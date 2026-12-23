#!/usr/bin/env bash
set -euo pipefail
# Steps of pytest-shards.yml: the downstream project's pytest set split into
# SHARDS runs on separate runners, with public counts and sealed JUnit.
#
# Usage: pytest.sh plan|prepare|collect|run|seal|verdict|summary DIR|cleanup
#
#   plan     (plan job) read the inputs, resolve insider_ref to one commit SHA
#            and set the outputs `sha`, `shards`, `matrix` ([0..SHARDS-1]) and
#            `coverage` (0 or 1)
#   prepare  (shard job) fetch the downstream project at SHA into ./downstream,
#            hand the checkout to another user as on the project's container
#            runners (foreign_owner) and install it (see scripts/lib/downstream.sh; core_version, when
#            given, replaces the lock's spectrafit-core), then its node
#            packages with npm ci --ignore-scripts (needs npm on PATH, see
#            scripts/ci/install-node.sh)
#   collect  pytest --collect-only -q with the `marks` expression; the sorted
#            ids, their count and sha256 digest; this shard's ids are those
#            with sha256(id) mod SHARDS == SHARD, written as a pytest @file.
#            Every shard collects for itself, and the summary checks that all
#            saw the same list
#   run      pytest @<args file> in two passes: `(<marks>) and not serial` with -n auto --dist
#            loadgroup (one worker per processor, tests of one xdist_group on
#            one worker), then `(<marks>) and serial` in one process. A pass
#            that selects no test (pytest exit 5 and an empty JUnit) counts
#            as passed; the verdict still needs every assigned test to have run. The JUnit of
#            both passes is joined, the second appends to the coverage data.
#            All output and the JUnit stay in the private directory; a shard
#            with no ids runs nothing.
#            With coverage=0 pytest runs with --no-cov; with coverage=1 with
#            --cov --cov-report= --cov-fail-under=0 (the project's own cov
#            options, no report, no total check per shard) and COVERAGE_FILE
#            in the private directory; a shard with no ids gets an empty
#            coverage file.
#            Writes public/counts-shard-<k>.txt: format, shard, shards,
#            collected, digest, assigned, tests, failures, errors, skipped,
#            pytest_exit (integers, and the digest)
#   seal     seal the JUnit to keys/results.age.pub as
#            public/junit-shard-<k>.age and, with coverage=1, the coverage
#            data file as public/coverage-shard-<k>.age (an empty plaintext
#            means the shard ran no tests); the plaintexts are deleted
#   verdict  fail this shard on a failure, an error, a non-zero pytest exit or
#            fewer tests run than assigned (after the uploads)
#   summary DIR
#            (summary job) check the downloaded counts files and sealed files
#            in DIR with scripts/py/shard.py summary: fails on a missing shard,
#            a disagreeing collected count or digest, assigned counts that do
#            not add up, a missing sealed JUnit, with coverage=1 a missing
#            sealed coverage file, any failure or error
#   cleanup  remove ~/.netrc
#
# The public log carries counts and exit codes only. Test ids, messages,
# tracebacks and install logs stay under $RUNNER_TEMP/private.
# Environment: INSIDER_USER, INSIDER_REPO_URL, INSIDER_TOKEN, CORE_PYPI_URL,
# CORE_READ_USER, CORE_READ_TOKEN; SHA and SHARD in the shard job; GITHUB_EVENT_PATH for the
# inputs insider_ref, shards, marks, core_version, coverage (0 or 1, empty
# means 0).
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
# shellcheck source=scripts/lib/seal.sh
. "$here/../lib/seal.sh"
py="$here/../py"

read_inputs() {
    read_common_inputs
    MARKS=$(event_input marks)
    is_marks "$MARKS" || die "marks must be a pytest -m expression of words, spaces and parentheses"
    CORE_VERSION=$(event_input core_version)
    [[ -z $CORE_VERSION ]] || is_dev_version "$CORE_VERSION" ||
        die "core_version must be empty or look like 0.1.4.dev20261125183533"
    read_coverage_input
}

