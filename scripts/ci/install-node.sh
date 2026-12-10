#!/usr/bin/env bash
set -euo pipefail
# Install Node.js v26.14.0 from nodejs.org, verified by sha256 before it is
# unpacked, and put its bin directory first on GITHUB_PATH, so the
# node-backed downstream checks run on the downstream project's node major
# instead of the runner image's own node. Prints the installed version.
#
# Usage: install-node.sh
# Supported runners: Linux x86_64, macOS arm64.
# Environment: RUNNER_TEMP, GITHUB_PATH. Exit codes: 0 installed, 1 an
# unsupported runner, a download or checksum failure, or a wrong version.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"

readonly NODE_VERSION=v26.14.0

# Prints "<os>-<arch> <sha256>" of the release archive for this runner.
platform_and_sum() {
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) echo "linux-x64 9d71dc178e15eb59247e7acfc863b1ad501d0c8feffbec81ff775d43cfb0e8f1" ;;
        Darwin-arm64) echo "darwin-arm64 57b68150e469154b550b3c7cc37311c53daeeb8517641d601e40c53e4c8ce26a" ;;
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
    local pair platform want dir archive bin got
    [[ -n ${RUNNER_TEMP:-} ]] || die "RUNNER_TEMP is not set"
    pair=$(platform_and_sum) || die "no pinned node build for $(uname -s) $(uname -m)"
    platform=${pair% *}
    want=${pair#* }
    dir="$RUNNER_TEMP/node-install"
    archive="$dir/node.tar.xz"
    mkdir -p "$dir"
    curl --fail --silent --show-error --location -o "$archive" \
        "https://nodejs.org/dist/$NODE_VERSION/node-$NODE_VERSION-$platform.tar.xz"
    [[ $(sha256_of "$archive") == "$want" ]] || die "node archive checksum mismatch"
    tar -xJf "$archive" -C "$dir"
    bin="$dir/node-$NODE_VERSION-$platform/bin"
    got=$("$bin/node" --version)
    [[ $got == "$NODE_VERSION" ]] || die "installed node reports $got, not $NODE_VERSION"
    printf '%s\n' "$bin" >>"$GITHUB_PATH"
    say "node $got installed"
}

main "$@"
