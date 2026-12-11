#!/usr/bin/env bash
set -euo pipefail
# Install cargo-nextest 0.9.152 from its GitHub release, verified by sha256
# before it is unpacked, and put it on GITHUB_PATH. Pinned version and sha256
# digests of the upstream release assets (each asset's `digest` in the release
# API, GET .../repos/nextest-rs/nextest/releases/tags/cargo-nextest-0.9.152).
#
# Usage: install-nextest.sh
# Supported runners: Linux x86_64, macOS arm64.
# Environment: RUNNER_TEMP, GITHUB_PATH. Exit codes: 0 installed, 1 an
# unsupported runner, a download or checksum failure, or a wrong version.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"

readonly NEXTEST_VERSION=0.9.152

# Prints "<target> <sha256>" of the release archive for this runner.
platform_and_sum() {
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) echo "x86_64-unknown-linux-gnu d039b43c3e0958441b6ad0a39c8884d018b3d2e8fb9928f209074b1100b5e17a" ;;
        Darwin-arm64) echo "universal-apple-darwin 2fadf57df4243e691f088ee3bff4f4ab9af16da0c95a1db84b5cb1685e098a76" ;;
        *) return 1 ;;
    esac
}

sha256_of() {
    if command -v sha256sum >/dev/null; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

main() {
    local pair platform want dir archive got
    [[ -n ${RUNNER_TEMP:-} ]] || die "RUNNER_TEMP is not set"
    pair=$(platform_and_sum) || die "no pinned cargo-nextest build for $(uname -s) $(uname -m)"
    platform=${pair% *}
    want=${pair#* }
    dir="$RUNNER_TEMP/nextest-install"
    archive="$dir/cargo-nextest.tar.gz"
    mkdir -p "$dir/bin"
    curl --fail --silent --show-error --location -o "$archive" \
        "https://github.com/nextest-rs/nextest/releases/download/cargo-nextest-$NEXTEST_VERSION/cargo-nextest-$NEXTEST_VERSION-$platform.tar.gz"
    [[ $(sha256_of "$archive") == "$want" ]] || die "cargo-nextest archive checksum mismatch"
    tar -xzf "$archive" -C "$dir/bin" cargo-nextest
    got=$("$dir/bin/cargo-nextest" nextest --version | sed -n 's/^cargo-nextest \([^ ]*\).*/\1/p')
    [[ $got == "$NEXTEST_VERSION" ]] || die "installed cargo-nextest reports $got, not $NEXTEST_VERSION"
    printf '%s\n' "$dir/bin" >>"$GITHUB_PATH"
    say "cargo-nextest $got installed"
}

main "$@"
