#!/usr/bin/env bash
set -euo pipefail
# Install bats-core v1.14.0 from its GitHub release tag archive, verified by
# sha256 before it is unpacked, and put its bin directory on GITHUB_PATH.
#
# Usage: install-bats.sh
# Environment: RUNNER_TEMP, GITHUB_PATH. Exit codes: 0 installed, 1 download
# or checksum failure.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"

readonly BATS_VERSION=1.14.0
readonly BATS_SHA256=bb537b70b15b732f6d8827dd6578e3d8ce166636ce1f18ea9a074184fcce9177

sha256_of() {
    if command -v sha256sum >/dev/null; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

main() {
    local dir archive
    [[ -n ${RUNNER_TEMP:-} ]] || die "RUNNER_TEMP is not set"
    dir="$RUNNER_TEMP/bats"
    archive="$dir/bats.tar.gz"
    mkdir -p "$dir"
    curl --fail --silent --show-error --location -o "$archive" \
        "https://github.com/bats-core/bats-core/archive/refs/tags/v$BATS_VERSION.tar.gz"
    [[ $(sha256_of "$archive") == "$BATS_SHA256" ]] || die "bats archive checksum mismatch"
    tar -xzf "$archive" -C "$dir"
    printf '%s\n' "$dir/bats-core-$BATS_VERSION/bin" >>"$GITHUB_PATH"
    say "bats $BATS_VERSION installed"
}

main "$@"
