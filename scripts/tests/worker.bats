#!/usr/bin/env bats
# run-shards logic: scripts/py/manifest.py and an end-to-end run of
# scripts/shards/worker.sh work, seal and summary with a stub worker
# (scripts/tests/fake-python). All files are synthetic.

load helpers

shard_dir() {
    local n=$1 count=$2 k=0
    mkdir -p "$BATS_TEST_TMPDIR/work/downstream/runs/a"
    python3 -I -c 'import json, sys
names = [f"shard-{k}.json" for k in range(int(sys.argv[1]))]
print(json.dumps({"shards": names, "note": "private-marker"}))' "$n" \
        >"$BATS_TEST_TMPDIR/work/downstream/runs/a/manifest.json"
    while ((k < count)); do
        printf '{"shard": %s, "payload": "private-marker"}' "$k" >"$BATS_TEST_TMPDIR/work/downstream/runs/a/shard-$k.json"
        k=$((k + 1))
    done
}

@test "manifest check passes a matching directory and prints nothing" {
    shard_dir 3 3
    run python3 -I "$ROOT/scripts/py/manifest.py" "$BATS_TEST_TMPDIR/work/downstream/runs/a" 3
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "manifest check refuses another count, missing shards and no manifest, without its other fields" {
    shard_dir 3 3
    run python3 -I "$ROOT/scripts/py/manifest.py" "$BATS_TEST_TMPDIR/work/downstream/runs/a" 4
    [ "$status" -eq 1 ]
    [ "$output" = "manifest.json names 3 shards, the input asks for 4" ]
    shard_dir 3 1
    rm -f "$BATS_TEST_TMPDIR"/work/downstream/runs/a/shard-[12].json
    run python3 -I "$ROOT/scripts/py/manifest.py" "$BATS_TEST_TMPDIR/work/downstream/runs/a" 3
    [ "$status" -eq 1 ]
    [[ $output == *"missing for: 1 2"* ]] || false
    [[ $output != *private-marker* ]] || false
    rm "$BATS_TEST_TMPDIR/work/downstream/runs/a/manifest.json"
    run python3 -I "$ROOT/scripts/py/manifest.py" "$BATS_TEST_TMPDIR/work/downstream/runs/a" 3
    [ "$status" -eq 1 ]
}

setup_run() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/event.json"
    export SHA=0123456789abcdef0123456789abcdef01234567
    mkdir -p "$RUNNER_TEMP"
    shard_dir 3 3
    mkdir -p "$BATS_TEST_TMPDIR/work/downstream/.venv/bin"
    ln -s "$ROOT/scripts/tests/fake-python" "$BATS_TEST_TMPDIR/work/downstream/.venv/bin/python"
    printf '{"inputs": {"insider_ref": "main", "shard_dir": "runs/a", "shards": "3", "core_version": ""}}' >"$GITHUB_EVENT_PATH"
}

work_and_seal() {
    (cd "$BATS_TEST_TMPDIR/work" && export SHARD=$1 &&
        "$ROOT/scripts/shards/worker.sh" work &&
        "$ROOT/scripts/shards/worker.sh" seal)
}

