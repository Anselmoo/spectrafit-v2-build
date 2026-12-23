#!/usr/bin/env bash
set -euo pipefail
# Steps of run-shards.yml: the downstream project's batch worker run as a
# Slurm-style array on GitHub-hosted runners, one runner per shard, with the
# result files sealed.
#
# Usage: worker.sh plan|prepare|work|seal|summary DIR|cleanup
#
#   plan     (plan job) read the inputs, resolve insider_ref to one commit
#            SHA, and check the committed shard directory there: manifest.json
#            must list exactly `shards` shards and shard-<k>.json must exist
#            for each k (scripts/py/manifest.py). Sets the outputs `sha` and
#            `matrix` ([0..shards-1])
#   prepare  (shard job) fetch the project at SHA into ./downstream and
#            install it (scripts/lib/downstream.sh)
#   work     copy the shard directory to a private work directory and run the
#            worker module with SPECTRAFIT_RUN_MANIFEST=<work dir>/manifest.json
#            and SLURM_ARRAY_TASK_ID=<k>, all output to a private log. The
#            module is WORKER_MODULE (python -I -m), or the one the committed
#            file <shard_dir>/worker names (python -m, run from the
#            checkout). GITHUB_OUTPUT, GITHUB_ENV, GITHUB_PATH and
#            GITHUB_STEP_SUMMARY point at private files for the worker, so it
#            cannot write to the public run page or later steps. Writes
#            public/status-shard-<k>.txt (shard, shards, worker_exit,
#            result 0|1). A failing item is a row of the result, not a
#            failure; only a missing result file (a lost shard) fails the job
#   seal     seal results/result-<k>.json to keys/results.age.pub as
#            public/result-shard-<k>.age; the plaintext is deleted
#   summary DIR
#            (summary job) fail when the sealed result of any shard is missing
#   cleanup  remove ~/.netrc
#
# The public log carries shard numbers and exit codes only. The inputs are
# restricted to neutral forms (insider_ref main or a full SHA, shard_dir
# runs/<name>), because the run page shows them.
# Environment: INSIDER_USER, INSIDER_REPO_URL, INSIDER_TOKEN, CORE_PYPI_URL,
# CORE_READ_USER, CORE_READ_TOKEN; SHA and SHARD in the shard job; GITHUB_EVENT_PATH for the
# inputs insider_ref, shard_dir, shards, core_version.
# Exit codes: 0 success, 1 a failed check or a lost shard (::error:: line).

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"
# shellcheck source=scripts/lib/check.sh
. "$here/../lib/check.sh"
# shellcheck source=scripts/lib/git.sh
. "$here/../lib/git.sh"
# shellcheck source=scripts/lib/downstream.sh
. "$here/../lib/downstream.sh"
# shellcheck source=scripts/lib/shards.sh
. "$here/../lib/shards.sh"
# shellcheck source=scripts/lib/seal.sh
. "$here/../lib/seal.sh"
py="$here/../py"

WORKER_MODULE=${WORKER_MODULE:-spectrafit.fitting._worker}

read_inputs() {
    read_common_inputs
    SHARD_DIR=$(event_input shard_dir)
    is_run_dir "$SHARD_DIR" || die "shard_dir must look like runs/<1 to 40 of a-z, 0-9, ->"
    CORE_VERSION=$(event_input core_version)
    [[ -z $CORE_VERSION ]] || is_dev_version "$CORE_VERSION" ||
        die "core_version must be empty or look like 0.1.4.dev20261125183533"
}

check_shard_dir() {
    local dir=$1 report rc=0
    [[ -d $dir ]] || die "shard_dir does not exist at this commit (it must be committed)"
    report=$(python3 -I "$py/manifest.py" "$dir" "$SHARDS") || rc=$?
    [[ $rc == 0 ]] || die "${report:-manifest check failed}"
    worker_args "$dir"
}

