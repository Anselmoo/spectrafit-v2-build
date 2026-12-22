#!/usr/bin/env bash
set -euo pipefail
# Inputs, public counts files and the job-to-job hand-over of the mutation
# workflow (mutation.yml), sourced by scripts/mutation/mutation.sh. Needs
# log.sh, check.sh and shards.sh first.
#
#   read_mutation_inputs   from $GITHUB_EVENT_PATH: INSIDER_REF
#                          (read_ref_input), PARTS_INPUT (`all` or up to
#                          MAX_PARTS distinct part numbers separated by
#                          spaces, default all), MAX_PARALLEL (1 to 20,
#                          default 10) and CORE_VERSION (empty or a dev
#                          version); dies on any other value
#   select_parts COUNT     set SELECTED (array of part numbers) from
#                          PARTS_INPUT for a project with COUNT parts; dies on
#                          a number that does not exist
#   check_mutation_env     SHA (from the plan job) is a full commit SHA
#   check_part             PART (the matrix value) is a number
#   write_stats_file FILE EXIT SECONDS
#   read_stats_file FILE   set STATS_EXIT and STATS_SECONDS; returns 2 when
#                          FILE is missing, 1 when it is malformed
#   write_part_file FILE PART EXIT SECONDS PLANNED JUDGED SURVIVED STOPPED
#   read_part_file FILE PART
#                          set PART_EXIT, PART_SECONDS, PART_PLANNED,
#                          PART_JUDGED, PART_SURVIVED and PART_STOPPED;
#                          returns as read_stats_file
#   carry_seal IN OUT      encrypt IN for the other jobs of this run, with the
#                          identity scripts/py/carry_identity.py derives from
#                          INSIDER_TOKEN, the run id and SHA; deletes IN on
#                          failure
#   carry_open IN OUT      the reverse; dies when IN was changed or belongs to
#                          another run or commit
#
# Part names are private, so only part numbers reach job names, artifact names
# and the log. Works with bash 3.2.

readonly MAX_PARTS=256
readonly MAX_PARALLEL_LIMIT=20

_mutation_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

# shellcheck disable=SC2034 # results for the sourcing script
read_mutation_inputs() {
    local raw word seen=' ' words=()
    read_ref_input
    CORE_VERSION=$(event_input core_version)
    [[ -z $CORE_VERSION ]] || is_dev_version "$CORE_VERSION" ||
        die "core_version must be empty or look like 0.1.4.dev20261125183533"
    MAX_PARALLEL=$(event_input max_parallel)
    MAX_PARALLEL=${MAX_PARALLEL:-10}
    if ! is_uint "$MAX_PARALLEL" || ((${#MAX_PARALLEL} > 2 || MAX_PARALLEL < 1 || MAX_PARALLEL > MAX_PARALLEL_LIMIT)); then
        die "max_parallel must be an integer from 1 to $MAX_PARALLEL_LIMIT"
    fi
    raw=$(event_input parts)
    PARTS_INPUT=${raw:-all}
    [[ $PARTS_INPUT != all ]] || return 0
    read -r -a words <<<"$PARTS_INPUT"
    ((${#words[@]} > 0 && ${#words[@]} <= MAX_PARTS)) || die "parts must be all or 1 to $MAX_PARTS part numbers"
    for word in "${words[@]}"; do
        if ! is_uint "$word" || ((${#word} > 3)); then
            die "parts must be all or part numbers separated by spaces"
        fi
        [[ $seen != *" $word "* ]] || die "part numbers must not repeat"
        seen="$seen$word "
    done
}

select_parts() {
    local count=$1 k
    if ! is_uint "$count" || ((count < 1 || count > MAX_PARTS)); then
        die "the project has no usable list of parts"
    fi
    SELECTED=()
    if [[ $PARTS_INPUT == all ]]; then
        for ((k = 0; k < count; k++)); do
            SELECTED+=("$k")
        done
        return 0
    fi
    read -r -a SELECTED <<<"$PARTS_INPUT"
    for k in "${SELECTED[@]}"; do
        ((k < count)) || die "part numbers must be in 0..$((count - 1))"
    done
}

check_mutation_env() {
    is_sha40 "${SHA:-}" || die "the plan job published no valid sha"
}

check_part() {
    is_uint "${PART:-}" || die "the part number is not set or malformed"
}

write_stats_file() {
    printf 'format=1\nexit=%s\nseconds=%s\n' "$2" "$3" >"$1"
}

# _field FILE NAME: the unsigned integer of the line NAME=...; empty otherwise.
_field() {
    local value
    value=$(sed -n "s/^$2=//p" "$1")
    if is_uint "$value"; then
        printf '%s\n' "$value"
    fi
}

read_stats_file() {
    local file=$1 rc seconds
    [[ -f $file ]] || return 2
    rc=$(_field "$file" exit)
    seconds=$(_field "$file" seconds)
    [[ -n $rc && -n $seconds ]] || return 1
    printf 'format=1\nexit=%s\nseconds=%s\n' "$rc" "$seconds" | cmp -s - "$file" || return 1
    # shellcheck disable=SC2034 # results for the sourcing script
    STATS_EXIT=$rc STATS_SECONDS=$seconds
}

_part_lines() {
    printf 'format=1\npart=%s\nexit=%s\nseconds=%s\nplanned=%s\njudged=%s\nsurvived=%s\nstopped=%s\n' "$@"
}

write_part_file() {
    local file=$1
    shift
    _part_lines "$@" >"$file"
}

read_part_file() {
    local file=$1 part=$2 name values=()
    [[ -f $file ]] || return 2
    for name in exit seconds planned judged survived stopped; do
        values+=("$(_field "$file" "$name")")
        [[ -n ${values[${#values[@]} - 1]} ]] || return 1
    done
    is_flag "${values[5]}" || return 1
    _part_lines "$part" "${values[@]}" | cmp -s - "$file" || return 1
    # shellcheck disable=SC2034 # results for the sourcing script
    PART_EXIT=${values[0]} PART_SECONDS=${values[1]} PART_PLANNED=${values[2]}
    # shellcheck disable=SC2034 # results for the sourcing script
    PART_JUDGED=${values[3]} PART_SURVIVED=${values[4]} PART_STOPPED=${values[5]}
}

_carry_identity() {
    local out=$1
    require_env INSIDER_TOKEN GITHUB_RUN_ID
    check_mutation_env
    (umask 077 && CARRY_SECRET=$INSIDER_TOKEN python3 -I "$_mutation_root/scripts/py/carry_identity.py" \
        "mutation-stats:1:$GITHUB_RUN_ID:$SHA" >"$out") || die "could not derive the identity of this run"
}

carry_seal() {
    local in=$1 out=$2 id
    id="$(private_dir carry)/identity"
    _carry_identity "$id"
    if ! age -e -i "$id" -o "$out" "$in" 2>/dev/null ||
        [[ $(head -n 1 "$out" 2>/dev/null) != age-encryption.org/v1 ]]; then
        rm -f "$in" "$out" "$id"
        die "encrypting the hand-over failed; the plaintext was deleted"
    fi
    rm -f "$id"
}

carry_open() {
    local in=$1 out=$2 id
    id="$(private_dir carry)/identity"
    _carry_identity "$id"
    if ! age -d -i "$id" -o "$out" "$in" 2>/dev/null; then
        rm -f "$out" "$id"
        die "the hand-over could not be opened: changed, or of another run or commit"
    fi
    rm -f "$id"
}
