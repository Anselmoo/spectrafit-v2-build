#!/usr/bin/env bash
set -euo pipefail
# Steps of mutation.yml: the downstream project's full mutation run at one
# commit, one runner per part, with public numbers and sealed results.
#
# Usage: mutation.sh plan|prepare|stats|seal-stats|open-stats|part|seal|
#                    verdict-stats|verdict|summary DIR|cleanup
#
#   plan        (plan job) read the inputs, resolve insider_ref to one commit
#               SHA, count the project's parts and set the outputs `sha`,
#               `matrix` (JSON list of part numbers) and `max_parallel`
#   prepare     (stats and part jobs) fetch the project at SHA into
#               ./downstream and install it as the gate jobs do; the time is
#               exported as MUTATION_START for the step limit
#   stats       `poe mutate-stats --jobs auto`, output to a private log only;
#               writes public/counts-stats.txt (format, exit, seconds) and, on
#               exit 0, public/stats.age: the stats file for the parts of this
#               run (carry_seal). Exits 0 whatever the exit code
#   seal-stats  seal the log to keys/results.age.pub as public/log-stats.age
#   open-stats  (part job) open $RUNNER_TEMP/stats/stats.age into the project
#   part        resolve PART to its private name and run `poe mutate --jobs
#               auto --part NAME --step-limit SECONDS --keep-stats`, output to
#               a private log only. SECONDS ends the run STOP_MARGIN before the
#               job's own timeout (JOB_MINUTES after MUTATION_START), so that
#               a part that does not fit still uploads what it judged. Writes
#               public/counts-part-<k>.txt (write_part_file). Exits 0 whatever
#               the exit code
#   seal        pack the result files that exist and the log and seal them as
#               public/result-part-<k>.age; the plaintext is deleted
#   verdict-stats, verdict
#               fail this job when its counts file is missing or malformed,
#               its exit is not 0 or the part was stopped (after the uploads)
#   summary DIR (summary job) one line per part with its numbers, the totals
#               and a verdict; fails on a missing or malformed file, an exit
#               other than 0, a stopped part, a part without mutants, or
#               judged and planned counts that differ
#   cleanup     remove ~/.netrc
#
# The public log carries part numbers, exit codes, durations and counts only.
# The names of the parts, the project's own output, install logs and git
# messages stay under $RUNNER_TEMP/private.
# Environment: INSIDER_USER, INSIDER_REPO_URL, INSIDER_TOKEN, CORE_PYPI_URL,
# CORE_READ_USER, CORE_READ_TOKEN; SHA in the stats and part jobs, PART and
# JOB_MINUTES in the part job, MATRIX (the plan's output) in the summary job;
# GITHUB_EVENT_PATH for the inputs insider_ref, parts, max_parallel,
# core_version. Exit codes: 0 success, 1 a failed check (::error:: line).

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
py="$here/../py"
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
# shellcheck source=scripts/lib/mutation.sh
. "$here/../lib/mutation.sh"

# Seconds kept back from the job's timeout: the tool needs up to 150 s to stop
# its workers, then writes the results; sealing and uploading follow.
readonly STOP_MARGIN=900
readonly PARTS_FILE=tools/mutation_parts.py
readonly STATS_FILE=downstream/mutants/mutmut-stats.json

step_plan() {
    local cred dir count
    read_mutation_inputs
    require_env INSIDER_REPO_URL INSIDER_TOKEN
    recipient_check
    cred=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$cred"
    dir="$(private_dir plan)/downstream"
    fetch_ref "$dir" "$INSIDER_REPO_URL" "$cred" "$INSIDER_REF"
    count=$(python3 -I "$py/mutation_parts.py" count "$dir/$PARTS_FILE" 2>/dev/null) ||
        die "the project has no usable list of parts"
    select_parts "$count"
    set_output sha "$FETCHED_SHA"
    set_output matrix "[$(IFS=,; printf '%s' "${SELECTED[*]}")]"
    set_output max_parallel "$MAX_PARALLEL"
    say "parts: ${#SELECTED[@]} of $count, at most $MAX_PARALLEL at once; core: ${CORE_VERSION:-from the lock}"
}

