#!/usr/bin/env bash

set -euo pipefail

# Usage: configured-models.sh <crushrc> [provider]
# Statically reads model add declarations and prints JSON records containing
# provider and id. Optional provider filter is exact and case-sensitive.
# Exit codes: 0 success, 1 invalid arguments, missing file, or missing jq.

die() { printf 'configured-models.sh: %s\n' "$*" >&2; exit 1; }

[[ "$#" -ge 1 && "$#" -le 2 ]] || die "usage: configured-models.sh <crushrc> [provider]"
config="$1"
target="${2:-}"
[[ -f "$config" ]] || die "file not found: $config"
command -v jq >/dev/null 2>&1 || die "jq is required but not found on PATH"

jq_bin="$(command -v jq)"
if ! "$jq_bin" --version >/dev/null 2>&1; then
  for candidate in "${HOME:-}/.asdf/installs/jq/"*/bin/jq; do
    [[ -x "$candidate" ]] && jq_bin="$candidate"
  done
fi
"$jq_bin" --version >/dev/null 2>&1 || die "jq is present but not executable in this environment"

tmpfile="$(mktemp)"
trap 'rm -f "$tmpfile"' EXIT

awk -v target="$target" '
  function emit(command, token, provider, model, separator) {
    sub(/^[[:space:]]+/, "", command)
    if (command !~ /^model[[:space:]]+add[[:space:]]+/) return
    sub(/^model[[:space:]]+add[[:space:]]+/, "", command)
    token = command
    sub(/[[:space:]].*$/, "", token)
    if ((token ~ /^\047.*\047$/) || (token ~ /^".*"$/)) token = substr(token, 2, length(token) - 2)
    separator = index(token, "/")
    if (separator < 2 || separator == length(token)) return
    provider = substr(token, 1, separator - 1)
    model = substr(token, separator + 1)
    if (target == "" || provider == target) print provider "\t" model
  }
  {
    line = $0
    if (line ~ /\\[[:space:]]*$/) {
      sub(/\\[[:space:]]*$/, "", line)
      pending = pending line " "
      next
    }
    emit(pending line)
    pending = ""
  }
  END { if (pending != "") emit(pending) }
' "$config" | LC_ALL=C sort -u > "$tmpfile"

"$jq_bin" -R -s '
  split("\n")
  | map(select(length > 0) | split("\t") | {provider: .[0], id: .[1]})
' < "$tmpfile"
