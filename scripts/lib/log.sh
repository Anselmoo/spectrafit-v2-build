#!/usr/bin/env bash
set -euo pipefail
# Logging and runner helpers, sourced by every script under scripts/.
#
# This repository is public and its job logs are public. The helpers here are
# the only way the scripts talk to the runner, so that what reaches the log is
# decided in one place:
#   mask VALUE...        register values with the runner's log masking; empty
#                        values are skipped (an empty mask would hide nothing
#                        and the runner rejects it)
#   say TEXT             one line to the log
#   warn TEXT            a ::warning:: annotation
#   die TEXT             an ::error:: annotation, then exit 1
#   require_env NAME...  die unless every named variable is set and non-empty
#   set_output NAME VAL  append NAME=VAL to $GITHUB_OUTPUT
#   set_env NAME VAL     append NAME=VAL to $GITHUB_ENV
#   summary TEXT         append a line to $GITHUB_STEP_SUMMARY
#   private_dir NAME     create $RUNNER_TEMP/private/NAME (mode 700), print it;
#                        everything that may quote private source or test ids
#                        (build logs, pytest output, JUnit, worker output)
#                        lives there and is never printed or uploaded in clear
#   run_quiet LOG CMD... run CMD with stdout and stderr to LOG; returns CMD's
#                        exit code without printing anything
#   basic_auth USER TOK  print base64("USER:TOK") on one line; the caller masks
#                        it, because a mask command inside $(...) would be
#                        captured instead of reaching the runner
#   event_input NAME     print workflow_dispatch input NAME from
#                        $GITHUB_EVENT_PATH (empty when absent, e.g. schedule).
#                        Reading inputs here instead of `${{ inputs.NAME }}` in
#                        `env:` keeps private values out of the step headers,
#                        which list a step's environment in clear.
#
# set_output and set_env refuse values with a newline (they would inject
# further lines into the runner files). Works with bash 3.2 (macOS runners).

mask() {
    local value line
    for value in "$@"; do
        [[ -n $value ]] || continue
        while IFS= read -r line; do
            if [[ -n $line ]]; then
                printf '::add-mask::%s\n' "$line"
            fi
        done <<<"$value"
    done
    return 0
}

say() {
    printf '%s\n' "$*"
}

warn() {
    printf '::warning::%s\n' "$*"
}

die() {
    printf '::error::%s\n' "$*"
    exit 1
}

require_env() {
    local name
    for name in "$@"; do
        [[ -n ${!name:-} ]] || die "$name is not set (repository secret or job environment)"
    done
}

_runner_file_line() {
    local file=$1 name=$2 value=$3
    [[ -n $file ]] || die "runner file for $name is not set"
    [[ $name =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "invalid name $name"
    case $value in
        *$'\n'* | *$'\r'*) die "value of $name contains a line break" ;;
    esac
    printf '%s=%s\n' "$name" "$value" >>"$file"
}

set_output() {
    _runner_file_line "${GITHUB_OUTPUT:-}" "$1" "$2"
}

set_env() {
    _runner_file_line "${GITHUB_ENV:-}" "$1" "$2"
}

summary() {
    [[ -n ${GITHUB_STEP_SUMMARY:-} ]] || return 0
    printf '%s\n' "$*" >>"$GITHUB_STEP_SUMMARY"
}

private_dir() {
    local name=$1 dir
    [[ -n ${RUNNER_TEMP:-} ]] || die "RUNNER_TEMP is not set"
    [[ $name =~ ^[A-Za-z0-9._-]+$ && $name != . && $name != .. ]] || die "invalid private directory name"
    dir="$RUNNER_TEMP/private/$name"
    (umask 077 && mkdir -p "$dir")
    chmod 700 "$RUNNER_TEMP/private" "$dir"
    printf '%s\n' "$dir"
}

run_quiet() {
    local log=$1
    shift
    local rc=0
    "$@" >"$log" 2>&1 || rc=$?
    return "$rc"
}

basic_auth() {
    printf '%s:%s' "$1" "$2" | base64 | tr -d '\n'
    printf '\n'
}

event_input() {
    local name=$1
    [[ $name =~ ^[a-z_]+$ ]] || die "invalid input name $name"
    [[ -n ${GITHUB_EVENT_PATH:-} && -f ${GITHUB_EVENT_PATH:-} ]] || return 0
    python3 -I -c '
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    inputs = json.load(fh).get("inputs") or {}
value = inputs.get(sys.argv[2])
print("" if value is None else str(value))
' "$GITHUB_EVENT_PATH" "$name"
}
