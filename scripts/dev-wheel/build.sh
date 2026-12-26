#!/usr/bin/env bash
set -euo pipefail
# Steps of the `build` job of dev-wheel.yml: one cp313 wheel of core at SHA for
# PLATFORM, checked and uploaded to the private registry.
#
# Usage: build.sh check|fetch|pyproject|wheel|verify|upload   (in this order,
# from the workspace root)
#
#   check      SHA and VERSION from `resolve` are well formed, the core secrets
#              are set, the runner has the platform's architecture; exports
#              WHEEL_RE
#   fetch      fetch core at SHA into ./core, check the version suffix against
#              the UTC commit time, export SOURCE_DATE_EPOCH
#   pyproject  set the version and Source-Commit in core/pyproject.toml (this
#              checkout only)
#   wheel      build with the maturin version of core's uv.lock (natively on
#              macOS; on Linux in the image and with the rustc that core's
#              scripts/dev_wheel_build.sh pins at SHA) into ./dist. The compiler output
#              goes to a private log that is never printed: rustc warnings and
#              panics quote source lines. A failure prints the count of
#              `error` lines only (and a mismatch of maturin, rustc or the pins)
#   verify     exactly one wheel with the expected name; METADATA version and
#              Source-Commit; the installed binary's core_sha is SHA; core's
#              own `smoke` (evaluate, describe, fits) passes on the wheel, since
#              one that imports can still crash there; prints the wheel's sha256
#   upload     uv publish to CORE_PYPI_URL
#
# Environment: PLATFORM (macos|linux), SHA, VERSION, CORE_REPO_URL,
# CORE_READ_TOKEN, CORE_READ_USER, CORE_PYPI_URL; WHEEL_RE and
# SOURCE_DATE_EPOCH from the earlier steps. Only `upload` gets CORE_TOKEN and
# CORE_USER (registry write), in its step's own env. Exit codes: 0 success, 1 a failed check (::error:: line).

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"
# shellcheck source=scripts/lib/check.sh
. "$here/../lib/check.sh"
# shellcheck source=scripts/lib/git.sh
. "$here/../lib/git.sh"
# shellcheck source=scripts/lib/registry.sh
. "$here/../lib/registry.sh"
# shellcheck source=scripts/lib/downstream.sh
. "$here/../lib/downstream.sh"
py="$here/../py"

step_check() {
    local want_arch
    is_sha40 "$SHA" || die "the resolve job published no valid sha"
    is_dev_version "$VERSION" || die "the resolve job published no valid version"
    require_env CORE_REPO_URL CORE_READ_TOKEN CORE_READ_USER CORE_PYPI_URL
    case $PLATFORM in
        macos) want_arch=arm64 ;;
        linux) want_arch=x86_64 ;;
        *) die "unknown platform $PLATFORM" ;;
    esac
    wheel_regex "$PLATFORM"
    set_env WHEEL_RE "$WHEEL_RE"
    [[ $(uname -m) == "$want_arch" ]] || die "runner is not $want_arch"
}

step_fetch() {
    local auth ts want
    auth=$(basic_auth "$CORE_READ_USER" "$CORE_READ_TOKEN")
    mask "$auth"
    fetch_at_sha core "$CORE_REPO_URL" "$auth" "$SHA"
    ts=$(commit_time core)
    want=$(python3 -I "$py/version.py" stamp "$ts")
    [[ $VERSION == *."$want" ]] || die "version suffix must be $want (UTC commit time of $SHA)"
    set_env SOURCE_DATE_EPOCH "$ts"
    say "commit: $SHA, version: $VERSION"
}

step_pyproject() {
    python3 -I "$py/pyproject_set.py" core/pyproject.toml "$VERSION" "$CORE_REPO_URL/-/commit/$SHA" ||
        die "cannot set the version and Source-Commit in pyproject.toml"
    say "pyproject.toml: version and Source-Commit set"
}

_maturin_version() {
    python3 -I -c '
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    data = tomllib.load(fh)
print(next(p["version"] for p in data["package"] if p["name"] == "maturin"))
' core/uv.lock
}

# Print the value of NAME=VALUE in core's wheel script, if it is there exactly
# once and matches the extended regex.
_core_pin() {
    local value
    value=$(sed -n "s/^$1=//p" core/scripts/dev_wheel_build.sh)
    [[ $value =~ ^$2$ ]] || return 1
    printf '%s\n' "$value"
}

_build_macos() {
    local maturin=$1 python
    uv python install -q 3.13 || return
    python=$(uv python find 3.13) || return
    (cd core && SPECTRAFIT_CORE_SHA=$SHA uvx -q "maturin==$maturin" build --release --locked \
        --interpreter "$python" --target aarch64-apple-darwin --out ../dist)
}

