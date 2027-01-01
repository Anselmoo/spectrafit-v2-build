#!/usr/bin/env bats
# The installation test on three systems: scripts/install/install.sh, with a
# made-up index page, uv and pip. FAIL_ON names the pip command that fails.

load helpers

HASH=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json"
    export SYSTEM=ubuntu-latest CALLS="$BATS_TEST_TMPDIR/calls" FAIL_ON=none
    local fakes="$BATS_TEST_TMPDIR/fakes"
    mkdir -p "$RUNNER_TEMP" "$fakes"
    printf '{"inputs": {"version": "2.0.0a1"}}' >"$GITHUB_EVENT_PATH"
    printf '<a href="https://x/spectrafit-2.0.0a1-py3-none-any.whl#sha256=%s">x</a>\n' \
        "$HASH" >"$BATS_TEST_TMPDIR/page"
    # shellcheck disable=SC2016 # expanded by the made-up programs
    {
        printf '#!/bin/bash\ncp "%s" page.html\n' "$BATS_TEST_TMPDIR/page" >"$fakes/curl"
        printf '#!/bin/bash\necho "$*" >>"$CALLS"\n[[ "$*" != *"$FAIL_ON"* ]]\n' >"$fakes/python"
        printf '#!/bin/bash\n[[ $2 == venv ]] || exit 0\nfolder=${!#}\nmkdir -p "$folder/bin"\ncp "%s/python" "$folder/bin/python"\nprintf "#!/bin/bash\\n" >"$folder/bin/sf"\nchmod +x "$folder/bin/sf"\n' \
            "$fakes" >"$fakes/uv"
    }
    chmod +x "$fakes"/*
    PATH="$fakes:$PATH"
}

install_step() {
    run "$ROOT/scripts/install/install.sh" "$@"
}

@test "install: a version of another form is refused before anything runs" {
    printf '{"inputs": {"version": "2.0.0; id"}}' >"$GITHUB_EVENT_PATH"
    install_step pinned
    [ "$status" -eq 1 ]
    [[ $output == *"version must look like"* ]] || false
    [ ! -e "$CALLS" ]
}

@test "install: a version that the index does not hold is refused" {
    printf '{"inputs": {"version": "2.0.0a2"}}' >"$GITHUB_EVENT_PATH"
    install_step pinned
    [ "$status" -eq 1 ]
    [[ $output == *"TestPyPI has no wheel of this version"* ]] || false
}

@test "install: the newest pip may fail and is only told" {
    FAIL_ON=test.pypi.org
    install_step newest
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "newest pip, Python 3.13: exit 1, program there" ]
    [ "${#lines[@]}" -eq 3 ]
}

@test "install: the pinned way installs the downloaded wheel by its digest" {
    install_step pinned
    [ "$status" -eq 0 ]
    [ "${lines[2]}" = "pinned pip, Python 3.15: exit 0, program there" ]
    grep -qx "spectrafit==2.0.0a1 --hash=sha256:$HASH" "$RUNNER_TEMP/private/pinned/wheel.txt"
    grep -q -- "pip download .*--index-url https://test.pypi.org/simple/ --dest env-3.14-wheel" "$CALLS"
    grep -q -- "pip install --no-deps --require-hashes --no-index --find-links env-3.14-wheel" "$CALLS"
}

@test "install: a failure of the pinned way is red and names the Pythons" {
    FAIL_ON="pip check"
    install_step pinned
    [ "$status" -eq 1 ]
    [[ $output == *"the pinned way failed for Python 3.13 3.14 3.15"* ]] || false
}
