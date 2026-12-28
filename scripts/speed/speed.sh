#!/usr/bin/env bash
set -euo pipefail
# Steps of speed.yml: the speed of core's development wheel next to core 0.1.3,
# lmfit and SciPy, measured in turns on the same runners and compared under
# neutral letters. With `cases: hard` the runners make difficult fits themselves
# (scripts/py/speed_hard.py) and the comparison also counts who solves them
# (scripts/py/speed_hard_eval.py).
#
# Usage: speed.sh plan|install|measure|evaluate|cleanup
#
#   plan      (plan job) read the inputs, check keys/results.age.pub, draw the
#             letters, seal them to the owner's key as public/names.age and hand
#             them to the other jobs as public/names-carry.age; outputs `matrix`
#   install   (measure job) the cases and adapters from the public core 0.1.3
#             commit, and two environments: old (0.1.3, lmfit, SciPy from PyPI)
#             and new (the same libraries, core_version from the registry)
#   measure   scripts/py/speed_measure.py with the letters; hands its output to
#             the evaluate job as public/measured-<system>-<runner>.age
#   evaluate  (evaluate job) scripts/py/speed_eval.py over all runners. Seals
#             public/result.age (letters only) and public/measured.age (all
#             single times) to the owner's key and prints the sha256 of the
#             result, so that a later opening of names.age cannot change it
#   cleanup   remove ~/.netrc
#
# The public log carries versions, counts and the sha256 only: no time, no ratio
# and no letter. Files between the jobs are encrypted with an identity derived
# from CORE_READ_TOKEN and the run id (scripts/py/carry_identity.py).
#
# Environment: CORE_PYPI_URL, CORE_READ_TOKEN, CORE_READ_USER, GITHUB_RUN_ID;
# SYSTEM and RUNNER in the measure job; GITHUB_EVENT_PATH for the inputs
# core_version, cases, platforms and runners. Exit codes: 0 success, 1 a failed check
# (::error:: line). Works with bash 3.2.

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"
# shellcheck source=scripts/lib/check.sh
. "$here/../lib/check.sh"
# shellcheck source=scripts/lib/downstream.sh
. "$here/../lib/downstream.sh"
# shellcheck source=scripts/lib/shards.sh
. "$here/../lib/shards.sh"
# shellcheck source=scripts/lib/seal.sh
. "$here/../lib/seal.sh"
py="$here/../py"

readonly CASES_REPO=https://github.com/Anselmoo/SpectraFit-Core
readonly CASES_SHA=952c5c954eed2e0e36224ddf2f9859086d36fad7 # v0.1.3
readonly SESSIONS=4 BLOCKS=5
readonly MIN_RUNNERS=5 MAX_RUNNERS=20
readonly HARD_PER_FAMILY=3

read_speed_inputs() {
    CORE_VERSION=$(event_input core_version)
    is_dev_version "$CORE_VERSION" || die "core_version must look like 0.1.4.dev20261125183533"
    RUNNERS=$(event_input runners)
    RUNNERS=${RUNNERS:-8}
    if ! is_uint "$RUNNERS" || ((${#RUNNERS} > 2 || RUNNERS < MIN_RUNNERS || RUNNERS > MAX_RUNNERS)); then
        die "runners must be an integer from $MIN_RUNNERS to $MAX_RUNNERS"
    fi
    CASES=$(event_input cases)
    case ${CASES:=standard} in
        standard | hard) ;;
        *) die "cases must be standard or hard" ;;
    esac
    PLATFORMS=$(event_input platforms)
    case ${PLATFORMS:=linux} in
        linux | macos) SYSTEMS=("$PLATFORMS") ;;
        both) SYSTEMS=(linux macos) ;;
        *) die "platforms must be linux, macos or both" ;;
    esac
}

# carry seal|open IN OUT: encrypt or decrypt a file between the jobs of this run.
carry() {
    local mode=$1 in=$2 out=$3 id rc=0
    require_env CORE_READ_TOKEN GITHUB_RUN_ID
    id="$(private_dir carry)/identity"
    (umask 077 && CARRY_SECRET=$CORE_READ_TOKEN python3 -I "$py/carry_identity.py" "speed:1:$GITHUB_RUN_ID" >"$id") ||
        die "could not derive the identity of this run"
    case $mode in
        seal) age -e -i "$id" -o "$out" "$in" 2>/dev/null || rc=1 ;;
        open) age -d -i "$id" -o "$out" "$in" 2>/dev/null || rc=1 ;;
    esac
    rm -f "$id"
    [[ $rc == 0 ]] || { rm -f "$out"; die "the hand-over between the jobs failed"; }
}

