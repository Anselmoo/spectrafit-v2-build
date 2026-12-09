#!/usr/bin/env bash
set -euo pipefail
# The repository's own checks, run by checks.yml and locally alike.
#
# Usage: checks.sh lint|test
#   lint  shellcheck -x on every shell script and library under scripts/ and
#         on the bats files (as bash); python3 compiles every scripts/py file;
#         scripts/ci/check-tokens.sh (the registry write token reaches only
#         the upload step)
#   test  bats on scripts/tests, failing when a file yields no tests (bash
#         3.2 silently drops a file it cannot parse); set BATS_BASH=/bin/bash to run the scripts
#         under another bash first in PATH (the macOS leg uses bash 3.2)
#
# Run from the repository root. Needs shellcheck, python3 >= 3.11 and bats on
# PATH. Exit codes: 0 clean, otherwise the failing tool's exit code.

lint() {
    local shells=() tests=() f
    while IFS= read -r f; do
        shells+=("$f")
    done < <(find scripts -type f -name '*.sh' | sort)
    while IFS= read -r f; do
        tests+=("$f")
    done < <(find scripts/tests -type f \( -name '*.bats' -o -name '*.bash' -o -name 'fake-*' \) | sort)
    shellcheck -x "${shells[@]}"
    shellcheck -s bash "${tests[@]}"
    python3 -I -c '
import pathlib, sys
for path in sorted(pathlib.Path("scripts/py").glob("*.py")):
    compile(path.read_text(encoding="utf-8"), str(path), "exec")
'
    printf 'lint: %s shell scripts, bats files and python helpers clean\n' "${#shells[@]}"
    scripts/ci/check-tokens.sh
}

run_bats() {
    local f
    for f in scripts/tests/*.bats; do
        [[ $(bats --count "$f") -gt 0 ]] || { printf '%s: bats found no tests (parse error?)\n' "$f" >&2; return 1; }
    done
    bats scripts/tests
}

test_all() {
    if [[ -n ${BATS_BASH:-} ]]; then
        PATH="$(dirname "$BATS_BASH"):$PATH" run_bats
    else
        run_bats
    fi
}

case ${1:-} in
    lint) lint ;;
    test) test_all ;;
    *)
        printf 'usage: checks.sh lint|test\n' >&2
        exit 2
        ;;
esac
