#!/usr/bin/env bash
set -euo pipefail
# Steps of wheel-systems.yml: the jobs of the downstream project's own test
# workflow, taken from the commit under test itself, each on a runner of its
# own, with step numbers, exit codes and counts of tests in the public log and
# everything else in a sealed file.
#
# Usage: wheel.sh plan|fetch|matrix|read|job|help|seal|summary
#
#   plan   (plan job) check the inputs `commit` and `jobs` (wheel or all) and
#          the recipient of the sealed files; set the outputs `sha` and `jobs`
#   fetch  fetch the project at SHA into $RUNNER_TEMP/private/src; refuse a
#          lock file that names a server other than PyPI, or a spectrafit-core
#          other than the released files in scripts/wheel/core-*.txt
#   matrix (plan job, after fetch) set the output `matrix`: the runs the jobs
#          JOBS need, as scripts/py/wheel_job.py lists them
#   read   read the steps of row JOB_ROW of the job JOB_NAME
#          (scripts/py/wheel_job.py) and check that it asks for the uv and the
#          Node.js that are installed
#   job    run the job's own scripts in their order as the runner would (bash
#          -e -o pipefail, the environment of the job and of the step, a
#          private GITHUB_ENV whose lines reach the next step). A failed step
#          does not stop the later ones, so that one run tells as much as it
#          can; the exit code is then 1 all the same. It is 1 also when the
#          scripts took longer than the time limit of the job
#   help   the help page of the installed program and of each of its commands
#   seal   seal the logs to keys/results.age.pub as
#          public/log-<JOB_NAME>-<JOB_ROW>-<SYSTEM>.age
#   summary
#          (summary job) fail unless RUN_RESULT, the result of all runs of
#          MATRIX, is "success"
#
# The public log gets one line per step: its number in the job, exit code and
# seconds, and the counts of the last summary line of pytest, if there is one.
# Script texts, their output, names of files, git and install
# messages stay in $RUNNER_TEMP/private/log.
# Environment: SHA; SYSTEM (the runner label), JOB_NAME and JOB_ROW for a run;
# SOURCE_URL and SOURCE_TOKEN for `fetch` only; GITHUB_EVENT_PATH for `plan`;
# JOBS for `matrix`; MATRIX and RUN_RESULT for `summary`.
# What differs from the project's own run: its folder lies below RUNNER_TEMP,
# the commit is checked out itself and not a merge with main, and the GITHUB_*
# values not listed in `job` are those of this workflow.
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

# The run is one of the matrix: a job name, a row and a runner label.
check_run() {
    check_system
    [[ ${JOB_NAME:-} =~ ^[a-z][a-z0-9-]*$ ]] || die "JOB_NAME is not a job name"
    is_uint "${JOB_ROW:-}" || die "JOB_ROW is not a number"
}

step_plan() {
    local sha jobs
    sha=$(event_input commit)
    is_sha40 "$sha" || die "commit must be a full 40-character commit SHA"
    jobs=$(event_input jobs)
    jobs=${jobs:-wheel}
    [[ $jobs == wheel || $jobs == all ]] || die "jobs must be wheel or all"
    recipient_check
    set_output sha "$sha"
    set_output jobs "$jobs"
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
}

step_matrix() {
    local found
    [[ ${JOBS:-} == wheel || ${JOBS:-} == all ]] || die "the plan job published no valid jobs"
    found=$(wheel_job matrix "$(private_dir src)" "$JOBS" 2>"$(private_dir log)/matrix.log") ||
        die "the jobs could not be read (exit $?, run wheel_job.py matrix on the commit for the reason)"
    found=${found%$'\r'}
    set_output matrix "$found"
    say "matrix: $(grep -o '"job"' <<<"$found" | grep -c '') runs"
}

step_read() {
    local steps uv node
    check_run
    steps=$(private_dir steps)
    run_quiet "$(private_dir log)/read.log" wheel_job steps "$(private_dir src)" "$SYSTEM" "$steps" "$JOB_NAME" "$JOB_ROW" ||
        die "the job could not be read (exit $?, details in the sealed log)"
    uv=$(cat "$steps/uv.txt")
    node=$(cat "$steps/node.txt")
    [[ -z $uv || "$(uv --version) " == "uv $uv "* ]] ||
        die "the job asks for another uv than this workflow installs"
    [[ -z $node || $(node --version) == "v$node" ]] ||
        die "the job asks for another Node.js than this workflow installs"
    say "job: read"
}

