#!/usr/bin/env bash
set -euo pipefail
# Steps of tests-systems.yml: the downstream project's test suite at one commit
# on Windows and macOS, in PARTS parts per system or in some of them only, with
# counts in the public log and everything else in a sealed file.
#
# Usage: systems.sh plan|fetch|install|run|seal|verdict|summary DIR
#
#   plan     (plan job) check the inputs `commit` and `parts` and the recipient
#            of the sealed files. `parts` is a list such as
#            "windows-latest/6 macos-latest/1"; empty means all parts. Set the
#            outputs `sha`, `parts` (the list, in order, each part once) and
#            `matrix` (the same as JSON for the test job)
#   fetch    fetch the project at SHA into $RUNNER_TEMP/private/src; refuse a
#            lock file that names a server other than PyPI, so that no registry
#            credential is needed here. The files keep the line ends of the
#            commit (core.autocrlf=false) on Windows too. A user's own clone
#            there may get CRLF instead: what goes wrong only then is NOT
#            covered by this run
#   install  uv sync --locked, then npm ci --ignore-scripts
#   run      the project deals its test files to the parts itself
#            (python -m tools.suite_parts). Check that the parts together hold
#            every committed tests/**/test_*.py exactly once, collect this
#            part's files, then run them in three passes: the tests without a
#            mark serial or xdist_group on all processors, those of an
#            xdist_group with each group on one worker, and the serial ones in
#            one process. A red pass does not stop the next. The logs name each
#            test as it starts and ends. Two limits apply. A test that takes
#            longer than TEST_LIMIT seconds is ended with its worker, its stack
#            in the log; the first pass should then go on with a new worker.
#            But a pass can also stand still from there on (seen on Windows,
#            and with pytest-xdist 3.8 under loadgroup, so the other two do not
#            replace a worker). So each pass as a whole is killed after its own
#            limit (LIMIT_*, together below the limit of the job), which leaves
#            the time for the next passes and for `seal`. A pass without a
#            report of its own, killed or not, gets one from the results so
#            far, in which a test that started and did not end is an error
#            (py/watched_pytest.py); log/unended-<pass>.txt names these tests.
#            A file that cannot be collected is left out of the passes, counted
#            in `uncollected` and named in log/uncollected.txt; its error is in
#            log/collect.log.
#            Writes public/counts-<SYSTEM>-<PART>.txt: uncollected (files),
#            collected, tests, failures, errors, skipped, pytest_exit
#            (integers only)
#   seal     seal the logs and the JUnit reports as a tar.gz to
#            keys/results.age.pub: public/result-<SYSTEM>-<PART>.age
#   verdict  fail this part on a file that was not collected, a failure, an
#            error, a non-zero pytest exit, fewer tests run than collected, or none
#   summary DIR
#            (summary job) print one line per part in ASKED_PARTS (the plan's
#            output `parts`) and the sums per system from the counts files in
#            DIR, and say when these are not all parts; fail on a missing or
#            malformed file, on all that `verdict` fails on, and when
#            TEST_RESULT, the result of the test jobs, is not "success"
#
# Text recognition is not installed on these systems, so the tests that need it
# are skipped and appear in that count. With SF_REQUIRE_KATEX=1 a test that
# finds no formula program fails instead of being skipped.
# Test names, messages, file names, git and install messages stay under
# $RUNNER_TEMP/private. The tests see none of the secrets, and the runner files
# (GITHUB_OUTPUT and the like) they see are private ones.
# Environment: SHA, SYSTEM (the runner label) and PART (1..PARTS) in the test
# job; SOURCE_URL and SOURCE_TOKEN for `fetch` only; GITHUB_EVENT_PATH for
# `plan`; ASKED_PARTS and TEST_RESULT for `summary`.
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
# shellcheck source=scripts/lib/downstream.sh
. "$here/../lib/downstream.sh"
py="$here/../py"

readonly SOURCE_USER=spectrafit-v2-build-insider
readonly SYSTEMS='windows-latest macos-latest'
readonly PARTS=8
# The slowest test seen on these runners took 505 s.
readonly TEST_LIMIT=900
# Seconds for each pass. The slowest passes seen took 23 min (parallel) and 3 min (serial); the
# job ends after 90 min, and fetching, installing and sealing need about 5.
readonly LIMIT_PARALLEL=2700
readonly LIMIT_GROUPS=960
readonly LIMIT_SERIAL=960
readonly MARKS='not fuzz and not replay and not nightly'
readonly KEYS='uncollected collected tests failures errors skipped pytest_exit'

