#!/usr/bin/env bash
#
# review.sh - local helpers for asking a team to review a pull request that a
# FORGE Wish opened. It never contacts FORGE, Slack or GitHub: the agent posts
# the message with its own Slack tool, and this script prepares what goes in
# it and remembers what was done.
#
# Every subcommand prints exactly ONE JSON document on stdout. Success
# documents carry "ok": true; failures print {"ok": false, "kind": ...,
# "error": ...} and exit non-zero.
#
# Subcommands:
#   hints [-C DIR] [--repo OWNER/NAME]
#                         Look in the repository for who owns it and where its
#                         team asks for reviews: the owner and any Slack lines
#                         in catalog-info.yaml, the teams in CODEOWNERS, and
#                         lines of the README, CONTRIBUTING and docs that
#                         mention both Slack (or a #channel) and reviews. These
#                         are clues for the agent to confirm in Slack, never an
#                         answer on their own.
#   message --user-id SLACK_ID (--pr URL [--title TEXT])... [--wish-url URL]
#           [--summary TEXT] [--agent NAME] [--update]
#                         Compose the review request. It says in its first and
#                         last lines that an AI agent wrote it on behalf of the
#                         user, and mentions the user with their Slack id so
#                         reviewers know whom to answer. --update words it as a
#                         follow-up after review feedback was addressed.
#                         Prints {"text": ...} in Markdown, as Slack tools take.
#   mark --wish-id ID --pr KEY [--pr KEY]... --outcome posted|declined
#        [--channel SLACK_CHANNEL_ID]
#                         Record that the user was offered a review request for
#                         these PRs (KEY is `pull_request.key` of the monitor
#                         event, like owner/repo#12), so the monitor stops
#                         offering it. Use the Wish's full id from the event.
#   channel get|set|forget [--repo OWNER/NAME] [-C DIR] [--id SLACK_CHANNEL_ID]
#                          [--name NAME]
#                         Remember which Slack channel a repository's team
#                         expects review requests in, once the user confirmed
#                         it, so the next PR of that repository needs no hunt.
#
# Environment:
#   WISH_IT_AWAY_STATE_DIR  where state is kept; shared with wish.sh monitor
#                           (default: $XDG_STATE_HOME/wish-it-away/monitor,
#                           else ~/.local/state/wish-it-away/monitor).
#
# Exit codes:
#   0  success
#   1  usage error
#   2  missing dependency (jq)

set -euo pipefail

readonly PROG="${0##*/}"
SELF="$(cd "$(dirname "$0")" && pwd)/${0##*/}"
readonly SELF

usage() {
  awk 'NR < 3 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$SELF"
}

fail() {
  local code="$1" kind="$2" msg="$3"
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg kind "$kind" --arg error "$msg" '{ok: false, kind: $kind, error: $error}'
  else
    printf '{"ok":false,"kind":"%s","error":"%s"}\n' "$kind" "jq is not installed"
  fi
  exit "$code"
}

usage_error() {
  fail 1 usage "$1"
}

need_jq() {
  command -v jq >/dev/null 2>&1 || fail 2 missing_dependency "jq is not installed"
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || usage_error "$1 needs a value"
}

state_dir() {
  local dir="${WISH_IT_AWAY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/wish-it-away/monitor}"
  mkdir -p "$dir"
  printf '%s\n' "$dir"
}

# Write a file in one step, so a monitor reading it never sees half a document.
write_atomic() {
  local file="$1" content="$2" tmp
  tmp="$(mktemp "$file.XXXXXX")"
  printf '%s\n' "$content" >"$tmp"
  mv "$tmp" "$file"
}

