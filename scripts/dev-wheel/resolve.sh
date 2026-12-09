#!/usr/bin/env bash
set -euo pipefail
# Steps of the `resolve` job of dev-wheel.yml: which commit, which version and
# which platforms still lack a wheel in the registry.
#
# Usage: resolve.sh inputs|sha|version|platforms   (one call per step, in order)
#
#   inputs     check the event and the workflow_dispatch inputs, require the
#              core secrets, export the masked basic-auth value AUTH
#   sha        SHA = SHA_INPUT, or on schedule the head of core's develop;
#              exported and set as step output `sha`
#   version    fetch core at SHA into ./core; VERSION = VERSION_INPUT (its
#              suffix must be the UTC commit time) or <base>.dev<time>, with
#              <base> from BASE_INPUT or derived by scripts/py/version.py;
#              exported, set as output `version`, written to the job summary
#   platforms  read the registry's simple index and set output `platforms` to
#              the JSON list of wanted platforms without a cp313 wheel of
#              VERSION; on workflow_dispatch a wheel already present is an error
#
# Environment: EVENT (schedule or workflow_dispatch), SHA_INPUT, VERSION_INPUT,
# BASE_INPUT, PLATFORMS_INPUT, CORE_REPO_URL, CORE_READ_TOKEN, CORE_PYPI_URL,
# CORE_READ_USER; AUTH, SHA, VERSION from the earlier steps. Only the read
# token is used; the registry write token is not available to this job.
# Exit codes: 0 success, 1 a refused input or a failed check (::error:: line).

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/log.sh
. "$here/../lib/log.sh"
# shellcheck source=scripts/lib/check.sh
. "$here/../lib/check.sh"
# shellcheck source=scripts/lib/git.sh
. "$here/../lib/git.sh"
# shellcheck source=scripts/lib/registry.sh
. "$here/../lib/registry.sh"
py="$here/../py"

check_inputs() {
    [[ $EVENT == schedule || $EVENT == workflow_dispatch ]] || die "unexpected event $EVENT"
    if [[ $EVENT == workflow_dispatch ]]; then
        is_sha40 "$SHA_INPUT" || die "sha must be 40 lowercase hex characters"
        [[ -z $VERSION_INPUT ]] || is_dev_version "$VERSION_INPUT" ||
            die "version must be empty or look like 0.1.4.dev20261125183533"
        [[ -z $BASE_INPUT ]] || is_base "$BASE_INPUT" || die "base must be empty or look like 0.1.4"
    fi
    require_env CORE_REPO_URL CORE_READ_TOKEN CORE_READ_USER CORE_PYPI_URL
    local cred
    cred=$(basic_auth "$CORE_READ_USER" "$CORE_READ_TOKEN")
    mask "$cred"
    set_env AUTH "$cred"
}

resolve_sha() {
    local sha
    if [[ $EVENT == schedule ]]; then
        head_of "$CORE_REPO_URL" "$AUTH" develop
        sha=$HEAD_SHA
    else
        sha=$SHA_INPUT
    fi
    set_env SHA "$sha"
    set_output sha "$sha"
    say "commit: $sha"
}

resolve_version() {
    local want base resolved
    fetch_at_sha core "$CORE_REPO_URL" "$AUTH" "$SHA"
    want=$(python3 -I "$py/version.py" stamp "$(commit_time core)")
    if [[ -n $VERSION_INPUT ]]; then
        [[ $VERSION_INPUT == *."$want" ]] || die "version suffix must be $want (UTC commit time of $SHA)"
        resolved=$VERSION_INPUT
        [[ -z $BASE_INPUT ]] || warn "base is ignored because version is given"
    else
        base=$(python3 -I "$py/version.py" base core/pyproject.toml "$BASE_INPUT") ||
            die "cannot derive the base version from pyproject.toml"
        resolved=$base.$want
    fi
    is_dev_version "$resolved" || die "resolved version $resolved is malformed"
    set_env VERSION "$resolved"
    set_output version "$resolved"
    say "version: $resolved"
    summary "commit: $SHA"
    summary ""
    summary "version: $resolved"
}

select_platforms() {
    local wanted page status curl_log
    if [[ $EVENT == schedule ]]; then
        wanted=(macos linux)
    else
        case ${PLATFORMS_INPUT:-both} in
            both) wanted=(macos linux) ;;
            macos | linux) wanted=("$PLATFORMS_INPUT") ;;
            *) die "unknown platforms $PLATFORMS_INPUT" ;;
        esac
    fi
    page=$(mktemp)
    curl_log="$(private_dir resolve)/curl.log"
    status=$(curl --silent -u "$CORE_READ_USER:$CORE_READ_TOKEN" -o "$page" -w '%{http_code}' \
        "${CORE_PYPI_URL%/}/simple/spectrafit-core/" 2>"$curl_log") || status=${status:-000}
    case $status in
        200) ;;
        301 | 302 | 303 | 307 | 308 | 404)
            say "registry has no spectrafit-core files yet (HTTP $status)"
            : >"$page"
            ;;
        *) die "registry index returned HTTP $status" ;;
    esac
    select_missing "$page" "$VERSION" "${wanted[@]}" || die "unknown platform"
    if [[ $EVENT != schedule && ${#PRESENT[@]} -gt 0 ]]; then
        die "a cp313 wheel of $VERSION is already in the registry for: ${PRESENT[*]} (choose platforms accordingly)"
    fi
    set_output platforms "$(json_list ${MISSING[@]+"${MISSING[@]}"})"
    if [[ ${#MISSING[@]} -eq 0 ]]; then
        say "registry: all wheels of $VERSION are present, nothing to build"
        summary "registry: all wheels present, nothing to build"
    else
        say "registry: to build for $VERSION: ${MISSING[*]}"
    fi
}

case ${1:-} in
    inputs) check_inputs ;;
    sha) resolve_sha ;;
    version) resolve_version ;;
    platforms) select_platforms ;;
    *) die "usage: resolve.sh inputs|sha|version|platforms" ;;
esac