step_plan() {
    local cred checkout
    read_inputs
    require_env INSIDER_REPO_URL INSIDER_TOKEN
    recipient_check
    cred=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$cred"
    checkout="$(private_dir plan)/downstream"
    fetch_ref "$checkout" "$INSIDER_REPO_URL" "$cred" "$INSIDER_REF"
    check_shard_dir "$checkout/$SHARD_DIR"
    set_output sha "$FETCHED_SHA"
    set_output matrix "$(matrix_json "$SHARDS")"
    say "shards: $SHARDS (manifest and shard files present), core: ${CORE_VERSION:-from the lock}"
}

step_prepare() {
    local cred
    read_inputs
    check_shard_env
    require_env INSIDER_REPO_URL INSIDER_TOKEN
    registry_netrc
    cred=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$cred"
    fetch_at_sha downstream "$INSIDER_REPO_URL" "$cred" "$SHA"
    install_downstream downstream "$CORE_VERSION" "$(private_dir shard)/install.log"
    say "shard $SHARD of $SHARDS prepared"
}

# Set WORKER to the interpreter arguments of the worker of the shard directory $1.
worker_args() {
    local file="$1/worker" module
    WORKER=(-I -m "$WORKER_MODULE")
    [[ -e $file || -L $file ]] || return 0
    [[ -f $file && ! -L $file ]] || die "the worker file must be a regular file"
    module=$(<"$file")
    [[ $module =~ ^[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)*$ ]] || die "the worker file must hold one module name"
    WORKER=(-m "$module")
}

step_work() {
    local priv work rc=0 result=0
    read_inputs
    check_shard_env
    check_shard_dir "downstream/$SHARD_DIR"
    priv=$(private_dir shard)
    work="$priv/work"
    mkdir -p "$work/results"
    cp "downstream/$SHARD_DIR/manifest.json" "downstream/$SHARD_DIR/shard-$SHARD.json" "$work/"
    (cd downstream && export SLURM_ARRAY_TASK_ID="$SHARD" SPECTRAFIT_RUN_MANIFEST="$work/manifest.json" &&
        run_quiet "$priv/worker.log" env "GITHUB_OUTPUT=$priv/output" "GITHUB_ENV=$priv/env" \
            "GITHUB_PATH=$priv/path" "GITHUB_STEP_SUMMARY=$priv/step-summary" \
            .venv/bin/python "${WORKER[@]}") || rc=$?
    [[ ! -f $work/results/result-$SHARD.json ]] || result=1
    printf 'format=1\nshard=%s\nshards=%s\nworker_exit=%s\nresult=%s\n' "$SHARD" "$SHARDS" "$rc" "$result" \
        >"$(public_dir)/status-shard-$SHARD.txt"
    say "shard $SHARD: worker exit $rc, result file $([[ $result == 1 ]] && echo present || echo missing)"
    [[ $result == 1 ]] || die "shard $SHARD is lost: the worker wrote no result (output kept private)"
}

step_seal() {
    local file
    is_uint "${SHARD:-}" || die "shard index is not set"
    file="$RUNNER_TEMP/private/shard/work/results/result-$SHARD.json"
    [[ -f $file ]] || die "shard $SHARD has no result file to seal"
    seal "$file" "$(public_dir)/result-shard-$SHARD.age"
    say "shard $SHARD: result sealed"
}

step_summary() {
    local dir=${1:-} k=0 lost=0
    read_common_inputs
    [[ -d $dir ]] || die "usage: worker.sh summary DIR"
    while ((k < SHARDS)); do
        if [[ $(head -n 1 "$dir/result-shard-$k.age" 2>/dev/null) != age-encryption.org/v1 ]]; then
            say "problem: shard $k: sealed result missing (shard lost)"
            lost=$((lost + 1))
        fi
        k=$((k + 1))
    done
    say "total: $((SHARDS - lost))/$SHARDS shards with a sealed result"
    summary "run shards: $((SHARDS - lost))/$SHARDS shards with a sealed result"
    [[ $lost == 0 ]] || die "$lost of $SHARDS shards lost"
}

step_cleanup() {
    rm -f "$HOME/.netrc"
}

case ${1:-} in
    plan | prepare | work | seal | cleanup) "step_$1" ;;
    summary) step_summary "${2:-}" ;;
    *) die "usage: worker.sh plan|prepare|work|seal|summary DIR|cleanup" ;;
esac
