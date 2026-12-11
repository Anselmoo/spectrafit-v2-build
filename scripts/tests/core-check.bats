#!/usr/bin/env bats
# The core check of scripts/lib/core-check.sh and scripts/core-check/core-check.sh:
# input validation (core_sha, platforms, suite, rust_filter), the counts file,
# the toolchain pin, an end-to-end run of the rust and python steps, seal,
# verdict and summary with stub tools (scripts/tests/fake-core), and the
# publication rules of core-check.yml. All names and outputs are synthetic.

load helpers

SHA_A=0123456789abcdef0123456789abcdef01234567

event() {
    printf '{"inputs": {"core_sha": "%s", "platforms": "%s", "suite": "%s", "rust_filter": "%s"}}' \
        "$1" "${2:-both}" "${3:-both}" "${4:-}" >"$BATS_TEST_TMPDIR/e.json"
}

inputs() {
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" in_lib log,check,core-check read_core_check_inputs
}

print_inputs() {
    read_core_check_inputs
    # shellcheck disable=SC2153 # PLATFORMS is set by read_core_check_inputs
    printf '%s|' "${PLATFORMS[@]}" "${SUITES[@]}" "$RUN_RUST" "$RUN_PYTHON" ${RUST_FILTERS[@]+"${RUST_FILTERS[@]}"}
    printf '%s\n' "${#RUST_FILTERS[@]}"
}
export -f print_inputs

print_inputs_of() {
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" in_lib log,check,core-check print_inputs
}

@test "inputs: a full SHA with the defaults selects both platforms and both suites" {
    event "$SHA_A"
    run print_inputs_of
    [ "$status" -eq 0 ]
    [ "$output" = "linux|macos|rust|python|1|1|0" ]
    printf '{"inputs": {"core_sha": "%s"}}' "$SHA_A" >"$BATS_TEST_TMPDIR/e.json"
    run print_inputs_of
    [ "$output" = "linux|macos|rust|python|1|1|0" ]
}

@test "inputs: one platform and one suite" {
    event "$SHA_A" macos rust
    run print_inputs_of
    [ "$output" = "macos|rust|1|0|0" ]
    event "$SHA_A" linux python
    run print_inputs_of
    [ "$output" = "linux|python|0|1|0" ]
}

@test "inputs: core_sha must be a full lowercase SHA, never a branch name" {
    for bad in "" main develop feat/x "${SHA_A:0:39}" "${SHA_A}0" "$(printf '%s' "$SHA_A" | tr a-f A-F)" " $SHA_A"; do
        event "$bad"
        run inputs
        [ "$status" -eq 1 ]
        [ "$output" = "::error::core_sha must be a full 40-character commit SHA" ]
    done
}

@test "inputs: unknown platforms or suite values are refused" {
    for bad in windows Linux "linux macos" all; do
        event "$SHA_A" "$bad"
        run inputs
        [ "$status" -eq 1 ]
        [ "$output" = "::error::platforms must be both, linux or macos" ]
    done
    for bad in Rust js all "rust python"; do
        event "$SHA_A" both "$bad"
        run inputs
        [ "$status" -eq 1 ]
        [ "$output" = "::error::suite must be both, rust or python" ]
    done
}

@test "inputs: rust_filter accepts test paths separated by spaces, each one word" {
    event "$SHA_A" macos rust "mod_a::tests::a_b  tests::c9 D_e"
    run print_inputs_of
    [ "$status" -eq 0 ]
    [ "$output" = "macos|rust|1|0|mod_a::tests::a_b|tests::c9|D_e|3" ]
}

@test "inputs: rust_filter refuses anything beyond letters, digits, _, : and spaces" {
    local bad
    # shellcheck disable=SC2016 # a literal command substitution is the refused input
    for bad in "-E all()" "a;b" "a*" "a.b" "a/b" 'a$(x)' "a-b" "a,b" "a'b" "a\\tb" "a\\nb" \
        "a|b" "a)" "a(" "a)|test(b" "a&b" "a=b" "a~b" "a#b" "a\\\"b" "a+b" "a!b"; do
        event "$SHA_A" both both "$bad"
        run inputs
        [ "$status" -eq 1 ]
        [ "$output" = "::error::rust_filter must be test names of letters, digits, _ and : separated by spaces" ]
    done
}

