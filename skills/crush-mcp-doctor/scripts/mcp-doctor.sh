#!/usr/bin/env bash
#
# mcp-doctor.sh - inspect and repair Crush's ephemeral MCP state.
#
# This script performs LOCAL operations only: it never talks to the network.
# Any data that must be fetched (docs, catalogs) is the agent's job.
#
# Subcommands:
#   audit  [data-dir]                 List MCP servers holding OAuth tokens,
#                                     with humanised expiry and status.
#   redact [data-dir]                 Print the ephemeral store to stdout with
#                                     every secret value replaced by REDACTED.
#   purge  <server-name> [data-dir]   Delete one server's stored OAuth token,
#                                     after backing the store up.
#   purge-all --yes-i-mean-it [data-dir]
#                                     Delete EVERY stored OAuth token, after
#                                     backing the store up. Destructive: only
#                                     run when the user explicitly asked to be
#                                     logged out of all MCP servers. The long
#                                     flag is mandatory so this can never be
#                                     reached by an agent improvising a fix.
#   probe  -- <command> [args...]     Send a JSON-RPC `initialize` to a stdio
#                                     MCP server and report whether it answers.
#
# Data directory resolution (when [data-dir] is omitted):
#   $CRUSH_DATA_DIR, else $XDG_DATA_HOME/crush, else ~/.local/share/crush
#   Prefer passing the path resolved from `crush_info`; the fallback is a
#   convenience, not a guarantee.
#
# Exit codes:
#   0  success
#   1  usage error
#   2  missing dependency
#   3  data store missing or not valid JSON
#   4  requested server not found in the store
#   5  probe failed (server did not answer with a JSON-RPC result)
#   6  destructive operation refused (confirmation flag missing)

set -euo pipefail

readonly PROG="${0##*/}"

die() {
  local code="$1"; shift
  printf '%s: %s\n' "$PROG" "$*" >&2
  exit "$code"
}

usage() {
  sed -n '3,37p' "$0" | sed 's/^# \{0,1\}//'
}

need() {
  command -v "$1" >/dev/null 2>&1 || die 2 "required tool not found: $1"
}

# Resolve the ephemeral store path, preferring an explicit argument because the
# agent should have learned the real path from `crush_info`.
resolve_store() {
  local dir="${1:-}"
  if [[ -z "$dir" ]]; then
    if [[ -n "${CRUSH_DATA_DIR:-}" ]]; then
      dir="$CRUSH_DATA_DIR"
    elif [[ -n "${XDG_DATA_HOME:-}" ]]; then
      dir="$XDG_DATA_HOME/crush"
    else
      dir="$HOME/.local/share/crush"
    fi
  fi
  local store="$dir/crush.json"
  [[ -f "$store" ]] || die 3 "ephemeral store not found: $store"
  jq -e . "$store" >/dev/null 2>&1 || die 3 "ephemeral store is not valid JSON: $store"
  printf '%s\n' "$store"
}

# `date` flags differ between BSD/macOS and GNU; probe once instead of guessing
# from `uname`, which is wrong when GNU coreutils are installed on macOS.
epoch_to_human() {
  local epoch="$1"
  [[ "$epoch" =~ ^[0-9]+$ ]] || { printf 'unknown\n'; return 0; }
  date -r "$epoch" 2>/dev/null || date -d "@$epoch" 2>/dev/null || printf 'unknown\n'
}

cmd_audit() {
  need jq
  local store now
  store="$(resolve_store "${1:-}")"
  now="$(date +%s)"

  printf 'store: %s\n\n' "$store"
  printf '%-24s %-12s %-32s %s\n' "SERVER" "STATUS" "ACCESS_TOKEN_EXPIRES" "EXPIRES_AT"
  # Only names and timestamps are emitted: transcripts get logged and shared, so
  # token material must never reach stdout.
  jq -r '(.mcp // {}) | to_entries[] | "\(.key)\t\(.value.oauth_token.expires_at // "none")"' "$store" |
    while IFS=$'\t' read -r name expires; do
      local status human
      if [[ "$expires" == "none" || ! "$expires" =~ ^[0-9]+$ ]]; then
        status="no-token"
        human="-"
      elif (( expires <= now )); then
        # Expired access tokens are normal: Crush refreshes them silently. Only
        # a rejected *refresh* token is an actual failure.
        status="expired"
        human="$(epoch_to_human "$expires")"
      else
        status="valid"
        human="$(epoch_to_human "$expires")"
      fi
      printf '%-24s %-12s %-32s %s\n' "$name" "$status" "$human" "$expires"
    done

  printf '\nnote: "expired" alone is self-healing via refresh; only purge when '
  printf 'the refresh token itself is rejected.\n'
}

