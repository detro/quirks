#!/usr/bin/env bash
#
# subagent-peek.sh - Inspect, show, focus, and collapse Crush native sub-agents in Rex.
#
# Usage:
#   subagent-peek.sh [list] [--db FILE] [--json]
#   subagent-peek.sh peek [TARGET] [--mode float|split] [--focus|--no-focus] [--db FILE]
#   subagent-peek.sh hide [TARGET|--all]
#   subagent-peek.sh close [TARGET|--all]
#   subagent-peek.sh --watch --db FILE --rowid N [--label NAME]
#   subagent-peek.sh --hook-record
#   subagent-peek.sh --hook-cleanup
#
# Subcommands:
#   list      (default) List native sub-agents spawned by the current Crush
#             session, showing label, short ID, run state, message count, and
#             current Rex viewer state (closed, visible, minimized, detached).
#   peek      Open or restore a live read-only Rex viewer pane for TARGET
#             (label such as "athena-probe", short ID, or omitted for the most
#             recent running/created sub-agent).
#             --mode float (default): centered floating overlay via
#               `session.new_layer`, focused by default so you can read/scroll.
#             --mode split: right split (30%) via `rex split`.
#   hide      Collapse the viewer back to the background without stopping the
#             sub-agent or losing viewer scrollback (`minimized` for float,
#             `session.detach_block` for split). Defaults to all visible viewers
#             of this Crush pane when TARGET is omitted.
#   close     Close the viewer pane or layer completely. Never stops or harms
#             the Crush sub-agent itself, which runs inside Crush's runtime.
#
# Internal flags (used by crushrc hooks and the viewer pane):
#   --watch         Run the read-only SQLite WAL live stream inside a Rex pane.
#   --hook-record   PostToolUse hook for `agent_dispatch`: maps sub-agent labels
#                   to parent session and tool_use_id in per-pane temp state.
#   --hook-cleanup  SessionEnd hook: closes viewer panes/layers opened by this
#                   Crush pane and removes per-pane temp state.
#
# Exit codes:
#   0  Success (or no-op in hook modes outside Rex).
#   1  Sub-agent or database not found, or Rex API call failed.
#   2  Invalid arguments, or missing `jq` / `sqlite3`.
#   3  Not running inside a Rex pane (or integrations disabled).

set -euo pipefail

export REX_LIB_CALLER="subagent-peek"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_path="$script_dir/$(basename "${BASH_SOURCE[0]}")"
# shellcheck source=lib/rex-env.sh
source "$script_dir/lib/rex-env.sh"

usage() {
  sed -n '3,41p' "$0" | sed 's/^# \{0,1\}//' >&2
}

state_file_path() {
  printf '%s/crush-rex-peek-%s.json\n' "$(rex_tmp_dir)" "$(rex_pane_key)"
}

init_state_json() {
  local sf="$1"
  if [[ ! -f "$sf" ]]; then
    umask 077
    printf '{"parent_session_id":"","dispatched":[],"viewers":{}}\n' >"$sf"
  fi
}

find_crush_db() {
  local explicit="${1:-}"
  if [[ -n "$explicit" ]]; then
    [[ -f "$explicit" ]] && { printf '%s\n' "$explicit"; return 0; }
    echo "subagent-peek: database not found: $explicit" >&2
    return 1
  fi
  if [[ -n "${CRUSH_DATA_DIR:-}" && -f "$CRUSH_DATA_DIR/crush.db" ]]; then
    printf '%s\n' "$CRUSH_DATA_DIR/crush.db"
    return 0
  fi
  local cur="${CRUSH_CWD:-$PWD}"
  while [[ -n "$cur" && "$cur" != "/" ]]; do
    if [[ -f "$cur/.crush/crush.db" ]]; then
      printf '%s\n' "$cur/.crush/crush.db"
      return 0
    fi
    cur=$(dirname "$cur")
  done
  local fallback="${XDG_DATA_HOME:-$HOME/.local/share}/crush/crush.db"
  if [[ -f "$fallback" ]]; then
    printf '%s\n' "$fallback"
    return 0
  fi
  echo "subagent-peek: could not find .crush/crush.db from ${CRUSH_CWD:-$PWD}" >&2
  return 1
}

