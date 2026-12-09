#!/usr/bin/env bash
set -euo pipefail
# Install age v1.4.0 from its GitHub release, verified by sha256 before it is
# unpacked, and put it on GITHUB_PATH. v1.4.0 is pinned because the results
# recipient is a post-quantum hybrid key (age1pq1...).
#
# Usage: install-age.sh
# Supported runners: Linux x86_64, Linux arm64, macOS arm64.
# Environment: RUNNER_TEMP, GITHUB_PATH. Exit codes: 0 installed, 1 an
# unsupported runner, a download or checksum failure, or a wrong version.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"

readonly AGE_VERSION=v1.4.0

# Prints "<os>-<arch> <sha256>" of the release archive for this runner.
platform_and_sum() {
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) echo "linux-amd64 63d2f666efd5456eff86c956449ecb322f2b6eb6c5a5af4714ebb318650867cd" ;;
        Linux-aarch64) echo "linux-arm64 2d6f8a8c3eb30f365103993601a71fce71e57eeccf6a4c43c42192f899eab436" ;;
        Darwin-arm64) echo "darwin-arm64 4df1e454ac5385da12332df159e74c1c834cd59aac80dc084d0dcac3a9ce4876" ;;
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
    pair=$(platform_and_sum) || die "no pinned age build for $(uname -s) $(uname -m)"
    platform=${pair% *}
    want=${pair#* }
    dir="$RUNNER_TEMP/age-install"
    archive="$dir/age.tar.gz"
    mkdir -p "$dir"
    curl --fail --silent --show-error --location -o "$archive" \
        "https://github.com/FiloSottile/age/releases/download/$AGE_VERSION/age-$AGE_VERSION-$platform.tar.gz"
    [[ $(sha256_of "$archive") == "$want" ]] || die "age archive checksum mismatch"
    tar -xzf "$archive" -C "$dir"
    got=$("$dir/age/age" --version)
    [[ $got == "$AGE_VERSION" ]] || die "installed age reports $got, not $AGE_VERSION"
    printf '%s\n' "$dir/age" >>"$GITHUB_PATH"
    say "age $got installed"
}

main "$@"
