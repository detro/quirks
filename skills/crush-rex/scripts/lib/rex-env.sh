#!/usr/bin/env bash
#
# rex-env.sh - Shared Rex detection and target helpers for crush-rex scripts.
#
# Source this file (do not execute it directly):
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/rex-env.sh"
#
# Defining functions only keeps sourcing side-effect-free for hooks and helpers.
#
# Functions:
#   rex_disabled          Returns 0 when CRUSH_REX_DISABLED (or legacy
#                         CRUSH_REX_INTEGRATION_DISABLED) is set to non-"0".
#                         Child agents started by crush-rex set this variable so
#                         they never rename the parent's tab or spawn panes.
#   rex_in_rex            Returns 0 when integrations are enabled, REX_BLOCK is
#                         set, and the `rex` CLI is on PATH.
#   rex_require_jq        Exits 2 when `jq` is missing.
#   rex_require_sqlite3   Exits 2 when `sqlite3` is missing.
#   rex_tmp_dir           Prints ${TMPDIR:-/tmp} without a trailing slash.
#   rex_pane_key          Prints a filesystem-safe token derived from $REX_BLOCK.
#   rex_whoami_json       Prints verified `rex whoami --json` when it confirms
#                         $REX_BLOCK exists on the connected Rex server.
#   rex_own_session_id    Prints the live session_id that holds $REX_BLOCK.
#   rex_own_window_id     Prints the live window_id (tab) that holds $REX_BLOCK.
#   rex_tab_label         Prints the current label of $REX_BLOCK's tab.

rex_disabled() {
  if [[ -n "${CRUSH_REX_DISABLED:-}" && "${CRUSH_REX_DISABLED}" != "0" ]]; then
    return 0
  fi
  if [[ -n "${CRUSH_REX_INTEGRATION_DISABLED:-}" && "${CRUSH_REX_INTEGRATION_DISABLED}" != "0" ]]; then
    return 0
  fi
  return 1
}

rex_in_rex() {
  rex_disabled && return 1
  [[ -n "${REX_BLOCK:-}" ]] && command -v rex >/dev/null 2>&1
}

rex_require_jq() {
  if ! command -v jq >/dev/null 2>&1; then
    echo "${REX_LIB_CALLER:-crush-rex}: jq is required; install it" >&2
    exit 2
  fi
}

rex_require_sqlite3() {
  if ! command -v sqlite3 >/dev/null 2>&1; then
    echo "${REX_LIB_CALLER:-crush-rex}: sqlite3 is required; install it" >&2
    exit 2
  fi
}

rex_tmp_dir() {
  local d="${TMPDIR:-/tmp}"
  printf '%s\n' "${d%/}"
}

rex_pane_key() {
  local raw="${REX_BLOCK##*:}"
  printf '%s\n' "$raw" | tr -cd 'A-Za-z0-9_.-'
}

# `rex whoami --json` reports only IDs that currently exist on the server.
# Checking `.block_id == $REX_BLOCK` avoids acting on a fallback active window
# when $REX_BLOCK is stale.
rex_whoami_json() {
  local out block
  out=$(rex whoami --json 2>/dev/null) || return 1
  block=$(printf '%s' "$out" | jq -r '.block_id // empty' 2>/dev/null) || return 1
  [[ "$block" == "${REX_BLOCK:-}" ]] || return 1
  printf '%s\n' "$out"
}

rex_own_session_id() {
  local info sid
  if info=$(rex_whoami_json); then
    sid=$(printf '%s' "$info" | jq -r '.session_id // empty')
    if [[ -n "$sid" ]]; then
      printf '%s\n' "$sid"
      return 0
    fi
  fi
  if [[ -n "${REX_SESSION:-}" ]]; then
    printf '%s\n' "$REX_SESSION"
  fi
}

rex_own_window_id() {
  local info wid
  if info=$(rex_whoami_json); then
    wid=$(printf '%s' "$info" | jq -r '.window_id // empty')
    if [[ -n "$wid" ]]; then
      printf '%s\n' "$wid"
      return 0
    fi
  fi
  rex block inspect "$REX_BLOCK" --json 2>/dev/null | jq -r '.block.window_id // empty'
}

rex_tab_label() {
  local window="${1:-}" session="${2:-}"
  [[ -n "$window" ]] || window=$(rex_own_window_id)
  [[ -n "$session" ]] || session=$(rex_own_session_id)
  [[ -n "$window" && -n "$session" ]] || return 0
  rex window inspect -s "$session" "$window" --json 2>/dev/null |
    jq -r '.label // empty'
}