step_prepare() {
    local cred
    set_env MUTATION_START "$(date +%s)"
    read_mutation_inputs
    check_mutation_env
    require_env INSIDER_REPO_URL INSIDER_TOKEN
    registry_netrc
    cred=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$cred"
    fetch_at_sha downstream "$INSIDER_REPO_URL" "$cred" "$SHA"
    install_downstream downstream "$CORE_VERSION" "$(private_dir mutation)/install.log"
    say "prepared"
}

# in_project LOG CMD...: run CMD in ./downstream with its output in LOG; the
# runner files point at private ones, so a CI-aware tool cannot write to the
# public run page or to later steps.
in_project() {
    local log=$1 priv
    shift
    priv=$(private_dir mutation)
    (cd downstream && run_quiet "$log" env "GITHUB_OUTPUT=$priv/output" "GITHUB_ENV=$priv/env" \
        "GITHUB_PATH=$priv/path" "GITHUB_STEP_SUMMARY=$priv/step-summary" "$@")
}

step_stats() {
    local start rc=0 out
    check_mutation_env
    out=$(public_dir)
    start=$(date +%s)
    in_project "$(private_dir mutation)/stats.log" uv run --no-sync poe mutate-stats --jobs auto || rc=$?
    write_stats_file "$out/counts-stats.txt" "$rc" "$(($(date +%s) - start))"
    say "stats: $(tail -n 2 "$out/counts-stats.txt" | tr '\n' ' ')"
    [[ $rc == 0 ]] || return 0
    [[ -s $STATS_FILE ]] || die "the stats step wrote no file"
    carry_seal "$STATS_FILE" "$out/stats.age"
    say "stats: encrypted for the parts of this run"
}

step_seal_stats() {
    local log
    log="$(private_dir mutation)/stats.log"
    [[ -f $log ]] || die "the stats step has no log to seal"
    seal "$log" "$(public_dir)/log-stats.age"
    say "stats: log sealed"
}

step_open_stats() {
    [[ -f $RUNNER_TEMP/stats/stats.age ]] || die "the stats artifact is missing"
    mkdir -p "$(dirname "$STATS_FILE")"
    carry_open "$RUNNER_TEMP/stats/stats.age" "$STATS_FILE"
    say "stats: opened"
}

step_part() {
    local name start now limit rc=0 crc=0 counts priv
    check_mutation_env
    check_part
    if ! is_uint "${MUTATION_START:-}" || ! is_uint "${JOB_MINUTES:-}"; then
        die "the job's start or its timeout is not known"
    fi
    name=$(python3 -I "$py/mutation_parts.py" name "downstream/$PARTS_FILE" "$PART" 2>/dev/null) ||
        die "part $PART does not exist"
    now=$(date +%s)
    limit=$((MUTATION_START + JOB_MINUTES * 60 - STOP_MARGIN - now))
    ((limit > 0)) || die "no time is left for part $PART"
    priv=$(private_dir mutation)
    start=$now
    in_project "$priv/part.log" uv run --no-sync poe mutate --jobs auto --part "$name" \
        --step-limit "$limit" --keep-stats || rc=$?
    counts=$(python3 -I "$py/mutation_counts.py" downstream/mutants 2>"$priv/counts.log") || crc=$?
    if [[ $crc != 0 ]]; then
        warn "part $PART: its results could not be counted"
        counts=$'planned=0\njudged=0\nsurvived=0\nstopped=0'
        [[ $rc != 0 ]] || rc=1
    fi
    # shellcheck disable=SC2046 # four numbers, one word each
    write_part_file "$(public_dir)/counts-part-$PART.txt" "$PART" "$rc" "$(($(date +%s) - start))" \
        $(printf '%s\n' "$counts" | cut -d= -f2)
    say "part $PART: $(sed 1,2d "$(public_dir)/counts-part-$PART.txt" | tr '\n' ' ')"
}