sql_json() {
  local db="$1" query="$2" out
  out=$(sqlite3 -readonly -cmd ".timeout 2000" -json "$db" "$query" 2>/dev/null || true)
  if [[ -z "$out" ]]; then
    printf '[]\n'
  else
    printf '%s\n' "$out"
  fi
}

# --- Hook modes --------------------------------------------------------------

if [[ "${1:-}" == "--hook-record" ]]; then
  if ! rex_in_rex || ! command -v jq >/dev/null 2>&1; then
    echo '{}'
    exit 0
  fi
  payload=""
  if [[ ! -t 0 ]]; then
    IFS= read -r -d '' -t 2 payload || true
  fi
  if [[ -z "$payload" ]]; then
    echo '{}'
    exit 0
  fi
  parent_sid="${CRUSH_SESSION_ID:-$(printf '%s' "$payload" | jq -r '.session_id // empty' 2>/dev/null || true)}"
  tool_id=$(printf '%s' "$payload" | jq -r '.tool_use_id // empty' 2>/dev/null || true)
  raw_label=$(printf '%s' "$payload" | jq -r '.tool_input.label // empty' 2>/dev/null || true)
  resp=$(printf '%s' "$payload" | jq -r '.tool_response // empty' 2>/dev/null || true)
  dispatched_name=$(printf '%s\n' "$resp" | sed -nE 's/.*Started subagent "([^"]+)".*/\1/p' | head -n 1)
  label="${dispatched_name:-$raw_label}"

  if [[ -n "$parent_sid" || -n "$label" ]]; then
    sf=$(state_file_path)
    init_state_json "$sf"
    cur_state=$(cat "$sf" 2>/dev/null || echo '{"parent_session_id":"","dispatched":[],"viewers":{}}')
    updated=$(jq -n \
      --argjson st "$cur_state" \
      --arg psid "$parent_sid" \
      --arg tid "$tool_id" \
      --arg lbl "$label" '
      $st
      | (if $psid != "" then .parent_session_id = $psid else . end)
      | (if $lbl != "" then
          .dispatched = ((.dispatched // []) + [{tool_use_id: $tid, label: $lbl, parent_session_id: $psid}] | unique_by(.tool_use_id + ":" + .label))
        else . end)')
    printf '%s\n' "$updated" >"$sf"
  fi
  echo '{}'
  exit 0
fi

if [[ "${1:-}" == "--hook-cleanup" ]]; then
  rex_in_rex || exit 0
  command -v jq >/dev/null 2>&1 || exit 0
  sf=$(state_file_path)
  [[ -f "$sf" ]] || exit 0
  cur_state=$(cat "$sf" 2>/dev/null || echo '{}')
  while IFS=$'\t' read -r mode session layer block; do
    [[ -n "$session" ]] || continue
    if [[ "$mode" == "float" && -n "$layer" ]]; then
      rex api call -s "$session" session.close_layer \
        "$(jq -n -c --arg s "$session" --arg l "$layer" '{session_id: $s, layer_id: $l}')" \
        >/dev/null 2>&1 || true
    elif [[ -n "$block" ]]; then
      rex block close -s "$session" "$block" >/dev/null 2>&1 || true
    fi
  done < <(printf '%s' "$cur_state" | jq -r '(.viewers // {}) | to_entries[] | [.value.mode // "", .value.session_id // "", .value.layer_id // "", .value.block_id // ""] | @tsv' 2>/dev/null || true)
  rm -f "$sf"
  exit 0
fi

# --- Live watcher mode (runs inside the Rex viewer pane) ---------------------

if [[ "${1:-}" == "--watch" ]]; then
  shift
  db=""
  rowid=""
  label="subagent"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --db) db="${2:-}"; shift 2 ;;
      --rowid) rowid="${2:-}"; shift 2 ;;
      --label) label="${2:-subagent}"; shift 2 ;;
      *) shift ;;
    esac
  done
  if [[ -z "$db" || ! -f "$db" || ! "$rowid" =~ ^[0-9]+$ ]]; then
    echo "subagent-peek --watch: valid --db and numeric --rowid required" >&2
    exit 2
  fi
  rex_require_jq
  rex_require_sqlite3

  printf '\033]0;Peek: %s\007' "$label"
  meta_json=$(sql_json "$db" "SELECT title, created_at FROM sessions WHERE rowid = $rowid;")
  title=$(printf '%s' "$meta_json" | jq -r '.[0].title // "Sub-agent"')

  c_bold=$'\033[1m'
  c_dim=$'\033[2m'
  c_cyan=$'\033[36m'
  c_green=$'\033[32m'
  c_yellow=$'\033[33m'
  c_magenta=$'\033[35m'
  c_red=$'\033[31m'
  c_reset=$'\033[0m'

  printf '%s=== Crush Sub-Agent: %s ===%s\n' "$c_bold$c_cyan" "$label" "$c_reset"
  printf '%sTask: %s | Read-only crush.db view (q or Ctrl+C closes viewer; sub-agent keeps running)%s\n\n' "$c_dim" "$title" "$c_reset"

  seen_file=$(mktemp "${TMPDIR:-/tmp}/crush-rex-watch.XXXXXX")
  trap 'rm -f "$seen_file"' EXIT INT TERM
  reported_idle=false

  while true; do
    msgs=$(sql_json "$db" "SELECT rowid AS mrow, role, parts FROM messages WHERE session_id = (SELECT id FROM sessions WHERE rowid = $rowid) ORDER BY created_at ASC, rowid ASC;")
    events=$(printf '%s' "$msgs" | jq -c '
      .[] as $m
      | ($m.parts | fromjson? // [])
      | to_entries[]
      | select((.value.type == "tool_call" and (.value.data.finished == false)) | not)
      | {
          key: "\($m.mrow):\(.key):\(.value.type)",
          role: $m.role,
          type: .value.type,
          data: (.value.data // {})
        }')

    new_activity=false
    if [[ -n "$events" ]]; then
      while IFS= read -r ev; do
        [[ -n "$ev" ]] || continue
        key=$(printf '%s' "$ev" | jq -r '.key')
        if grep -Fxq -- "$key" "$seen_file" 2>/dev/null; then
          continue
        fi
        printf '%s\n' "$key" >>"$seen_file"
        new_activity=true

        etype=$(printf '%s' "$ev" | jq -r '.type')
        erole=$(printf '%s' "$ev" | jq -r '.role')

        case "$etype" in
          text)
            txt=$(printf '%s' "$ev" | jq -r '.data.text // empty')
            [[ -n "${txt//[[:space:]]/}" ]] || continue
            if [[ "$erole" == "user" ]]; then
              printf '%s[PROMPT]%s\n%s\n\n' "$c_bold$c_magenta" "$c_reset" "$txt"
              reported_idle=false
            else
              printf '%s[AGENT]%s\n%s\n\n' "$c_bold$c_green" "$c_reset" "$txt"
            fi
            ;;
          reasoning)
            th=$(printf '%s' "$ev" | jq -r '.data.thinking // empty' | head -n 4)
            [[ -n "${th//[[:space:]]/}" ]] || continue
            printf '%s[THINK] %s%s\n\n' "$c_dim" "$th" "$c_reset"
            ;;
          tool_call)
            tname=$(printf '%s' "$ev" | jq -r '.data.name // "tool"')
            tinput=$(printf '%s' "$ev" | jq -r '(.data.input // "") | (fromjson? // .) | tostring' | tr '\n' ' ' | cut -c1-140)
            printf '%s[TOOL ->] %s%s %s%s%s\n' "$c_bold$c_yellow" "$tname" "$c_reset" "$c_dim" "$tinput" "$c_reset"
            reported_idle=false
            ;;
          tool_result)
            tname=$(printf '%s' "$ev" | jq -r '.data.name // "tool"')
            is_err=$(printf '%s' "$ev" | jq -r '.data.is_error // false')
            preview=$(printf '%s' "$ev" | jq -r '.data.content // ""' | head -n 6 | sed 's/^/  | /')
            if [[ "$is_err" == "true" ]]; then
              printf '%s[TOOL <- %s ERROR]%s\n%s\n\n' "$c_red" "$tname" "$c_reset" "$preview"
            else
              printf '%s[TOOL <- %s]%s\n%s%s%s\n\n' "$c_cyan" "$tname" "$c_reset" "$c_dim" "$preview" "$c_reset"
            fi
            ;;
          finish)
            reason=$(printf '%s' "$ev" | jq -r '.data.reason // ""')
            if [[ "$erole" == "assistant" && -n "$reason" && "$reason" != "tool_use" && "$reported_idle" == false ]]; then
              printf '%s--- Sub-agent turn finished (%s). Watching for follow-ups (press q to close) ---%s\n\n' "$c_dim" "$reason" "$c_reset"
              reported_idle=true
            fi
            ;;
        esac
      done <<<"$events"
    fi

    # Allow pressing 'q' in the viewer terminal to exit cleanly.
    if [[ -t 0 ]]; then
      ch=""
      if IFS= read -r -s -n 1 -t 1 ch; then
        if [[ "$ch" == "q" || "$ch" == "Q" ]]; then
          exit 0
        fi
      fi
    else
      if [[ "$new_activity" == true || "$reported_idle" == false ]]; then
        sleep 1
      else
        sleep 2
      fi
    fi
  done