print_filter_args() {
    local arg
    read_core_check_inputs
    for arg in ${RUST_FILTER_ARGS[@]+"${RUST_FILTER_ARGS[@]}"}; do
        printf '[%s]\n' "$arg"
    done
    printf '%s\n' "${#RUST_FILTER_ARGS[@]}"
}
export -f print_filter_args

filter_args_of() {
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" in_lib log,check,core-check print_filter_args
}

@test "inputs: each rust_filter name becomes one exact-name nextest filterset" {
    event "$SHA_A" linux rust "mod_a::tests::a_b"
    run filter_args_of
    [ "$status" -eq 0 ]
    [ "$output" = $'[-E]\n[test(=mod_a::tests::a_b)]\n2' ]
    event "$SHA_A" linux rust " mod_a::tests::a_b  c9 D_e "
    run filter_args_of
    [ "$status" -eq 0 ]
    [ "$output" = $'[-E]\n[test(=mod_a::tests::a_b)]\n[-E]\n[test(=c9)]\n[-E]\n[test(=D_e)]\n6' ]
    event "$SHA_A" linux rust
    run filter_args_of
    [ "$status" -eq 0 ]
    [ "$output" = "0" ]
}

@test "inputs: rust_filter needs the rust suite and at most 32 names" {
    local k many=''
    event "$SHA_A" both python "a_test"
    run inputs
    [ "$status" -eq 1 ]
    [ "$output" = "::error::rust_filter needs suite rust or both" ]
    for k in $(seq 1 32); do many="$many t$k"; done
    event "$SHA_A" both rust "$many"
    run inputs
    [ "$status" -eq 0 ]
    event "$SHA_A" both rust "$many t33"
    run inputs
    [ "$status" -eq 1 ]
    [ "$output" = "::error::at most 32 rust_filter names per run" ]
}

@test "counts file: write_counts derives passed and reads back; malformed files are refused" {
    local f="$BATS_TEST_TMPDIR/c.txt" bad
    run in_lib log,check,core-check write_counts "$f" macos rust 10 2 1 3 100 test
    [ "$status" -eq 0 ]
    [ "$(cat "$f")" = $'format=1\nplatform=macos\nsuite=rust\ntests=10\npassed=4\nfailures=2\nerrors=1\nskipped=3\nexit=100\nstage=test' ]
    run in_lib log,check,core-check read_counts "$f" macos rust
    [ "$status" -eq 0 ]
    run in_lib log,check,core-check read_counts "$f" linux rust
    [ "$status" -eq 1 ]
    for bad in 's/^passed=4/passed=5/' 's/^exit=100/exit=-1/' 's/^stage=test/stage=deploy/' '/^skipped/d' 's/^tests=10/tests=10 /'; do
        sed "$bad" "$BATS_TEST_TMPDIR/c.txt" >"$BATS_TEST_TMPDIR/m.txt"
        run in_lib log,check,core-check read_counts "$BATS_TEST_TMPDIR/m.txt" macos rust
        [ "$status" -eq 1 ]
    done
    run in_lib log,check,core-check read_counts "$BATS_TEST_TMPDIR/none.txt" macos rust
    [ "$status" -eq 2 ]
}

print_channel() {
    toolchain_channel "$1"
    printf '%s\n' "$RUST_CHANNEL"
}
export -f print_channel

@test "toolchain: stable without a pin, else the pinned channel; a bad pin dies" {
    local d="$BATS_TEST_TMPDIR/core"
    mkdir -p "$d"
    run in_lib log,check,core-check print_channel "$d"
    [ "$output" = stable ]
    printf '[toolchain]\nchannel = "1.87.0"\ncomponents = ["clippy"]\n' >"$d/rust-toolchain.toml"
    run in_lib log,check,core-check print_channel "$d"
    [ "$output" = 1.87.0 ]
    rm "$d/rust-toolchain.toml"
    printf 'nightly-2026-01-01\n' >"$d/rust-toolchain"
    run in_lib log,check,core-check print_channel "$d"
    [ "$output" = nightly-2026-01-01 ]
    printf '[toolchain]\nchannel = "1.87; rm -rf /"\n' >"$d/rust-toolchain"
    run in_lib log,check,core-check print_channel "$d"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::core's Rust toolchain file could not be read" ]
}

