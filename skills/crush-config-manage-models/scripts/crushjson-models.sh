#!/usr/bin/env bash

set -euo pipefail

# Usage: crushjson-models.sh [--strict] [--provider NAME] <crush.json> [crush.json ...]
# Reads model definitions declared under .providers[<id>].models[] in one or more
# crush.json files and prints a sorted JSON array of records shaped as
# {provider, id, ...model fields}. Later files win on duplicate provider/id, so
# pass files from lowest to highest precedence.
# --strict fails when a model omits a field of the current Crush model layout
# (id, name, context_window, default_max_tokens, pricing.input, pricing.output,
# capabilities.vision, reasoning.thinking) or still uses legacy flat fields
# (cost_per_1m_*, can_reason, reasoning_levels, supports_attachments, ...).
# --provider filters by exact, case-sensitive provider key.
# Exit codes: 0 success, 1 invalid arguments, file, JSON, shape, or missing jq.

die() { printf 'crushjson-models.sh: %s\n' "$*" >&2; exit 1; }

strict=false
provider=""
files=()

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --strict) strict=true; shift ;;
    --provider)
      [[ "$#" -ge 2 ]] || die "--provider requires a value"
      provider="$2"; shift 2 ;;
    --provider=*) provider="${1#--provider=}"; shift ;;
    -h|--help)
      printf 'usage: crushjson-models.sh [--strict] [--provider NAME] <crush.json> [crush.json ...]\n'
      exit 0 ;;
    --) shift; files+=("$@"); break ;;
    -*) die "unknown option: $1" ;;
    *) files+=("$1"); shift ;;
  esac
done

[[ "${#files[@]}" -ge 1 ]] || die "usage: crushjson-models.sh [--strict] [--provider NAME] <crush.json> [crush.json ...]"
command -v jq >/dev/null 2>&1 || die "jq is required but not found on PATH"

jq_bin="$(command -v jq)"
if ! "$jq_bin" --version >/dev/null 2>&1; then
  for candidate in "${HOME:-}/.asdf/installs/jq/"*/bin/jq; do
    [[ -x "$candidate" ]] && jq_bin="$candidate"
  done
fi
"$jq_bin" --version >/dev/null 2>&1 || die "jq is present but not executable in this environment"

normalize='
def legacy: [
  "cost_per_1m_in", "cost_per_1m_out", "cost_per_1m_in_cached",
  "cost_per_1m_out_cached", "can_reason", "reasoning_levels",
  "default_reasoning_effort", "supports_attachments"
];
def missing_fields:
  . as $model
  | [
      (["id", "name", "context_window", "default_max_tokens"][]
        | select($model[.] == null)),
      (if ($model.pricing | type) != "object" then "pricing"
       else (["input", "output"][] | select($model.pricing[.] == null) | "pricing." + .) end),
      (if ($model.capabilities | type) != "object" or $model.capabilities.vision == null
       then "capabilities.vision" else empty end),
      (if ($model.reasoning | type) != "object" or ($model.reasoning.thinking | type) != "string"
       then "reasoning.thinking" else empty end)
    ];
def legacy_fields:
  . as $model | [legacy[] | select(. as $field | $model | has($field))];
if type != "object" then error("expected a crush.json object") else . end
| (.providers // {})
| if type != "object" then error("providers must be an object") else . end
| to_entries
| map(
    .key as $provider
    | ((.value // {}).models // [])
    | if type != "array" then error("providers[\"" + $provider + "\"].models must be an array") else . end
    | map(
        if type != "object" then error("providers[\"" + $provider + "\"].models entries must be objects") else . end
        | if (.id | type) == "string" and (.id | length) > 0 then . else error("every model must contain a non-empty string id") end
        | . as $model
        | ($model | missing_fields) as $missing
        | ($model | legacy_fields) as $old
        | if $strict and (($missing | length) > 0 or ($old | length) > 0)
          then error("model \"" + $provider + "/" + $model.id + "\""
            + (if ($missing | length) > 0 then " is missing required fields: " + ($missing | join(", ")) else "" end)
            + (if ($old | length) > 0 then (if ($missing | length) > 0 then "; " else " " end) + "uses legacy fields: " + ($old | join(", ")) else "" end))
          else . end
        | {provider: $provider} + $model
      )
  )
| add // []
| if $provider_filter == "" then . else map(select(.provider == $provider_filter)) end
'

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

index=0
for input in "${files[@]}"; do
  [[ -f "$input" ]] || die "file not found: $input"
  "$jq_bin" --argjson strict "$strict" --arg provider_filter "$provider" "$normalize" \
    < "$input" > "$tmpdir/$index.json" \
    || die "invalid crush.json model data: $input"
  index=$((index + 1))
done

combined='[]'
for input in "$tmpdir"/*.json; do
  models="$(< "$input")"
  combined="$("$jq_bin" -n --argjson current "$combined" --argjson models "$models" '
    ($current + $models)
    | sort_by(.provider, .id)
    | group_by(.provider + "/" + .id)
    | map(last)
  ')"
done

"$jq_bin" -n --argjson models "$combined" '$models'
