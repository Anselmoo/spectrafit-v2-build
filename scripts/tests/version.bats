#!/usr/bin/env bats
# Dev-version rules of scripts/py/version.py and the pyproject rewrite of
# scripts/py/pyproject_set.py.

load helpers

pyproject() {
    printf '[project]\nname = "x"\nversion = "%s"\n' "$1" >"$BATS_TEST_TMPDIR/pyproject.toml"
}

@test "stamp formats the commit time in UTC" {
    run python3 -I "$ROOT/scripts/py/version.py" stamp 0
    [ "$status" -eq 0 ]
    [ "$output" = dev19700101000000 ]
    run python3 -I "$ROOT/scripts/py/version.py" stamp 1764095733
    [ "$output" = dev20251125183533 ]
}

@test "a release X.Y.Z gives the next patch" {
    pyproject 0.1.3
    run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml"
    [ "$status" -eq 0 ]
    [ "$output" = 0.1.4 ]
}

@test "a dev version X.Y.Z.devN keeps X.Y.Z, a local part is ignored" {
    pyproject 0.2.0.dev3
    run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml"
    [ "$output" = 0.2.0 ]
    pyproject 0.2.0+local.1
    run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml"
    [ "$output" = 0.2.1 ]
}

@test "rc, alpha, beta and two-part versions are refused" {
    for v in 1.0.0rc1 1.0.0a1 1.0.0b2 1.0; do
        pyproject "$v"
        run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml"
        [ "$status" -eq 1 ]
    done
}

@test "next_version wins over the derived base, a malformed one is refused" {
    for v in 0.1.3 0.2.0rc1; do
        pyproject "$v"
        printf '\n[tool.spectrafit]\nnext_version = "0.2.0"\n' >>"$BATS_TEST_TMPDIR/pyproject.toml"
        run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml"
        [ "$status" -eq 0 ]
        [ "$output" = 0.2.0 ]
    done
    run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml" 9.9.9
    [ "$output" = 9.9.9 ]
    pyproject 0.1.3
    printf '\n[tool.spectrafit]\nnext_version = "0.2"\n' >>"$BATS_TEST_TMPDIR/pyproject.toml"
    run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml"
    [ "$status" -eq 1 ]
}

@test "a non-empty override wins and an empty one is ignored" {
    pyproject 0.1.3
    run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml" 9.9.9
    [ "$output" = 9.9.9 ]
    run python3 -I "$ROOT/scripts/py/version.py" base "$BATS_TEST_TMPDIR/pyproject.toml" ""
    [ "$output" = 0.1.4 ]
}

@test "pyproject_set rewrites version and Source-Commit, and refuses a file without urls" {
    printf '[project]\nname = "x"\nversion = "0.1.3"\n\n[project.urls]\nHome = "h"\n' >"$BATS_TEST_TMPDIR/pyproject.toml"
    run python3 -I "$ROOT/scripts/py/pyproject_set.py" "$BATS_TEST_TMPDIR/pyproject.toml" 0.1.4.dev20261125183533 https://example.invalid/c
    [ "$status" -eq 0 ]
    grep -qx 'version = "0.1.4.dev20261125183533"' "$BATS_TEST_TMPDIR/pyproject.toml"
    grep -qx 'Source-Commit = "https://example.invalid/c"' "$BATS_TEST_TMPDIR/pyproject.toml"
    pyproject 0.1.3
    run python3 -I "$ROOT/scripts/py/pyproject_set.py" "$BATS_TEST_TMPDIR/pyproject.toml" 0.1.4.dev20261125183533 https://example.invalid/c
    [ "$status" -eq 1 ]
}
