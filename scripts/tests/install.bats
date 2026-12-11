#!/usr/bin/env bats
# The OCR and node tools of the shard job: scripts/ci/install-tesseract.sh
# (apt through stub sudo and apt-get, a stub tesseract), the refusals of
# scripts/ci/install-node.sh and scripts/ci/install-nextest.sh (the core
# check's test runner) before anything is unpacked (stub curl and uname),
# install_node_modules of scripts/lib/downstream.sh (stub npm), and the
# wiring of the shard job in pytest-shards.yml. The stubs are
# scripts/tests/fake-tool; their private markers must stay off the output.

load helpers

setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_PATH="$BATS_TEST_TMPDIR/github_path"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    STUBS="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$RUNNER_TEMP" "$STUBS"
    : >"$GITHUB_PATH"
}

stub() {
    local name
    for name in "$@"; do
        ln -sf "$ROOT/scripts/tests/fake-tool" "$STUBS/$name"
    done
}

# Runs CMD with only the stubs and the system directories on PATH, so a
# tesseract or node of the host cannot stand in for a missing stub.
run_bare() {
    run env PATH="$STUBS:/usr/bin:/bin" "$@"
}

@test "install-tesseract installs both packages quietly and prints the version line" {
    stub sudo apt-get tesseract
    run_bare "$ROOT/scripts/ci/install-tesseract.sh"
    [ "$status" -eq 0 ]
    [ "$output" = "tesseract 5.3.4, languages include eng" ]
    grep -qx 'apt-get update -q' "$STUB_LOG"
    grep -qx 'apt-get install -y -q --no-install-recommends tesseract-ocr tesseract-ocr-eng' "$STUB_LOG"
    grep -q private_marker_apt "$RUNNER_TEMP/private/tesseract-install/install.log"
}

@test "install-tesseract fails on a failed apt run with fixed text" {
    stub sudo apt-get tesseract
    FAKE_APT_EXIT=100 run_bare "$ROOT/scripts/ci/install-tesseract.sh"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::installing tesseract with apt-get failed (log kept off the public log)" ]
}

@test "install-tesseract fails when no tesseract is on PATH afterwards" {
    stub sudo apt-get
    run_bare "$ROOT/scripts/ci/install-tesseract.sh"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::tesseract is not on PATH after the install" ]
}

@test "install-tesseract fails without eng language data and keeps the data path private" {
    stub sudo apt-get tesseract
    FAKE_LANG=deu run_bare "$ROOT/scripts/ci/install-tesseract.sh"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::tesseract lists no eng language data" ]
    FAKE_LANG=english run_bare "$ROOT/scripts/ci/install-tesseract.sh"
    [ "$status" -eq 1 ]
    [[ $output != *private_marker* ]] || false
}

@test "install-node refuses an archive whose checksum differs and puts nothing on PATH" {
    stub curl uname
    run_bare "$ROOT/scripts/ci/install-node.sh"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::node archive checksum mismatch" ]
    [ ! -s "$GITHUB_PATH" ]
}

@test "install-node refuses a runner without a pinned build before downloading" {
    stub curl uname
    FAKE_UNAME_M=riscv64 run_bare "$ROOT/scripts/ci/install-node.sh"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::no pinned node build for Linux riscv64" ]
    [ ! -e "$STUB_LOG" ]
}

@test "install-nextest refuses an archive whose checksum differs and puts nothing on PATH" {
    stub curl uname
    run_bare "$ROOT/scripts/ci/install-nextest.sh"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::cargo-nextest archive checksum mismatch" ]
    [ ! -s "$GITHUB_PATH" ]
}

@test "install-nextest refuses a runner without a pinned build before downloading" {
    stub curl uname
    FAKE_UNAME_M=aarch64 run_bare "$ROOT/scripts/ci/install-nextest.sh"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::no pinned cargo-nextest build for Linux aarch64" ]
    [ ! -e "$STUB_LOG" ]
}