fi

# --- Interactive CLI subcommands ---------------------------------------------

subcommand="list"
case "${1:-}" in
  list | peek | hide | close)
    subcommand="$1"
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
esac

if rex_disabled; then
  echo "subagent-peek: integrations are disabled in this pane (CRUSH_REX_DISABLED is set)" >&2
  exit 3
fi
if ! rex_in_rex; then
  echo "subagent-peek: not running inside a Rex terminal pane (REX_BLOCK is unset or rex is missing)" >&2
  exit 3
fi
rex_require_jq
rex_require_sqlite3

db_arg=""
as_json=false
mode="float"
focus_flag=""
all_flag=false
target=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --db)
      [[ $# -ge 2 ]] || { echo "subagent-peek: --db needs a file path" >&2; exit 2; }
      db_arg="$2"
      shift 2
      ;;
    --json)
      as_json=true
      shift
      ;;
    --mode)
      [[ $# -ge 2 ]] || { echo "subagent-peek: --mode needs float or split" >&2; exit 2; }
      case "$2" in
        float | split) mode="$2" ;;
        *) echo "subagent-peek: --mode must be float or split (got '$2')" >&2; exit 2 ;;
      esac
      shift 2
      ;;
    --focus)
      focus_flag="true"
      shift
      ;;
    --no-focus)
      focus_flag="false"
      shift
      ;;
    --all)
      all_flag=true
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    --*)
      echo "subagent-peek: unknown option: $1" >&2
      usage
      exit 2
      ;;
    *)
      if [[ -n "$target" ]]; then
        usage
        exit 2
      fi
      target="$1"
      shift
      ;;
  esac
