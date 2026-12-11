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
#   foreign_owner DIR             hand DIR and DIR/.git (not their contents) to
#                                 root, mode 0777, as a container runner's
#                                 checkout belongs to another user than the
#                                 job; trust DIR in the global and system git
#                                 configuration as the project's own CI does;
#                                 then die unless git with no global and no
#                                 system configuration refuses DIR, so a test
#                                 helper that strips git's configuration fails
#                                 here as it fails there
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

foreign_owner() {
    local dir
    dir=$(cd "$1" && pwd -P)
    sudo chown root:root "$dir" "$dir/.git" || die "could not hand the downstream checkout to another user"
    sudo chmod 0777 "$dir" "$dir/.git" || die "could not keep the downstream checkout writable"
    git config --global --add safe.directory "$dir"
    sudo git config --system --add safe.directory "$dir" || die "could not trust the downstream checkout system-wide"
    if GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        die "git reads the downstream checkout without trust: the foreign-owner condition is not in place"
    fi
    git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || die "git refuses the trusted downstream checkout"
}

core_sha_of() {
    local python=$1 empty err
    empty=$(mktemp -d)
    err="$(private_dir core-sha)/stderr.log"
    CORE_SHA_FOUND=$(cd "$empty" && "$python" -I -c 'import json; from spectrafit_core import _core; print(json.loads(_core.capabilities())["core_sha"])' 2>"$err") ||
        die "the installed spectrafit-core could not report its core_sha (details kept off the public log)"
    is_sha40 "$CORE_SHA_FOUND" || die "the installed spectrafit-core reported a malformed core_sha"
}
