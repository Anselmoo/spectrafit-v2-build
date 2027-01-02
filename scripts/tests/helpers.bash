#!/usr/bin/env bash
# Shared setup of the bats tests: ROOT is the repository root, and in_lib
# runs a function of scripts/lib files in a fresh bash, so that the strict
# mode the libraries set never leaks into bats itself.
#
#   in_lib LIBS FUNCTION ARGS...   LIBS is a comma-separated list of names
#                                  under scripts/lib without ".sh"; FUNCTION
#                                  may also be a function defined in the test
#                                  file and exported with `export -f`
#   needs_yaml                     skip the test without PyYAML, except in a
#                                  Linux job, whose Python brings it: there
#                                  the test has to run

ROOT=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
export ROOT

in_lib() {
    local libs=$1
    shift
    bash -c '
        IFS=, read -r -a names <<<"$1"
        shift
        for n in "${names[@]}"; do . "$ROOT/scripts/lib/$n.sh"; done
        "$@"
    ' _ "$libs" "$@"
}

needs_yaml() {
    [[ -n ${CI:-} && $(uname -s) == Linux ]] || python3 -c 'import yaml' 2>/dev/null || skip "PyYAML is not installed"
}
