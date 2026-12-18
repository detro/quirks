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
#   2. Runs `tab-name.sh` immediately at config load so the Rex tab shows the
#      project name as soon as Crush launches (before the first user prompt,
#      since Crush fires `SessionStart` lazily on the first prompt).
#   3. Registers `crush-rex-tab-name` on SessionStart for subsequent sessions
#      started within the same Crush process.
#   4. Registers `crush-rex-subagent-track` on PostToolUse (`^agent_dispatch$`)
#      so native Crush sub-agents can be opened on demand via `subagent-peek.sh`.
#   5. Registers `crush-rex-cleanup` on SessionEnd to remove per-pane temp state.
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
      "$_crush_rex_dir/scripts/tab-name.sh" </dev/null >/dev/null 2>&1 || true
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

    unset _crush_rex_tmp _crush_rex_key _crush_rex_ctx
  fi
  unset _crush_rex_dir
fi