check_setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json"
    export SHA=$SHA_A PLATFORM=linux
    export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out.txt"
    export GITHUB_ENV="$BATS_TEST_TMPDIR/env.txt" GITHUB_PATH="$BATS_TEST_TMPDIR/path.txt"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    mkdir -p "$RUNNER_TEMP" "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/work/core"
    local name
    for name in cargo uv rustup; do
        ln -s "$ROOT/scripts/tests/fake-core" "$BATS_TEST_TMPDIR/bin/$name"
    done
    ln -s "$ROOT/scripts/tests/fake-tool" "$BATS_TEST_TMPDIR/bin/uname"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

step() {
    (cd "$BATS_TEST_TMPDIR/work" && "$ROOT/scripts/core-check/core-check.sh" "$@")
}

no_private_markers() {
    run grep -rl private_marker "$RUNNER_TEMP/public" "$GITHUB_STEP_SUMMARY" "$GITHUB_OUTPUT" "$GITHUB_ENV" "$GITHUB_PATH"
    [ "$status" -ne 0 ]
}

@test "plan: outputs the SHA, the platform matrix and the suite flags, never the filter words" {
    check_setup
    event "$SHA_A" macos rust "secret_filter_name"
    run step plan
    [ "$status" -eq 0 ]
    [ "$output" = "core: $SHA_A; platforms: macos; suites: rust; rust filters: 1" ]
    [ "$(cat "$GITHUB_OUTPUT")" = $'sha='"$SHA_A"$'\nmatrix=["macos"]\nrust=1\npython=0' ]
    : >"$GITHUB_OUTPUT"
    event "$SHA_A" linux rust "mod_a::tests::secret_a secret_b secret_c"
    run step plan
    [ "$status" -eq 0 ]
    [ "$output" = "core: $SHA_A; platforms: linux; suites: rust; rust filters: 3" ]
    run grep -e secret_ -e 'test(' "$GITHUB_OUTPUT"
    [ "$status" -eq 1 ]
}

@test "check: the plan's SHA, the platform and the runner architecture must agree" {
    check_setup
    export CORE_REPO_URL=https://example.invalid/core CORE_READ_TOKEN=t CORE_READ_USER=u
    event "$SHA_A" linux
    run step check
    [ "$status" -eq 0 ]
    [ "$output" = "linux: inputs and secrets checked" ]
    FAKE_UNAME_M=arm64 run step check
    [ "$status" -eq 1 ]
    [ "$output" = "::error::runner is not x86_64" ]
    PLATFORM=macos run step check
    [ "$status" -eq 1 ]
    [ "$output" = "::error::the platform is not one of the requested platforms" ]
    SHA=89abcdef0123456789abcdef0123456789abcdef run step check
    [ "$status" -eq 1 ]
    [ "$output" = "::error::the plan job's sha differs from core_sha" ]
    CORE_READ_TOKEN='' run step check
    [ "$status" -eq 1 ]
}

@test "toolchain: installs the pinned Rust quietly and exports nothing to later step headers" {
    check_setup
    event "$SHA_A" linux rust
    printf '[toolchain]\nchannel = "1.87.0"\n' >"$BATS_TEST_TMPDIR/work/core/rust-toolchain.toml"
    : >"$GITHUB_ENV"
    run step toolchain
    [ "$status" -eq 0 ]
    [ "$output" = "linux: Rust toolchain installed" ]
    grep -qx 'rustup toolchain install 1.87.0 --profile minimal --no-self-update' "$STUB_LOG"
    [ ! -s "$GITHUB_ENV" ]
    no_private_markers
    run step rust
    grep -qx 'cargo RUSTUP_TOOLCHAIN=1.87.0 test --workspace --no-run' "$STUB_LOG"
    run grep -q 1.87.0 "$GITHUB_ENV" "$RUNNER_TEMP/public/counts-linux-rust.txt"
    [ "$status" -eq 1 ]
}

@test "rust: each filter word reaches nextest as an exact-name filterset; output is counts only" {
    check_setup
    event "$SHA_A" linux rust "mod_a::tests::first second_name"
    run step rust
    [ "$status" -eq 0 ]
    [ "$output" = "linux rust: tests=2 passed=2 failures=0 errors=0 skipped=0 exit=0 stage=test " ]
    grep -qx 'cargo RUSTUP_TOOLCHAIN=stable test --workspace --no-run' "$STUB_LOG"
    grep -qx "cargo RUSTUP_TOOLCHAIN=stable nextest run --workspace --config-file $RUNNER_TEMP/private/rust/nextest.toml --profile core-check --no-fail-fast --no-tests=fail -E test(=mod_a::tests::first) -E test(=second_name)" "$STUB_LOG"
    run ls "$RUNNER_TEMP/public"
    [ "$output" = counts-linux-rust.txt ]
    no_private_markers
    grep -q private_marker_stdout "$RUNNER_TEMP/private/rust/test.log"
}

