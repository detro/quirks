#!/usr/bin/env bash

set -euo pipefail

# Usage: catwalk-models.sh <provider.json>
# Reads downloaded Catwalk provider JSON and prints its validated model array.
# Exit codes: 0 success, 1 invalid arguments, file, JSON, shape, or missing jq.

die() { printf 'catwalk-models.sh: %s\n' "$*" >&2; exit 1; }

[[ "$#" -eq 1 ]] || die "usage: catwalk-models.sh <provider.json>"
input="$1"
[[ -f "$input" ]] || die "file not found: $input"
command -v jq >/dev/null 2>&1 || die "jq is required but not found on PATH"

jq_bin="$(command -v jq)"
if ! "$jq_bin" --version >/dev/null 2>&1; then
  for candidate in "${HOME:-}/.asdf/installs/jq/"*/bin/jq; do
    [[ -x "$candidate" ]] && jq_bin="$candidate"
  done
fi
"$jq_bin" --version >/dev/null 2>&1 || die "jq is present but not executable in this environment"

"$jq_bin" '
  if type == "array" then .
  elif type == "object" and (.models | type) == "array" then .models
  else error("expected a model array or provider object with models array")
  end
  | if all(.[]; type == "object" and (.id | type == "string" and length > 0))
    then .
    else error("every model must contain a non-empty string id")
    end
' < "$input" 2>/dev/null || die "invalid Catwalk provider JSON: $input"
