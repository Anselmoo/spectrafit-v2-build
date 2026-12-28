#!/usr/bin/env bats
# Speed comparison of scripts/speed/speed.sh and scripts/py/speed_*.py: inputs,
# the turns of the measurement with a stub program (speed_python.py), the rule of
# the comparison on synthetic times, the letters and their controls, and the way
# from plan to the sealed result. All times are synthetic. The steps with age are
# skipped locally without it, failed in CI.

bats_require_minimum_version 1.5.0
load helpers

PY() {
    local script=$1
    shift
    python3 -I "$ROOT/scripts/py/$script.py" "$@"
}

event() {
    printf '{"inputs": {"core_version": "%s", "platforms": "%s", "runners": "%s", "cases": "%s"}}' "$1" "$2" "$3" "${4:-}" \
        >"$BATS_TEST_TMPDIR/e.json"
}

need_age() {
    command -v age >/dev/null && return 0
    [ -z "${CI:-}" ] || return 1
    skip "age is not on PATH"
}

job() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/rt" GITHUB_RUN_ID=77 CORE_READ_TOKEN=synthetic-token
    export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output" GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json"
    mkdir -p "$RUNNER_TEMP"
}

# measured FILE CPU NOISE LETTER=FACTOR...: a runner whose programs need FACTOR
# times 100 us (case c0) and 1 ms (case c1), all shifted by the runner's NOISE.
# The case "other" has another chi-square per program, "dropped" was too slow.
measured() {
    python3 -I - "$@" <<'P'
import json, sys
out, cpu, noise, *arms = sys.argv[1:]
factors = {a.split("=")[0]: float(a.split("=")[1]) for a in arms}
run = {"format": 1, "machine": {"cpu": cpu, "system": "Linux"}, "rows": [], "skipped": {}, "chi2": {}}
for n, (arm, factor) in enumerate(factors.items()):
    run["chi2"][arm] = {"c0": 1.0, "c1": 2.0 * (1 + 1e-9 * n), "other": 1.0 + n, "dropped": 1.0}
    run["skipped"][arm] = ["dropped"]
    for block in range(4):
        for case, base in (("c0", 1e5), ("c1", 1e6), ("other", 1e5)):
            ns = base * factor * float(noise) * (1 + 0.1 * block)
            run["rows"].append([0, block, case, n, arm, [ns * 9, ns, ns, ns], 1])
json.dump(run, open(out, "w"))
P
}

pair() {
    python3 -I -c '
import json, sys
table = json.load(open(sys.argv[1]))["systems"]["Linux"]
p = next(p for p in table["pairs"] if [p["a"], p["b"]] == sys.argv[2:4])
print(p["verdict"], "%.3f" % p["ratio"], p["cases"], sorted(p["classes"]))
' "$BATS_TEST_TMPDIR/r.json" "$@"
}

evaluate() {
    PY speed_eval "$BATS_TEST_TMPDIR/r.json" "$BATS_TEST_TMPDIR/r.txt" "$BATS_TEST_TMPDIR"/m*.json
}

@test "plan refuses other versions, platforms and runner numbers" {
    job
    for args in "0.2.0 linux 8" "0.2.0.dev20261228091712 windows 8" "0.2.0.dev20261228091712 linux 4" \
        "0.2.0.dev20261228091712 linux 21" "0.2.0.dev20261228091712 linux x" \
        "0.2.0.dev20261228091712 linux 8 easy"; do
        read -r version platforms runners cases <<<"$args"
        event "$version" "$platforms" "$runners" "$cases"
        run "$ROOT/scripts/speed/speed.sh" plan
        [ "$status" -eq 1 ]
        [[ $output == *::error::* ]] || false
    done
}

@test "the programs take turns: every case has all of them next to each other" {
    cat >"$BATS_TEST_TMPDIR/plan.json" <<P
{"arms": {"A": {"python": "$ROOT/scripts/tests/speed_python.py", "kind": "core"},
          "B": {"python": "$ROOT/scripts/tests/speed_python.py", "kind": "double"},
          "reference": {"python": "$ROOT/scripts/tests/speed_python.py", "kind": "reference"}},
 "cases_dir": "-", "sessions": 2, "blocks": 2, "sequential": 1, "seed": "s"}
P
    PY speed_measure "$BATS_TEST_TMPDIR/plan.json" "$BATS_TEST_TMPDIR/m.json"
    run python3 -I - "$BATS_TEST_TMPDIR/m.json" <<'P'
import json, sys
run = json.load(open(sys.argv[1]))
turns = [r for r in run["rows"] if r[0] >= 0]
assert len(turns) == 2 * 2 * 3 * 3, len(turns)  # none for "slow"
groups = {}
for n, (session, block, case, _, arm, ns, _) in enumerate(turns):
    groups.setdefault((session, block, case), []).append((n, arm))
for key, members in groups.items():
    places = [n for n, _ in members]
    assert places == list(range(places[0], places[0] + len(places))), key
    assert len(members) == 3
assert run["skipped"] == {"A": ["slow"], "B": ["slow"], "reference": []}
assert sum(r[0] == -1 for r in run["rows"]) == 9
P
    [ "$status" -eq 0 ]
    FAKE_EMPTY=1 run PY speed_measure "$BATS_TEST_TMPDIR/plan.json" "$BATS_TEST_TMPDIR/n.json"
    [ "$status" -eq 1 ]
    [ ! -e "$BATS_TEST_TMPDIR/n.json" ]
}

