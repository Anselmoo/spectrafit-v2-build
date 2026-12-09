#!/usr/bin/env bats
# Runner helpers of scripts/lib/log.sh.

load helpers

@test "set_output appends a line and refuses a line break" {
    export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out"
    run in_lib log set_output answer 42
    [ "$status" -eq 0 ]
    [ "$(cat "$GITHUB_OUTPUT")" = answer=42 ]
    run in_lib log set_output evil $'a\nINJECT=1'
    [ "$status" -eq 1 ]
    [[ $output == *"::error::"* ]] || false
    [ "$(wc -l <"$GITHUB_OUTPUT")" -eq 1 ]
}

@test "mask skips empty values and masks each line" {
    run in_lib log mask "" $'one\ntwo'
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = "::add-mask::one" ]
    [ "${lines[1]}" = "::add-mask::two" ]
}

@test "require_env names the missing variable" {
    # shellcheck disable=SC2016 # $ROOT expands in the inner bash, not here
    run env -u NOPE bash -c '. "$ROOT/scripts/lib/log.sh"; require_env HOME NOPE'
    [ "$status" -eq 1 ]
    [ "$output" = "::error::NOPE is not set (repository secret or job environment)" ]
}

@test "private_dir creates a mode-700 directory under RUNNER_TEMP" {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR"
    run in_lib log private_dir shard-3
    [ "$status" -eq 0 ]
    [ "$output" = "$BATS_TEST_TMPDIR/private/shard-3" ]
    [ -n "$(find "$output" -maxdepth 0 -type d -perm 700)" ]
    run in_lib log private_dir ../x
    [ "$status" -eq 1 ]
}

@test "run_quiet prints nothing and returns the exit code" {
    run in_lib log run_quiet "$BATS_TEST_TMPDIR/log" sh -c 'echo secret; echo more >&2; exit 7'
    [ "$status" -eq 7 ]
    [ -z "$output" ]
    grep -q secret "$BATS_TEST_TMPDIR/log"
    grep -q more "$BATS_TEST_TMPDIR/log"
}

@test "basic_auth is one line of base64" {
    run in_lib log basic_auth user token
    [ "$output" = "$(printf user:token | base64)" ]
}

@test "event_input reads dispatch inputs and is empty on schedule" {
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/event.json"
    printf '{"inputs": {"insider_ref": "topic/x", "shards": 4}}' >"$GITHUB_EVENT_PATH"
    run in_lib log event_input insider_ref
    [ "$output" = topic/x ]
    run in_lib log event_input shards
    [ "$output" = 4 ]
    run in_lib log event_input missing
    [ -z "$output" ]
    printf '{"inputs": null, "schedule": "17 * * * *"}' >"$GITHUB_EVENT_PATH"
    run in_lib log event_input insider_ref
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}
