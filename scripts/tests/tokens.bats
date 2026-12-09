#!/usr/bin/env bats
# scripts/ci/check-tokens.sh: the registry write token may reach only the
# upload step. Runs on the repository itself and on copies with one injected
# violation each.

# shellcheck disable=SC2016 # the sed patterns match literal ${{ }} and $VAR text
load helpers

copy_repo() {
    mkdir -p "$BATS_TEST_TMPDIR/r"
    cp -R "$ROOT/.github" "$ROOT/scripts" "$BATS_TEST_TMPDIR/r/"
}

check_copy() {
    (cd "$BATS_TEST_TMPDIR/r" && scripts/ci/check-tokens.sh)
}

@test "the repository passes" {
    run bash -c 'cd "$1" && scripts/ci/check-tokens.sh' _ "$ROOT"
    [ "$status" -eq 0 ]
}

@test "the write token in a job env fails" {
    copy_repo
    sed -i.bak 's|      CORE_READ_TOKEN: \${{ secrets.CORE_READ_TOKEN }}|      CORE_TOKEN: ${{ secrets.CORE_TOKEN }}|' \
        "$BATS_TEST_TMPDIR/r/.github/workflows/dev-wheel.yml"
    run check_copy
    [ "$status" -eq 1 ]
    [[ $output == *"dev-wheel.yml"*"outside the upload step env"* ]] || false
}

@test "the write token missing from the upload step fails" {
    copy_repo
    sed -i.bak '/          CORE_TOKEN: \${{ secrets.CORE_TOKEN }}/d' "$BATS_TEST_TMPDIR/r/.github/workflows/dev-wheel.yml"
    run check_copy
    [ "$status" -eq 1 ]
    [[ $output == *"occurs 0 times"* ]] || false
}

@test "a script using the write token outside step_upload fails" {
    copy_repo
    sed -i.bak 's|basic_auth "\$CORE_READ_USER" "\$CORE_READ_TOKEN"|basic_auth "$CORE_USER" "$CORE_TOKEN"|' \
        "$BATS_TEST_TMPDIR/r/scripts/dev-wheel/build.sh"
    run check_copy
    [ "$status" -eq 1 ]
    [[ $output == *"build.sh"*"outside step_upload"* ]] || false
}