@test "end to end: every shard yields a sealed result and the summary passes" {
    command -v age >/dev/null || skip "age is not on PATH"
    setup_run
    for k in 0 1 2; do
        run work_and_seal "$k"
        [ "$status" -eq 0 ]
        [[ $output != *private-marker* ]] || false
    done
    [ "$(head -n 1 "$RUNNER_TEMP/public/result-shard-1.age")" = age-encryption.org/v1 ]
    [ ! -e "$RUNNER_TEMP/private/shard/work/results/result-1.json" ]
    run grep -l private-marker "$RUNNER_TEMP"/public/*
    [ "$status" -eq 1 ]
    run "$ROOT/scripts/shards/worker.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 0 ]
    [[ $output == *"total: 3/3 shards with a sealed result"* ]] || false
}

@test "end to end: a lost shard fails its job and the summary, quietly" {
    command -v age >/dev/null || skip "age is not on PATH"
    setup_run
    export FAKE_LOSE_SHARD=1
    for k in 0 1 2; do
        run work_and_seal "$k"
        [[ $output != *"private detail"* ]] || false
        if [ "$k" -eq 1 ]; then [ "$status" -eq 1 ]; else [ "$status" -eq 0 ]; fi
    done
    grep -qx worker_exit=2 "$RUNNER_TEMP/public/status-shard-1.txt"
    run "$ROOT/scripts/shards/worker.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [[ $output == *"shard 1: sealed result missing (shard lost)"* ]] || false
    [[ $output == *"1 of 3 shards lost"* ]] || false
}

@test "a committed worker file names the module, anything else in it is refused" {
    setup_run
    export FAKE_ARGS="$BATS_TEST_TMPDIR/args"
    # shellcheck disable=SC2016 # $1 and $2 expand in the inner bash, not here
    local work='cd "$1" && SHARD=0 "$2/scripts/shards/worker.sh" work'
    run bash -c "$work" _ "$BATS_TEST_TMPDIR/work" "$ROOT"
    [ "$status" -eq 0 ]
    echo mod_a.worker_b >"$BATS_TEST_TMPDIR/work/downstream/runs/a/worker"
    run bash -c "$work" _ "$BATS_TEST_TMPDIR/work" "$ROOT"
    [ "$status" -eq 0 ]
    [ "$(cat "$FAKE_ARGS")" = "$(printf '%s\n' '-I -m spectrafit.fitting._worker' '-m mod_a.worker_b')" ]
    echo 'mod_a.x; private-marker' >"$BATS_TEST_TMPDIR/work/downstream/runs/a/worker"
    run bash -c "$work" _ "$BATS_TEST_TMPDIR/work" "$ROOT"
    [ "$status" -eq 1 ]
    [[ $output == *"the worker file must hold one module name"* ]] || false
    [[ $output != *private-marker* ]] || false
    rm "$BATS_TEST_TMPDIR/work/downstream/runs/a/worker"
    ln -s missing "$BATS_TEST_TMPDIR/work/downstream/runs/a/worker"
    run bash -c "$work" _ "$BATS_TEST_TMPDIR/work" "$ROOT"
    [ "$status" -eq 1 ]
    [[ $output == *"the worker file must be a regular file"* ]] || false
}

@test "the worker cannot write to the public runner files, and its module name is not printed" {
    local f
    setup_run
    for f in GITHUB_OUTPUT GITHUB_ENV GITHUB_PATH GITHUB_STEP_SUMMARY; do
        export "$f=$BATS_TEST_TMPDIR/public-$f"
        : >"$BATS_TEST_TMPDIR/public-$f"
    done
    echo mod_a.worker_b >"$BATS_TEST_TMPDIR/work/downstream/runs/a/worker"
    # shellcheck disable=SC2016 # $1 and $2 expand in the inner bash, not here
    run bash -c 'cd "$1" && SHARD=0 "$2/scripts/shards/worker.sh" work' _ "$BATS_TEST_TMPDIR/work" "$ROOT"
    [ "$status" -eq 0 ]
    [[ $output != *worker_b* ]] || false
    run grep -l private-marker "$BATS_TEST_TMPDIR"/public-*
    [ "$status" -eq 1 ]
}

@test "manifest: a number, another order or a foreign name is refused without printing it" {
    local d="$BATS_TEST_TMPDIR/m" shards
    mkdir -p "$d"
    echo '{}' >"$d/shard-0.json"
    echo '{}' >"$d/shard-1.json"
    for shards in 2 '["shard-1.json", "shard-0.json"]' '["shard-0.json", "private-marker"]'; do
        printf '{"shards": %s}' "$shards" >"$d/manifest.json"
        run python3 -I "$ROOT/scripts/py/manifest.py" "$d" 2
        [ "$status" -eq 1 ]
        [[ $output == "manifest.json "* ]] || false
        [[ $output != *private-marker* && $output != *Traceback* ]] || false
    done
}

@test "shard_dir must be runs/<name>" {
    setup_run
    for bad in ../x runs/../x runs/A work/x runs/ runs/a/b; do
        printf '{"inputs": {"insider_ref": "main", "shard_dir": "%s", "shards": "3"}}' "$bad" >"$GITHUB_EVENT_PATH"
        # shellcheck disable=SC2016 # $1 and $2 expand in the inner bash, not here
        run bash -c 'cd "$1" && SHARD=0 "$2/scripts/shards/worker.sh" work' _ "$BATS_TEST_TMPDIR/work" "$ROOT"
        [ "$status" -eq 1 ]
        [[ $output == *"shard_dir must look like runs/"* ]] || false
    done
}
