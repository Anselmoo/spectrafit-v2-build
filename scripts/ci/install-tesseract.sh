#!/usr/bin/env bash
set -euo pipefail
# Install the tesseract OCR program and its English language data from the
# runner's apt sources, so that the downstream OCR checks run instead of
# skipping, and print the first line of `tesseract --version`.
#
# Usage: install-tesseract.sh
# Supported runners: Linux with apt-get and sudo (ubuntu-latest). The apt
# output goes to $RUNNER_TEMP/private/tesseract-install, never to the public
# log. Afterwards `tesseract` must be on PATH and `tesseract --list-langs`
# must list `eng`; otherwise the job fails here, before any test runs.
# Environment: RUNNER_TEMP. Exit codes: 0 installed, 1 no apt-get, a failed
# apt run, no tesseract on PATH afterwards, or no eng language data.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"

apt_install() {
    local dir=$1 packages=(tesseract-ocr tesseract-ocr-eng)
    run_quiet "$dir/update.log" sudo apt-get update -q &&
        run_quiet "$dir/install.log" sudo env DEBIAN_FRONTEND=noninteractive \
            apt-get install -y -q --no-install-recommends "${packages[@]}"
}

# Exits 0 when `tesseract --list-langs` names eng on a line of its own.
has_english() {
    local langs
    langs=$(tesseract --list-langs 2>/dev/null) || return 1
    grep -qx eng <<<"$langs"
}

main() {
    local version
    command -v apt-get >/dev/null || die "apt-get is not available on this runner"
    apt_install "$(private_dir tesseract-install)" ||
        die "installing tesseract with apt-get failed (log kept off the public log)"
    command -v tesseract >/dev/null || die "tesseract is not on PATH after the install"
    has_english || die "tesseract lists no eng language data"
    version=$(tesseract --version 2>&1) || die "tesseract --version failed"
    version=${version%%$'\n'*}
    say "$version, languages include eng"
}

main "$@"
