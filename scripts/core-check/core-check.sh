#!/usr/bin/env bash
set -euo pipefail
# Steps of core-check.yml: core's Rust and Python test suites at one commit on
# a GitHub-hosted Linux x86_64 or macOS arm64 runner, with public counts and
# sealed JUnit reports and logs.
#
# Usage: core-check.sh plan|check|fetch|toolchain|rust|python|seal|verdict|summary DIR
#
#   plan       (plan job) read the inputs, check keys/results.age.pub and set
#              the outputs `sha`, `matrix` (JSON list of platforms), `rust`
#              and `python` (0 or 1)
#   check      (check job) SHA from the plan job equals core_sha, PLATFORM is
#              one of the requested platforms, the runner has its
#              architecture (linux x86_64, macos arm64), the core secrets are
#              set
#   fetch      fetch core at SHA into ./core (scripts/lib/git.sh) and check
#              that HEAD is SHA
#   toolchain  (rust suite) install the Rust toolchain named in
#              rust-toolchain(.toml), else stable (rustup, minimal profile).
#              Output goes to a private log; nothing names the version, and
#              the channel is not exported through GITHUB_ENV (later step
#              headers would list it): the rust step re-reads it and passes
#              RUSTUP_TOOLCHAIN to cargo only. pyo3 builds against the
#              runner's python3 (no PYO3_PYTHON); the python suite's uv sync
#              installs its Python itself
#   rust       with RUSTUP_TOOLCHAIN set to that channel: build stage
#              `cargo test --workspace --no-run`, then test stage
#              `cargo nextest run --workspace --no-fail-fast --no-tests=fail`
#              with a nextest config of this repository (profile core-check:
#              JUnit to target/nextest/core-check/junit.xml) and one
#              filterset `-E test(=WORD)` per rust_filter word, an exact
#              test-name match (lib/core-check.sh). nextest does not
#              run doctests, and --config-file replaces a .config/nextest.toml
#              of core. Writes public/counts-<platform>-rust.txt
#   python     install stage `uv sync --all-extras --all-groups --frozen
#              --no-install-project`, build stage `uv run --no-sync --with
#              maturin maturin develop --release`, test stage
#              `PYTHONPATH=python uv run --no-sync pytest -q -n auto
#              -p no:cacheprovider --no-cov --junitxml=... -o
#              junit_family=xunit1`. Writes
#              public/counts-<platform>-python.txt
#   seal       per requested suite: seal the JUnit and the stage logs (one
#              file) to keys/results.age.pub as
#              public/junit-<platform>-<suite>.age and
#              public/log-<platform>-<suite>.age; plaintexts are deleted
#   verdict    fail the job unless every requested suite's counts show at
#              least one test, no failure or error and exit 0 (after the
#              uploads)
#   summary DIR
#              (summary job) one line per platform and suite (counts, exit,
#              stage), the same as a table in the step summary, and a verdict;
#              fails on a missing or malformed counts file, a missing sealed
#              file, or any unclean suite
#
# Each stage's command runs under run_quiet with stdout and stderr in a
# private log, and with GITHUB_OUTPUT, GITHUB_ENV, GITHUB_PATH and
# GITHUB_STEP_SUMMARY pointed at private files, so a CI-aware tool cannot
# write to the public run page or later steps. A stage that fails stops its
# suite; the suite's counts record that stage and its exit code, and when no
# JUnit was written all counts are 0 (an empty placeholder report is sealed).
# The run and suite steps exit 0 whatever the tests do; the verdict step
# fails.
#
# The public log carries the SHA, platform and suite names, counts, exit
# codes and stage names only. Compiler output, test names, messages and
# tracebacks stay under $RUNNER_TEMP/private until sealed.
# Environment: CORE_REPO_URL, CORE_READ_TOKEN, CORE_READ_USER; SHA and
# PLATFORM in the check job; GITHUB_EVENT_PATH for the inputs core_sha,
# platforms, suite, rust_filter.
# Exit codes: 0 success, 1 a failed check (::error:: line).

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
# shellcheck source=scripts/lib/core-check.sh
. "$here/../lib/core-check.sh"
py="$here/../py"

json_words() {
    local out='[' sep='' word
    for word in "$@"; do
        out="$out$sep\"$word\""
        sep=,
    done
    printf '%s]\n' "$out"
}

check_platform_env() {
    local name
    is_sha40 "${SHA:-}" || die "the plan job published no valid sha"
    [[ $SHA == "$CORE_SHA" ]] || die "the plan job's sha differs from core_sha"
    for name in "${PLATFORMS[@]}"; do
        [[ $name != "${PLATFORM:-}" ]] || return 0
    done
    die "the platform is not one of the requested platforms"
}

# Sets PRIVATE_ENV to the runner-file variables pointed at files in $1.
private_env() {
    PRIVATE_ENV=("GITHUB_OUTPUT=$1/output" "GITHUB_ENV=$1/env" "GITHUB_PATH=$1/path"
        "GITHUB_STEP_SUMMARY=$1/step-summary" CARGO_TERM_COLOR=never)
}