step_seal() {
    local priv pack file
    check_part
    priv=$(private_dir mutation)
    pack=$(private_dir pack)
    [[ -f $priv/part.log ]] || die "part $PART has no log to seal"
    mv "$priv/part.log" "$pack/part.log"
    for file in results.txt part.txt gate.json stopped.txt mutmut-run.log; do
        if [[ -f downstream/mutants/$file ]]; then
            cp "downstream/mutants/$file" "$pack/$file"
        fi
    done
    tar -czf "$priv/result.tar.gz" -C "$pack" .
    rm -rf "$pack"
    seal "$priv/result.tar.gz" "$(public_dir)/result-part-$PART.age"
    say "part $PART: results sealed"
}

step_verdict_stats() {
    read_stats_file "$(public_dir)/counts-stats.txt" || die "the stats step wrote no valid counts file"
    [[ $STATS_EXIT == 0 ]] || die "the stats step failed with exit $STATS_EXIT (output only in the sealed log)"
}

step_verdict() {
    check_part
    read_part_file "$(public_dir)/counts-part-$PART.txt" "$PART" || die "part $PART wrote no valid counts file"
    [[ $PART_STOPPED == 0 ]] || die "part $PART stopped at its time limit with $PART_JUDGED of $PART_PLANNED judged"
    [[ $PART_EXIT == 0 ]] || die "part $PART failed with exit $PART_EXIT (output only in the sealed results)"
}

step_summary() {
    local dir=${1:-} rc=0 k parts=() problems=0 planned=0 judged=0 survived=0 total
    [[ -n $dir ]] || die "usage: mutation.sh summary DIR"
    [[ ${MATRIX:-} =~ ^\[[0-9]+(,[0-9]+)*\]$ ]] || die "the plan job published no valid list of parts"
    IFS=, read -r -a parts <<<"${MATRIX//[\[\]]/}"
    read_stats_file "$dir/counts-stats.txt" || rc=$?
    if [[ $rc != 0 ]]; then
        say "stats missing or malformed"
        problems=1
    else
        say "stats exit=$STATS_EXIT seconds=$STATS_SECONDS"
        [[ $STATS_EXIT == 0 ]] || problems=1
    fi
    for k in "${parts[@]}"; do
        rc=0
        read_part_file "$dir/counts-part-$k.txt" "$k" || rc=$?
        if [[ $rc != 0 ]]; then
            if [[ $rc == 2 ]]; then say "part $k missing"; else say "part $k malformed"; fi
            problems=$((problems + 1))
            continue
        fi
        say "part $k exit=$PART_EXIT seconds=$PART_SECONDS planned=$PART_PLANNED judged=$PART_JUDGED survived=$PART_SURVIVED stopped=$PART_STOPPED"
        planned=$((planned + PART_PLANNED))
        judged=$((judged + PART_JUDGED))
        survived=$((survived + PART_SURVIVED))
        if ((PART_EXIT != 0 || PART_STOPPED != 0 || PART_PLANNED == 0 || PART_JUDGED != PART_PLANNED)); then
            problems=$((problems + 1))
        fi
    done
    total="${#parts[@]} parts, $judged of $planned mutants judged, $survived survived"
    say "total: $total"
    if ((problems == 0)); then
        say "verdict: pass"
        summary "mutation: pass, $total"
    else
        say "verdict: fail"
        summary "mutation: fail, $total"
        die "$problems of $((${#parts[@]} + 1)) results failed, are incomplete, missing or malformed (lines above)"
    fi
}

step_cleanup() {
    rm -f "$HOME/.netrc"
}

case ${1:-} in
    plan | prepare | stats | part | seal | verdict | cleanup) "step_$1" ;;
    seal-stats) step_seal_stats ;;
    open-stats) step_open_stats ;;
    verdict-stats) step_verdict_stats ;;
    summary) step_summary "${2:-}" ;;
    *) die "usage: mutation.sh plan|prepare|stats|seal-stats|open-stats|part|seal|verdict-stats|verdict|summary DIR|cleanup" ;;
esac