cmd_redact() {
  need jq
  local store
  store="$(resolve_store "${1:-}")"
  # jq rather than sed: BSD/macOS sed lacks `\|` alternation in basic regex, so
  # a sed one-liner silently redacts nothing there. Matching on key names also
  # survives reformatting and unknown future secret fields.
  jq 'walk(
        if type == "object" then
          with_entries(
            if (.key | test("token|secret|password|client_id"; "i"))
               and (.key | test("_url$|_at$"; "i") | not)
               and (.value | type == "string")
            then .value = "REDACTED"
            else .
            end
          )
        else . end
      )' "$store"
}

# Back up the store and hand back the backup path. The same file holds tokens
# for every server, so any mutation must be reversible before it starts.
backup_store() {
  local store="$1" backup
  backup="$store.bak.$(date +%Y%m%d%H%M%S)"
  cp -p "$store" "$backup"
  printf '%s\n' "$backup"
}

# Apply a jq program to the store in place. Writing to a sibling temp file then
# `mv` is mandatory: `jq f > f` truncates the input before jq reads it, and `mv`
# within the same directory is atomic. `chmod 600` is re-applied because shell
# redirection creates the temp file under the current umask, which may be
# world-readable, and the store holds bearer credentials.
rewrite_store() {
  local store="$1"; shift
  local tmp
  tmp="$(mktemp "${store}.XXXXXX")"
  jq "$@" "$store" > "$tmp"
  mv "$tmp" "$store"
  chmod 600 "$store"
}

cmd_purge() {
  need jq
  local name="${1:-}"
  [[ -n "$name" ]] || die 1 "purge requires a server name"
  local store backup
  store="$(resolve_store "${2:-}")"

  jq -e --arg n "$name" 'has("mcp") and (.mcp | has($n))' "$store" >/dev/null 2>&1 \
    || die 4 "server not present in store: $name"

  backup="$(backup_store "$store")"
  rewrite_store "$store" --arg n "$name" 'del(.mcp[$n])'

  printf 'purged %s\nbackup: %s\nrestart Crush for the OAuth flow to re-run.\n' \
    "$name" "$backup"
}

# Deliberately gated behind an unmistakable flag. Logging the user out of every
# MCP server costs them one interactive browser login per server, so this must
# only ever run because the user asked for it in those terms, never as a
# troubleshooting guess.
cmd_purge_all() {
  need jq
  local confirm="" dir=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes-i-mean-it) confirm=1 ;;
      *) dir="$1" ;;
    esac
    shift
  done

  [[ -n "$confirm" ]] || die 6 \
    'purge-all requires --yes-i-mean-it; it logs you out of EVERY MCP server'

  local store backup count
  store="$(resolve_store "$dir")"
  count="$(jq '(.mcp // {}) | length' "$store")"
  (( count > 0 )) || die 4 'no MCP tokens stored; nothing to purge'

  backup="$(backup_store "$store")"
  # Empty the map rather than deleting the `mcp` key: an absent key and an empty
  # object are both "never authenticated" to Crush, but keeping the key makes
  # the file shape stable for anything else reading it.
  rewrite_store "$store" '.mcp = {}'

  printf 'purged all %s MCP token(s)\nbackup: %s\n' "$count" "$backup"
  printf 'restart Crush; each OAuth server will prompt for login again.\n'
}

cmd_probe() {
  [[ "${1:-}" == "--" ]] && shift
  [[ $# -ge 1 ]] || die 1 "probe requires a command"

  local req out
  req='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"mcp-doctor","version":"1"}}}'

  # No `timeout`: it is GNU coreutils and frequently absent on macOS. Closing
  # stdin via the pipe makes a well-behaved stdio server exit on its own.
  set +e
  out="$(printf '%s\n' "$req" | "$@" 2>&1)"
  local rc=$?
  set -e

  if printf '%s' "$out" | grep -q '"serverInfo"'; then
    printf 'OK: %s answered initialize\n' "$1"
    printf '%s\n' "$out" | head -c 2000
    return 0
  fi

  printf 'FAIL: %s did not answer initialize (exit %d)\n' "$1" "$rc" >&2
  printf -- '--- output ---\n%s\n' "$out" >&2
  printf -- '--- hints ---\n' >&2
  printf 'binary on PATH: %s\n' "$(command -v "$1" 2>/dev/null || printf 'NOT FOUND')" >&2
  printf 'a shim that resolves but exits non-zero means no version is selected\n' >&2
  printf '(check `asdf current` / `mise current`); silence often means the CLI\n' >&2
  printf 'requires an interactive login first.\n' >&2
  return 5
}

main() {
  local sub="${1:-}"
  [[ $# -gt 0 ]] && shift || true
  case "$sub" in
    audit)     cmd_audit "$@" ;;
    redact)    cmd_redact "$@" ;;
    purge)     cmd_purge "$@" ;;
    purge-all) cmd_purge_all "$@" ;;
    probe)     cmd_probe "$@" ;;
    -h|--help|help|"") usage ;;
    *) die 1 "unknown subcommand: $sub" ;;
  esac
}

main "$@"