@test "the rule: noise of the runners cancels, a real difference shows" {
    local i
    for i in 1 2 3 4 5; do
        measured "$BATS_TEST_TMPDIR/m$i.json" "cpu$((i % 2))" "$i" A=1 "B=1.00$i" C=1.2 "D=1.0$((i * 2 - 1))"
    done
    evaluate
    [ "$(pair A B)" = "no difference shown 1.003 2 ['above 2 ms', 'below 0.5 ms']" ]
    [ "$(pair A C)" = "b slower 1.200 2 ['above 2 ms', 'below 0.5 ms']" ]
    # 5 % on average, but the runners do not agree.
    [[ $(pair A D) == "no difference shown 1.05"* ]] || false
    [[ $(pair C D) == "a slower"* ]] || false
    grep -q 'cpu0 (2): ' "$BATS_TEST_TMPDIR/r.txt"
}

@test "too few runners or other programs are refused" {
    local i
    for i in 1 2 3 4; do measured "$BATS_TEST_TMPDIR/m$i.json" cpu 1 A=1 B=1; done
    run evaluate
    [ "$status" -eq 1 ]
    [[ $output == *"too few runners"* ]] || false
    measured "$BATS_TEST_TMPDIR/m5.json" cpu 1 A=1 C=1
    run evaluate
    [ "$status" -eq 1 ]
}

@test "reveal names the programs, and fails when a program differs from itself" {
    local i
    cat >"$BATS_TEST_TMPDIR/n.json" <<'P'
{"names": {"A": "core dev again", "B": "core 0.1.3", "C": "core dev", "D": "core 0.1.3 again"}}
P
    for i in 1 2 3 4 5; do measured "$BATS_TEST_TMPDIR/m$i.json" cpu "$i" A=2 B=1 C="2.00$i" D="1.00$i"; done
    evaluate
    run ! grep -q core "$BATS_TEST_TMPDIR/r.txt" "$BATS_TEST_TMPDIR/r.json"
    run PY speed_names reveal "$BATS_TEST_TMPDIR/r.json" "$BATS_TEST_TMPDIR/n.json"
    [ "$status" -eq 0 ]
    [[ $output == *"core 0.1.3 / core dev again: 0.500"*"core dev again slower"* ]] || false
    [[ $output == *"controls passed"* ]] || false
    for i in 1 2 3 4 5; do measured "$BATS_TEST_TMPDIR/m$i.json" cpu "$i" A=2 B=1 C=2 D=1.1; done
    evaluate
    run PY speed_names reveal "$BATS_TEST_TMPDIR/r.json" "$BATS_TEST_TMPDIR/n.json"
    [ "$status" -eq 1 ]
    [[ $output == *"CONTROL FAILED"*"core 0.1.3 (Linux)"* ]] || false
    # Too noisy to show that the program equals itself.
    for i in 1 2 3 4 5; do measured "$BATS_TEST_TMPDIR/m$i.json" cpu "$i" A=2 B=1 C=2 D="1.0$((i % 2 * 5))"; done
    evaluate
    run PY speed_names reveal "$BATS_TEST_TMPDIR/r.json" "$BATS_TEST_TMPDIR/n.json"
    [ "$status" -eq 1 ]
    [[ $output == *"0.1.3"*"no difference shown"*"CONTROL FAILED"* ]] || false
}

