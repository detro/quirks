#!/usr/bin/env bash
#
# crushrc.sh - Hook wiring for the crush-rex-integration skill.
#
# Source it from your crushrc (do not run it):
#   source "$HOME/.agents/skills/crush-rex-integration/scripts/hooks/crushrc.sh"
#
# crushrc is a Bash script, so one `source` line installs every hook this skill
# offers. Adding a feature to the skill then needs no change in your crushrc:
# add its hook here, reinstall the skill, restart Crush.
#
# Why one file: crushrc is where Crush hooks belong (crush.json is kept for
# model tuning), and a single entry point keeps the user's crushrc short and
# makes the set of hooks reviewable in one place.
#
# The skill must be installed (task install) for the hooks to find their
# scripts; they run the installed copy, not the repo.
#
# Every hook is harmless outside Rex: the scripts they run exit 0 quietly when
# REX_BLOCK is unset.
#
# Hooks, by feature (see references/<feature>.md):
#   tab-name   SessionStart   Give the tab a short project name as a placeholder
#                             (not on resume, so the agent's choice stays).

# Not derived from BASH_SOURCE: crushrc runs in Crush's embedded shell, which
# does not promise it. Set CRUSH_REX_INTEGRATION_DIR before sourcing this file
# when the skill is installed somewhere else.
_crush_rex_dir="${CRUSH_REX_INTEGRATION_DIR:-$HOME/.agents/skills/crush-rex-integration}/scripts"

# SessionStart takes no --matcher: only tool events do. Output goes to
# /dev/null because SessionStart is observe-only.
hook add SessionStart \
  --name rex-tab-name \
  --command "\"$_crush_rex_dir/tab-name.sh\" --hook >/dev/null"

unset _crush_rex_dir
