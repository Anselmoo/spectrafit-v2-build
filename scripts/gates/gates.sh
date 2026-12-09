#!/usr/bin/env bash
set -euo pipefail
# Steps of gates.yml: named check gates of the downstream project at one
# commit, one runner per gate, with a public exit code and a sealed log.
#
# Usage: gates.sh plan|prepare|run|seal|verdict|summary DIR|cleanup
#
#   plan     (plan job) read the inputs, resolve insider_ref to one commit SHA
#            and set the outputs `sha` and `matrix` (JSON list of gate names)
#   prepare  (gate job) fetch the downstream project at SHA into ./downstream,
#            add base_sha to the clone when given (depth 1: `git show
#            <base>:<file>` works, merge-base does not), and install it as the
#            shard jobs do (scripts/lib/downstream.sh)
#   run      in ./downstream: `uv run --locked poe ci-gate <GATE>` with
#            BASE_SHA set to base_sha (may be empty); stdout and stderr go to
#            a private log only. With core_version given, UV_NO_SYNC=1 is set
#            as well, because `uv run --locked` would otherwise reinstall the
#            lock's spectrafit-core over the requested one. GITHUB_OUTPUT,
#            GITHUB_ENV, GITHUB_PATH and GITHUB_STEP_SUMMARY point at private
#            files for the command, so a CI-aware tool cannot write to the
#            public run page or later steps. Writes
#            public/gate-<GATE>.txt: gate=<GATE>, exit=<int>, seconds=<int>.
#            Exits 0 whatever the gate's exit code (the verdict step fails)
#   seal     seal the log to keys/results.age.pub as
#            public/log-gate-<GATE>.age; the plaintext is deleted
#   verdict  fail this job when the gate file is missing or malformed or its
#            exit is not 0 (after the uploads)
#   summary DIR
#            (summary job) read gate-<name>.txt for every requested gate in
#            DIR, print one line per gate (name, exit, seconds) and a verdict;
#            fails on a missing or malformed file or any exit other than 0;
#            an absent DIR (no gate uploaded anything) counts as empty
#   cleanup  remove ~/.netrc
#
# The public log carries gate names, exit codes and durations only; the
# gate's own output, install logs and git messages stay under
# $RUNNER_TEMP/private.
# Environment: INSIDER_USER, INSIDER_REPO_URL, INSIDER_TOKEN, CORE_PYPI_URL,
# CORE_READ_USER, CORE_READ_TOKEN; SHA and GATE in the gate job;
# GITHUB_EVENT_PATH for the inputs insider_ref, base_sha, gates, core_version.
# Exit codes: 0 success, 1 a failed check (::error:: line).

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
# shellcheck source=scripts/lib/registry.sh
. "$here/../lib/registry.sh"
# shellcheck source=scripts/lib/seal.sh
. "$here/../lib/seal.sh"
# shellcheck source=scripts/lib/gates.sh
. "$here/../lib/gates.sh"

step_plan() {
    local cred
    read_gate_inputs
    require_env INSIDER_REPO_URL INSIDER_TOKEN
    recipient_check
    cred=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$cred"
    fetch_ref "$(private_dir plan)/downstream" "$INSIDER_REPO_URL" "$cred" "$INSIDER_REF"
    set_output sha "$FETCHED_SHA"
    set_output matrix "$(json_list "${GATES[@]}")"
    say "gates: ${GATES[*]}; base: ${BASE_SHA:-none}; core: ${CORE_VERSION:-from the lock}"
}

step_prepare() {
    local cred
    read_gate_inputs
    check_gate_env
    require_env INSIDER_REPO_URL INSIDER_TOKEN
    registry_netrc
    cred=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$cred"
    fetch_at_sha downstream "$INSIDER_REPO_URL" "$cred" "$SHA"
    [[ -z $BASE_SHA ]] || fetch_commit downstream "$cred" "$BASE_SHA"
    install_downstream downstream "$CORE_VERSION" "$(private_dir gate)/install.log"
    say "gate $GATE prepared"
}

step_run() {
    local priv log start rc=0 envs
    read_gate_inputs
    check_gate_env
    priv=$(private_dir gate)
    log="$priv/gate.log"
    envs=("BASE_SHA=$BASE_SHA" "GITHUB_OUTPUT=$priv/output" "GITHUB_ENV=$priv/env"
        "GITHUB_PATH=$priv/path" "GITHUB_STEP_SUMMARY=$priv/step-summary")
    if [[ -n $CORE_VERSION ]]; then
        envs+=(UV_NO_SYNC=1)
    fi
    start=$(date +%s)
    (cd downstream && run_quiet "$log" env "${envs[@]}" uv run --locked poe ci-gate "$GATE") || rc=$?
    write_gate_file "$(public_dir)/gate-$GATE.txt" "$GATE" "$rc" "$(($(date +%s) - start))"
    say "gate $GATE: exit $rc"
}

step_seal() {
    local log
    is_gate_name "${GATE:-}" || die "the gate name is not set or malformed"
    log="$(private_dir gate)/gate.log"
    [[ -f $log ]] || die "gate $GATE has no log to seal"
    seal "$log" "$(public_dir)/log-gate-$GATE.age"
    say "gate $GATE: log sealed"
}

step_verdict() {
    local rc=0
    is_gate_name "${GATE:-}" || die "the gate name is not set or malformed"
    read_gate_file "$(public_dir)/gate-$GATE.txt" "$GATE" || rc=$?
    [[ $rc == 0 ]] || die "gate $GATE wrote no valid result file"
    [[ $GATE_EXIT == 0 ]] || die "gate $GATE failed with exit $GATE_EXIT (output only in the sealed log)"
}

step_summary() {
    local dir=${1:-} name rc problems=0
    read_gate_inputs
    [[ -n $dir ]] || die "usage: gates.sh summary DIR"
    for name in "${GATES[@]}"; do
        rc=0
        read_gate_file "$dir/gate-$name.txt" "$name" || rc=$?
        case $rc in
            0)
                say "$name exit=$GATE_EXIT seconds=$GATE_SECONDS"
                [[ $GATE_EXIT == 0 ]] || problems=$((problems + 1))
                ;;
            2)
                say "$name missing"
                problems=$((problems + 1))
                ;;
            *)
                say "$name malformed"
                problems=$((problems + 1))
                ;;
        esac
    done
    if ((problems == 0)); then
        say "verdict: pass (${#GATES[@]} gates)"
        summary "gates: pass, ${#GATES[@]} gates"
    else
        say "verdict: fail ($problems of ${#GATES[@]} gates)"
        summary "gates: fail, $problems of ${#GATES[@]} gates"
        die "$problems of ${#GATES[@]} gates failed, are missing or malformed (lines above)"
    fi
}

step_cleanup() {
    rm -f "$HOME/.netrc"
}

case ${1:-} in
    plan | prepare | run | seal | verdict | cleanup) "step_$1" ;;
    summary) step_summary "${2:-}" ;;
    *) die "usage: gates.sh plan|prepare|run|seal|verdict|summary DIR|cleanup" ;;
esac