done

session=$(rex_own_session_id)
window=$(rex_own_window_id)
if [[ -z "$session" || -z "$window" ]]; then
  echo "subagent-peek: could not resolve Rex session/window for $REX_BLOCK" >&2
  exit 1
fi

sf=$(state_file_path)
init_state_json "$sf"
state_json=$(cat "$sf" 2>/dev/null || echo '{"parent_session_id":"","dispatched":[],"viewers":{}}')

# Live Rex window/block snapshot to determine viewer states accurately.
win_inspect=$(rex window inspect -s "$session" "$window" --json 2>/dev/null || echo '{}')
all_blocks=$(rex block ls -s "$session" --json 2>/dev/null || echo '{"blocks":[]}')

viewer_live_status() {
  local v_mode="$1" v_layer="$2" v_block="$3"
  if [[ "$v_mode" == "float" && -n "$v_layer" ]]; then
    local lstate
    lstate=$(printf '%s' "$win_inspect" | jq -r --arg l "$v_layer" '
      (.layers // []) | map(select(.layer_id == $l)) | first
      | if . == null then "closed" elif (.state // "normal") == "minimized" then "minimized (float)" else "visible (float)" end')
    printf '%s\n' "$lstate"
    return 0
  fi
  if [[ "$v_mode" == "split" && -n "$v_block" ]]; then
    local bwin
    bwin=$(printf '%s' "$all_blocks" | jq -r --arg b "$v_block" '
      (.blocks // []) | map(select(.block_id == $b)) | first
      | if . == null then "MISSING" else (.window_id // "") end')
    if [[ "$bwin" == "MISSING" ]]; then
      echo "closed"
    elif [[ -z "$bwin" ]]; then
      echo "detached (split)"
    else
      echo "visible (split)"
    fi
    return 0
  fi
  echo "closed"
}

# Build unified list of child sessions for the active parent Crush session.
discover_subagents_json() {
  local db="$1"
  local parent_sid
  parent_sid="${CRUSH_SESSION_ID:-$(printf '%s' "$state_json" | jq -r '.parent_session_id // empty')}"
  if [[ -z "$parent_sid" ]]; then
    parent_sid=$(sql_json "$db" "SELECT id FROM sessions WHERE parent_session_id IS NULL ORDER BY updated_at DESC LIMIT 1;" | jq -r '.[0].id // empty')
  fi
  if [[ -z "$parent_sid" ]]; then
    echo '[]'
    return 0
  fi
  local psid_sql="${parent_sid//\'/\'\'}"

  # Child rows + whether latest assistant message has a non-tool_use finish.
  local children parent_dispatches
  children=$(sql_json "$db" "
    SELECT
      s.rowid AS rowid,
      s.id AS id,
      s.title AS title,
      s.message_count AS message_count,
      s.created_at AS created_at,
      s.updated_at AS updated_at,
      COALESCE((
        SELECT CASE
          WHEN m.role = 'assistant' AND EXISTS (
            SELECT 1 FROM json_each(m.parts) p
            WHERE json_extract(p.value, '\$.type') = 'finish'
              AND COALESCE(json_extract(p.value, '\$.data.reason'), '') != 'tool_use'
          ) THEN 'finished'
          ELSE 'running'
        END
        FROM messages m
        WHERE m.session_id = s.id
        ORDER BY m.created_at DESC, m.rowid DESC
        LIMIT 1
      ), 'running') AS run_state
    FROM sessions s
    WHERE s.parent_session_id = '$psid_sql'
    ORDER BY s.created_at DESC, s.rowid DESC;
  ")

  # Extract agent_dispatch labels directly from parent tool_result parts in crush.db
  # so discovery works even when the PostToolUse hook was not active yet.
  parent_dispatches=$(sql_json "$db" "
    SELECT
      json_extract(p.value, '\$.data.tool_call_id') AS tool_call_id,
      json_extract(p.value, '\$.data.content') AS content
    FROM messages m, json_each(m.parts) p
    WHERE m.session_id = '$psid_sql'
      AND json_extract(p.value, '\$.type') = 'tool_result'
      AND json_extract(p.value, '\$.data.name') = 'agent_dispatch';
  ")

  jq -n \
    --argjson children "$children" \
    --argjson db_disp "$parent_dispatches" \
    --argjson st "$state_json" \
    --argjson win "$win_inspect" \
    --argjson blks "$all_blocks" '
    ($db_disp | map({
      tid: (.tool_call_id // ""),
      label: ((.content // "") | capture("Started subagent \"(?<n>[^\"]+)\"")? | .n // "")
    }) | map(select(.tid != "" and .label != ""))) as $from_db
    | (($st.dispatched // []) | map({tid: (.tool_use_id // ""), label: (.label // "")}) | map(select(.tid != "" and .label != ""))) as $from_hook
    | ($from_db + $from_hook) as $labels
    | $children | map(
        . as $c
        | ($c.id | if contains("$$") then split("$$")[1] else "" end) as $call_id
        | (($labels | map(select(.tid == $call_id)) | first | .label) // "") as $matched_label
        | ("r" + ($c.rowid | tostring)) as $short_id
        | (($st.viewers // {})[$short_id] // null) as $v
        | (if $v == null then "closed"
           elif $v.mode == "float" then
             (($win.layers // []) | map(select(.layer_id == $v.layer_id)) | first
              | if . == null then "closed" elif (.state // "normal") == "minimized" then "minimized (float)" else "visible (float)" end)
           elif $v.mode == "split" then
             (($blks.blocks // []) | map(select(.block_id == $v.block_id)) | first
              | if . == null then "closed" elif (.window_id // "") == "" then "detached (split)" else "visible (split)" end)
           else "closed" end) as $vstatus
        | {
            short_id: $short_id,
            rowid: $c.rowid,
            label: (if $matched_label != "" then $matched_label else $short_id end),
            state: $c.run_state,
            messages: $c.message_count,
            viewer: $vstatus,
            title: $c.title
          }
      )'
}

case "$subcommand" in
  list)
    db=$(find_crush_db "$db_arg") || exit 1
    items=$(discover_subagents_json "$db")
    if [[ "$as_json" == true ]]; then
      printf '%s\n' "$items"
      exit 0
    fi
    if [[ "$(printf '%s' "$items" | jq 'length')" -eq 0 ]]; then
      echo "No native sub-agents found for the current Crush session."
      exit 0
    fi
    {
      printf 'LABEL\tID\tSTATE\tMSGS\tVIEWER\tTITLE\n'
      printf '%s' "$items" | jq -r '.[] | [.label, .short_id, .state, (.messages | tostring), .viewer, .title] | @tsv'
    } | column -t -s "$(printf '\t')"
    ;;

  peek)
    db=$(find_crush_db "$db_arg") || exit 1
    items=$(discover_subagents_json "$db")
    if [[ "$(printf '%s' "$items" | jq 'length')" -eq 0 ]]; then
      echo "subagent-peek: no native sub-agents found in the current Crush session" >&2
      exit 1
    fi

    picked=""
    if [[ -z "$target" ]]; then
      picked=$(printf '%s' "$items" | jq -c '([.[] | select(.state == "running")] | first) // (.[0])')
    else
      matches=$(printf '%s' "$items" | jq -c --arg t "$target" '
        [ .[] | select(.label == $t or .short_id == $t or (.label | ascii_downcase | contains($t | ascii_downcase))) ]')
      mcount=$(printf '%s' "$matches" | jq 'length')
      if [[ "$mcount" -eq 0 ]]; then
        echo "subagent-peek: no sub-agent matching '$target' (run: subagent-peek.sh list)" >&2
        exit 1
      elif [[ "$mcount" -gt 1 ]]; then
        exact=$(printf '%s' "$matches" | jq -c --arg t "$target" '[ .[] | select(.label == $t or .short_id == $t) ]')
        if [[ "$(printf '%s' "$exact" | jq 'length')" -eq 1 ]]; then
          picked=$(printf '%s' "$exact" | jq -c '.[0]')
        else
          echo "subagent-peek: '$target' matches $mcount sub-agents; specify its ID from 'subagent-peek.sh list'" >&2
          exit 1
        fi
      else
        picked=$(printf '%s' "$matches" | jq -c '.[0]')
      fi
    fi

    short_id=$(printf '%s' "$picked" | jq -r '.short_id')
    rowid=$(printf '%s' "$picked" | jq -r '.rowid')
    label=$(printf '%s' "$picked" | jq -r '.label')

    if [[ -z "$focus_flag" ]]; then
      if [[ "$mode" == "float" ]]; then
        focus_flag="true"
      else
        focus_flag="false"
      fi
    fi

    existing=$(printf '%s' "$state_json" | jq -c --arg k "$short_id" '(.viewers // {})[$k] // empty')
    if [[ -n "$existing" ]]; then
      ex_mode=$(printf '%s' "$existing" | jq -r '.mode // ""')
      ex_layer=$(printf '%s' "$existing" | jq -r '.layer_id // ""')
      ex_block=$(printf '%s' "$existing" | jq -r '.block_id // ""')
      live=$(viewer_live_status "$ex_mode" "$ex_layer" "$ex_block")
      if [[ "$live" != "closed" ]]; then
        if [[ "$ex_mode" == "float" ]]; then
          rex api call -s "$session" session.set_layer_state "$(jq -n -c \
            --arg s "$session" --arg l "$ex_layer" --argjson f "$focus_flag" \
            '{session_id: $s, layer_id: $l, state: "normal", focus: $f}')" >/dev/null
          jq -n --arg label "$label" --arg id "$short_id" --arg mode "float" \
            --arg layer "$ex_layer" --arg block "$ex_block" --arg action "restored" \
            '{label: $label, id: $id, mode: $mode, layer_id: $layer, block_id: $block, action: $action}'
          exit 0
        elif [[ "$ex_mode" == "split" ]]; then
          if [[ "$live" == "detached (split)" ]]; then
            rex api call -s "$session" session.move_block "$(jq -n -c \
              --arg s "$session" --arg b "$ex_block" --arg a "$REX_BLOCK" \
              '{session_id: $s, block_id: $b, anchor_block_id: $a, direction: "horizontal", side: "after", ratio: 0.7}')" >/dev/null
          fi
          if [[ "$focus_flag" == "true" ]]; then
            rex focus -s "$session" "$ex_block" >/dev/null 2>&1 || true
          fi
          jq -n --arg label "$label" --arg id "$short_id" --arg mode "split" \
            --arg block "$ex_block" --arg action "restored" \
            '{label: $label, id: $id, mode: $mode, block_id: $block, action: $action}'
          exit 0
        fi
      fi
    fi

    cwd="${CRUSH_CWD:-$PWD}"
    pane_title="Peek: $label"

    if [[ "$mode" == "float" ]]; then
      req=$(jq -n -c \
        --arg s "$session" \
        --arg w "$window" \
        --arg lbl "$pane_title" \
        --arg cwd "$cwd" \
        --arg path_env "$PATH" \
        --arg cmd "$script_path" \
        --arg db "$db" \
        --arg rowid "$rowid" \
        --arg sublbl "$label" \
        --argjson focus "$focus_flag" '
        {
          session_id: $s,
          window_id: $w,
          bounds: [0.08, 0.08, 0.84, 0.84],
          focus: $focus,
          layout: {
            block: {
              flavor: "com.superlogical.terminal.shell",
              label: $lbl,
              options: {
                cwd: $cwd,
                shell: "none",
                env: { PATH: $path_env, CRUSH_REX_DISABLED: "1" },
                exit: { on_completion: true },
                command: [$cmd, "--watch", "--db", $db, "--rowid", $rowid, "--label", $sublbl]
              }
            }
          }
        }')
      created=$(rex api call -s "$session" session.new_layer "$req")
      layer_id=$(printf '%s' "$created" | jq -r '.layer_id // empty')
      block_id=$(printf '%s' "$created" | jq -r '.block_ids[0] // empty')
      updated=$(jq -n \
        --argjson st "$state_json" \
        --arg k "$short_id" \
        --arg lbl "$label" \
        --arg s "$session" \
        --arg w "$window" \
        --arg l "$layer_id" \
        --arg b "$block_id" '
        $st | .viewers[$k] = {label: $lbl, mode: "float", session_id: $s, window_id: $w, layer_id: $l, block_id: $b}')
      printf '%s\n' "$updated" >"$sf"
      jq -n --arg label "$label" --arg id "$short_id" --arg mode "float" \
        --arg layer "$layer_id" --arg block "$block_id" --arg action "opened" \
        '{label: $label, id: $id, mode: $mode, layer_id: $layer, block_id: $block, action: $action}'
    else
      created=$(rex split -s "$session" -b "$REX_BLOCK" \
        --split right --ratio 30 --focus="$focus_flag" --shell=none \
        --label "$pane_title" --env PATH --env CRUSH_REX_DISABLED=1 --json -c "$cwd" -- \
        "$script_path" --watch --db "$db" --rowid "$rowid" --label "$label")
      block_id=$(printf '%s' "$created" | jq -r '.block_ids[0] // empty')
      updated=$(jq -n \
        --argjson st "$state_json" \
        --arg k "$short_id" \
        --arg lbl "$label" \
        --arg s "$session" \
        --arg w "$window" \
        --arg b "$block_id" '
        $st | .viewers[$k] = {label: $lbl, mode: "split", session_id: $s, window_id: $w, layer_id: "", block_id: $b}')
      printf '%s\n' "$updated" >"$sf"
      jq -n --arg label "$label" --arg id "$short_id" --arg mode "split" \
        --arg block "$block_id" --arg action "opened" \
        '{label: $label, id: $id, mode: $mode, block_id: $block, action: $action}'
    fi
    ;;

  hide | close)
    entries=$(printf '%s' "$state_json" | jq -c \
      --arg t "$target" --argjson all "$all_flag" '
      [ (.viewers // {}) | to_entries[]
        | select($all or $t == "" or .key == $t or .value.label == $t or (.value.label | ascii_downcase | contains($t | ascii_downcase)))
      ]')
    ecount=$(printf '%s' "$entries" | jq 'length')
    if [[ "$ecount" -eq 0 ]]; then
      echo "subagent-peek: no open sub-agent viewer matches '${target:-all}'" >&2
      exit 0
    fi

    new_state="$state_json"
    while IFS= read -r entry; do
      [[ -n "$entry" ]] || continue
      key=$(printf '%s' "$entry" | jq -r '.key')
      lbl=$(printf '%s' "$entry" | jq -r '.value.label')
      v_mode=$(printf '%s' "$entry" | jq -r '.value.mode')
      v_session=$(printf '%s' "$entry" | jq -r '.value.session_id')
      v_layer=$(printf '%s' "$entry" | jq -r '.value.layer_id // ""')
      v_block=$(printf '%s' "$entry" | jq -r '.value.block_id // ""')
      live=$(viewer_live_status "$v_mode" "$v_layer" "$v_block")

      if [[ "$subcommand" == "hide" ]]; then
        if [[ "$v_mode" == "float" && "$live" == "visible (float)" ]]; then
          rex api call -s "$v_session" session.set_layer_state "$(jq -n -c \
            --arg s "$v_session" --arg l "$v_layer" \
            '{session_id: $s, layer_id: $l, state: "minimized"}')" >/dev/null
          echo "Hidden (minimized): $lbl ($key)"
        elif [[ "$v_mode" == "split" && "$live" == "visible (split)" ]]; then
          rex api call -s "$v_session" session.detach_block "$(jq -n -c \
            --arg s "$v_session" --arg b "$v_block" \
            '{session_id: $s, block_id: $b}')" >/dev/null
          echo "Hidden (detached): $lbl ($key)"
        elif [[ "$live" == "closed" ]]; then
          new_state=$(printf '%s' "$new_state" | jq --arg k "$key" 'del(.viewers[$k])')
        else
          echo "Already hidden: $lbl ($key)"
        fi
      else
        if [[ "$v_mode" == "float" && -n "$v_layer" && "$live" != "closed" ]]; then
          rex api call -s "$v_session" session.close_layer "$(jq -n -c \
            --arg s "$v_session" --arg l "$v_layer" \
            '{session_id: $s, layer_id: $l}')" >/dev/null 2>&1 || true
        elif [[ -n "$v_block" && "$live" != "closed" ]]; then
          rex block close -s "$v_session" "$v_block" >/dev/null 2>&1 || true
        fi
        new_state=$(printf '%s' "$new_state" | jq --arg k "$key" 'del(.viewers[$k])')
        echo "Closed viewer: $lbl ($key)"
      fi
    done < <(printf '%s' "$entries" | jq -c '.[]')

    printf '%s\n' "$new_state" >"$sf"
    ;;
esac