step_plan() {
    local names system k matrix='[' sep=''
    read_speed_inputs
    recipient_check
    names="$(private_dir speed)/names.json"
    python3 -I "$py/speed_names.py" draw "$names" "$CASES"
    carry seal "$names" "$(public_dir)/names-carry.age"
    seal "$names" "$(public_dir)/names.age"
    for system in "${SYSTEMS[@]}"; do
        for ((k = 1; k <= RUNNERS; k++)); do
            matrix="$matrix$sep{\"system\":\"$system\",\"runner\":$k}"
            sep=,
        done
    done
    set_output matrix "$matrix]"
    say "core $CORE_VERSION; $CASES cases; ${SYSTEMS[*]}, $RUNNERS runners each; names drawn and sealed"
}

step_install() {
    local dir log env
    read_speed_inputs
    dir=$(private_dir speed)
    log="$dir/install.log"
    git init -q "$dir/core"
    git -C "$dir/core" fetch -q --depth 1 "$CASES_REPO" "$CASES_SHA" 2>>"$log" || die "could not fetch the cases"
    git -C "$dir/core" checkout -q --detach "$CASES_SHA" 2>>"$log"
    # Only this package: the source of spectrafit_core would hide the wheels.
    mkdir "$dir/cases"
    mv "$dir/core/python/oracles" "$dir/cases/oracles"
    for env in old new; do
        uv venv -q --python 3.13 "$dir/env/$env"
        run_quiet "$log" uv pip install -q --python "$dir/env/$env/bin/python" --only-binary :all: \
            --require-hashes -r "$here/requirements.txt" || die "installing the libraries failed"
    done
    run_quiet "$log" uv pip install -q --python "$dir/env/old/bin/python" --only-binary :all: --no-deps \
        --require-hashes -r "$here/core-0.1.3.txt" || die "installing core 0.1.3 failed"
    registry_netrc
    run_quiet "$log" uv pip install -q --python "$dir/env/new/bin/python" --no-deps --no-cache \
        --index-url "${CORE_PYPI_URL%/}/simple" --only-binary :all: "spectrafit-core==$CORE_VERSION" ||
        die "installing core $CORE_VERSION from the registry failed (log kept off the public log)"
    core_sha_of "$dir/env/new/bin/python"
    say "installed: core 0.1.3 and core $CORE_VERSION ($CORE_SHA_FOUND)"
}

check_runner() {
    [[ ${SYSTEM:-} =~ ^(linux|macos)$ ]] || die "the system is not set"
    is_uint "${RUNNER:-}" || die "the runner number is not set"
}

step_measure() {
    local dir measure=("$py/speed_measure.py") sessions=$SESSIONS
    read_speed_inputs
    check_runner
    if [[ $CASES == hard ]]; then
        measure=("$py/speed_hard.py" measure)
        sessions=$HARD_PER_FAMILY
    fi
    dir=$(private_dir speed)
    carry open "$RUNNER_TEMP/names/names-carry.age" "$dir/names.json"
    python3 -I "$py/speed_names.py" plan "$dir/names.json" "$dir/env" "$dir/cases" \
        "$sessions" "$BLOCKS" "$GITHUB_RUN_ID-$SYSTEM-$RUNNER" "$dir/plan.json"
    run_quiet "$dir/measure.log" python3 -I "${measure[@]}" "$dir/plan.json" "$dir/measured.json" ||
        die "the measurement failed (log kept off the public log)"
    carry seal "$dir/measured.json" "$(public_dir)/measured-$SYSTEM-$RUNNER.age"
    say "$SYSTEM $RUNNER: $CASES cases measured"
}

step_evaluate() {
    local dir in system k files=() rule=speed_eval.py
    read_speed_inputs
    [[ $CASES == standard ]] || rule=speed_hard_eval.py
    dir=$(private_dir speed)
    mkdir "$dir/measured"
    for system in "${SYSTEMS[@]}"; do
        for ((k = 1; k <= RUNNERS; k++)); do
            in="$RUNNER_TEMP/measured/measured-$system-$k.age"
            if [[ ! -f $in ]]; then
                warn "$system $k: no measurement"
                continue
            fi
            carry open "$in" "$dir/measured/$system-$k.json"
            files+=("$dir/measured/$system-$k.json")
        done
    done
    ((${#files[@]})) || die "no measurement arrived"
    mkdir "$dir/result"
    run_quiet "$dir/evaluate.log" python3 -I "$py/$rule" "$dir/result/result.json" \
        "$dir/result/result.txt" "${files[@]}" ||
        die "the evaluation failed: too few runners, or they measured different programs"
    say "result: sha256 $(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$dir/result/result.json")"
    tar -czf "$dir/result.tar.gz" -C "$dir/result" .
    tar -czf "$dir/measured.tar.gz" -C "$dir/measured" .
    seal "$dir/result.tar.gz" "$(public_dir)/result.age"
    seal "$dir/measured.tar.gz" "$(public_dir)/measured.age"
    rm -rf "$dir/result" "$dir/measured"
    say "${#files[@]} runners evaluated; result and single times sealed"
}

step_cleanup() {
    rm -f "$HOME/.netrc"
}

case ${1:-} in
    plan | install | measure | evaluate | cleanup) "step_$1" ;;
    *) die "usage: speed.sh plan|install|measure|evaluate|cleanup" ;;
esac
