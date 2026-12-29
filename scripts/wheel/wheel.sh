#!/usr/bin/env bash
set -euo pipefail
# Steps of wheel-systems.yml: the downstream project's job `wheel`, taken from
# the commit under test itself, on one runner, with step numbers and exit codes
# in the public log and everything else in a sealed file.
#
# Usage: wheel.sh plan|fetch|job|help|seal
#
#   plan   (plan job) check the input `commit` and the recipient of the sealed
#          files; set the output `sha`
#   fetch  fetch the project at SHA into $RUNNER_TEMP/private/src; refuse a
#          lock file that names a server other than PyPI, or a spectrafit-core
#          other than the released files in scripts/wheel/core-*.txt; read the
#          job (scripts/py/wheel_job.py) and check that it asks for the uv
#          that is installed
#   job    run the job's own scripts in their order as the runner would (bash
#          -e -o pipefail, the job's environment, a private GITHUB_ENV whose
#          lines reach the next step). A failed step does not stop the later
#          ones, so that one run tells as much as it can; the exit code is
#          then 1 all the same
#   help   the help page of the installed program and of each of its commands
#   seal   seal the logs to keys/results.age.pub as
#          public/log-wheel-<SYSTEM>.age
#
# The public log gets one line per step: its number in the job, exit code and
# seconds. Script texts, their output, names of files, git and install
# messages stay in $RUNNER_TEMP/private/log.
# Environment: SHA and SYSTEM (the runner label); SOURCE_URL and SOURCE_TOKEN
# for `fetch` only; GITHUB_EVENT_PATH for `plan`.
# Exit codes: 0 success, 1 a failed check (::error:: line). Works with bash 3.2
# and with Git Bash on Windows.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"
# shellcheck source=scripts/lib/check.sh
. "$here/../lib/check.sh"
# shellcheck source=scripts/lib/git.sh
. "$here/../lib/git.sh"
# shellcheck source=scripts/lib/shards.sh
. "$here/../lib/shards.sh"
# shellcheck source=scripts/lib/seal.sh
. "$here/../lib/seal.sh"

readonly SOURCE_USER=spectrafit-v2-build-insider
readonly CORE_HASHES="$here/core-0.2.0a1.txt"

# Runs wheel_job.py in an environment of its own; its Python is kept apart, so
# that the job under test finds the same Pythons as on a fresh runner.
wheel_job() {
    UV_PYTHON_INSTALL_DIR="$(private_dir python)" uv run -q --no-project --python 3.13 \
        --with-requirements "$here/requirements.txt" python -I "$here/../py/wheel_job.py" "$@"
}

check_system() {
    case ${SYSTEM:-} in
        ubuntu-latest | macos-latest | windows-latest) ;;
        *) die "SYSTEM is not one of the runner labels" ;;
    esac
}

step_plan() {
    local sha
    sha=$(event_input commit)
    is_sha40 "$sha" || die "commit must be a full 40-character commit SHA"
    recipient_check
    set_output sha "$sha"
    say "plan: ok"
}

step_fetch() {
    local cred log src rc=0
    check_system
    is_sha40 "${SHA:-}" || die "the plan job published no valid sha"
    require_env SOURCE_URL SOURCE_TOKEN
    cred=$(basic_auth "$SOURCE_USER" "$SOURCE_TOKEN")
    mask "$cred"
    src="$(private_dir src)"
    log="$(private_dir log)/fetch.log"
    fetch_at_sha "$src" "$SOURCE_URL" "$cred" "$SHA"
    run_quiet "$log" wheel_job lock "$src/uv.lock" "$CORE_HASHES" || rc=$?
    case $rc in
        0) say "lock file: PyPI only, released spectrafit-core" ;;
        3) die "the lock file names a package server other than PyPI (address not shown)" ;;
        5) die "the lock file does not name the released spectrafit-core files" ;;
        *) die "the lock file could not be checked (exit $rc, details in the sealed log)" ;;
    esac
    run_quiet "$log" wheel_job steps "$src" "$SYSTEM" "$(private_dir steps)" ||
        die "the job could not be read (exit $?, details in the sealed log)"
    [[ $(uv --version) == "uv $(cat "$(private_dir steps)/uv.txt")"* ]] ||
        die "the job asks for another uv than this workflow installs"
    say "job: read"
}

