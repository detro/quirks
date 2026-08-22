#!/usr/bin/env bash

set -euo pipefail

# Usage: litellm-models.sh [response.json ...]
# Reads one or more saved LiteLLM /models responses, or stdin when no files are
# provided, and prints a sorted unique JSON model array.
# Exit codes: 0 success, 1 missing file, invalid JSON/shape, or missing jq.

die() { printf 'litellm-models.sh: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required but not found on PATH"
jq_bin="$(command -v jq)"
if ! "$jq_bin" --version >/dev/null 2>&1; then
  for candidate in "${HOME:-}/.asdf/installs/jq/"*/bin/jq; do
    [[ -x "$candidate" ]] && jq_bin="$candidate"
  done
fi
"$jq_bin" --version >/dev/null 2>&1 || die "jq is present but not executable in this environment"

normalize='def models:
  if type == "array" then .
  elif type == "object" and (.data | type) == "array" then .data
  elif type == "object" and (.models | type) == "array" then .models
  else error("expected array or object with data/models array")
  end;
models
| map(if type == "object" then . elif type == "string" then {id: .} else null end)
| if all(.[]; type == "object" and (.id | type == "string" and length > 0))
  then .
  else error("every model must contain a non-empty string id")
  end'

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

if [[ "$#" -eq 0 ]]; then
  "$jq_bin" "$normalize" 2>/dev/null > "$tmpdir/0.json" \
    || die "invalid LiteLLM models response from stdin"
else
  index=0
  for input in "$@"; do
    [[ -f "$input" ]] || die "file not found: $input"
    "$jq_bin" "$normalize" < "$input" 2>/dev/null > "$tmpdir/$index.json" \
      || die "invalid LiteLLM models response: $input"
    index=$((index + 1))
  done
fi

combined='[]'
for input in "$tmpdir"/*.json; do
  models="$(< "$input")"
  combined="$("$jq_bin" -n --argjson current "$combined" --argjson models "$models" '
    ($current + $models)
    | sort_by(.id)
    | group_by(.id)
    | map(last)
  ')"
done

"$jq_bin" -n --argjson models "$combined" '$models'
