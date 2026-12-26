#!/usr/bin/env bats
# scripts/dev-wheel/build.sh. `wheel` on Linux: image and rustc come from core's
# scripts/dev_wheel_build.sh, and a missing pin or a mismatch builds nothing.
# `verify`: a wheel that core's `smoke` refuses is refused. docker, maturin,
# rustup, rustc, uv and core's script are stand-ins; no container is started.

# shellcheck disable=SC2016,SC2030,SC2031 # the stand-ins expand their own variables; bats sets output per test
load helpers

setup() {
    W="$BATS_TEST_TMPDIR/w"
    mkdir -p "$W/bin" "$W/core/scripts" "$W/tmp"
    cd "$W" || return 1
    DIGEST=$(printf 'a%.0s' {1..64})
    printf 'IMAGE=ghcr.io/pyo3/maturin@sha256:%s\nRUST_VERSION=1.98.1\n' "$DIGEST" >core/scripts/dev_wheel_build.sh
    printf '[[package]]\nname = "maturin"\nversion = "1.15.0"\n' >core/uv.lock
    # The container's script runs here; `-e NAME=VALUE` reaches it as in docker.
    printf '%s\n' '#!/usr/bin/env bash' \
        'while [[ $1 != -c ]]; do' \
        '    [[ $1 == -e && $2 == *=* ]] && export "${2?}"' \
        '    [[ $1 == ghcr.io/* ]] && echo "$1" >image' \
        '    shift' 'done' 'exec bash -c "$2"' >bin/docker
    printf '%s\n' '#!/usr/bin/env bash' 'echo "maturin ${FAKE_MATURIN:-1.15.0}"' \
        'if [[ $1 == build ]]; then echo "$RUSTUP_TOOLCHAIN" >built; fi' >bin/maturin
    printf '%s\n' '#!/usr/bin/env bash' 'echo "rustc ${FAKE_RUSTC:-$RUSTUP_TOOLCHAIN} (x)"' >bin/rustc
    printf '%s\n' '#!/usr/bin/env bash' 'exit "${FAKE_RUSTUP:-0}"' >bin/rustup
    printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >bin/chown
    chmod +x bin/*
}

build() {
    run env PATH="$W/bin:$PATH" PLATFORM=linux SHA=x RUNNER_TEMP="$W/tmp" "$@" "$ROOT/scripts/dev-wheel/build.sh" wheel
}

refused() {
    [ "$status" -eq 1 ]
    [[ $output == *"$1"* ]] || false
    [ ! -e built ]
}

@test "builds with the image and the rustc that core pins" {
    build
    [ "$status" -eq 0 ]
    [ "$(cat built)" = 1.98.1 ]
    [ "$(cat image)" = "ghcr.io/pyo3/maturin@sha256:$DIGEST" ]
}

@test "an image with tag and digest is used as written" {
    printf 'IMAGE=ghcr.io/pyo3/maturin:v1.17.0@sha256:%s\nRUST_VERSION=1.100.1\n' "$DIGEST" >core/scripts/dev_wheel_build.sh
    build
    [ "$status" -eq 0 ]
    [ "$(cat built)" = 1.100.1 ]
    [ "$(cat image)" = "ghcr.io/pyo3/maturin:v1.17.0@sha256:$DIGEST" ]
}

@test "a commit without a pinned rustc is refused" {
    printf 'IMAGE=ghcr.io/pyo3/maturin@sha256:%s\n' "$DIGEST" >core/scripts/dev_wheel_build.sh
    build
    refused "core pins no usable image and rustc"
}

@test "an image without a digest is refused" {
    printf 'IMAGE=ghcr.io/pyo3/maturin:v1.17.0\nRUST_VERSION=1.98.1\n' >core/scripts/dev_wheel_build.sh
    build
    refused "core pins no usable image and rustc"
}

@test "another rustc or maturin in the container is refused and named" {
    build FAKE_RUSTC=1.98.0
    refused "image rustc 1.98.0 != core pin 1.98.1"
    build FAKE_MATURIN=1.17.0
    refused "image maturin 1.17.0 != uv.lock 1.15.0"
}

@test "a failed toolchain install stops before the build" {
    build FAKE_RUSTUP=1
    refused "build failed"
}

# A wheel with the right METADATA and core_sha; core's `smoke` exits $1.
# $2 is the ABI tag of its name (default cp313).
verify() {
    VERSION=0.2.0.dev20260101000000
    SHA=$(printf 'b%.0s' {1..40})
    WHEEL="dist/spectrafit_core-$VERSION-cp313-${2:-cp313}-manylinux_2_28_x86_64.whl"
    mkdir -p dist
    python3 -I -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("x.dist-info/METADATA", f"Version: {sys.argv[2]}\nProject-URL: Source-Commit, https://core.example/-/commit/{sys.argv[3]}\n")' \
        "$WHEEL" "$VERSION" "$SHA"
    printf '%s\n' '#!/usr/bin/env bash' 'if [[ $1 == venv ]]; then' '    mkdir -p "${@: -1}/bin"' \
        '    printf "#!/bin/sh\necho $SHA\n" >"${@: -1}/bin/python"' '    chmod +x "${@: -1}/bin/python"' 'fi' >bin/uv
    chmod +x bin/uv
    printf '%s\n' 'import pathlib, sys' 'print("PRIVATE-SMOKE")' \
        'pathlib.Path("smoked").write_text(" ".join(sys.argv[1:]))' "sys.exit($1)" >core/scripts/stamp_dev_version.py
    run env PATH="$W/bin:$PATH" SHA="$SHA" VERSION="$VERSION" WHEEL_RE=manylinux_2_28_x86_64 \
        CORE_REPO_URL=https://core.example RUNNER_TEMP="$W/tmp" "$ROOT/scripts/dev-wheel/build.sh" verify
    [ -e smoked ] || return 0
    [ "$(cat smoked)" = "smoke $WHEEL" ]
    [[ $output == *"core_sha: $SHA"* ]] || false
    [[ $output != *PRIVATE-SMOKE* ]] || false
}

@test "a wheel that passes core's smoke is accepted" {
    verify 0
    [ "$status" -eq 0 ]
    [ -e smoked ]
}

@test "a wheel that core's smoke refuses is refused, its output stays private" {
    verify 1
    [ "$status" -eq 1 ]
    [ -e smoked ]
    [[ $output == *"the wheel failed evaluate, describe or a fit"* ]] || false
}

@test "a stable-ABI wheel is accepted, any other ABI tag is refused" {
    verify 0 abi3
    [ "$status" -eq 0 ]
    [ -e smoked ]
    rm -rf dist smoked
    verify 0 cp312
    [ "$status" -eq 1 ]
    [[ $output == *"unexpected wheel name"* ]] || false
    [ ! -e smoked ]
}