read_coverage_input() {
    COVERAGE=$(event_input coverage)
    COVERAGE=${COVERAGE:-0}
    is_flag "$COVERAGE" || die "coverage must be 0 or 1"
}

cov_args() {
    if [[ $COVERAGE == 1 ]]; then
        printf '%s\n' --cov --cov-report= --cov-fail-under=0
    else
        printf '%s\n' --no-cov
    fi
}

value_of() {
    sed -n "s/^$1=//p" "$2"
}

step_plan() {
    local cred
    read_inputs
    require_env INSIDER_REPO_URL INSIDER_TOKEN
    recipient_check
    cred=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$cred"
    fetch_ref "$(private_dir plan)/downstream" "$INSIDER_REPO_URL" "$cred" "$INSIDER_REF"
    set_output sha "$FETCHED_SHA"
    set_output shards "$SHARDS"
    set_output matrix "$(matrix_json "$SHARDS")"
    set_output coverage "$COVERAGE"
    say "shards: $SHARDS, marks: $MARKS, core: ${CORE_VERSION:-from the lock}, coverage: $COVERAGE"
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
    foreign_owner downstream
    install_downstream downstream "$CORE_VERSION" "$(private_dir shard)/install.log"
    install_node_modules downstream "$(private_dir shard)/npm.log"
    say "shard $SHARD of $SHARDS prepared"
}

step_collect() {
    local priv rc=0
    read_inputs
    check_shard_env
    priv=$(private_dir shard)
    (cd downstream && run_quiet "$priv/collect.log" \
        uv run -q --no-sync pytest --collect-only -q -p no:cacheprovider --no-cov -m "$MARKS") || rc=$?
    [[ $rc == 0 ]] || die "collection failed (pytest exit $rc; output kept private)"
    run_quiet "$priv/collect.part" python3 -I "$py/shard.py" ids "$priv/collect.log" "$priv/ids.txt" ||
        die "the collection output could not be read (kept private)"
    python3 -I "$py/shard.py" assign "$priv/ids.txt" "$SHARDS" "$SHARD" "$priv/args.txt" >>"$priv/collect.part"
    say "shard $SHARD: collected $(value_of collected "$priv/collect.part"), assigned $(value_of assigned "$priv/collect.part")"
}

# run_pass NAME MARKS PYTEST_ARG...: one pass over this shard's ids; pytest's exit code, 0 when it selected no test.
run_pass() {
    local name=$1 marks=$2 rc=0
    shift 2
    (cd downstream && run_quiet "$priv/pytest-$name.log" env COVERAGE_FILE="$priv/coverage.dat" \
        uv run -q --no-sync pytest "@$priv/args.txt" -q -p no:cacheprovider "$@" \
        -m "$marks" --junitxml="$priv/junit-$name.xml") || rc=$?
    if [[ $rc == 5 ]] && [[ $(python3 -I "$py/junit_counts.py" "$priv/junit-$name.xml" | head -n 1) == tests=0 ]]; then
        rc=0
    fi
    [[ $rc == 0 ]] || say "shard $SHARD: the $name pass exited $rc"
    return "$rc"
}

