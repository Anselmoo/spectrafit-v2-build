#!/usr/bin/env bats
# Input validators of scripts/lib/check.sh.

load helpers

@test "is_sha40 accepts a full lowercase SHA only" {
    run in_lib check is_sha40 0123456789abcdef0123456789abcdef01234567
    [ "$status" -eq 0 ]
    run in_lib check is_sha40 0123456789ABCDEF0123456789abcdef01234567
    [ "$status" -eq 1 ]
    run in_lib check is_sha40 0123456789abcdef
    [ "$status" -eq 1 ]
    run in_lib check is_sha40 ""
    [ "$status" -eq 1 ]
}

@test "is_dev_version wants X.Y.Z.dev and fourteen digits" {
    run in_lib check is_dev_version 0.1.4.dev20261125183533
    [ "$status" -eq 0 ]
    run in_lib check is_dev_version 0.1.4.dev2026112518353
    [ "$status" -eq 1 ]
    run in_lib check is_dev_version 0.1.4
    [ "$status" -eq 1 ]
    run in_lib check is_dev_version 0.1.4rc1.dev20261125183533
    [ "$status" -eq 1 ]
}

@test "is_base wants X.Y.Z" {
    run in_lib check is_base 1.20.3
    [ "$status" -eq 0 ]
    run in_lib check is_base 1.2
    [ "$status" -eq 1 ]
    run in_lib check is_base 1.2.3.dev1
    [ "$status" -eq 1 ]
}

@test "is_main_or_sha accepts main and full SHAs only" {
    run in_lib check is_main_or_sha main
    [ "$status" -eq 0 ]
    run in_lib check is_main_or_sha 0123456789abcdef0123456789abcdef01234567
    [ "$status" -eq 0 ]
    run in_lib check is_main_or_sha feature/x
    [ "$status" -eq 1 ]
    run in_lib check is_main_or_sha 0123456
    [ "$status" -eq 1 ]
    run in_lib check is_main_or_sha ""
    [ "$status" -eq 1 ]
}

@test "is_uint refuses signs, leading zeros and empty" {
    run in_lib check is_uint 0
    [ "$status" -eq 0 ]
    run in_lib check is_uint 42
    [ "$status" -eq 0 ]
    run in_lib check is_uint 042
    [ "$status" -eq 1 ]
    run in_lib check is_uint -1
    [ "$status" -eq 1 ]
    run in_lib check is_uint ""
    [ "$status" -eq 1 ]
}

@test "is_run_dir accepts runs/<name> only" {
    run in_lib check is_run_dir runs/batch-1
    [ "$status" -eq 0 ]
    run in_lib check is_run_dir runs/0123456789012345678901234567890123456789
    [ "$status" -eq 0 ]
    run in_lib check is_run_dir runs/01234567890123456789012345678901234567890
    [ "$status" -eq 1 ]
    run in_lib check is_run_dir /runs/a
    [ "$status" -eq 1 ]
    run in_lib check is_run_dir runs/../x
    [ "$status" -eq 1 ]
    run in_lib check is_run_dir runs/A
    [ "$status" -eq 1 ]
    run in_lib check is_run_dir work/a
    [ "$status" -eq 1 ]
}

@test "is_marks accepts a marker expression and refuses quotes" {
    run in_lib check is_marks 'not fuzz and (not nightly)'
    [ "$status" -eq 0 ]
    run in_lib check is_marks "not x' or '1"
    [ "$status" -eq 1 ]
    run in_lib check is_marks ""
    [ "$status" -eq 1 ]
}

@test "is_rust_filter accepts empty or test paths and refuses filterset syntax" {
    run in_lib check is_rust_filter ""
    [ "$status" -eq 0 ]
    run in_lib check is_rust_filter 'mod_a::tests::a_b  c9'
    [ "$status" -eq 0 ]
    run in_lib check is_rust_filter 'test(=a) | b'
    [ "$status" -eq 1 ]
    run in_lib check is_rust_filter $'a\nb'
    [ "$status" -eq 1 ]
}
