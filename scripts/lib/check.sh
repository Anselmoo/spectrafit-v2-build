#!/usr/bin/env bash
set -euo pipefail
# Input validators, sourced by the scripts under scripts/. Each returns 0 when
# its argument has the expected form and 1 otherwise; none prints anything, so
# a refused value never reaches the log.
#
#   is_sha40 S        40 lowercase hex characters (a full commit SHA)
#   is_dev_version V  X.Y.Z.devYYYYMMDDHHMMSS (a dev version of this build)
#   is_base B         X.Y.Z
#   is_main_or_sha R  "main" or a full commit SHA: workflow_dispatch inputs
#                     are shown on the public run page, so no branch names
#   is_uint N         a non-negative decimal integer without leading zeros
#   is_run_dir P      runs/<1 to 40 of a-z, 0-9, ->: the only shard
#                     directory form, neutral on the public run page
#   is_marks M        a pytest -m expression: letters, digits, "_", spaces and
#                     parentheses only
#   is_gate_name G    a gate name: a lowercase letter, then lowercase letters,
#                     digits and "-"
#   is_flag F         "0" or "1"
#   is_rust_filter F  Rust test name filters: words of letters, digits, "_"
#                     and ":", separated by single or repeated spaces; empty
#                     is accepted (no filter)
#
# Works with bash 3.2 (macOS runners).

is_sha40() {
    [[ $1 =~ ^[0-9a-f]{40}$ ]]
}

is_dev_version() {
    [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+\.dev[0-9]{14}$ ]]
}

is_base() {
    [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

is_main_or_sha() {
    [[ $1 == main ]] || is_sha40 "$1"
}

is_uint() {
    [[ $1 =~ ^(0|[1-9][0-9]*)$ ]]
}

is_run_dir() {
    [[ $1 =~ ^runs/[a-z0-9-]{1,40}$ ]]
}

is_marks() {
    local re='^[A-Za-z0-9_ ()]+$'
    [[ -n $1 && $1 =~ $re ]]
}

is_gate_name() {
    [[ $1 =~ ^[a-z][a-z0-9-]*$ ]]
}

is_flag() {
    [[ $1 == 0 || $1 == 1 ]]
}

is_rust_filter() {
    local re='^[A-Za-z0-9_: ]*$'
    [[ $1 =~ $re ]]
}
