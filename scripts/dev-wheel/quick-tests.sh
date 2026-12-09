#!/usr/bin/env bash
set -euo pipefail
# Steps of the `quick-tests` job of dev-wheel.yml: the downstream project's
# fast pytest set at insider_ref against the wheel this run uploaded.
#
# Usage: quick-tests.sh check|fetch|install|run|seal|cleanup   (in this order,
# from the workspace root; seal and cleanup run always)
#
#   check    VERSION is well formed, insider_ref (read from the event file)
#            is main or a full SHA, the secrets are set; writes ~/.netrc for
#            the registry, from which uv reads the --index-url credentials
#   fetch    shallow-fetch the downstream project at insider_ref into
#            ./downstream; its commit SHA is masked, never printed
#   install  uv sync --locked without spectrafit-core (log kept private), then
#            spectrafit-core==VERSION from the registry; the installed binary's
#            core_sha must be SHA
#   run      pytest -m 'not fuzz and not replay and not serial and not
#            nightly' -n auto. Output and JUnit go to a private directory; the
#            log shows only the four counts and the pytest exit code, never a
#            test id, message or traceback (they may quote private source)
#   seal     seal the JUnit to keys/results.age.pub as
#            $RUNNER_TEMP/public/junit-quick-<PLATFORM>.age (the only place
#            the failing test ids go); the plaintext is deleted
#   cleanup  remove ~/.netrc
#
# Environment: PLATFORM, SHA, VERSION, CORE_PYPI_URL, CORE_READ_USER,
# CORE_READ_TOKEN, INSIDER_USER, INSIDER_REPO_URL, INSIDER_TOKEN;
# GITHUB_EVENT_PATH for insider_ref (default main). Exit codes: 0 success, 1 a failed check, a failing or erroring test,
# or a pytest exit code other than 0 (::error:: line with counts only).

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"
# shellcheck source=scripts/lib/check.sh
. "$here/../lib/check.sh"
# shellcheck source=scripts/lib/git.sh
. "$here/../lib/git.sh"
# shellcheck source=scripts/lib/downstream.sh
. "$here/../lib/downstream.sh"
# shellcheck source=scripts/lib/seal.sh
. "$here/../lib/seal.sh"
py="$here/../py"

_insider_ref() {
    INSIDER_REF=$(event_input insider_ref)
    INSIDER_REF=${INSIDER_REF:-main}
    is_main_or_sha "$INSIDER_REF" || die "insider_ref must be main or a full 40-character commit SHA"
}

step_check() {
    is_dev_version "$VERSION" || die "the build job published no valid version"
    _insider_ref
    require_env CORE_PYPI_URL CORE_READ_TOKEN INSIDER_REPO_URL INSIDER_TOKEN
    registry_netrc
}

step_fetch() {
    local auth
    _insider_ref
    auth=$(basic_auth "$INSIDER_USER" "$INSIDER_TOKEN")
    mask "$auth"
    fetch_ref downstream "$INSIDER_REPO_URL" "$auth" "$INSIDER_REF"
    mask "$FETCHED_SHA"
    say "downstream fetched"
}

step_install() {
    local got
    install_downstream downstream "$VERSION" "$(private_dir quick-tests)/install.log"
    core_sha_of "$PWD/downstream/.venv/bin/python"
    got=$CORE_SHA_FOUND
    [[ $got == "$SHA" ]] || die "installed core_sha $got differs from $SHA"
    say "core_sha: $got"
}

step_run() {
    local dir rc=0 counts crc=0 failures errors
    dir=$(private_dir quick-tests)
    (cd downstream && export SF_EXTERNAL_CORE_BUILD=1 && run_quiet "$dir/pytest.log" \
        uv run -q --no-sync pytest -n auto -q --tb=no -rN -p no:cacheprovider --no-cov \
        -m 'not fuzz and not replay and not serial and not nightly' \
        --junitxml="$dir/junit.xml") || rc=$?
    counts=$(python3 -I "$py/junit_counts.py" "$dir/junit.xml") || crc=$?
    [[ $crc == 0 ]] || die "pytest exited $rc without a JUnit report (collection or startup error)"
    failures=$(sed -n 's/^failures=//p' <<<"$counts")
    errors=$(sed -n 's/^errors=//p' <<<"$counts")
    say "$(tr '\n' ' ' <<<"$counts")pytest_exit=$rc"
    if [[ $rc != 0 || $failures != 0 || $errors != 0 ]]; then
        die "$failures failures, $errors errors (pytest exit $rc); test ids are not published"
    fi
}

step_seal() {
    local file
    [[ $PLATFORM =~ ^(macos|linux)$ ]] || die "unknown platform $PLATFORM"
    file="$(private_dir quick-tests)/junit.xml"
    [[ -f $file ]] || die "no JUnit report to seal"
    mkdir -p "$RUNNER_TEMP/public"
    seal "$file" "$RUNNER_TEMP/public/junit-quick-$PLATFORM.age"
    say "JUnit sealed"
}

step_cleanup() {
    rm -f "$HOME/.netrc"
}

case ${1:-} in
    check | fetch | install | run | seal | cleanup) "step_$1" ;;
    *) die "usage: quick-tests.sh check|fetch|install|run|seal|cleanup" ;;
esac