check_part() {
    case " $SYSTEMS " in
        *" ${SYSTEM:-none} "*) ;;
        *) die "SYSTEM is not one of the runner labels" ;;
    esac
    if ! is_uint "${PART:-}" || ((PART < 1 || PART > PARTS)); then
        die "PART must be in 1..$PARTS"
    fi
    is_sha40 "${SHA:-}" || die "the plan job published no valid sha"
}

value_of() {
    sed -n "s/^$1=//p" "$2" | tr -d '\r'
}

# in_project LOG CMD...: run CMD in the project, its output to LOG; CMD sees private runner files.
in_project() {
    local log=$1 own
    shift
    own=$(private_dir runner)
    (cd "$(private_dir src)" && run_quiet "$log" env "GITHUB_OUTPUT=$own/output" "GITHUB_ENV=$own/env" \
        "GITHUB_PATH=$own/path" "GITHUB_STEP_SUMMARY=$own/step-summary" \
        SF_REQUIRE_KATEX=1 UV_NO_SYNC=1 "$@" </dev/null)
}

# helper ARG...: run a helper of scripts/py on the project's own Python, as Windows runners
# promise no python3. The project's packages run code at its start, so a caller keeps what it
# prints private and takes single integers out of it with value_of and is_uint.
helper() {
    (cd "$(private_dir src)" && uv run -q --no-sync python -I "$@" 2>>"$(private_dir log)/helper.log")
}

# deal PART: write the files of a part to log/files-PART.txt, one per line.
deal() {
    local list
    list="$(private_dir log)/files-$1"
    in_project "$list.raw" uv run -q python -m tools.suite_parts "$PARTS" "$1" ||
        die "the project could not deal its test files (output only in the sealed file)"
    { tr -d '\r' <"$list.raw"; echo; } | sed '/^$/d' >"$list.txt"
}

# check_deal: fail unless the parts together hold every committed test file exactly once.
check_deal() {
    local logs part=1
    logs=$(private_dir log)
    while ((part <= PARTS)); do
        deal "$part"
        part=$((part + 1))
    done
    git -C "$(private_dir src)" -c core.quotePath=false ls-files tests | tr -d '\r' |
        grep -E '(^|/)test_[^/]*\.py$' | LC_ALL=C sort >"$logs/committed.txt" ||
        die "the project has no test files"
    cat "$logs"/files-*.txt | LC_ALL=C sort | cmp -s - "$logs/committed.txt" ||
        die "the parts do not hold every test file exactly once"
}

# all_parts: print every part as SYSTEM/PART, one per line, in order.
all_parts() {
    local system part
    for system in $SYSTEMS; do
        part=1
        while ((part <= PARTS)); do
            printf '%s/%s\n' "$system" "$part"
            part=$((part + 1))
        done
    done
}

# chosen_parts LIST: print the parts named in LIST in the order of all_parts, each once; all of them
# when LIST is empty. Returns 1 when LIST names anything else.
chosen_parts() {
    local all words word
    all=$(all_parts)
    words=$(printf '%s' "$1" | tr -s ' \t\r\n' '\n' | sed '/^$/d')
    [[ -n $words ]] || words=$all
    while IFS= read -r word; do
        grep -qxF -- "$word" <<<"$all" || return 1
    done <<<"$words"
    grep -xF -- "$words" <<<"$all"
}

step_plan() {
    local sha parts matrix='' part
    sha=$(event_input commit)
    is_sha40 "$sha" || die "commit must be a full 40-character commit SHA"
    parts=$(chosen_parts "$(event_input parts)") ||
        die "parts must be empty or a list of SYSTEM/PART, such as windows-latest/6"
    for part in $parts; do
        matrix="$matrix,{\"system\":\"${part%/*}\",\"part\":${part#*/}}"
    done
    recipient_check
    set_output sha "$sha"
    set_output parts "$(printf '%s' "$parts" | tr '\n' ' ')"
    set_output matrix "[${matrix#,}]"
    say "plan: ok"
}

step_fetch() {
    local cred src servers
    check_part
    require_env SOURCE_URL SOURCE_TOKEN
    cred=$(basic_auth "$SOURCE_USER" "$SOURCE_TOKEN")
    mask "$cred"
    src=$(private_dir src)
    git init -q "$src"
    git -C "$src" config core.autocrlf false
    fetch_at_sha "$src" "$SOURCE_URL" "$cred" "$SHA"
    [[ -f $src/uv.lock ]] || die "the project has no lock file"
    servers=$(grep -oE '[a-z+]+://[^/" ]+' "$src/uv.lock" | sort -u |
        grep -cvxE 'https://(pypi\.org|files\.pythonhosted\.org)' || true)
    [[ $servers == 0 ]] || die "the lock file names a package server other than PyPI (address not shown)"
    say "project: fetched, packages from PyPI only"
}

