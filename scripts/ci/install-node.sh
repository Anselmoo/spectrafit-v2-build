#!/usr/bin/env bash
set -euo pipefail
# Install Node.js v26.14.0 from nodejs.org, verified by sha256 before it is
# unpacked, and put its program directory first on GITHUB_PATH, so the
# node-backed downstream checks run on the downstream project's node major
# instead of the runner image's own node. Prints the installed version.
#
# Usage: install-node.sh
# Supported runners: Linux x86_64, macOS arm64, Windows x86_64 (Git Bash; the
# release archive there is a zip, unpacked by Windows' own tar, and holds the
# programs at its top).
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
        MINGW*-x86_64) echo "win-x64 3a86e25cddbf8d669289f91130c59ba6b0d4a0f4726a5a1d85f26ea50806920c" ;;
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
    local pair platform want dir archive bin got kind=tar.xz tar=tar
    [[ -n ${RUNNER_TEMP:-} ]] || die "RUNNER_TEMP is not set"
    pair=$(platform_and_sum) || die "no pinned node build for $(uname -s) $(uname -m)"
    platform=${pair% *}
    want=${pair#* }
    dir="$RUNNER_TEMP/node-install"
    if [[ $platform == win-* ]]; then
        dir="$(cygpath -m "$RUNNER_TEMP")/node-install"
        kind=zip
        tar="$(cygpath -u "$SYSTEMROOT")/System32/tar.exe"
    fi
    archive="$dir/node.$kind"
    mkdir -p "$dir"
    curl --fail --silent --show-error --location -o "$archive" \
        "https://nodejs.org/dist/$NODE_VERSION/node-$NODE_VERSION-$platform.$kind"
    [[ $(sha256_of "$archive") == "$want" ]] || die "node archive checksum mismatch"
    "$tar" -xf "$archive" -C "$dir"
    bin="$dir/node-$NODE_VERSION-$platform"
    [[ $platform == win-* ]] || bin="$bin/bin"
    got=$("$bin/node" --version)
    [[ $got == "$NODE_VERSION" ]] || die "installed node reports $got, not $NODE_VERSION"
    printf '%s\n' "$bin" >>"$GITHUB_PATH"
    say "node $got installed"
}

main "$@"
