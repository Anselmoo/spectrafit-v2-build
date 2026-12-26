#!/usr/bin/env bash
set -euo pipefail
# Wheel-platform logic of the dev-wheel workflow, sourced by its scripts.
#
#   wheel_regex PLATFORM      set WHEEL_RE to the wheel platform tag pattern of
#                             macos (macosx_<n>_arm64) or linux
#                             (manylinux_2_28_x86_64); returns 1 for any other
#   select_missing PAGE VERSION PLATFORM...
#                             split PLATFORMs by whether PAGE (a saved simple
#                             index page; may be empty) lists the cp313 wheel
#                             of VERSION for it: sets the arrays PRESENT and
#                             MISSING, in the order given; returns 1 on an
#                             unknown platform
#   json_list ITEM...         print the items as a compact JSON array of
#                             strings (items must not contain quotes or
#                             backslashes; platform names never do)
#
# A cp313 wheel carries the ABI tag cp313 or abi3 (stable ABI): WHEEL_ABI_RE
# matches both, because core builds the one or the other depending on the commit.
#
# Works with bash 3.2: empty arrays are expanded with ${a[@]+"${a[@]}"}.

WHEEL_ABI_RE='(cp313|abi3)'

wheel_regex() {
    case $1 in
        macos) WHEEL_RE='macosx_[0-9_]+_arm64' ;;
        linux) WHEEL_RE='manylinux_2_28_x86_64' ;;
        *) return 1 ;;
    esac
}

select_missing() {
    local page=$1 ver=$2 p
    shift 2
    PRESENT=()
    MISSING=()
    for p in "$@"; do
        wheel_regex "$p" || return 1
        if grep -Eq "spectrafit_core-${ver//./\\.}-cp313-${WHEEL_ABI_RE}-${WHEEL_RE}\.whl" "$page"; then
            PRESENT+=("$p")
        else
            MISSING+=("$p")
        fi
    done
}

json_list() {
    local out='[' sep='' item
    for item in "$@"; do
        out="$out$sep\"$item\""
        sep=,
    done
    printf '%s]\n' "$out"
}
