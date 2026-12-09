#!/usr/bin/env bats
# Sealing of scripts/lib/seal.sh: the committed recipient is accepted, a
# placeholder is refused, and a sealed file is an age file without the
# plaintext. Needs age v1.4.0 on PATH (checks.yml installs it): skipped
# locally without it, failed in CI. No identity is needed or used.

bats_require_minimum_version 1.5.0
load helpers

setup() {
    if ! command -v age >/dev/null; then
        [ -n "${CI:-}" ] && return 1
        skip "age is not on PATH"
    fi
}

@test "the committed keys/results.age.pub passes the recipient check" {
    run in_lib log,seal recipient_check
    [ "$status" -eq 0 ]
}

@test "a placeholder or two recipients are refused clearly" {
    printf '# comment\nPLACEHOLDER replace with an age recipient\n' >"$BATS_TEST_TMPDIR/p.pub"
    SEAL_RECIPIENTS="$BATS_TEST_TMPDIR/p.pub" run in_lib log,seal recipient_check
    [ "$status" -eq 1 ]
    [[ $output == *"still the placeholder?"* ]] || false
    printf 'age1abc\nage1def\n' >"$BATS_TEST_TMPDIR/two.pub"
    SEAL_RECIPIENTS="$BATS_TEST_TMPDIR/two.pub" run in_lib log,seal recipient_check
    [ "$status" -eq 1 ]
}

@test "seal writes an age file to the committed recipient and deletes the plaintext" {
    printf 'plain-marker-%s\n' 12345 >"$BATS_TEST_TMPDIR/in.xml"
    run in_lib log,seal seal "$BATS_TEST_TMPDIR/in.xml" "$BATS_TEST_TMPDIR/out.age"
    [ "$status" -eq 0 ]
    [ "$(head -n 1 "$BATS_TEST_TMPDIR/out.age")" = age-encryption.org/v1 ]
    run ! grep -q plain-marker "$BATS_TEST_TMPDIR/out.age"
    [ ! -e "$BATS_TEST_TMPDIR/in.xml" ]
}

@test "a failed seal leaves neither plaintext nor output" {
    printf 'x\n' >"$BATS_TEST_TMPDIR/in.xml"
    printf 'age1notavalidkey\n' >"$BATS_TEST_TMPDIR/bad.pub"
    SEAL_RECIPIENTS="$BATS_TEST_TMPDIR/bad.pub" run in_lib log,seal seal "$BATS_TEST_TMPDIR/in.xml" "$BATS_TEST_TMPDIR/out.age"
    [ "$status" -eq 1 ]
    [ ! -e "$BATS_TEST_TMPDIR/in.xml" ]
    [ ! -e "$BATS_TEST_TMPDIR/out.age" ]
}
