#!/usr/bin/env bats
# Failures that would quote private names stay off the log: a failing core
# import (scripts/lib/downstream.sh core_sha_of) and failing git network
# commands (scripts/lib/git.sh) print fixed text only; the details go to
# files under $RUNNER_TEMP/private.

load helpers

setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    mkdir -p "$RUNNER_TEMP" "$BATS_TEST_TMPDIR/bin"
}

@test "a failing core import prints fixed text, not the traceback" {
    printf '#!/bin/sh\necho "Traceback: private_marker_module" >&2\nexit 1\n' >"$BATS_TEST_TMPDIR/bin/python"
    chmod +x "$BATS_TEST_TMPDIR/bin/python"
    run in_lib log,check,downstream core_sha_of "$BATS_TEST_TMPDIR/bin/python"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::the installed spectrafit-core could not report its core_sha (details kept off the public log)" ]
    grep -q private_marker_module "$RUNNER_TEMP/private/core-sha/stderr.log"
}

@test "a reported core_sha is accepted only as a full SHA" {
    printf '#!/bin/sh\necho 0123456789abcdef0123456789abcdef01234567\n' >"$BATS_TEST_TMPDIR/bin/python"
    chmod +x "$BATS_TEST_TMPDIR/bin/python"
    show() {
        core_sha_of "$1"
        printf '%s\n' "$CORE_SHA_FOUND"
    }
    export -f show
    run in_lib log,check,downstream show "$BATS_TEST_TMPDIR/bin/python"
    [ "$status" -eq 0 ]
    [ "$output" = 0123456789abcdef0123456789abcdef01234567 ]
    printf '#!/bin/sh\necho private_marker_value\n' >"$BATS_TEST_TMPDIR/bin/python"
    run in_lib log,check,downstream core_sha_of "$BATS_TEST_TMPDIR/bin/python"
    [ "$status" -eq 1 ]
    [[ $output != *private_marker* ]] || false
}

@test "failing git fetch and ls-remote print fixed text, not the URL" {
    local url="$BATS_TEST_TMPDIR/private-marker-host/repo"
    run in_lib log,git head_of "$url" Y3JlZA== develop
    [ "$status" -eq 1 ]
    [ "$output" = "::error::could not read the head of develop (details kept off the public log)" ]
    run in_lib log,git fetch_ref "$BATS_TEST_TMPDIR/d1" "$url" Y3JlZA== main
    [ "$status" -eq 1 ]
    [[ $output != *private-marker* ]] || false
    run in_lib log,git fetch_at_sha "$BATS_TEST_TMPDIR/d2" "$url" Y3JlZA== 0123456789abcdef0123456789abcdef01234567
    [ "$status" -eq 1 ]
    [[ $output != *private-marker* ]] || false
    grep -q private-marker "$RUNNER_TEMP/private/git/git.log"
}
