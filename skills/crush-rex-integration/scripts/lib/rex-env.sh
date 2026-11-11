#!/usr/bin/env bash
#
# rex-env.sh - Shared helpers for the crush-rex-integration scripts.
#
# Source it, do not run it:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/rex-env.sh"
#
# It only defines functions and does nothing when sourced, so it is safe to
# source from hooks. Every helper is quiet unless noted.
#
# Why this exists: each feature needs the same three answers (am I inside Rex,
# which tab and session am I in, is jq available). Keeping them in one place
# means a fix to, say, how the tab is found reaches every feature at once.
#
# Functions:
#   rex_in_rex          Succeeds when running in a Rex pane, `rex` is on PATH, and
#                       integrations are not switched off (see below).
#   rex_integration_disabled
#                       Succeeds when CRUSH_REX_INTEGRATION_DISABLED is set to
#                       anything but 0. A Crush started by this skill as a
#                       sub-agent gets it, so its hooks and scripts do nothing.
#                       Why: the sub-agent loads the user's crushrc, so the
#                       SessionStart hook would run inside it and rename the
#                       parent's tab, and it could start sub-agents of its own.
#   rex_require_jq      Exits 2 with a message when jq is missing.
#   rex_session_args    Prints "-s SESSION" words for `rex`, or nothing.
#   rex_own_window_id   Prints the window (tab) ID that holds $REX_BLOCK.
#   rex_tab_label       Prints the current label of that tab.
#
# Not for sourcing into a shell that must keep `set -e` semantics off: the
# scripts using this library all run with `set -euo pipefail`.

rex_integration_disabled() {
  [[ -n "${CRUSH_REX_INTEGRATION_DISABLED:-}" && "${CRUSH_REX_INTEGRATION_DISABLED}" != "0" ]]
}

rex_in_rex() {
  rex_integration_disabled && return 1
  [[ -n "${REX_BLOCK:-}" ]] && command -v rex >/dev/null 2>&1
}

rex_require_jq() {
  if ! command -v jq >/dev/null 2>&1; then
    echo "${REX_LIB_CALLER:-crush-rex-integration}: jq is required; install it" >&2
    exit 2
  fi
}

# Prints the words, one per line, so callers can read them into an array:
#   mapfile -t args < <(rex_session_args)
rex_session_args() {
  if [[ -n "${REX_SESSION:-}" ]]; then
    printf '%s\n' -s "$REX_SESSION"
  fi
}

# The tab that holds Crush's own pane. Not the tab the user is looking at: they
# may be viewing another one, and the work belongs to where Crush lives.
rex_own_window_id() {
  rex block inspect "$REX_BLOCK" --json | jq -r '.block.window_id // empty'
}

rex_tab_label() {
  local window="${1:-$(rex_own_window_id)}"
  [[ -n "${REX_SESSION:-}" && -n "$window" ]] || return 0
  rex session inspect "$REX_SESSION" --json |
    jq -r --arg window "$window" '.windows[] | select(.window_id == $window) | .label // empty'
}