# Sets RC to the exit code of script FILE, run in the project with the
# variables of the arrays job_env and own_env; its output goes to LOG.
run_script() {
    local file=$1 log=$2
    RC=0
    (cd "$(private_dir src)" && run_quiet "$log" env "${job_env[@]}" "${own_env[@]}" \
        "$BASH" --noprofile --norc -e -o pipefail "$file" </dev/null) || RC=$?
}

read_env() {
    local line
    while IFS= read -r line; do
        line=${line%$'\r'}
        [[ $line =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || die "the job sets its environment in an unknown form"
        job_env+=("$line")
    done <"$1"
}

step_job() {
    local steps logs number kind start total failed='' job_env=() own_env=()
    steps=$(private_dir steps)
    logs=$(private_dir log)
    [[ -f $steps/plan.txt ]] || die "the job was not read"
    total=$(wc -l <"$steps/plan.txt" | tr -d ' ')
    read_env "$steps/env.txt"
    own_env=("GITHUB_SHA=$SHA" "GITHUB_WORKSPACE=$(private_dir src)" "GITHUB_ENV=$steps/github-env"
        "GITHUB_PATH=$steps/github-path" "GITHUB_OUTPUT=$steps/github-output"
        "GITHUB_STEP_SUMMARY=$steps/github-summary")
    : >"$steps/github-path"
    while read -r number kind <&3; do
        case $kind in
            action) say "step $number of $total: done by this workflow" ;;
            other) say "step $number of $total: not for this system" ;;
            run)
                : >"$steps/github-env"
                start=$(date +%s)
                run_script "$steps/$number.sh" "$logs/step-$number.log"
                say "step $number of $total: exit $RC, $(($(date +%s) - start)) s"
                [[ $RC == 0 ]] || failed="$failed $number"
                read_env "$steps/github-env"
                [[ ! -s $steps/github-path ]] || die "the job changes PATH, which this script does not do"
                ;;
            *) die "the plan of the job is malformed" ;;
        esac
    done 3<"$steps/plan.txt"
    printf '%s\n' "${job_env[@]}" >"$steps/env.txt"
    [[ -z $failed ]] || die "failed steps:$failed (output only in the sealed log)"
    say "verdict: pass"
}

step_help() {
    local steps bin programs=() line rc=0
    steps=$(private_dir steps)
    bin=$(sed -n 's/^BIN=//p' "$steps/env.txt" | tail -n 1)
    bin="$(private_dir src)/$bin"
    [[ -d $bin ]] || die "help: the package is not installed"
    while IFS= read -r line; do
        programs+=("$line")
    done <"$steps/programs.txt"
    run_quiet "$(private_dir log)/help.log" wheel_job help "$bin" "${programs[@]}" || rc=$?
    [[ $rc == 0 ]] || die "help: exit $rc (output only in the sealed log)"
    say "help: exit 0"
}

step_seal() {
    local logs all file
    check_system
    logs=$(private_dir log)
    all="$(private_dir sealed)/all.log"
    printf 'system %s, commit %s\n' "$SYSTEM" "${SHA:-unknown}" >"$all"
    for file in "$(private_dir git)"/*.log "$logs"/*.log; do
        [[ -f $file ]] || continue
        printf '\n===== %s\n' "$(basename "$file")" >>"$all"
        cat "$file" >>"$all"
    done
    seal "$all" "$(public_dir)/log-wheel-$SYSTEM.age"
    say "log: sealed"
}

case ${1:-} in
    plan | fetch | job | help | seal) "step_$1" ;;
    *) die "usage: wheel.sh plan|fetch|job|help|seal" ;;
esac
