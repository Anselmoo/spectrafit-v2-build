#!/usr/bin/env bash
set -euo pipefail
# Install ShellCheck v0.12.0 from its GitHub release, verified by sha256 before
# it is unpacked, and put it first on GITHUB_PATH, so that CI lints with the
# same version as local runs instead of the runner image's own shellcheck.
#
# Usage: install-shellcheck.sh
# Supported runners: Linux x86_64, macOS arm64.
# Environment: RUNNER_TEMP, GITHUB_PATH. Exit codes: 0 installed, 1 an
# unsupported runner, a download or checksum failure, or a wrong version.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"

readonly SC_VERSION=v0.12.0

# Prints "<os>.<arch> <sha256>" of the release archive for this runner.
platform_and_sum() {
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) echo "linux.x86_64 11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294e" ;;
        Darwin-arm64) echo "darwin.aarch64 c014f7e5f766d68c9ce6f2cd322f8c2b7e531dc7ad7f008b30ec76b6d606a307" ;;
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
    pair=$(platform_and_sum) || die "no pinned shellcheck build for $(uname -s) $(uname -m)"
    platform=${pair% *}
    want=${pair#* }
    dir="$RUNNER_TEMP/shellcheck-install"
    archive="$dir/shellcheck.tar.gz"
    mkdir -p "$dir"
    curl --fail --silent --show-error --location -o "$archive" \
        "https://github.com/koalaman/shellcheck/releases/download/$SC_VERSION/shellcheck-$SC_VERSION.$platform.tar.gz"
    [[ $(sha256_of "$archive") == "$want" ]] || die "shellcheck archive checksum mismatch"
    tar -xzf "$archive" -C "$dir"
    got=$("$dir/shellcheck-$SC_VERSION/shellcheck" --version | sed -n 's/^version: //p')
    [[ v$got == "$SC_VERSION" ]] || die "installed shellcheck reports $got, not $SC_VERSION"
    printf '%s\n' "$dir/shellcheck-$SC_VERSION" >>"$GITHUB_PATH"
    say "shellcheck $got installed"
}

main "$@"