@test "install_node_modules runs npm ci without install scripts, quietly" {
    local dir="$BATS_TEST_TMPDIR/downstream"
    mkdir -p "$dir"
    : >"$dir/package-lock.json"
    dir=$(cd "$dir" && pwd)
    stub npm
    PATH="$STUBS:$PATH" run in_lib log,check,downstream install_node_modules "$dir" "$BATS_TEST_TMPDIR/npm.log"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    [ "$(cat "$STUB_LOG")" = "npm ci --ignore-scripts --no-audit --no-fund in $dir" ]
    grep -q private_marker_npm "$BATS_TEST_TMPDIR/npm.log"
}

@test "install_node_modules fails with fixed text on a missing lock or a failing npm" {
    local dir="$BATS_TEST_TMPDIR/downstream"
    mkdir -p "$dir"
    stub npm
    PATH="$STUBS:$PATH" run in_lib log,check,downstream install_node_modules "$dir" "$BATS_TEST_TMPDIR/npm.log"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::the downstream project has no package-lock.json" ]
    : >"$dir/package-lock.json"
    FAKE_NPM_EXIT=1 PATH="$STUBS:$PATH" run in_lib log,check,downstream install_node_modules "$dir" "$BATS_TEST_TMPDIR/npm.log"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::npm ci of the downstream project failed (log kept off the public log)" ]
}

@test "the shard job requires OCR and KaTeX and installs tesseract and node before the project" {
    local job want
    job=$(sed -n '/^  shard:/,/^  summary:/p' "$ROOT/.github/workflows/pytest-shards.yml")
    grep -qx '      SF_REQUIRE_OCR: "1"' <<<"$job"
    grep -qx '      SF_REQUIRE_KATEX: "1"' <<<"$job"
    want=$(printf '%s\n' install-tesseract.sh install-node.sh 'pytest.sh prepare')
    [ "$(sed -n 's|^ *run: scripts/[a-z]*/||p' <<<"$job" | grep -e '^install-tesseract' -e '^install-node' -e '^pytest.sh prepare$')" = "$want" ]
}

# foreign_owner with stub sudo and chown; git is real, with HOME and the system
# configuration in the test directory. GIT_TEST_ASSUME_DIFFERENT_OWNER stands
# in for the owner change the stub chown does not make.
foreign_checkout() {
    export HOME="$BATS_TEST_TMPDIR/home" GIT_CONFIG_SYSTEM="$BATS_TEST_TMPDIR/system.gitconfig"
    mkdir -p "$HOME"
    : >"$GIT_CONFIG_SYSTEM"
    dir="$BATS_TEST_TMPDIR/downstream"
    git init -q "$dir"
    stub sudo chown
}

@test "foreign_owner hands the checkout to root, trusts it and checks git refuses it untrusted" {
    foreign_checkout
    GIT_TEST_ASSUME_DIFFERENT_OWNER=1 PATH="$STUBS:$PATH" run in_lib log,check,downstream foreign_owner "$dir"
    [ "$status" -eq 0 ]
    real=$(cd "$dir" && pwd -P)
    grep -qx "chown root:root $real $real/.git" "$STUB_LOG"
    [ "$(git config --global --get-all safe.directory)" = "$real" ]
    [ "$(git config --system --get-all safe.directory)" = "$real" ]
}

@test "foreign_owner fails when git still reads the checkout without trust" {
    foreign_checkout
    PATH="$STUBS:$PATH" run in_lib log,check,downstream foreign_owner "$dir"
    [ "$status" -ne 0 ]
    [[ $output == *"the foreign-owner condition is not in place"* ]]
}

@test "the shard job hands the checkout to another user before installing it" {
    run grep -n -e '^    fetch_at_sha downstream' -e '^    foreign_owner downstream' -e '^    install_downstream downstream' "$ROOT/scripts/shards/pytest.sh"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 3 ]
    [[ ${lines[1]} == *foreign_owner* ]]
}
