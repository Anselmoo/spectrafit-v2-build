#!/usr/bin/env bash
set -euo pipefail
# Seal private result files with age before they leave the runner. Sourced by
# the shard workflows; needs log.sh sourced first and age v1.4.0 on PATH
# (scripts/ci/install-age.sh). v1.4.0 is required: the recipient is a
# post-quantum hybrid key (age1pq1...), which older age cannot encrypt to.
#
#   recipient_check [FILE]  die unless FILE (default $SEAL_RECIPIENTS, else
#                           keys/results.age.pub of this repository) holds
#                           exactly one recipient line age1... and nothing
#                           else but comments; a placeholder fails here with
#                           a clear message, before any test runs
#   seal IN OUT             encrypt IN to the recipient into OUT, check that
#                           OUT is an age file, then delete IN; on any failure
#                           OUT and IN are deleted, so plaintext is never left
#                           where an upload step could pick it up
#
# Only the holder of the matching identity can open OUT
# (age -d -i <identity> OUT). Works with bash 3.2.

_seal_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

_recipients() {
    printf '%s\n' "${SEAL_RECIPIENTS:-$_seal_root/keys/results.age.pub}"
}

recipient_check() {
    local file=${1:-$(_recipients)} lines
    [[ -f $file ]] || die "recipient file $(basename "$file") is missing"
    lines=$(grep -v -e '^#' -e '^[[:space:]]*$' "$file" || true)
    [[ -n $lines && $lines != *$'\n'* && $lines =~ ^age1[0-9a-z]+$ ]] ||
        die "$(basename "$file") holds no single age recipient (still the placeholder?); results cannot be sealed"
}

seal() {
    local in=$1 out=$2 file
    file=$(_recipients)
    recipient_check "$file"
    command -v age >/dev/null || { rm -f "$in"; die "age is not installed"; }
    if ! age -R "$file" -o "$out" "$in" 2>/dev/null ||
        [[ $(head -n 1 "$out" 2>/dev/null) != age-encryption.org/v1 ]]; then
        rm -f "$in" "$out"
        die "sealing failed; the plaintext was deleted"
    fi
    rm -f "$in"
}