@test "rust: a single filter word reaches nextest as one exact-name filterset" {
    check_setup
    event "$SHA_A" linux rust "mod_a::tests::a_b"
    run step rust
    [ "$status" -eq 0 ]
    grep -qx "cargo RUSTUP_TOOLCHAIN=stable nextest run --workspace --config-file $RUNNER_TEMP/private/rust/nextest.toml --profile core-check --no-fail-fast --no-tests=fail -E test(=mod_a::tests::a_b)" "$STUB_LOG"
    no_private_markers
}

@test "rust: without a filter nextest gets no name arguments" {
    check_setup
    event "$SHA_A" linux rust
    run step rust
    [ "$status" -eq 0 ]
    grep -qx "cargo RUSTUP_TOOLCHAIN=stable nextest run --workspace --config-file $RUNNER_TEMP/private/rust/nextest.toml --profile core-check --no-fail-fast --no-tests=fail" "$STUB_LOG"
}

@test "rust: a build failure records stage build, zero tests and a placeholder report" {
    check_setup
    event "$SHA_A" linux rust
    FAKE_BUILD_EXIT=101 run step rust
    [ "$status" -eq 0 ]
    [ "$output" = "linux rust: tests=0 passed=0 failures=0 errors=0 skipped=0 exit=101 stage=build " ]
    run grep -c nextest "$STUB_LOG"
    [ "$output" = 0 ]
    [ "$(cat "$RUNNER_TEMP/private/rust/junit.xml")" = "<testsuites/>" ]
}

@test "rust: no JUnit after nextest (e.g. no test matched) counts as zero tests" {
    check_setup
    event "$SHA_A" linux rust "no_such_test"
    FAKE_NO_JUNIT=1 run step rust
    [ "$output" = "linux rust: tests=0 passed=0 failures=0 errors=0 skipped=0 exit=4 stage=test " ]
}

@test "python: sync, maturin develop and pytest forms, with PYTHONPATH=python" {
    check_setup
    event "$SHA_A" linux python
    run step python
    [ "$status" -eq 0 ]
    [ "$output" = "linux python: tests=3 passed=2 failures=0 errors=0 skipped=1 exit=0 stage=test " ]
    [ "$(sed -n 1p "$STUB_LOG")" = "uv sync -q --all-extras --all-groups --frozen --no-install-project" ]
    [ "$(sed -n 2p "$STUB_LOG")" = "uv PYTHONPATH= run --no-sync --with maturin maturin develop --release" ]
    [ "$(sed -n 3p "$STUB_LOG")" = "uv PYTHONPATH=python run --no-sync pytest -q -n auto -p no:cacheprovider --no-cov --junitxml=$RUNNER_TEMP/private/python/junit.xml -o junit_family=xunit1" ]
    no_private_markers
}

@test "python: a failed sync stops the suite at stage install" {
    check_setup
    event "$SHA_A" linux python
    FAKE_SYNC_EXIT=2 run step python
    [ "$status" -eq 0 ]
    [ "$output" = "linux python: tests=0 passed=0 failures=0 errors=0 skipped=0 exit=2 stage=install " ]
    [ "$(wc -l <"$STUB_LOG")" -eq 1 ]
}

