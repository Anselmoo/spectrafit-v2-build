#!/usr/bin/env bash
set -euo pipefail
# Check that the registry write token reaches only the upload step (owner
# decision 2026-12-09, split tokens).
#
# Usage: check-tokens.sh [WORKFLOWS_DIR [SCRIPTS_DIR]]
#   (defaults .github/workflows and scripts, from the repository root)
#
# Rules:
#   1. `secrets.CORE_TOKEN` occurs exactly once in WORKFLOWS_DIR/*.yml, inside
#      the `env:` of the step named "Upload to the private registry"; every
#      other job and step uses CORE_READ_TOKEN.
#   2. In the shell scripts under SCRIPTS_DIR (scripts/tests and this file
#      excluded), CORE_TOKEN occurs on non-comment lines only inside the
#      function step_upload.
#
# Prints one line per violation with file and line number.
# Exit codes: 0 clean, 1 a violation, 2 usage error.

workflow_uses() {
    awk '
        /^[[:space:]]*- name:/ {
            step = $0
            sub(/^[[:space:]]*- name:[[:space:]]*/, "", step)
            in_env = 0
        }
        /^[[:space:]]+env:[[:space:]]*$/ { in_env = (step != "") }
        /^  [A-Za-z_-]+:[[:space:]]*$/ { step = ""; in_env = 0 }
        /secrets\.CORE_TOKEN([^A-Za-z0-9_]|$)/ {
            n++
            if (step != "Upload to the private registry" || !in_env)
                printf "%s:%d: secrets.CORE_TOKEN outside the upload step env\n", FILENAME, FNR
        }
        END { if (n != 1) printf "secrets.CORE_TOKEN occurs %d times in the workflows, want 1\n", n + 0 }
    ' "$@"
}

script_uses() {
    awk '
        FNR == 1 { fn = "" }
        /^[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{/ { fn = $1; sub(/\(\).*/, "", fn) }
        /^}/ { fn = "" }
        /^[[:space:]]*#/ { next }
        /(^|[^A-Za-z0-9_])CORE_TOKEN([^A-Za-z0-9_]|$)/ {
            if (fn != "step_upload")
                printf "%s:%d: CORE_TOKEN used outside step_upload\n", FILENAME, FNR
        }
    ' "$@"
}

main() {
    local workflows=${1:-.github/workflows} scripts=${2:-scripts} found files=()
    [[ -d $workflows && -d $scripts ]] || { printf 'usage: check-tokens.sh [WORKFLOWS_DIR [SCRIPTS_DIR]]\n' >&2; exit 2; }
    while IFS= read -r f; do
        files+=("$f")
    done < <(find "$scripts" -type f -name '*.sh' ! -path '*/tests/*' ! -name check-tokens.sh | sort)
    found=$(workflow_uses "$workflows"/*.yml; script_uses "${files[@]}")
    if [[ -n $found ]]; then
        printf '%s\n' "$found"
        exit 1
    fi
    printf 'tokens: the registry write token reaches only the upload step\n'
}

main "$@"