step_run() {
    local priv counts_file assigned rc=0 src=0 crc=0 counts cov=() arg
    read_inputs
    check_shard_env
    priv=$(private_dir shard)
    counts_file="$(public_dir)/counts-shard-$SHARD.txt"
    assigned=$(value_of assigned "$priv/collect.part")
    while IFS= read -r arg; do
        cov+=("$arg")
    done < <(cov_args)
    if [[ $assigned == 0 ]]; then
        counts=$'tests=0\nfailures=0\nerrors=0\nskipped=0'
        printf '<testsuites/>\n' >"$priv/junit.xml"
        if [[ $COVERAGE == 1 ]]; then
            : >"$priv/coverage.dat"
        fi
    else
        run_pass parallel "($MARKS) and not serial" -n auto --dist loadgroup "${cov[@]}" || rc=$?
        if [[ $COVERAGE == 1 ]]; then
            cov+=(--cov-append)
        fi
        run_pass serial "($MARKS) and serial" "${cov[@]}" || { src=$?; [[ $rc != 0 ]] || rc=$src; }
        python3 -I "$py/junit_merge.py" "$priv/junit.xml" \
            "$priv/junit-parallel.xml" "$priv/junit-serial.xml" || crc=$?
        if [[ $crc == 0 ]]; then
            counts=$(python3 -I "$py/junit_counts.py" "$priv/junit.xml") || crc=$?
        fi
        if [[ $crc != 0 ]]; then
            counts=$'tests=0\nfailures=0\nerrors=1\nskipped=0'
            warn "shard $SHARD: pytest exited $rc without a JUnit report"
        fi
    fi
    {
        printf 'format=1\nshard=%s\nshards=%s\n' "$SHARD" "$SHARDS"
        grep -E '^(collected|digest|assigned)=' "$priv/collect.part"
        printf '%s\npytest_exit=%s\n' "$counts" "$rc"
    } >"$counts_file"
    say "shard $SHARD: $(grep -v '^digest=' "$counts_file" | tr '\n' ' ')"
}

step_seal() {
    local priv
    check_shard_env_light
    priv=$(private_dir shard)
    rm -f "$priv/junit-parallel.xml" "$priv/junit-serial.xml" "$priv"/coverage.dat.*
    [[ -f $priv/junit.xml ]] || die "shard $SHARD has no JUnit report to seal"
    seal "$priv/junit.xml" "$(public_dir)/junit-shard-$SHARD.age"
    say "shard $SHARD: JUnit sealed"
    read_coverage_input
    [[ $COVERAGE == 1 ]] || return 0
    [[ -f $priv/coverage.dat ]] || die "shard $SHARD has no coverage data to seal"
    seal "$priv/coverage.dat" "$(public_dir)/coverage-shard-$SHARD.age"
    say "shard $SHARD: coverage sealed"
}

check_shard_env_light() {
    is_uint "${SHARD:-}" || die "shard index is not set"
}

step_verdict() {
    local file
    check_shard_env_light
    file="$(public_dir)/counts-shard-$SHARD.txt"
    [[ -f $file ]] || die "shard $SHARD wrote no counts"
    if [[ $(value_of failures "$file") != 0 || $(value_of errors "$file") != 0 ||
        $(value_of pytest_exit "$file") != 0 || $(value_of tests "$file") != "$(value_of assigned "$file")" ]]; then
        die "shard $SHARD failed (counts above; test ids are only in the sealed JUnit)"
    fi
}

step_summary() {
    local dir=${1:-} k missing=0 rc=0
    read_common_inputs
    read_coverage_input
    [[ -d $dir ]] || die "usage: pytest.sh summary DIR"
    python3 -I "$py/shard.py" summary "$dir" "$SHARDS" || rc=$?
    k=0
    while ((k < SHARDS)); do
        if [[ $(head -n 1 "$dir/junit-shard-$k.age" 2>/dev/null) != age-encryption.org/v1 ]]; then
            say "problem: shard $k: sealed JUnit missing"
            missing=$((missing + 1))
        fi
        if [[ $COVERAGE == 1 && $(head -n 1 "$dir/coverage-shard-$k.age" 2>/dev/null) != age-encryption.org/v1 ]]; then
            say "problem: shard $k: sealed coverage missing"
            missing=$((missing + 1))
        fi
        k=$((k + 1))
    done
    summary "pytest shards: $SHARDS, see the summary job log for counts"
    [[ $rc == 0 && $missing == 0 ]] || die "the shard run is incomplete or has failures (problems above)"
}

step_cleanup() {
    rm -f "$HOME/.netrc"
}

case ${1:-} in
    plan | prepare | collect | run | seal | verdict | cleanup) "step_$1" ;;
    summary) step_summary "${2:-}" ;;
    *) die "usage: pytest.sh plan|prepare|collect|run|seal|verdict|summary DIR|cleanup" ;;
esac