@test "end to end: a failing test is counted, sealed with the log, and fails verdict and summary only" {
    command -v age >/dev/null || skip "age is not on PATH"
    check_setup
    event "$SHA_A" linux both
    FAKE_TEST_FAIL=1 run step rust
    [ "$output" = "linux rust: tests=3 passed=2 failures=1 errors=0 skipped=0 exit=100 stage=test " ]
    run step python
    [ "$status" -eq 0 ]
    run step seal
    [ "$status" -eq 0 ]
    [ "$output" = $'linux rust: JUnit and log sealed\nlinux python: JUnit and log sealed' ]
    run ls "$RUNNER_TEMP/public"
    [ "$output" = $'counts-linux-python.txt\ncounts-linux-rust.txt\njunit-linux-python.age\njunit-linux-rust.age\nlog-linux-python.age\nlog-linux-rust.age' ]
    no_private_markers
    run find "$RUNNER_TEMP/private/rust" "$RUNNER_TEMP/private/python" -type f \( -name '*.xml' -o -name '*.log' \)
    [ -z "$output" ]
    run step verdict
    [ "$status" -eq 1 ]
    [ "$output" = "::error::1 suite(s) on linux failed (counts above; test names only in the sealed JUnit)" ]
    event "$SHA_A" linux both
    run "$ROOT/scripts/core-check/core-check.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "linux rust tests=3 passed=2 failures=1 errors=0 skipped=0 exit=100 stage=test" ]
    [ "${lines[1]}" = "linux python tests=3 passed=2 failures=0 errors=0 skipped=1 exit=0 stage=test" ]
    [ "${lines[2]}" = "verdict: fail (1 problems in 2 suites)" ]
    grep -qx '| linux | rust | 3 | 2 | 1 | 0 | 0 | 100 | test |' "$GITHUB_STEP_SUMMARY"
}

@test "verdict: clean suites pass; zero tests fail" {
    check_setup
    event "$SHA_A" linux rust
    step rust
    run step verdict
    [ "$status" -eq 0 ]
    FAKE_NO_JUNIT=1 step rust
    run step verdict
    [ "$status" -eq 1 ]
}

counts() {
    printf 'format=1\nplatform=%s\nsuite=%s\ntests=5\npassed=5\nfailures=0\nerrors=0\nskipped=0\nexit=0\nstage=test\n' \
        "$1" "$2" >"$BATS_TEST_TMPDIR/s/counts-$1-$2.txt"
    printf 'age-encryption.org/v1\n' >"$BATS_TEST_TMPDIR/s/junit-$1-$2.age"
    printf 'age-encryption.org/v1\n' >"$BATS_TEST_TMPDIR/s/log-$1-$2.age"
}

summary_of() {
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" "$ROOT/scripts/core-check/core-check.sh" summary "$BATS_TEST_TMPDIR/s"
}

@test "summary: all suites on both platforms pass with one line each" {
    mkdir "$BATS_TEST_TMPDIR/s"
    event "$SHA_A"
    counts linux rust; counts linux python; counts macos rust; counts macos python
    run summary_of
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 5 ]
    [ "${lines[2]}" = "macos rust tests=5 passed=5 failures=0 errors=0 skipped=0 exit=0 stage=test" ]
    [ "${lines[4]}" = "verdict: pass (4 suites)" ]
}

@test "summary: a missing platform, a malformed file or a missing sealed file fails" {
    mkdir "$BATS_TEST_TMPDIR/s"
    event "$SHA_A" both rust
    counts linux rust
    run summary_of
    [ "$status" -eq 1 ]
    [ "${lines[1]}" = "macos rust missing" ]
    counts macos rust
    sed -i.bak 's/^passed=5/passed=4/' "$BATS_TEST_TMPDIR/s/counts-macos-rust.txt"
    run summary_of
    [ "$status" -eq 1 ]
    [ "${lines[1]}" = "macos rust malformed" ]
    counts macos rust
    rm "$BATS_TEST_TMPDIR/s/log-macos-rust.age"
    run summary_of
    [ "$status" -eq 1 ]
    [ "${lines[2]}" = "macos rust: sealed JUnit or log missing" ]
}

@test "workflow: inputs come from the event file, no caches, artifacts kept 3 days" {
    local wf="$ROOT/.github/workflows/core-check.yml"
    run grep -n -e 'inputs\.' -e 'github\.event\.inputs' "$wf"
    [ "$status" -eq 1 ]
    run bash -c 'grep -v "^ *#" "$1" | grep -i -e actions/cache -e "enable-cache: true" -e self-hosted -e "^ *cache:"' _ "$wf"
    [ "$status" -eq 1 ]
    [ "$(grep -c 'retention-days: 3' "$wf")" -eq "$(grep -c 'actions/upload-artifact@' "$wf")" ]
    [ "$(grep -v '^ *#' "$wf" | grep -c 'enable-cache: false')" -eq "$(grep -c 'astral-sh/setup-uv@' "$wf")" ]
    run grep -n -E '^on:|^  workflow_dispatch:|^  (push|pull_request|schedule):' "$wf"
    [ "${#lines[@]}" -eq 2 ]
}
