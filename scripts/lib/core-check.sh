#!/usr/bin/env bash
set -euo pipefail
# Inputs, the public counts file and the toolchain pin of the core check
# workflow (core-check.yml), sourced by scripts/core-check/core-check.sh.
# Needs log.sh and check.sh first.
#
#   read_core_check_inputs
#                        from $GITHUB_EVENT_PATH: CORE_SHA (a full commit
#                        SHA), PLATFORMS (array from `platforms`: both ->
#                        linux macos, or one of them; default both), SUITES
#                        (array from `suite`: both -> rust python, or one of
#                        them; default both), RUN_RUST and RUN_PYTHON (0 or
#                        1), RUST_FILTERS (array of the words of
#                        `rust_filter`, is_rust_filter, at most
#                        MAX_RUST_FILTERS, only with the rust suite) and
#                        RUST_FILTER_ARGS (the nextest arguments `-E
#                        test(=WORD)` per word: an exact match of the test
#                        name within its binary, the full path for a word
#                        with "::"; empty without a filter); dies on any
#                        other value
#   write_counts FILE PLATFORM SUITE TESTS FAILURES ERRORS SKIPPED EXIT STAGE
#                        write the counts file: format=1, platform, suite,
#                        tests, passed (tests minus the other outcomes),
#                        failures, errors, skipped, exit (the exit code of
#                        STAGE) and stage (install, build or test: the last
#                        stage that ran)
#   read_counts FILE PLATFORM SUITE
#                        set COUNT_TESTS, COUNT_PASSED, COUNT_FAILURES,
#                        COUNT_ERRORS, COUNT_SKIPPED, COUNT_EXIT and
#                        COUNT_STAGE from FILE; returns 2 when FILE is
#                        missing and 1 unless FILE is exactly what
#                        write_counts writes for PLATFORM and SUITE
#   counts_ok            0 when the counts read last show a clean run: at
#                        least one test, no failure, no error, exit 0
#   toolchain_channel DIR
#                        set RUST_CHANNEL to the channel of DIR's
#                        rust-toolchain.toml or rust-toolchain (TOML
#                        [toolchain].channel, or the legacy one-line form),
#                        stable when neither exists; dies with fixed text on
#                        an unreadable file or a channel outside
#                        [A-Za-z0-9._-]
#
# Platform and suite names reach job and artifact names and the public log,
# so they are fixed words. The filter words are only passed to the test
# runner, never printed. is_rust_filter admits no filterset syntax (no
# parentheses, operators, matcher prefixes or quotes), so a word cannot leave
# its test(=...) predicate. Works with bash 3.2.

readonly MAX_RUST_FILTERS=32

# shellcheck disable=SC2034 # results for the sourcing script
read_core_check_inputs() {
    local raw words=() word
    CORE_SHA=$(event_input core_sha)
    is_sha40 "$CORE_SHA" || die "core_sha must be a full 40-character commit SHA"
    raw=$(event_input platforms)
    case ${raw:-both} in
        both) PLATFORMS=(linux macos) ;;
        linux | macos) PLATFORMS=("$raw") ;;
        *) die "platforms must be both, linux or macos" ;;
    esac
    raw=$(event_input suite)
    case ${raw:-both} in
        both) SUITES=(rust python) ;;
        rust | python) SUITES=("$raw") ;;
        *) die "suite must be both, rust or python" ;;
    esac
    RUN_RUST=0
    RUN_PYTHON=0
    for word in "${SUITES[@]}"; do
        case $word in
            rust) RUN_RUST=1 ;;
            python) RUN_PYTHON=1 ;;
        esac
    done
    raw=$(event_input rust_filter)
    is_rust_filter "$raw" || die "rust_filter must be test names of letters, digits, _ and : separated by spaces"
    read -r -a words <<<"$raw"
    RUST_FILTERS=()
    RUST_FILTER_ARGS=()
    if ((${#words[@]})); then
        ((RUN_RUST == 1)) || die "rust_filter needs suite rust or both"
        ((${#words[@]} <= MAX_RUST_FILTERS)) || die "at most $MAX_RUST_FILTERS rust_filter names per run"
        RUST_FILTERS=("${words[@]}")
        for word in "${words[@]}"; do
            RUST_FILTER_ARGS+=(-E "test(=$word)")
        done
    fi
}

write_counts() {
    local file=$1 platform=$2 suite=$3 tests=$4 failures=$5 errors=$6 skipped=$7 rc=$8 stage=$9
    printf 'format=1\nplatform=%s\nsuite=%s\ntests=%s\npassed=%s\nfailures=%s\nerrors=%s\nskipped=%s\nexit=%s\nstage=%s\n' \
        "$platform" "$suite" "$tests" "$((tests - failures - errors - skipped))" \
        "$failures" "$errors" "$skipped" "$rc" "$stage" >"$file"
}

read_counts() {
    local file=$1 platform=$2 suite=$3 key value
    local tests='' passed='' failures='' errors='' skipped='' rc='' stage=''
    [[ -f $file ]] || return 2
    while IFS='=' read -r key value; do
        case $key in
            tests) tests=$value ;;
            passed) passed=$value ;;
            failures) failures=$value ;;
            errors) errors=$value ;;
            skipped) skipped=$value ;;
            exit) rc=$value ;;
            stage) stage=$value ;;
        esac
    done <"$file"
    for value in "$tests" "$passed" "$failures" "$errors" "$skipped" "$rc"; do
        is_uint "$value" || return 1
    done
    case $stage in
        install | build | test) ;;
        *) return 1 ;;
    esac
    printf 'format=1\nplatform=%s\nsuite=%s\ntests=%s\npassed=%s\nfailures=%s\nerrors=%s\nskipped=%s\nexit=%s\nstage=%s\n' \
        "$platform" "$suite" "$tests" "$passed" "$failures" "$errors" "$skipped" "$rc" "$stage" |
        cmp -s - "$file" || return 1
    ((passed == tests - failures - errors - skipped)) || return 1
    # shellcheck disable=SC2034 # results for the sourcing script
    COUNT_TESTS=$tests COUNT_PASSED=$passed COUNT_FAILURES=$failures COUNT_ERRORS=$errors
    # shellcheck disable=SC2034 # results for the sourcing script
    COUNT_SKIPPED=$skipped COUNT_EXIT=$rc COUNT_STAGE=$stage
}

counts_ok() {
    ((COUNT_TESTS > 0 && COUNT_FAILURES == 0 && COUNT_ERRORS == 0 && COUNT_EXIT == 0))
}

toolchain_channel() {
    local dir=$1 file channel rc=0
    RUST_CHANNEL=stable
    if [[ -f $dir/rust-toolchain.toml ]]; then
        file=$dir/rust-toolchain.toml
    elif [[ -f $dir/rust-toolchain ]]; then
        file=$dir/rust-toolchain
    else
        return 0
    fi
    channel=$(python3 -I -c '
import sys, tomllib
text = open(sys.argv[1], encoding="utf-8").read()
try:
    print(tomllib.loads(text)["toolchain"]["channel"])
except (tomllib.TOMLDecodeError, KeyError, TypeError):
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if len(lines) != 1 or "=" in lines[0]:
        sys.exit(1)
    print(lines[0])
' "$file" 2>/dev/null) || rc=$?
    [[ $rc == 0 && $channel =~ ^[A-Za-z0-9._-]+$ ]] || die "core's Rust toolchain file could not be read"
    # shellcheck disable=SC2034 # result for the sourcing script
    RUST_CHANNEL=$channel
}
