#!/usr/bin/env bash
set -euo pipefail
# Inputs and the public result file of the gates workflow (gates.yml), sourced
# by scripts/gates/gates.sh. Needs log.sh, check.sh and shards.sh first.
#
#   read_gate_inputs     from $GITHUB_EVENT_PATH: INSIDER_REF (read_ref_input),
#                        BASE_SHA (empty or a full commit SHA), GATES (the
#                        array of names from the space-separated `gates`
#                        input, default DEFAULT_GATES; 1..MAX_GATES names,
#                        each is_gate_name, no duplicates) and CORE_VERSION
#                        (empty or a dev version); dies on any other value
#   check_gate_env       GATE (the matrix value) is a gate name and one of
#                        GATES; SHA (from the plan job) is a full commit SHA
#   write_gate_file FILE NAME EXIT SECONDS
#                        write the three lines gate=NAME, exit=EXIT,
#                        seconds=SECONDS to FILE
#   read_gate_file FILE NAME
#                        set GATE_EXIT and GATE_SECONDS from FILE; returns 2
#                        when FILE is missing and 1 unless FILE is exactly
#                        the three lines write_gate_file writes for NAME,
#                        with unsigned integers
#
# Gate names reach job names, artifact names and the public run page, so they
# are restricted to neutral words instead of being masked. Works with bash 3.2.

readonly MAX_GATES=16
readonly DEFAULT_GATES='lint ts release replay fuzz schemas golden'

read_gate_inputs() {
    local raw name seen=' ' words=()
    read_ref_input
    BASE_SHA=$(event_input base_sha)
    [[ -z $BASE_SHA ]] || is_sha40 "$BASE_SHA" || die "base_sha must be empty or a full 40-character commit SHA"
    CORE_VERSION=$(event_input core_version)
    [[ -z $CORE_VERSION ]] || is_dev_version "$CORE_VERSION" ||
        die "core_version must be empty or look like 0.1.4.dev20261125183533"
    raw=$(event_input gates)
    [[ -n ${raw//[[:space:]]/} ]] || raw=$DEFAULT_GATES
    read -r -a words <<<"$raw"
    GATES=()
    for name in "${words[@]}"; do
        is_gate_name "$name" || die "each gate name must match ^[a-z][a-z0-9-]*$"
        [[ $seen != *" $name "* ]] || die "gate names must not repeat"
        seen="$seen$name "
        GATES+=("$name")
    done
    ((${#GATES[@]} <= MAX_GATES)) || die "at most $MAX_GATES gates per run"
}

check_gate_env() {
    local name
    is_sha40 "${SHA:-}" || die "the plan job published no valid sha"
    is_gate_name "${GATE:-}" || die "the gate name is not set or malformed"
    for name in "${GATES[@]}"; do
        [[ $name != "$GATE" ]] || return 0
    done
    die "the gate is not one of the requested gates"
}

write_gate_file() {
    printf 'gate=%s\nexit=%s\nseconds=%s\n' "$2" "$3" "$4" >"$1"
}

read_gate_file() {
    local file=$1 name=$2 l1='' l2='' l3=''
    [[ -f $file ]] || return 2
    { IFS= read -r l1 && IFS= read -r l2 && IFS= read -r l3; } <"$file" || return 1
    [[ $l1 == "gate=$name" && ${l2#exit=} != "$l2" && ${l3#seconds=} != "$l3" ]] || return 1
    if ! is_uint "${l2#exit=}" || ! is_uint "${l3#seconds=}"; then
        return 1
    fi
    printf 'gate=%s\nexit=%s\nseconds=%s\n' "$name" "${l2#exit=}" "${l3#seconds=}" | cmp -s - "$file" || return 1
    # shellcheck disable=SC2034 # result for the sourcing script
    GATE_EXIT=${l2#exit=}
    # shellcheck disable=SC2034 # result for the sourcing script
    GATE_SECONDS=${l3#seconds=}
}
