#!/usr/bin/env bash
set -euo pipefail
# Steps of install-systems.yml: one published version of the downstream project
# is installed from TestPyPI by its SHA-256 and without dependencies, into an
# empty environment for each Python.
#
# Usage: install.sh newest|pinned
#
#   newest  with the pip that `uv venv --seed` brings. pip 26.3 and 26.3.1 stop
#           on Windows with Python 3.14.11 and 3.15.3 in the middle of a
#           package that brings a program. This step only tells what happens:
#           a failed installation does not make it red
#   pinned  with pip 26.2.2, the wheel downloaded before it is installed, then
#           the dependencies from PyPI, as the release does it. Any failure
#           makes the step red
#
# The log gets one line per Python: the exit code of the installation and
# whether the program is there. The output of pip stays in
# $RUNNER_TEMP/private; its last lines are shown when the pinned way fails.
# Every package in it is public.
# Environment: SYSTEM (the runner label), GITHUB_EVENT_PATH, RUNNER_TEMP.
# Exit codes: 0 success, 1 a failed check (::error:: line). Works with bash 3.2
# and with Git Bash on Windows.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"

readonly CORE="$here/../wheel/core-0.2.0a1.txt"
readonly PYPI=https://pypi.org/simple/
readonly TESTPYPI=https://test.pypi.org/simple/
readonly PIP="pip==26.2.2 --hash=sha256:fd7f4dfa8190e014013b9f08f3e973f4e4c26ffd179a204895533a7254813a70"
readonly PYTHONS="3.13 3.14 3.15"

is_version() {
    [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+((a|b|rc)[0-9]+)?(\.dev[0-9]{14})?$ ]]
}

# Writes the line for `pip install --require-hashes` from the page of the index.
requirement() {
    local digest
    curl -fsS --retry 3 --max-time 60 -o page.html "${TESTPYPI}spectrafit/"
    digest=$(sed -n "s/.*spectrafit-$version-py3-none-any\.whl#sha256=\([0-9a-f]*\).*/\1/p" page.html)
    [[ ${#digest} == 64 ]] || die "TestPyPI has no wheel of this version"
    printf 'spectrafit==%s --hash=sha256:%s\n' "$version" "$digest" >wheel.txt
}

# Calls pip with COMMAND and one index ADDRESS; the rest are more arguments.
from_index() {
    local command=$1 address=$2
    shift 2
    "$bin/python" -m pip "$command" --no-cache-dir --no-deps --require-hashes \
        --only-binary ":all:" --index-url "$address" "$@"
}

with_newest() {
    from_index install "$PYPI" -r "$CORE" &&
        from_index install "$TESTPYPI" -r wheel.txt
}

with_pinned() {
    uv --no-config pip install --python "./$folder" --no-deps --require-hashes \
        --only-binary ":all:" --default-index "$PYPI" -r pip.txt &&
        from_index install "$PYPI" -r "$CORE" &&
        from_index download "$TESTPYPI" --dest "$folder-wheel" -r wheel.txt &&
        "$bin/python" -m pip install --no-deps --require-hashes --no-index \
            --find-links "$folder-wheel" -r wheel.txt &&
        "$bin/python" -m pip install --only-binary ":all:" --index-url "$PYPI" \
            "spectrafit==$version" &&
        "$bin/python" -m pip check &&
        "$bin/sf" --version
}

run_way() {
    local way=$1 version python folder bin rc program failed=''
    version=$(event_input version)
    is_version "$version" || die "version must look like 2.0.0a1 or 2.0.0a1.dev20270101152811"
    cd "$(private_dir "$way")"
    requirement
    printf '%s\n' "$PIP" >pip.txt
    for python in $PYTHONS; do
        folder="env-$python"
        uv -q venv --seed --python "$python" "$folder" >"$python.log" 2>&1 ||
            die "no environment for Python $python"
        case ${SYSTEM:-} in
            windows-*) bin="$folder/Scripts" ;;
            *) bin="$folder/bin" ;;
        esac
        rc=0
        "with_$way" >>"$python.log" 2>&1 || rc=$?
        program=missing
        if [[ -f $bin/sf || -f $bin/sf.exe ]]; then program=there; fi
        say "$way pip, Python $python: exit $rc, program $program"
        [[ $rc == 0 && $program == there ]] || failed="$failed $python"
    done
    [[ $way == pinned && -n $failed ]] || return 0
    for python in $failed; do
        tail -n 20 "$python.log"
    done
    die "the pinned way failed for Python$failed"
}

case ${1:-} in
    newest | pinned) run_way "$1" ;;
    *) die "usage: install.sh newest|pinned" ;;
esac
