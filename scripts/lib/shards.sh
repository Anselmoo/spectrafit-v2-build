#!/usr/bin/env bash
set -euo pipefail
# Inputs and directories shared by the shard workflows (pytest-shards.yml,
# run-shards.yml), sourced by their scripts. Needs log.sh and check.sh first.
#
#   read_ref_input       from $GITHUB_EVENT_PATH: INSIDER_REF (main or a
#                        full commit SHA, default main); dies on any other
#                        value (also used by the gates workflow)
#   read_common_inputs   read_ref_input, then SHARDS (1..MAX_SHARDS); dies on
#                        any other value
#   matrix_json N        print [0,1,...,N-1]
#   check_shard_env      SHA (40 hex, from the plan job) and SHARD (0..SHARDS-1,
#                        the matrix value) are well formed
#   public_dir           print $RUNNER_TEMP/public, created; only counts files
#                        and sealed .age files are written there, and only
#                        that directory is uploaded
#
# Inputs are read from the event file rather than `${{ inputs.* }}` in
# `env:`. Dispatch inputs are shown on the public run page, so they are
# restricted to neutral forms instead of being masked.

readonly MAX_SHARDS=256

read_ref_input() {
    INSIDER_REF=$(event_input insider_ref)
    INSIDER_REF=${INSIDER_REF:-main}
    is_main_or_sha "$INSIDER_REF" || die "insider_ref must be main or a full 40-character commit SHA"
}

read_common_inputs() {
    read_ref_input
    SHARDS=$(event_input shards)
    if ! is_uint "$SHARDS" || ((SHARDS < 1 || SHARDS > MAX_SHARDS)); then
        die "shards must be an integer from 1 to $MAX_SHARDS"
    fi
}

matrix_json() {
    local n=$1 k=0 out='[' sep=''
    while ((k < n)); do
        out="$out$sep$k"
        sep=,
        k=$((k + 1))
    done
    printf '%s]\n' "$out"
}

check_shard_env() {
    is_sha40 "${SHA:-}" || die "the plan job published no valid sha"
    if ! is_uint "${SHARD:-}" || ((SHARD >= SHARDS)); then
        die "shard index must be in 0..$((SHARDS - 1))"
    fi
}

public_dir() {
    [[ -n ${RUNNER_TEMP:-} ]] || die "RUNNER_TEMP is not set"
    mkdir -p "$RUNNER_TEMP/public"
    printf '%s\n' "$RUNNER_TEMP/public"
}