step_install() {
    local src logs
    check_part
    src=$(private_dir src)
    logs=$(private_dir log)
    install_downstream "$src" "" "$logs/install.log"
    install_node_modules "$src" "$logs/npm.log"
    say "project: installed"
}

# run_pass NAME LIMIT MARKS ARG...: one pass over the files of this part, of at most LIMIT seconds;
# sets RC to pytest's exit code, 0 when the pass selected no test and 124 when the limit ended it.
run_pass() {
    local name=$1 limit=$2 marks=$3 unended
    shift 3
    RC=0
    in_project "$logs/pytest-$name.log" uv run -q python -P "$py/watched_pytest.py" "$limit" \
        "$logs/record-$name.txt" "$logs/unended-$name.txt" "$logs/junit-$name.xml" -p no:cacheprovider -v \
        -o "faulthandler_timeout=$TEST_LIMIT" -o faulthandler_exit_on_timeout=true "$@" \
        -m "$marks" "${files[@]}" || RC=$?
    if [[ $RC == 5 ]] && helper "$py/junit_counts.py" "$logs/junit-$name.xml" >"$logs/counts-$name.txt" &&
        [[ $(value_of tests "$logs/counts-$name.txt") == 0 ]]; then
        RC=0
    fi
    say "$SYSTEM part $PART: the $name pass exited $RC"
    [[ $RC != 124 ]] || say "$SYSTEM part $PART: the $name pass was ended after its limit of $limit s"
    unended=$(grep -c '' "$logs/unended-$name.txt" 2>/dev/null || true)
    [[ ${unended:-0} == 0 ]] ||
        say "$SYSTEM part $PART: $unended tests started and never ended (named only in the sealed file)"
}

# sort_out: read the errors pytest lists at the end of log/collect.log and split the files of this
# part: log/uncollected.txt has those with an error, log/collectable.txt the others. Fails unless the
# files with an error are as many as the errors pytest counts, so that an error of anything else
# (a conftest.py, a folder) is not passed over.
sort_out() {
    local line file errors
    tr -d '\r' <"$logs/collect.log" | sed -n 's/^ERROR //p' >"$logs/collect-errors.txt"
    : >"$logs/uncollected.txt"
    : >"$logs/collectable.txt"
    while IFS= read -r file; do
        while IFS= read -r line; do
            if [[ $line == "$file" || $line == "$file - "* ]]; then
                printf '%s\n' "$file" >>"$logs/uncollected.txt"
                continue 2
            fi
        done <"$logs/collect-errors.txt"
        printf '%s\n' "$file" >>"$logs/collectable.txt"
    done <"$logs/files-$PART.txt"
    errors=$(tr -d '\r' <"$logs/collect.log" | sed -nE 's/^.*tests? collected.*, ([0-9]+) errors? in .*$/\1/p' | tail -n 1)
    uncollected=$(grep -c '' "$logs/uncollected.txt" || true)
    is_uint "$errors" && ((uncollected > 0 && uncollected == errors))
}

