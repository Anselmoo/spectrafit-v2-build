#!/usr/bin/env bash
set -euo pipefail
# Install the private downstream project for a test job, sourced by the
# quick-tests and shard scripts. Needs log.sh and check.sh sourced first.
#
#   registry_netrc                write ~/.netrc (mode 600) with the registry
#                                 host of CORE_PYPI_URL and the read-only
#                                 CORE_READ_USER/CORE_READ_TOKEN; uv
#                                 reads --index-url credentials from it
#   install_downstream DIR CORE_VERSION LOG
#                                 uv sync --locked in DIR with output to LOG.
#                                 With CORE_VERSION empty the lock's own
#                                 spectrafit-core is installed. Otherwise the
#                                 sync leaves spectrafit-core out and
#                                 spectrafit-core==CORE_VERSION is installed
#                                 from the registry, and SF_EXTERNAL_CORE_BUILD=1
#                                 is exported to later steps (the project then
#                                 skips its checks against its own lock pin)
#   install_node_modules DIR LOG  npm ci --ignore-scripts in DIR with output to
#                                 LOG (no package runs code at install time),
#                                 for the project's node-backed checks; dies
#                                 when DIR has no package-lock.json or npm
#                                 fails
#   core_sha_of PYTHON            set CORE_SHA_FOUND to core_sha of the
#                                 spectrafit-core binary PYTHON imports
#                                 (run from an empty directory, stderr to a
#                                 private file: a failed import would quote
#                                 the package); dies with fixed text
#
# Environment: CORE_PYPI_URL, CORE_READ_USER, CORE_READ_TOKEN; the job sets
# UV_INDEX_SPECTRAFIT_CORE_DEV_USERNAME/PASSWORD for the project's own index.
# Nothing printed names a downstream path or test. Works with bash 3.2.

registry_netrc() {
    local host
    require_env CORE_PYPI_URL CORE_READ_USER CORE_READ_TOKEN
    host=$(python3 -I -c 'import sys,urllib.parse; print(urllib.parse.urlsplit(sys.argv[1]).hostname)' "$CORE_PYPI_URL")
    (umask 077 && printf 'machine %s\nlogin %s\npassword %s\n' "$host" "$CORE_READ_USER" "$CORE_READ_TOKEN" >"$HOME/.netrc")
}

install_downstream() {
    local dir=$1 core=$2 log=$3
    if [[ -z $core ]]; then
        (cd "$dir" && run_quiet "$log" uv sync -q --locked --python 3.13) ||
            die "uv sync of the downstream project failed (log kept off the public log)"
        return 0
    fi
    is_dev_version "$core" || die "core version must look like 0.1.4.dev20261125183533"
    (cd "$dir" && run_quiet "$log" uv sync -q --locked --python 3.13 --no-install-package spectrafit-core) ||
        die "uv sync of the downstream project failed (log kept off the public log)"
    (cd "$dir" && run_quiet "$log.core" uv pip install -q --python .venv/bin/python --no-deps --no-cache \
        --index-url "${CORE_PYPI_URL%/}/simple" --only-binary :all: "spectrafit-core==$core") ||
        die "installing spectrafit-core $core from the registry failed (log kept off the public log)"
    set_env SF_EXTERNAL_CORE_BUILD 1
}

install_node_modules() {
    local dir=$1 log=$2
    [[ -f $dir/package-lock.json ]] || die "the downstream project has no package-lock.json"
    (cd "$dir" && run_quiet "$log" npm ci --ignore-scripts --no-audit --no-fund) ||
        die "npm ci of the downstream project failed (log kept off the public log)"
}

core_sha_of() {
    local python=$1 empty err
    empty=$(mktemp -d)
    err="$(private_dir core-sha)/stderr.log"
    CORE_SHA_FOUND=$(cd "$empty" && "$python" -I -c 'import json; from spectrafit_core import _core; print(json.loads(_core.capabilities())["core_sha"])' 2>"$err") ||
        die "the installed spectrafit-core could not report its core_sha (details kept off the public log)"
    is_sha40 "$CORE_SHA_FOUND" || die "the installed spectrafit-core reported a malformed core_sha"
}