# owner/name from the origin remote, for GitHub or GitLab, over https or ssh.
repo_from_remote() {
  local url
  url="$(git remote get-url origin 2>/dev/null)" || return 1
  url="${url%.git}"
  url="${url#*://}"
  url="${url#*@}"
  url="${url#*[:/]}"
  [[ "$url" == */* ]] || return 1
  printf '%s\n' "$url"
}

lines_json() {
  jq -R -s 'split("\n") | map(select(length > 0))'
}

cmd_hints() {
  local dir="" repo=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      --repo) require_value "$@"; repo="$2"; shift 2 ;;
      *) usage_error "unknown hints option: $1" ;;
    esac
  done
  need_jq
  [[ -z "$dir" ]] || cd "$dir" 2>/dev/null || usage_error "cannot enter directory: $dir"
  local top
  top="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  cd "$top"
  [[ -n "$repo" ]] || repo="$(repo_from_remote || true)"

  local catalog="" catalog_owner="" catalog_slack='[]'
  for catalog in catalog-info.yaml catalog-info.yml; do
    [[ -f "$catalog" ]] && break
    catalog=""
  done
  if [[ -n "$catalog" ]]; then
    catalog_owner="$(grep -E '^[[:space:]]*owner:' "$catalog" | head -1 \
      | sed -E 's/^[[:space:]]*owner:[[:space:]]*//; s/^["'"'"']//; s/["'"'"']$//; s/^group://' || true)"
    catalog_slack="$({ grep -n -i 'slack' "$catalog" || true; } | head -10 | lines_json)"
  fi

  local codeowners="" owners='[]' file
  for file in CODEOWNERS .github/CODEOWNERS docs/CODEOWNERS; do
    if [[ -f "$file" ]]; then codeowners="$file"; break; fi
  done
  if [[ -n "$codeowners" ]]; then
    owners="$({ grep -v '^[[:space:]]*#' "$codeowners" | grep -o '@[A-Za-z0-9_./-]*' || true; } | sort -u | head -20 | lines_json)"
  fi

  local -a doc_files=()
  while IFS= read -r file; do
    [[ -n "$file" ]] && doc_files+=("$file")
  done < <(ls README* CONTRIBUTING* .github/*.md docs/*.md 2>/dev/null | head -20 || true)
  local docs='[]'
  if [[ ${#doc_files[@]} -gt 0 ]]; then
    docs="$({ grep -n -H -i -E '(slack|#[a-z0-9][a-z0-9_-]+).*(review|pull request|\bPR\b)|(review|pull request|\bPR\b).*(slack|#[a-z0-9][a-z0-9_-]+)' \
      "${doc_files[@]}" 2>/dev/null || true; } | head -10 \
      | jq -R -s 'split("\n") | map(select(length > 0)
          | capture("^(?<file>[^:]+):(?<line>[0-9]+):(?<text>.*)$")
          | {file, line: (.line | tonumber), text: (.text | if length > 240 then .[0:240] + "..." else . end)})' \
      )"
  fi

  jq -n --arg repo "$repo" --arg catalog "$catalog" --arg owner "$catalog_owner" \
    --argjson slack "$catalog_slack" --arg codeowners "$codeowners" --argjson owners "$owners" \
    --argjson docs "$docs" '{
      ok: true,
      repository: (if $repo == "" then null else $repo end),
      catalog: (if $catalog == "" then null else {file: $catalog, owner: (if $owner == "" then null else $owner end), slack_lines: $slack} end),
      codeowners: (if $codeowners == "" then null else {file: $codeowners, owners: $owners} end),
      docs: $docs,
      note: "Clues only. Confirm the channel in Slack and with the user before posting."
    }'
}

# owner/repo#12 from a GitHub PR URL, group/project!3 from a GitLab MR URL,
# and the URL itself when it is neither.
pr_label() {
  local url="$1"
  if [[ "$url" =~ ^https://github\.com/([^/]+/[^/]+)/pull/([0-9]+) ]]; then
    printf '%s#%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  elif [[ "$url" =~ ^https://[^/]+/(.+)/-/merge_requests/([0-9]+) ]]; then
    printf '%s!%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  else
    printf '%s\n' "$url"
  fi
}

cmd_message() {
  local user="" wish_url="" summary="" agent="an AI agent" update=0
  local -a urls=() titles=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --user-id) require_value "$@"; user="$2"; shift 2 ;;
      --pr) require_value "$@"; urls+=("$2"); titles+=(""); shift 2 ;;
      --title)
        require_value "$@"
        [[ ${#urls[@]} -gt 0 ]] || usage_error "--title comes after the --pr it describes"
        titles[$((${#titles[@]} - 1))]="$2"; shift 2 ;;
      --wish-url) require_value "$@"; wish_url="$2"; shift 2 ;;
      --summary) require_value "$@"; summary="$2"; shift 2 ;;
      --agent) require_value "$@"; agent="$2"; shift 2 ;;
      --update) update=1; shift ;;
      *) usage_error "unknown message option: $1" ;;
    esac
  done
  need_jq
  [[ "$user" =~ ^[UW][A-Z0-9]{6,}$ ]] \
    || usage_error "--user-id must be the user's Slack member id (like U012AB3CD), got: ${user:-nothing}"
  [[ ${#urls[@]} -gt 0 ]] || usage_error "give at least one --pr URL"

  local who="<@$user>" i label bullets="" text
  for i in "${!urls[@]}"; do
    label="$(pr_label "${urls[$i]}")"
    bullets+="- [$label](${urls[$i]})"
    [[ -z "${titles[$i]}" ]] || bullets+=": ${titles[$i]}"
    bullets+=$'\n'
  done
  local one_pr="pull request is"
  [[ ${#urls[@]} -eq 1 ]] || one_pr="pull requests are"

  if [[ "$update" -eq 1 ]]; then
    text="*Review follow-up from $agent, on behalf of $who*"$'\n\n'
    text+="$who had a FORGE agent address the review feedback, and the $one_pr updated with checks green again. Could you take another look?"
  else
    text="*Review request from $agent, on behalf of $who*"$'\n\n'
    text+="$who had a FORGE agent do this work, and the $one_pr ready: checks are green. Could someone from the team review it?"
  fi
  text+=$'\n\n'"$bullets"
  [[ -z "$summary" ]] || text+=$'\n'"$summary"$'\n'
  [[ -z "$wish_url" ]] || text+=$'\n'"FORGE Wish: $wish_url"$'\n'
  text+=$'\n'"_Written and posted by $agent on behalf of $who. Reply in the thread and $who will see it._"
  jq -n --arg text "$text" '{ok: true, text: $text}'
}

cmd_mark() {
  local wish="" outcome="" channel=""
  local -a keys=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --wish-id) require_value "$@"; wish="$2"; shift 2 ;;
      --pr) require_value "$@"; keys+=("$2"); shift 2 ;;
      --outcome) require_value "$@"; outcome="$2"; shift 2 ;;
      --channel) require_value "$@"; channel="$2"; shift 2 ;;
      *) usage_error "unknown mark option: $1" ;;
    esac
  done
  need_jq
  [[ "$wish" =~ ^w-[0-9a-f]{7,}$ ]] || usage_error "--wish-id must be the Wish's full id (w- and hex), got: ${wish:-nothing}"
  [[ ${#keys[@]} -gt 0 ]] || usage_error "give at least one --pr KEY (the pull_request.key of the event)"
  [[ "$outcome" == "posted" || "$outcome" == "declined" ]] || usage_error "--outcome must be posted or declined"

  local file cur new
  file="$(state_dir)/$wish.asked.json"
  cur='{}'
  [[ ! -s "$file" ]] || cur="$(cat "$file")"
  jq -e 'type == "object"' >/dev/null 2>&1 <<<"$cur" || cur='{}'
  new="$(jq -n --argjson cur "$cur" --arg outcome "$outcome" --arg channel "$channel" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson keys "$(printf '%s\n' "${keys[@]}" | jq -R . | jq -s .)" \
    '$cur + ($keys | map({(.): ({outcome: $outcome, at: $at} + (if $channel == "" then {} else {channel: $channel} end))}) | add)')"
  write_atomic "$file" "$new"
  jq -n --argjson keys "$(printf '%s\n' "${keys[@]}" | jq -R . | jq -s .)" --arg outcome "$outcome" \
    '{ok: true, recorded: $keys, outcome: $outcome}'
}

cmd_channel() {
  [[ $# -gt 0 ]] || usage_error "channel needs a subcommand: get, set or forget"
  local sub="$1"; shift
  local repo="" dir="" id="" name=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) require_value "$@"; repo="$2"; shift 2 ;;
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      --id) require_value "$@"; id="$2"; shift 2 ;;
      --name) require_value "$@"; name="$2"; shift 2 ;;
      *) usage_error "unknown channel option: $1" ;;
    esac
  done
  need_jq
  if [[ -z "$repo" ]]; then
    [[ -z "$dir" ]] || cd "$dir" 2>/dev/null || usage_error "cannot enter directory: $dir"
    repo="$(repo_from_remote || true)"
  fi
  [[ "$repo" == */* ]] || usage_error "give --repo OWNER/NAME, or run inside the repository"

  local file cur
  file="$(state_dir)/review-channels.json"
  cur='{}'
  [[ ! -s "$file" ]] || cur="$(cat "$file")"
  jq -e 'type == "object"' >/dev/null 2>&1 <<<"$cur" || cur='{}'
  case "$sub" in
    get)
      jq -n --argjson cur "$cur" --arg repo "$repo" '{ok: true, repository: $repo, channel: ($cur[$repo] // null)}' ;;
    set)
      [[ "$id" =~ ^[CG][A-Z0-9]{6,}$ ]] || usage_error "--id must be a Slack channel id (like C012AB3CD), got: ${id:-nothing}"
      write_atomic "$file" "$(jq -n --argjson cur "$cur" --arg repo "$repo" --arg id "$id" --arg name "$name" \
        --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '$cur + {($repo): ({id: $id, set_at: $at} + (if $name == "" then {} else {name: $name} end))}')"
      jq -n --arg repo "$repo" --arg id "$id" --arg name "$name" \
        '{ok: true, repository: $repo, channel: ({id: $id} + (if $name == "" then {} else {name: $name} end))}' ;;
    forget)
      write_atomic "$file" "$(jq -n --argjson cur "$cur" --arg repo "$repo" '$cur | del(.[$repo])')"
      jq -n --arg repo "$repo" '{ok: true, repository: $repo, channel: null}' ;;
    *) usage_error "unknown channel subcommand: $sub (use get, set or forget)" ;;
  esac
}

main() {
  [[ $# -gt 0 ]] || { usage; exit 1; }
  local sub="$1"; shift
  case "$sub" in
    hints) cmd_hints "$@" ;;
    message) cmd_message "$@" ;;
    mark) cmd_mark "$@" ;;
    channel) cmd_channel "$@" ;;
    -h|--help|help) usage ;;
    *) usage_error "unknown subcommand: $sub (try: $PROG help)" ;;
  esac
}

main "$@"