_build_linux() {
    local maturin=$1 image rust
    # Image, maturin and rustc come from the commit that is built, so they
    # always belong together. Without a pinned rustc nothing is built.
    if ! image=$(_core_pin IMAGE 'ghcr\.io/pyo3/maturin(:v[0-9.]+)?@sha256:[0-9a-f]{64}') ||
        ! rust=$(_core_pin RUST_VERSION '[0-9]+\.[0-9]+\.[0-9]+'); then
        echo "core pins no usable image and rustc" >&2
        return 1
    fi
    # The image's maturin is checked against uv.lock, as in core.
    docker run --rm -e SPECTRAFIT_CORE_SHA="$SHA" -e SOURCE_DATE_EPOCH \
        -e OWNER="$(id -u):$(id -g)" -e WANT="$maturin" -e RUSTUP_TOOLCHAIN="$rust" \
        -v "$PWD/core:/work" -v "$PWD/dist:/dist" -w /work --entrypoint bash "$image" -c '
            set -euo pipefail
            trap "chown -R \"\$OWNER\" /work/target /dist 2>/dev/null || true" EXIT
            got=$(maturin --version | cut -d" " -f2)
            [[ $got == "$WANT" ]] || { echo "image maturin $got != uv.lock $WANT" >&2; exit 3; }
            rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal --no-self-update
            got=$(rustc --version | cut -d" " -f2)
            [[ $got == "$RUSTUP_TOOLCHAIN" ]] || { echo "image rustc $got != core pin $RUSTUP_TOOLCHAIN" >&2; exit 3; }
            maturin build --release --locked --compatibility manylinux_2_28 \
                --interpreter /opt/python/cp313-cp313/bin/python --out /dist'
}

step_wheel() {
    local maturin log errors
    maturin=$(_maturin_version)
    say "maturin $maturin (from core's uv.lock)"
    mkdir -p dist
    log="$(private_dir build)/build.log"
    if ! run_quiet "$log" "_build_$PLATFORM" "$maturin"; then
        errors=$(grep -c '^error' "$log" || true)
        grep -E '^(image maturin [^ ]+ != uv.lock [^ ]+|image rustc [^ ]+ != core pin [^ ]+|core pins no usable image and rustc)$' "$log" || true
        die "build failed ($errors error lines; log not shown because it may quote source)"
    fi
    ls dist
}

step_verify() {
    local wheels wheel venv got
    shopt -s nullglob
    wheels=(dist/*.whl)
    shopt -u nullglob
    [[ ${#wheels[@]} == 1 ]] || die "expected one wheel, got ${#wheels[@]}"
    wheel=${wheels[0]}
    [[ $(basename "$wheel") =~ ^spectrafit_core-${VERSION//./\\.}-cp313-${WHEEL_ABI_RE}-${WHEEL_RE}\.whl$ ]] ||
        die "unexpected wheel name $(basename "$wheel")"
    python3 -I "$py/wheel_meta.py" "$wheel" "$VERSION" "$CORE_REPO_URL/-/commit/$SHA" ||
        die "wheel METADATA does not match"
    venv=$(mktemp -d)
    uv venv -q --python 3.13 "$venv"
    run_quiet "$(private_dir build)/verify-install.log" uv pip install -q --python "$venv/bin/python" "$wheel" ||
        die "installing the built wheel failed (log kept off the public log)"
    core_sha_of "$venv/bin/python"
    got=$CORE_SHA_FOUND
    [[ $got == "$SHA" ]] || die "binary core_sha $got differs from $SHA"
    say "core_sha: $got"
    run_quiet "$(private_dir build)/smoke.log" python3 -I core/scripts/stamp_dev_version.py smoke "$wheel" ||
        die "the wheel failed evaluate, describe or a fit (log kept off the public log)"
    python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest(), sys.argv[1])' "$wheel"
}

step_upload() {
    local wheels
    require_env CORE_USER CORE_TOKEN CORE_PYPI_URL
    wheels=(dist/*.whl)
    UV_PUBLISH_USERNAME=$CORE_USER UV_PUBLISH_PASSWORD="$CORE_TOKEN" \
        uv publish --publish-url "$CORE_PYPI_URL" "${wheels[@]}"
    say "uploaded $(basename "${wheels[0]}")"
}

case ${1:-} in
    check | fetch | pyproject | wheel | verify | upload) "step_$1" ;;
    *) die "usage: build.sh check|fetch|pyproject|wheel|verify|upload" ;;
esac