# whole CASES: plan, five runners and the evaluation with stand-in programs.
whole() {
    need_age
    job
    event 0.2.0.dev20261228091712 linux 5 "$1"
    age-keygen -o "$BATS_TEST_TMPDIR/id" 2>/dev/null
    age-keygen -y "$BATS_TEST_TMPDIR/id" >"$BATS_TEST_TMPDIR/pub"
    export SEAL_RECIPIENTS="$BATS_TEST_TMPDIR/pub"
    run "$ROOT/scripts/speed/speed.sh" plan
    [ "$status" -eq 0 ]
    [ "$(grep -o '"runner"' "$GITHUB_OUTPUT" | wc -l | tr -d ' ')" = 5 ]
    mkdir -p "$RUNNER_TEMP/names" "$RUNNER_TEMP/measured" "$RUNNER_TEMP/private/speed/env/old/bin" \
        "$RUNNER_TEMP/private/speed/env/new/bin"
    mv "$RUNNER_TEMP/public/names-carry.age" "$RUNNER_TEMP/names/"
    cp "$ROOT/scripts/tests/speed_python.py" "$RUNNER_TEMP/private/speed/env/old/bin/python"
    cp "$ROOT/scripts/tests/speed_python.py" "$RUNNER_TEMP/private/speed/env/new/bin/python"
    for k in 1 2 3 4 5; do
        SYSTEM=linux RUNNER=$k run "$ROOT/scripts/speed/speed.sh" measure
        [ "$status" -eq 0 ]
    done
    mv "$RUNNER_TEMP"/public/measured-*.age "$RUNNER_TEMP/measured/"
    run "$ROOT/scripts/speed/speed.sh" evaluate
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [[ ${lines[0]} =~ ^result:\ sha256\ [0-9a-f]{64}$ ]] || false
    [ "${lines[1]}" = "5 runners evaluated; result and single times sealed" ]
    age -d -i "$BATS_TEST_TMPDIR/id" "$RUNNER_TEMP/public/result.age" | tar -xz -C "$BATS_TEST_TMPDIR"
    age -d -i "$BATS_TEST_TMPDIR/id" -o "$BATS_TEST_TMPDIR/names.json" "$RUNNER_TEMP/public/names.age"
    [ "${lines[0]#result: sha256 }" = "$(shasum -a 256 "$BATS_TEST_TMPDIR/result.json" | cut -d' ' -f1)" ]
    run PY speed_names reveal "$BATS_TEST_TMPDIR/result.json" "$BATS_TEST_TMPDIR/names.json"
    [ "$status" -eq 0 ]
}

@test "from plan to the sealed result, without a letter or a time in the log" {
    whole standard
    # Another run cannot open the hand-over.
    GITHUB_RUN_ID=78 run "$ROOT/scripts/speed/speed.sh" evaluate
    [ "$status" -eq 1 ]
}

@test "hard cases from plan to the sealed result, with who solved them" {
    whole hard
    [[ $output == *"core dev, tolerance 1e-8: 135 / 0 / 0 / 0 / 15"* ]] || false
    [[ $output == *"lmfit: 0 / 0 / 135 / 0 / 15"* ]] || false
    [[ $output == *"against 135, p "*" solves more"* || $output == *"135 against 0, p "*" solves more"* ]] || false
    [[ $output == *"controls passed"* ]] || false
}

# hard FILE LETTER=PATTERN:NS...: a runner with one fit per character of PATTERN:
# s solved, n second best, w a wrong minimum, l stopped at the limit.
hard() {
    python3 -I - "$@" <<'P'
import json, sys
out, *arms = sys.argv[1:]
state = {"s": ("finished", 0.97), "n": ("finished", 0.98), "w": ("finished", 1.01), "l": ("limit", None)}
rows = []
for arm in arms:
    name, rest = arm.split("=")
    pattern, ns = rest.split(":")
    rows += [["f", i, name, *state[c], float(ns)] for i, c in enumerate(pattern)]
json.dump({"format": "hard 1", "machine": {"system": "Linux"}, "rows": rows}, open(out, "w"))
P
}

@test "the rule for hard cases: who solves more, and times only where both solved" {
    for i in 1 2 3 4 5; do hard "$BATS_TEST_TMPDIR/m$i.json" A=ssss:100 B=snwl:300 C=sssw:104; done
    PY speed_hard_eval "$BATS_TEST_TMPDIR/r.json" "$BATS_TEST_TMPDIR/r.txt" "$BATS_TEST_TMPDIR"/m*.json
    run cat "$BATS_TEST_TMPDIR/r.txt"
    [[ $output == *"A: 20 / 0 / 0 / 0 / 0"*"B: 5 / 5 / 5 / 5 / 0"* ]] || false
    [[ $output == *"B / A"*"0 against 15, p 6.1e-05, A solves more"*"on 5 common cases: 3.000 "*"B slower"*"f: 0 against 15, p 6.1e-05, A solves more"* ]] || false
    # Five cases are too few for a verdict, 4 % is within the margin.
    [[ $output == *"C / A"*"0 against 5, p 0.062, no difference shown"*"1.040 "*"no difference shown"* ]] || false
    rm "$BATS_TEST_TMPDIR/m5.json"
    run PY speed_hard_eval "$BATS_TEST_TMPDIR/r.json" "$BATS_TEST_TMPDIR/r.txt" "$BATS_TEST_TMPDIR"/m*.json
    [ "$status" -eq 1 ]
}