step_run() {
    local logs files=() file uncollected=0 collected exit_code key value counts='' rc=0
    check_part
    logs=$(private_dir log)
    check_deal
    while IFS= read -r file; do
        files+=("$file")
    done <"$logs/files-$PART.txt"
    ((${#files[@]} > 0)) || die "this part has no test files"
    in_project "$logs/collect.log" uv run -q pytest --collect-only -q -p no:cacheprovider \
        -m "$MARKS" "${files[@]}" || rc=$?
    if [[ $rc != 0 ]]; then
        if [[ $rc != 2 ]] || ! sort_out; then
            die "the tests could not be collected (pytest exit $rc, output only in the sealed file)"
        fi
        say "$SYSTEM part $PART: $uncollected files could not be collected (named only in the sealed file)"
        files=()
        while IFS= read -r file; do
            files+=("$file")
        done <"$logs/collectable.txt"
    fi
    if ((${#files[@]} == 0)); then
        printf 'uncollected=%s\ncollected=0\ntests=0\nfailures=0\nerrors=0\nskipped=0\npytest_exit=%s\n' \
            "$uncollected" "$rc" >"$(public_dir)/counts-$SYSTEM-$PART.txt"
        return 0
    fi
    helper "$py/shard.py" ids "$logs/collect.log" "$logs/ids.txt" >"$logs/counts-collected.txt" ||
        die "the collected tests could not be counted"
    collected=$(value_of collected "$logs/counts-collected.txt")
    is_uint "$collected" || die "the collected tests could not be counted"
    run_pass parallel "$LIMIT_PARALLEL" "$MARKS and not serial and not xdist_group" -n auto --dist load
    exit_code=$RC
    run_pass groups "$LIMIT_GROUPS" "$MARKS and not serial and xdist_group" -n auto --dist loadgroup --max-worker-restart=0
    [[ $exit_code != 0 ]] || exit_code=$RC
    run_pass serial "$LIMIT_SERIAL" "$MARKS and serial"
    [[ $exit_code != 0 ]] || exit_code=$RC
    {
        helper "$py/junit_merge.py" "$logs/junit.xml" "$logs/junit-parallel.xml" "$logs/junit-groups.xml" \
            "$logs/junit-serial.xml" \
            >>"$logs/helper.log" && helper "$py/junit_counts.py" "$logs/junit.xml" >"$logs/counts.txt"
    } || printf 'tests=0\nfailures=0\nerrors=1\nskipped=0\n' >"$logs/counts.txt"
    for key in tests failures errors skipped; do
        value=$(value_of "$key" "$logs/counts.txt")
        is_uint "$value" || die "the counts of the run are malformed"
        counts="$counts$key=$value"$'\n'
    done
    printf 'uncollected=%s\ncollected=%s\n%spytest_exit=%s\n' "$uncollected" "$collected" "$counts" "$exit_code" \
        >"$(public_dir)/counts-$SYSTEM-$PART.txt"
}

step_seal() {
    local logs file
    check_part
    logs=$(private_dir log)
    cp "$(private_dir git)"/*.log "$logs/" 2>/dev/null || true
    printf 'system %s, part %s, commit %s\n' "$SYSTEM" "$PART" "$SHA" >"$logs/about.txt"
    file="$(private_dir sealed)/result.tar.gz"
    (cd "$logs" && tar -czf - .) >"$file" || die "the output could not be packed"
    seal "$file" "$(public_dir)/result-$SYSTEM-$PART.age"
    say "output: sealed"
}

# Checks the counts file FILE of a part NAME and prints its line; returns 1 when the part is red.
part_line() {
    local name=$1 file=$2 key line='' value
    [[ -f $file ]] || { say "$name: no counts, this part is lost"; return 1; }
    for key in $KEYS; do
        value=$(value_of "$key" "$file")
        is_uint "$value" || { say "$name: malformed counts"; return 1; }
        line="$line, $key $value"
    done
    if [[ $(value_of uncollected "$file") != 0 || $(value_of collected "$file") == 0 || $(value_of failures "$file") != 0 ||
        $(value_of errors "$file") != 0 || $(value_of pytest_exit "$file") != 0 ||
        $(value_of tests "$file") != "$(value_of collected "$file")" ]]; then
        say "$name: RED${line}"
        return 1
    fi
    say "$name: green${line}"
}

step_verdict() {
    check_part
    part_line "$SYSTEM part $PART" "$(public_dir)/counts-$SYSTEM-$PART.txt" ||
        die "this part is red (the tests are named only in the sealed file)"
}

step_summary() {
    local dir=${1:-} asked system name key count red total bad=0 number=0
    [[ -d $dir ]] || die "usage: systems.sh summary DIR"
    [[ -n ${ASKED_PARTS:-} ]] || die "the plan job published no list of parts"
    asked=$(chosen_parts "$ASKED_PARTS") || die "the plan job published no valid list of parts"
    for system in $SYSTEMS; do
        red=0
        count=0
        for name in $asked; do
            [[ ${name%/*} == "$system" ]] || continue
            count=$((count + 1))
            part_line "$system part ${name#*/}" "$dir/counts-$system-${name#*/}.txt" || red=$((red + 1))
        done
        [[ $count != 0 ]] || continue
        for key in $KEYS; do
            total=$(cat "$dir/counts-$system-"*.txt 2>/dev/null | tr -d '\r' |
                awk -F= -v key="$key" '$1 == key { n += $2 } END { print n + 0 }') || total=0
            [[ $key == pytest_exit ]] || say "$system: $key $total"
        done
        summary "$system: $((count - red)) of $count parts green"
        bad=$((bad + red))
        number=$((number + count))
    done
    total=$(all_parts | grep -c '')
    if [[ $number != "$total" ]]; then
        say "only $number of $total parts were asked for"
        summary "only $number of $total parts were asked for"
    fi
    [[ $bad == 0 ]] || die "$bad parts are red or lost"
    [[ ${TEST_RESULT:-} == success ]] || die "the counts are green, but not every test job ended well"
    say "verdict: pass"
}

case ${1:-} in
    plan | fetch | install | run | seal | verdict) "step_$1" ;;
    summary) step_summary "${2:-}" ;;
    *) die "usage: systems.sh plan|fetch|install|run|seal|verdict|summary DIR" ;;
esac
