#!/usr/bin/env bats
# Platform selection of scripts/lib/registry.sh against a fake simple index.

load helpers

V=0.1.4.dev20261125183533

index() {
    printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/index.html"
}

select_and_show() {
    select_missing "$1" "$2" "${@:3}"
    printf 'present=%s\nmissing=%s\n' "${PRESENT[*]-}" "${MISSING[*]-}"
    json_list ${MISSING[@]+"${MISSING[@]}"}
}
export -f select_and_show

@test "an empty index misses every wanted platform" {
    : >"$BATS_TEST_TMPDIR/index.html"
    run in_lib registry select_and_show "$BATS_TEST_TMPDIR/index.html" "$V" macos linux
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "present=" ]
    [ "${lines[1]}" = "missing=macos linux" ]
    [ "${lines[2]}" = '["macos","linux"]' ]
}

@test "a present macOS wheel leaves only linux" {
    index "<a href=\"x/spectrafit_core-$V-cp313-cp313-macosx_11_0_arm64.whl#sha256=0\">w</a>"
    run in_lib registry select_and_show "$BATS_TEST_TMPDIR/index.html" "$V" macos linux
    [ "${lines[0]}" = "present=macos" ]
    [ "${lines[2]}" = '["linux"]' ]
}

@test "both present gives an empty list" {
    index "spectrafit_core-$V-cp313-cp313-macosx_11_0_arm64.whl" \
        "spectrafit_core-$V-cp313-cp313-manylinux_2_28_x86_64.whl"
    run in_lib registry select_and_show "$BATS_TEST_TMPDIR/index.html" "$V" macos linux
    [ "${lines[1]}" = "missing=" ]
    [ "${lines[2]}" = '[]' ]
}

@test "a stable-ABI wheel counts as present" {
    index "spectrafit_core-$V-cp313-abi3-macosx_11_0_arm64.whl" \
        "spectrafit_core-$V-cp313-abi3-manylinux_2_28_x86_64.whl"
    run in_lib registry select_and_show "$BATS_TEST_TMPDIR/index.html" "$V" macos linux
    [ "${lines[1]}" = "missing=" ]
}

@test "another version, Python or architecture does not count" {
    index "spectrafit_core-0.1.4.dev20261125183534-cp313-cp313-manylinux_2_28_x86_64.whl" \
        "spectrafit_core-$V-cp312-cp312-manylinux_2_28_x86_64.whl" \
        "spectrafit_core-$V-cp313-cp313-manylinux_2_28_aarch64.whl" \
        "spectrafit_core-0x1x4xdev20261125183533-cp313-cp313-macosx_11_0_arm64.whl"
    run in_lib registry select_and_show "$BATS_TEST_TMPDIR/index.html" "$V" macos linux
    [ "${lines[1]}" = "missing=macos linux" ]
}

@test "an unknown platform is refused" {
    : >"$BATS_TEST_TMPDIR/index.html"
    run in_lib registry select_missing "$BATS_TEST_TMPDIR/index.html" "$V" windows
    [ "$status" -eq 1 ]
}
