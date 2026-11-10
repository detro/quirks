#!/usr/bin/env bash

set -euo pipefail

# Usage: litellm-fetch.sh [--url-var NAME] [--key-var NAME] [--raw]
#
# Fetches the model list of a LiteLLM proxy and prints a sorted unique JSON
# model array on stdout (same shape as litellm-models.sh).
#
# Options:
#   --url-var NAME  Environment variable holding the proxy base URL.
#                   Default: LITELLM_URL
#   --key-var NAME  Environment variable holding the API key.
#                   Default: LITELLM_API_KEY
#   --raw           Print the response body as received instead of normalizing.
#
# Endpoint: <base URL>/v1/models, or <base URL>/models when the base URL already
# ends in /v1. A trailing slash on the base URL is ignored.
#
# This script is the one deliberate exception to the "no network in helper
# scripts" convention: the request needs a secret, and doing it here keeps the
# key out of the agent's context, command lines, and output. The key is never
# printed, never placed in argv, and the response body is never echoed on error.
#
# Exit codes: 0 success, 1 missing variable, bad argument, missing tool, network
# failure, non-2xx HTTP status, or invalid response.

die() { printf 'litellm-fetch.sh: %s\n' "$*" >&2; exit 1; }

url_var="LITELLM_URL"
key_var="LITELLM_API_KEY"
raw=0

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --url-var)
      [[ "$#" -ge 2 ]] || die "--url-var requires a variable name"
      url_var="$2"; shift 2 ;;
    --key-var)
      [[ "$#" -ge 2 ]] || die "--key-var requires a variable name"
      key_var="$2"; shift 2 ;;
    --raw)
      raw=1; shift ;;
    -h|--help)
      sed -n '5,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)
      die "unknown argument: $1" ;;
  esac
done

valid_name='^[A-Za-z_][A-Za-z0-9_]*$'
[[ "$url_var" =~ $valid_name ]] || die "invalid variable name: $url_var"
[[ "$key_var" =~ $valid_name ]] || die "invalid variable name: $key_var"

command -v curl >/dev/null 2>&1 || die "curl is required but not found on PATH"

base_url="${!url_var:-}"
api_key="${!key_var:-}"
[[ -n "$base_url" ]] || die "environment variable $url_var is not set or empty"
[[ -n "$api_key" ]] || die "environment variable $key_var is not set or empty"

case "$api_key" in
  *[\"\\]*|*$'\n'*|*$'\r'*) die "$key_var contains characters that cannot be sent safely" ;;
esac

base_url="${base_url%/}"
case "$base_url" in
  http://*|https://*) ;;
  *) die "$url_var must start with http:// or https://" ;;
esac

if [[ "$base_url" == */v1 ]]; then
  endpoint="$base_url/models"
else
  endpoint="$base_url/v1/models"
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
body="$tmpdir/response.json"

# The header travels over stdin via --config so the key never appears in argv.
status="$(
  printf 'header = "Authorization: Bearer %s"\n' "$api_key" \
    | curl --silent --show-error \
        --connect-timeout 10 --max-time 30 \
        --config - \
        --header "Accept: application/json" \
        --output "$body" \
        --write-out '%{http_code}' \
        "$endpoint"
)" || die "request to $endpoint failed"

[[ "$status" =~ ^2[0-9][0-9]$ ]] || die "HTTP $status from $endpoint (check $url_var and $key_var)"

if [[ "$raw" -eq 1 ]]; then
  cat "$body"
else
  "$script_dir/litellm-models.sh" "$body"
fi
