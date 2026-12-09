#!/usr/bin/env bash
set -euo pipefail
# Git helpers for private repositories, sourced by scripts under scripts/.
# Needs log.sh sourced first.
#
# The credential goes into an http.extraHeader for the one command that needs
# it, never into a URL, .git/config or the log; callers pass the base64
# basic-auth value from basic_auth() and mask it themselves. Network commands
# write their stderr to $RUNNER_TEMP/private/git/git.log, because git names the
# private host and URL in its messages; failures die with fixed text.
#
#   head_of URL AUTH BRANCH   set HEAD_SHA to the commit SHA of
#                             refs/heads/BRANCH; dies unless it is a full SHA
#   fetch_at_sha DIR URL AUTH SHA
#                             init DIR, fetch SHA (shallow, falling back to a
#                             full fetch when the server refuses a SHA fetch)
#                             and check it out detached; dies unless HEAD is SHA
#   fetch_commit DIR AUTH SHA add the commit SHA to the clone in DIR (made by
#                             fetch_at_sha) without checking it out: a
#                             depth-1 fetch, falling back to a full fetch;
#                             dies unless SHA is then a commit in DIR. Enough
#                             for `git show SHA:FILE`, not for merge-base
#   fetch_ref DIR URL AUTH REF
#                             init DIR, shallow-fetch REF (branch, tag or SHA)
#                             and check out FETCH_HEAD detached; sets
#                             FETCHED_SHA to HEAD
#   commit_time DIR           print the committer time of HEAD (Unix seconds)
#
# URL is the https URL of the repository without ".git". Results go into
# global variables rather than standard output, so that die() is never run
# inside $(...), where its ::error:: line would be captured. Works with bash 3.2.

_git_auth() {
    local cred=$1
    shift
    git -c http.extraHeader="Authorization: Basic $cred" "$@"
}

_git_log() {
    printf '%s/git.log\n' "$(private_dir git)"
}

head_of() {
    local url=$1 cred=$2 branch=$3 sha log
    log=$(_git_log)
    sha=$(_git_auth "$cred" ls-remote "$url.git" "refs/heads/$branch" 2>>"$log" |
        awk -v want="refs/heads/$branch" '$2 == want { print $1 }') || sha=
    [[ $sha =~ ^[0-9a-f]{40}$ ]] || die "could not read the head of $branch (details kept off the public log)"
    # shellcheck disable=SC2034 # result for the sourcing script
    HEAD_SHA=$sha
}

fetch_at_sha() {
    local dir=$1 url=$2 cred=$3 sha=$4 log
    log=$(_git_log)
    git init -q "$dir"
    git -C "$dir" remote add origin "$url.git"
    _git_auth "$cred" -C "$dir" fetch -q --depth 1 origin "$sha" 2>>"$log" ||
        _git_auth "$cred" -C "$dir" fetch -q origin 2>>"$log" ||
        die "could not fetch the commit (details kept off the public log)"
    git -C "$dir" checkout -q --detach "$sha" 2>>"$log" || die "could not check out the commit"
    [[ $(git -C "$dir" rev-parse HEAD) == "$sha" ]] || die "checkout is not $sha"
}

fetch_commit() {
    local dir=$1 cred=$2 sha=$3 log
    log=$(_git_log)
    _git_auth "$cred" -C "$dir" fetch -q --depth 1 origin "$sha" 2>>"$log" ||
        _git_auth "$cred" -C "$dir" fetch -q origin 2>>"$log" ||
        die "could not fetch the base commit (details kept off the public log)"
    git -C "$dir" cat-file -e "$sha^{commit}" 2>>"$log" || die "the base commit is not in the fetched history"
}

fetch_ref() {
    local dir=$1 url=$2 cred=$3 ref=$4 log
    log=$(_git_log)
    git init -q "$dir"
    git -C "$dir" remote add origin "$url.git"
    _git_auth "$cred" -C "$dir" fetch -q --depth 1 origin "$ref" 2>>"$log" ||
        die "could not fetch the requested ref (details kept off the public log)"
    git -C "$dir" checkout -q --detach FETCH_HEAD
    # shellcheck disable=SC2034 # result for the sourcing script
    FETCHED_SHA=$(git -C "$dir" rev-parse HEAD)
}

commit_time() {
    git -C "$1" show -s --format=%ct HEAD
}
