#!/usr/bin/env bash
#
# crushrc.sh - Crush startup context and hook wiring for the crush-rex skill.
#
# Source this file from ~/.config/crush/crushrc (do not execute it directly):
#   source "$HOME/.agents/skills/crush-rex/scripts/crushrc.sh"
#
# Override CRUSH_REX_DIR before sourcing if the skill is installed elsewhere:
#   export CRUSH_REX_DIR="/custom/path/to/crush-rex"
#
# What this file sets up when Crush starts inside a Rex terminal pane:
#   1. Generates Rex startup context (`rex __internal session-start
#      --feature-session-naming=false`) combined with `assets/startup-rules.md`
#      into a per-pane temp file, and registers it with `option global-context-path`.
#   2. Registers `crush-rex-tab-name` on SessionStart so `tab-name.sh` sets the
#      project name when a session starts on the first prompt (or `/new`).
#   3. Registers `crush-rex-subagent-track` on PostToolUse (`^agent_dispatch$`)
#      so native Crush sub-agents can be opened on demand via `subagent-peek.sh`.
#   4. Registers `crush-rex-cleanup` on SessionEnd to remove per-pane temp state.
#   5. Sets an initial Rex tab label from the foreground process's directory
#      basename, because Crush evaluates `crushrc` from its config directory
#      (without `CRUSH_CWD`) and fires `SessionStart` lazily on the first prompt.
#
# Safe outside Rex: when REX_BLOCK is unset, `rex` is missing, or
# CRUSH_REX_DISABLED=1 is set, this file exits cleanly and registers nothing.
# Never uses unguarded `$(...)` command substitutions because failing subshells
# abort `crushrc` loading in Crush.

if [[ -z "${CRUSH_REX_DISABLED:-}" || "${CRUSH_REX_DISABLED}" == "0" ]] &&
  [[ -z "${CRUSH_REX_INTEGRATION_DISABLED:-}" || "${CRUSH_REX_INTEGRATION_DISABLED}" == "0" ]] &&
  [[ -n "${REX_BLOCK:-}" ]] &&
  command -v rex >/dev/null 2>&1; then

  _crush_rex_dir="${CRUSH_REX_DIR:-$HOME/.agents/skills/crush-rex}"
  if [[ -d "$_crush_rex_dir" ]]; then
    _crush_rex_tmp="${TMPDIR:-/tmp}"
    _crush_rex_tmp="${_crush_rex_tmp%/}"
    _crush_rex_key="${REX_BLOCK##*:}"
    _crush_rex_ctx="$_crush_rex_tmp/crush-rex-context-$_crush_rex_key.md"

    if rex --timeout 5s __internal session-start --feature-session-naming=false \
      </dev/null >"$_crush_rex_ctx" 2>/dev/null && [[ -s "$_crush_rex_ctx" ]]; then
      if [[ -f "$_crush_rex_dir/assets/startup-rules.md" ]]; then
        printf '\n' >>"$_crush_rex_ctx"
        sed "s|__CRUSH_REX_DIR__|$_crush_rex_dir|g" \
          "$_crush_rex_dir/assets/startup-rules.md" >>"$_crush_rex_ctx"
      fi
      option global-context-path "$_crush_rex_ctx"
    else
      rm -f "$_crush_rex_ctx"
    fi

    hook add SessionStart \
      --name crush-rex-tab-name \
      --command "\"$_crush_rex_dir/scripts/tab-name.sh\" --hook >/dev/null 2>&1 || true"

    hook add PostToolUse \
      --name crush-rex-subagent-track \
      --matcher "^agent_dispatch$" \
      --command "\"$_crush_rex_dir/scripts/subagent-peek.sh\" --hook-record 2>/dev/null || echo '{}'"

    hook add SessionEnd \
      --name crush-rex-cleanup \
      --command "\"$_crush_rex_dir/scripts/subagent-peek.sh\" --hook-cleanup >/dev/null 2>&1 || true; rm -f '$_crush_rex_ctx' '$_crush_rex_tmp/crush-rex-tab-$_crush_rex_key.json'"

    if [[ -s "$_crush_rex_ctx" ]] && command -v jq >/dev/null 2>&1; then
      (
        whoami=$(rex --timeout 2s whoami --json 2>/dev/null) || exit 0
        block=$(printf '%s' "$whoami" | jq -r '.block_id // empty' 2>/dev/null) || exit 0
        [[ "$block" == "$REX_BLOCK" ]] || exit 0
        session=$(printf '%s' "$whoami" | jq -r '.session_id // empty' 2>/dev/null) || exit 0
        window=$(printf '%s' "$whoami" | jq -r '.window_id // empty' 2>/dev/null) || exit 0
        [[ -n "$session" && -n "$window" ]] || exit 0

        proc=$(rex --timeout 2s block call -b "$REX_BLOCK" process 2>/dev/null) || exit 0
        cwd=$(printf '%s' "$proc" | jq -r '.foreground.cwd // .ancestors[0].cwd // empty' 2>/dev/null) || exit 0
        cwd="${cwd%/}"
        [[ -n "$cwd" ]] || exit 0
        dir_name="${cwd##*/}"
        [[ -n "$dir_name" ]] || exit 0

        current=$(rex --timeout 2s window inspect -s "$session" "$window" --json 2>/dev/null | jq -r '.label // empty' 2>/dev/null || true)
        cur_project="${current%% · *}"
        cur_norm=$(printf '%s' "$cur_project" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')
        dir_norm=$(printf '%s' "$dir_name" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')
        if [[ -z "$cur_norm" || "$cur_norm" != "$dir_norm" ]]; then
          rex --timeout 2s window rename -s "$session" -- "$window" "$dir_name" >/dev/null 2>&1 || true
        fi
      ) </dev/null >/dev/null 2>&1 || true
    fi

    unset _crush_rex_tmp _crush_rex_key _crush_rex_ctx
  fi
  unset _crush_rex_dir
fi