# Runs CMD in ./core with stdout and stderr in LOG and the private runner
# files; returns CMD's exit code.
in_core() {
    local log=$1
    shift
    (cd core && run_quiet "$log" env "${PRIVATE_ENV[@]}" "$@")
}

# Writes the counts of JUNIT for SUITE with exit RC of STAGE: zeros when it is
# missing or unreadable, and an empty placeholder report when it is missing
# (an unreadable one is kept for sealing).
record() {
    local suite=$1 junit=$2 rc=$3 stage=$4 counts crc=0
    counts=$(python3 -I "$py/junit_counts.py" "$junit" 2>/dev/null) || crc=$?
    if [[ $crc != 0 ]]; then
        counts=$'tests=0\nfailures=0\nerrors=0\nskipped=0'
        [[ -f $junit ]] || printf '<testsuites/>\n' >"$junit"
    fi
    write_counts "$(public_dir)/counts-$PLATFORM-$suite.txt" "$PLATFORM" "$suite" \
        "$(sed -n 's/^tests=//p' <<<"$counts")" "$(sed -n 's/^failures=//p' <<<"$counts")" \
        "$(sed -n 's/^errors=//p' <<<"$counts")" "$(sed -n 's/^skipped=//p' <<<"$counts")" "$rc" "$stage"
    say "$PLATFORM $suite: $(grep -v -e '^format=' -e '^platform=' -e '^suite=' \
        "$(public_dir)/counts-$PLATFORM-$suite.txt" | tr '\n' ' ')"
}

step_plan() {
    read_core_check_inputs
    recipient_check
    set_output sha "$CORE_SHA"
    set_output matrix "$(json_words "${PLATFORMS[@]}")"
    set_output rust "$RUN_RUST"
    set_output python "$RUN_PYTHON"
    say "core: $CORE_SHA; platforms: ${PLATFORMS[*]}; suites: ${SUITES[*]}; rust filters: ${#RUST_FILTERS[@]}"
}

step_check() {
    local want_arch
    read_core_check_inputs
    check_platform_env
    require_env CORE_REPO_URL CORE_READ_TOKEN CORE_READ_USER
    case $PLATFORM in
        macos) want_arch=arm64 ;;
        linux) want_arch=x86_64 ;;
    esac
    [[ $(uname -m) == "$want_arch" ]] || die "runner is not $want_arch"
    say "$PLATFORM: inputs and secrets checked"
}

step_fetch() {
    local auth
    read_core_check_inputs
    check_platform_env
    require_env CORE_REPO_URL CORE_READ_TOKEN CORE_READ_USER
    auth=$(basic_auth "$CORE_READ_USER" "$CORE_READ_TOKEN")
    mask "$auth"
    fetch_at_sha core "$CORE_REPO_URL" "$auth" "$SHA"
    [[ $(git -C core rev-parse HEAD) == "$SHA" ]] || die "core HEAD is not $SHA"
    say "core at $SHA"
}

step_toolchain() {
    local priv
    read_core_check_inputs
    check_platform_env
    ((RUN_RUST == 1)) || die "the rust suite was not requested"
    priv=$(private_dir toolchain)
    private_env "$priv"
    toolchain_channel core
    command -v rustup >/dev/null || die "rustup is not on PATH"
    run_quiet "$priv/rust.log" env "${PRIVATE_ENV[@]}" rustup toolchain install "$RUST_CHANNEL" --profile minimal --no-self-update ||
        die "installing the Rust toolchain failed (log kept off the public log)"
    say "$PLATFORM: Rust toolchain installed"
}

step_rust() {
    local priv junit cfg rc=0 stage='build'
    read_core_check_inputs
    check_platform_env
    ((RUN_RUST == 1)) || die "the rust suite was not requested"
    priv=$(private_dir rust)
    private_env "$priv"
    toolchain_channel core
    PRIVATE_ENV+=("RUSTUP_TOOLCHAIN=$RUST_CHANNEL")
    junit=$priv/junit.xml
    cfg=$priv/nextest.toml
    printf '[profile.core-check]\nfail-fast = false\n\n[profile.core-check.junit]\npath = "junit.xml"\n' >"$cfg"
    in_core "$priv/build.log" cargo test --workspace --no-run || rc=$?
    if [[ $rc == 0 ]]; then
        stage='test'
        in_core "$priv/test.log" cargo nextest run --workspace --config-file "$cfg" --profile core-check \
            --no-fail-fast --no-tests=fail ${RUST_FILTER_ARGS[@]+"${RUST_FILTER_ARGS[@]}"} || rc=$?
        if [[ -f core/target/nextest/core-check/junit.xml ]]; then
            mv core/target/nextest/core-check/junit.xml "$junit"
        fi
    fi
    record rust "$junit" "$rc" "$stage"
}