# Prints the counts of the last summary line of pytest in LOG, such as
# "3 passed, 1 skipped"; nothing when there is none. Only numbers and the words
# of the list leave the log.
test_counts() {
    local word='(failed|passed|skipped|deselected|xfailed|xpassed|warnings?|errors?|subtests passed)'
    tr -d '\r' <"$1" | sed $'s/\033\\[[0-9;]*m//g' |
        grep -E "^(=+ )?[0-9]+ $word(, [0-9]+ $word)* in [0-9.]+s( \([0-9:]+\))?( =+)?\$" | tail -n 1 |
        grep -oE "[0-9]+ $word" | paste -s -d , - | sed 's/,/, /g' || true
}

# Sets RC to the exit code of script FILE, run in the project with the
# variables of the arrays job_env and own_env, then those of the file ENV; its
# output goes to LOG. The names this workflow uses for itself are not passed on.
run_script() {
    local file=$1 log=$2 line step_env=()
    while IFS= read -r line; do
        step_env+=("$line")
    done <"$3"
    RC=0
    (cd "$(private_dir src)" && run_quiet "$log" env -u SHA -u SYSTEM -u JOB_NAME -u JOB_ROW \
        ${job_env[@]+"${job_env[@]}"} "${own_env[@]}" ${step_env[@]+"${step_env[@]}"} \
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
    local steps logs number kind start begin limit total counts failed='' job_env=() own_env=()
    steps=$(private_dir steps)
    logs=$(private_dir log)
    [[ -f $steps/plan.txt ]] || die "the job was not read"
    total=$(wc -l <"$steps/plan.txt" | tr -d ' ')
    read_env "$steps/env.txt"
    limit=$(cat "$steps/minutes.txt")
    is_uint "$limit" || die "the time limit of the job is malformed"
    begin=$(date +%s)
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
                run_script "$steps/$number.sh" "$logs/step-$number.log" "$steps/$number.env"
                counts=$(test_counts "$logs/step-$number.log")
                say "step $number of $total: exit $RC, $(($(date +%s) - start)) s${counts:+, tests: $counts}"
                [[ $RC == 0 ]] || failed="$failed $number"
                read_env "$steps/github-env"
                [[ ! -s $steps/github-path ]] || die "the job changes PATH, which this script does not do"
                ;;
            *) die "the plan of the job is malformed" ;;
        esac
    done 3<"$steps/plan.txt"
    printf '%s\n' ${job_env[@]+"${job_env[@]}"} >"$steps/env.txt"
    [[ -z $failed ]] || die "failed steps:$failed (output only in the sealed log)"
    (($(date +%s) - begin <= limit * 60)) || die "the job took longer than its limit of $limit minutes"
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
    check_run
    logs=$(private_dir log)
    all="$(private_dir sealed)/all.log"
    printf 'job %s, row %s, system %s, commit %s\n' "$JOB_NAME" "$JOB_ROW" "$SYSTEM" "${SHA:-unknown}" >"$all"
    for file in "$(private_dir git)"/*.log "$logs"/*.log; do
        [[ -f $file ]] || continue
        printf '\n===== %s\n' "$(basename "$file")" >>"$all"
        cat "$file" >>"$all"
    done
    seal "$all" "$(public_dir)/log-$JOB_NAME-$JOB_ROW-$SYSTEM.age"
    say "log: sealed"
}

step_summary() {
    local number
    number=$(grep -o '"job"' <<<"${MATRIX:-}" | grep -c '' || true)
    ((number > 0)) || die "the plan job published no runs"
    [[ ${RUN_RESULT:-} == success ]] || die "not every one of the $number runs passed"
    summary "all $number runs passed"
    say "verdict: pass, $number runs"
}

case ${1:-} in
    plan | fetch | matrix | read | job | help | seal | summary) "step_$1" ;;
    *) die "usage: wheel.sh plan|fetch|matrix|read|job|help|seal|summary" ;;
esac