step_python() {
    local priv junit rc=0 stage='install'
    read_core_check_inputs
    check_platform_env
    ((RUN_PYTHON == 1)) || die "the python suite was not requested"
    priv=$(private_dir python)
    private_env "$priv"
    junit=$priv/junit.xml
    in_core "$priv/install.log" uv sync -q --all-extras --all-groups --frozen --no-install-project || rc=$?
    if [[ $rc == 0 ]]; then
        stage='build'
        in_core "$priv/build.log" uv run --no-sync --with maturin maturin develop --release || rc=$?
    fi
    if [[ $rc == 0 ]]; then
        stage='test'
        in_core "$priv/test.log" env PYTHONPATH=python uv run --no-sync pytest -q -n auto -p no:cacheprovider \
            --no-cov --junitxml="$junit" -o junit_family=xunit1 || rc=$?
    fi
    record python "$junit" "$rc" "$stage"
}

# Concatenates the stage logs of SUITE that exist into one file, prints its path.
suite_log() {
    local priv=$1 out=$1/suite.log stage
    : >"$out"
    for stage in install build test; do
        if [[ -f $priv/$stage.log ]]; then
            printf '==== %s ====\n' "$stage" >>"$out"
            cat "$priv/$stage.log" >>"$out"
            rm -f "$priv/$stage.log"
        fi
    done
    printf '%s\n' "$out"
}

step_seal() {
    local suite priv
    read_core_check_inputs
    [[ $PLATFORM == linux || $PLATFORM == macos ]] || die "the platform is not set"
    for suite in "${SUITES[@]}"; do
        priv=$(private_dir "$suite")
        [[ -f $priv/junit.xml ]] || die "$PLATFORM $suite has no JUnit report to seal"
        seal "$priv/junit.xml" "$(public_dir)/junit-$PLATFORM-$suite.age"
        seal "$(suite_log "$priv")" "$(public_dir)/log-$PLATFORM-$suite.age"
        say "$PLATFORM $suite: JUnit and log sealed"
    done
}

step_verdict() {
    local suite rc bad=0
    read_core_check_inputs
    [[ $PLATFORM == linux || $PLATFORM == macos ]] || die "the platform is not set"
    for suite in "${SUITES[@]}"; do
        rc=0
        read_counts "$(public_dir)/counts-$PLATFORM-$suite.txt" "$PLATFORM" "$suite" || rc=$?
        if [[ $rc != 0 ]]; then
            say "$PLATFORM $suite: no valid counts file"
            bad=$((bad + 1))
        elif ! counts_ok; then
            bad=$((bad + 1))
        fi
    done
    ((bad == 0)) || die "$bad suite(s) on $PLATFORM failed (counts above; test names only in the sealed JUnit)"
}

sealed_ok() {
    [[ $(head -n 1 "$1" 2>/dev/null) == age-encryption.org/v1 ]]
}

step_summary() {
    local dir=${1:-} platform suite rc problems=0 total=0 line
    read_core_check_inputs
    [[ -n $dir ]] || die "usage: core-check.sh summary DIR"
    summary "core check of $CORE_SHA"
    summary ""
    summary "| platform | suite | tests | passed | failures | errors | skipped | exit | stage |"
    summary "|---|---|---|---|---|---|---|---|---|"
    for platform in "${PLATFORMS[@]}"; do
        for suite in "${SUITES[@]}"; do
            total=$((total + 1))
            rc=0
            read_counts "$dir/counts-$platform-$suite.txt" "$platform" "$suite" || rc=$?
            case $rc in
                0)
                    line="$platform $suite tests=$COUNT_TESTS passed=$COUNT_PASSED failures=$COUNT_FAILURES"
                    line="$line errors=$COUNT_ERRORS skipped=$COUNT_SKIPPED exit=$COUNT_EXIT stage=$COUNT_STAGE"
                    say "$line"
                    summary "| $platform | $suite | $COUNT_TESTS | $COUNT_PASSED | $COUNT_FAILURES | $COUNT_ERRORS | $COUNT_SKIPPED | $COUNT_EXIT | $COUNT_STAGE |"
                    counts_ok || problems=$((problems + 1))
                    ;;
                2)
                    say "$platform $suite missing"
                    summary "| $platform | $suite | missing | | | | | | |"
                    problems=$((problems + 1))
                    continue
                    ;;
                *)
                    say "$platform $suite malformed"
                    summary "| $platform | $suite | malformed | | | | | | |"
                    problems=$((problems + 1))
                    continue
                    ;;
            esac
            if ! sealed_ok "$dir/junit-$platform-$suite.age" || ! sealed_ok "$dir/log-$platform-$suite.age"; then
                say "$platform $suite: sealed JUnit or log missing"
                problems=$((problems + 1))
            fi
        done
    done
    if ((problems == 0)); then
        say "verdict: pass ($total suites)"
        summary ""
        summary "verdict: pass ($total suites)"
    else
        say "verdict: fail ($problems problems in $total suites)"
        summary ""
        summary "verdict: fail ($problems problems in $total suites)"
        die "$problems problems in $total suites (lines above; test names only in the sealed JUnit)"
    fi
}

case ${1:-} in
    plan | check | fetch | toolchain | rust | python | seal | verdict) "step_$1" ;;
    summary) step_summary "${2:-}" ;;
    *) die "usage: core-check.sh plan|check|fetch|toolchain|rust|python|seal|verdict|summary DIR" ;;
esac
