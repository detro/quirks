#!/usr/bin/env bash
#
# wish.sh - drive FORGE Wishes through `polaris-cli forge`, with stable output.
#
# Every subcommand prints exactly ONE JSON document on stdout ("watch" prints
# one JSON object per line instead). Success documents carry "ok": true.
# Failures print {"ok": false, "kind": ..., "error": ...} on stdout and exit
# non-zero, so a caller only ever parses stdout. Progress from polaris-cli
# itself (for example during login) goes to stderr.
#
# Subcommands:
#   away --type feature|bug_fix --file INSTRUCTION [--repo OWNER/NAME]
#        [--repo-type github|gitlab] [--idempotency-key KEY] [--max-bytes N]
#        [-C DIR] [--include-sensitive] [--keep-local] [--dry-run]
#                                   Wish the local uncommitted work away: capture
#                                   it as a patch (changeset.sh), build a Wish
#                                   from INSTRUCTION plus the patch, create it,
#                                   then stash the local changes under a label
#                                   naming the Wish (unless --keep-local). The
#                                   repository comes from the git remote unless
#                                   --repo. --dry-run stops after building the
#                                   Wish body. -C runs in DIR instead of $PWD.
#   cleanup [--wish ID] [--dry-run] [-C DIR]
#                                   Drop the stashes `away` made whose Wish has
#                                   all its pull requests merged; report the
#                                   rest.
#   template list                   List the Wish templates and when to use
#                                   each one.
#   template new <name> [--out FILE] [--force]
#                                   Copy a template to FILE (default: a new
#                                   temporary file) for the agent to fill.
#                                   `create` and `away` refuse instructions
#                                   that still hold [[FILL: ...]] placeholders.
#   preflight                       Check tools and the FORGE session.
#   login [--timeout DUR]           Run `polaris-cli forge login` (opens Chrome
#                                   for Okta; a human finishes it), then
#                                   preflight. DUR like 5m (default 5m).
#   repos <query> [--type github|gitlab] [--limit N]
#                                   Search repositories FORGE can work in.
#   create --type feature|bug_fix --repo OWNER/NAME [--repo ...]
#          (--file PATH|- | --text TEXT) [--repo-type github|gitlab]
#          [--idempotency-key KEY] [--no-verify-repos] [--skip-fill-check]
#                                   Submit a Wish. Repos are checked against
#                                   `repos` first unless --no-verify-repos.
#                                   --skip-fill-check is for `away`, which
#                                   checks the instruction before the patch.
#   reply <wish-id> (--file PATH|- | --text TEXT) [--idempotency-key KEY]
#                                   Steer a Wish or answer its question.
#   get <wish-id> [--last N]        Compact Wish summary with the last N chat
#                                   messages (default 5, tool calls excluded).
#   list [--status S] [--query Q] [--limit N] [--all] [--cursor C]
#                                   Your Wishes (everyone's with --all).
#   messages <wish-id> [--last N] [--tool-calls]
#                                   Chat messages, oldest first (default 20).
#   pause <wish-id>                 Pause a Wish's run.
#   terminate <wish-id>             Terminate a Wish's run. IRREVERSIBLE.
#   metrics <wish-id>               Summed turns, tokens and cost.
#   watch <wish-id>... [--interval SECS] [--timeout SECS] [--max-text N]
#                                   Poll until every Wish reaches a stop state,
#                                   printing JSON Lines events. --interval
#                                   default 60 (minimum 5). --timeout default
#                                   540; 0 means no limit (for background use).
#                                   --max-text truncates message text (default
#                                   2000; 0 means never).
#   monitor <wish-id> [--once] [--pr-source auto|gh|forge] [--interval SECS]
#           [--timeout SECS] [--no-cleanup] [-C DIR]
#                                   Report one Wish's milestones until it ends
#                                   and every PR is merged or closed:
#                                   needs_reply, wish_blocked, wish_completed,
#                                   wish_ended, pr_opened, pr_checks_failing,
#                                   pr_checks_passing, pr_merged, pr_closed,
#                                   stash_dropped, then final. Prints JSON
#                                   Lines. --once exits after the first poll
#                                   that reported a milestone, so the agent
#                                   gets a turn to tell the user; that turn is
#                                   the notification. PR status comes from gh
#                                   when it is installed and signed in (auto,
#                                   the default), else from FORGE.
#                                   --timeout default 0 (no limit). When every
#                                   PR merged, runs `cleanup` for the Wish in
#                                   DIR (default $PWD) unless --no-cleanup.
#                                   State is kept per Wish, so a restarted
#                                   monitor does not repeat old milestones.
#
# Environment:
#   WISH_IT_AWAY_POLARIS_CLI  polaris-cli binary to use (default: from PATH).
#   WISH_IT_AWAY_STATE_DIR    where monitor keeps per-Wish state (default:
#                             $XDG_STATE_HOME/wish-it-away/monitor, else
#                             ~/.local/state/wish-it-away/monitor).
#   FORGE_BASE_URL            honoured by polaris-cli itself.
#
# Exit codes:
#   0   success (for watch: every Wish reached a stop state)
#   1   usage error
#   2   missing dependency (jq or polaris-cli)
#   3   FORGE or polaris-cli error not covered below
#   4   ambiguous Wish id prefix (use a longer id)
#   5   Wish or resource not found
#   6   network error (usually Zscaler Private Access is not connected)
#   7   a repository is not one FORGE can work in
#   8   the instruction still holds [[FILL: ...]] template placeholders
#   10  not signed in, or the session expired: run `wish.sh login`
#   20  watch or monitor timed out while still following (run it again)
#   22  monitor --once reported milestones; the Wish still needs following
#   23  another monitor is already following that Wish
#   30-38  from changeset.sh, passed through by `away` and `cleanup`: see
#          `changeset.sh help` (no changes, base not on the remote, too large,
#          files that look like secrets, ...)

set -euo pipefail

readonly PROG="${0##*/}"
SELF="$(cd "$(dirname "$0")" && pwd)/${0##*/}"
readonly SELF
readonly CHANGESET="${SELF%/*}/changeset.sh"
readonly TEMPLATE_DIR="${SELF%/*/*}/assets/templates"
readonly FILL_MARKER='[[FILL:'
readonly STOP_STATES='["waiting_for_input","completed","cancelled","wont_do","duplicate","archived","terminated"]'
readonly SHORT_LINK_BASE='https://s/wishes/'

POLARIS="${WISH_IT_AWAY_POLARIS_CLI:-polaris-cli}"
FORGE_OUT=""
FORGE_ERR=""

# TMPDIR often ends with a slash on macOS; strip it so paths stay tidy.
tmp_root() {
  local root="${TMPDIR:-/tmp}"
  printf '%s\n' "${root%/}"
}

usage() {
  awk 'NR < 3 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$SELF"
}

# Emit a failure document on stdout and exit. Callers parse stdout only, so
# errors must be JSON there too; a plain message on stderr would be missed.
fail() {
  local code="$1" kind="$2" msg="$3" key="${4:-}" extra="${5:-}" hint=""
  [[ -n "$extra" ]] || extra='{}'
  case "$kind" in
    auth) hint="Run: $PROG login (a Chrome window opens; the user finishes Okta there)" ;;
    network) hint="FORGE is only reachable over Zscaler Private Access (ZPA). Ask the user to authenticate ZPA, then retry" ;;
    ambiguous_id) hint="Use a longer wish id, or the full id from: $PROG list" ;;
  esac
  if [[ -n "$key" ]]; then
    hint="${hint:+$hint. }If the write may have landed, retry with --idempotency-key $key so it cannot be submitted twice"
  fi
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg kind "$kind" --arg error "$msg" --arg key "$key" --arg hint "$hint" --argjson extra "$extra" \
      '{ok: false, kind: $kind, error: $error}
       + $extra
       + (if $key != "" then {idempotency_key: $key} else {} end)
       + (if $hint != "" then {hint: $hint} else {} end)'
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

need_tools() {
  need_jq
  command -v "$POLARIS" >/dev/null 2>&1 \
    || fail 2 missing_dependency "polaris-cli not found (looked for: $POLARIS). Install it from github.com/snyk/polaris-cli"
}

# Run `polaris-cli forge <args> --json`, capturing stdout and stderr apart.
# --json goes last because it is a persistent flag that cobra accepts there for
# every subcommand. Returns polaris-cli's exit status.
run_forge() {
  local out err rc
  out="$(mktemp)"
  err="$(mktemp)"
  set +e
  "$POLARIS" forge "$@" --json >"$out" 2>"$err"
  rc=$?
  set -e
  FORGE_OUT="$(cat "$out")"
  FORGE_ERR="$(cat "$err")"
  rm -f "$out" "$err"
  return "$rc"
}

# Classify the last failed run_forge into "kind code". polaris-cli has no
# machine-readable errors, so this matches the messages its source prints.
classify_forge_error() {
  local msg="$FORGE_ERR"
  [[ -n "$msg" ]] || msg="$FORGE_OUT"
  if grep -q 'forge login' <<<"$msg"; then
    echo "auth 10"
  elif grep -q 'more than one wish' <<<"$msg"; then
    echo "ambiguous_id 4"
  elif grep -qE 'forge: 404|not found' <<<"$msg"; then
    echo "not_found 5"
  elif grep -qiE 'dial tcp|no such host|i/o timeout|connection refused|connection reset|TLS handshake|EOF$' <<<"$msg"; then
    echo "network 6"
  else
    echo "forge_error 3"
  fi
}

forge_error_message() {
  local msg="$FORGE_ERR"
  [[ -n "$msg" ]] || msg="$FORGE_OUT"
  [[ -n "$msg" ]] || msg="polaris-cli failed without a message"
  printf '%s' "$msg" | sed 's/^Error: //'
}

fail_forge() {
  local key="${1:-}" kind code
  read -r kind code <<<"$(classify_forge_error)"
  fail "$code" "$kind" "$(forge_error_message)" "$key"
}

new_uuid() {
  if command -v uuidgen >/dev/null 2>&1; then
    uuidgen | tr '[:upper:]' '[:lower:]'
  elif [[ -r /proc/sys/kernel/random/uuid ]]; then
    cat /proc/sys/kernel/random/uuid
  else
    od -An -N16 -tx1 /dev/urandom | tr -d ' \n' \
      | sed -E 's/(.{8})(.{4})(.{4})(.{4})(.{12})/\1-\2-\3-\4-\5/'
  fi
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || usage_error "$1 needs a value"
}

require_int() {
  [[ "$2" =~ ^[0-9]+$ ]] || usage_error "$1 must be a whole number, got: $2"
}

# jq helpers shared by get, list and watch, so every command reports a Wish the
# same way.
readonly JQ_DEFS='
  def short_id: .[0:10];
  def is_stop: . as $s | ($stops | index($s)) != null;
  def chat: [(.messages // [])[] | select(.kind != "tool_call")] | sort_by(.created_at);
  def msg: {message_id: .id, kind, from: .owner_type, text, created_at};
  def prs: [(.pull_requests // [])[] | {repository, number, title, url, status, checks}];
'

# Templates live in assets/templates; their metadata lives here so `template
# list` answers the same way every time, whatever the files contain.
template_catalog() {
  jq -n '[
    {name: "feature", wish_type: "feature", used_with: "create",
     use_when: "New work with nothing done locally: new behaviour, refactors, chores, docs."},
    {name: "bug-fix", wish_type: "bug_fix", used_with: "create",
     use_when: "Fixing broken behaviour, with nothing done locally."},
    {name: "away-complete", wish_type: "feature or bug_fix, by what the changes do", used_with: "away",
     use_when: "Local changes are finished: FORGE only opens the pull request."},
    {name: "away-continue", wish_type: "feature or bug_fix, by what the changes do", used_with: "away",
     use_when: "Local changes are partial: FORGE finishes the work from where it stopped."}
  ]'
}

cmd_template() {
  [[ $# -gt 0 ]] || usage_error "template needs a subcommand: list or new"
  local sub="$1"; shift
  case "$sub" in
    list)
      [[ $# -eq 0 ]] || usage_error "template list takes no arguments"
      need_jq
      jq -n --argjson t "$(template_catalog)" --arg marker "$FILL_MARKER" \
        '{ok: true, fill_marker: $marker, templates: $t}'
      ;;
    new)
      local name="" out="" force=0
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --out) require_value "$@"; out="$2"; shift 2 ;;
          --force) force=1; shift ;;
          -*) usage_error "unknown template option: $1" ;;
          *) [[ -z "$name" ]] || usage_error "template new takes one name"; name="$1"; shift ;;
        esac
      done
      need_jq
      [[ -n "$name" ]] || usage_error "template new needs a name (see: $PROG template list)"
      local meta
      meta="$(template_catalog | jq -c --arg n "$name" '.[] | select(.name == $n)')"
      [[ -n "$meta" ]] || usage_error "unknown template: $name (see: $PROG template list)"
      local src="$TEMPLATE_DIR/$name.md"
      [[ -s "$src" ]] || fail 2 missing_dependency "template file is missing: $src"
      if [[ -z "$out" ]]; then
        out="$(mktemp "$(tmp_root)/wish-$name.XXXXXX")"
        mv "$out" "$out.md"
        out="$out.md"
      elif [[ -s "$out" && "$force" -eq 0 ]]; then
        usage_error "refusing to overwrite $out; pass --force or another --out"
      fi
      cp "$src" "$out"
      jq --arg path "$out" --arg marker "$FILL_MARKER" \
        '{ok: true} + . + {path: $path, fill_marker: $marker}' <<<"$meta"
      ;;
    *) usage_error "unknown template subcommand: $sub (use list or new)" ;;
  esac
}

# Refuse to send an instruction that still holds template placeholders: a
# FORGE agent would treat them as the request, and the run would be wasted.
check_filled() {
  local file="$1" lines
  lines="$(grep -n -F "$FILL_MARKER" "$file" || true)"
  [[ -z "$lines" ]] && return 0
  fail 8 unfilled_template \
    "the instruction still has template placeholders ($FILL_MARKER ...). Replace or delete every one, then retry" \
    "" "$(jq -R -s -c 'split("\n") | map(select(length > 0)) | {unfilled: .}' <<<"$lines")"
}

cmd_preflight() {
  need_tools
  if run_forge status; then
    jq --arg cli "$POLARIS" '{ok: true, signed_in: true, polaris_cli: $cli,
      user: (.user // null), base_url, expires_at: (.expires_at // null),
      note: "FORGE sessions really end about 1 hour after login, whatever expires_at says"}' <<<"$FORGE_OUT"
    return 0
  fi
  if jq -e 'has("signed_in")' >/dev/null 2>&1 <<<"$FORGE_OUT"; then
    fail 10 auth "Not signed in to FORGE, or the session expired"
  fi
  fail_forge
}

cmd_login() {
  local timeout="5m"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --timeout) require_value "$@"; timeout="$2"; shift 2 ;;
      *) usage_error "unknown login option: $1" ;;
    esac
  done
  need_tools
  # Login is interactive (a Chrome window for Okta), so its own output goes to
  # stderr for the human, and stdout stays reserved for the JSON result.
  if ! "$POLARIS" forge login --timeout "$timeout" >&2; then
    fail 10 auth "polaris-cli forge login did not complete. The user must finish the Okta sign-in in the Chrome window before the timeout ($timeout)"
  fi
  cmd_preflight
}

cmd_repos() {
  local query="" type="github" limit=20
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --type) require_value "$@"; type="$2"; shift 2 ;;
      --limit) require_value "$@"; require_int "$1" "$2"; limit="$2"; shift 2 ;;
      -*) usage_error "unknown repos option: $1" ;;
      *) [[ -z "$query" ]] || usage_error "repos takes one query"; query="$1"; shift ;;
    esac
  done
  [[ -n "$query" ]] || usage_error "repos needs a query"
  need_tools
  run_forge repo search "$query" --type "$type" --limit "$limit" || fail_forge
  jq --arg type "$type" '{ok: true, repository_type: $type, repositories: (.repositories // [])}' <<<"$FORGE_OUT"
}

# Check every repo against FORGE's own search, because a repo FORGE cannot see
# makes create fail with an unhelpful "400 invalid_request".
verify_repos() {
  local type="$1"; shift
  local repo
  for repo in "$@"; do
    run_forge repo search "${repo##*/}" --type "$type" --limit 100 || fail_forge
    if ! jq -e --arg r "$repo" 'any((.repositories // [])[]; . == $r)' >/dev/null <<<"$FORGE_OUT"; then
      fail 7 unknown_repo "FORGE cannot work in $repo ($type). Search with: $PROG repos ${repo##*/}. Public repos and repos outside the snyk org are not supported."
    fi
  done
}

cmd_create() {
  local type="" repo_type="github" text="" file="" key="" verify=1 fill_check=1
  local -a repos=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --type|-t) require_value "$@"; type="$2"; shift 2 ;;
      --repo|-r) require_value "$@"; repos+=("$2"); shift 2 ;;
      --repo-type) require_value "$@"; repo_type="$2"; shift 2 ;;
      --text) require_value "$@"; text="$2"; shift 2 ;;
      --file|-f) require_value "$@"; file="$2"; shift 2 ;;
      --idempotency-key) require_value "$@"; key="$2"; shift 2 ;;
      --no-verify-repos) verify=0; shift ;;
      --skip-fill-check) fill_check=0; shift ;;
      *) usage_error "unknown create option: $1" ;;
    esac
  done
  [[ "$type" == "feature" || "$type" == "bug_fix" ]] || usage_error "--type must be feature or bug_fix"
  [[ "$repo_type" == "github" || "$repo_type" == "gitlab" ]] || usage_error "--repo-type must be github or gitlab"
  [[ ${#repos[@]} -gt 0 ]] || usage_error "give at least one --repo OWNER/NAME"
  [[ -n "$text" || -n "$file" ]] || usage_error "give the instruction with --file or --text"
  [[ -z "$text" || -z "$file" ]] || usage_error "use --file or --text, not both"
  [[ -z "$file" || "$file" == "-" || -s "$file" ]] || usage_error "instruction file is missing or empty: $file"
  need_tools

  # Always hand polaris-cli a file: --text and stdin are saved first, so every
  # instruction gets the same placeholder check and the same transport.
  if [[ -n "$text" || "$file" == "-" ]]; then
    local saved
    saved="$(mktemp "$(tmp_root)/wish-instruction.XXXXXX")"
    if [[ -n "$text" ]]; then printf '%s\n' "$text" >"$saved"; else cat >"$saved"; fi
    [[ -s "$saved" ]] || usage_error "the instruction on stdin is empty"
    file="$saved"
  fi
  [[ "$fill_check" -eq 0 ]] || check_filled "$file"

  local -a args=(wish create --type "$type" --repo-type "$repo_type")
  local repo
  for repo in "${repos[@]}"; do
    [[ "$repo" == */* ]] || usage_error "repository must be OWNER/NAME, got: $repo"
    args+=(--repo "$repo")
  done
  [[ "$verify" -eq 0 ]] || verify_repos "$repo_type" "${repos[@]}"

  # Generate the key here rather than letting polaris-cli do it, so it is in
  # the output of every attempt and a retry can never submit a second Wish.
  [[ -n "$key" ]] || key="$(new_uuid)"
  args+=(--idempotency-key "$key" --file "$file")

  run_forge "${args[@]}" || fail_forge "$key"
  jq --arg key "$key" '{ok: true, id, short_id: .id[0:10], url, short_url, idempotency_key: $key}' <<<"$FORGE_OUT"
}

cmd_reply() {
  local id="" text="" file="" key=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --text) require_value "$@"; text="$2"; shift 2 ;;
      --file|-f) require_value "$@"; file="$2"; shift 2 ;;
      --idempotency-key) require_value "$@"; key="$2"; shift 2 ;;
      -*) usage_error "unknown reply option: $1" ;;
      *) [[ -z "$id" ]] || usage_error "reply takes one wish id"; id="$1"; shift ;;
    esac
  done
  [[ -n "$id" ]] || usage_error "reply needs a wish id"
  [[ -n "$text" || -n "$file" ]] || usage_error "give the message with --file or --text"
  [[ -z "$text" || -z "$file" ]] || usage_error "use --file or --text, not both"
  [[ -z "$file" || "$file" == "-" || -s "$file" ]] || usage_error "message file is missing or empty: $file"
  need_tools
  [[ -n "$key" ]] || key="$(new_uuid)"
  local -a args=(wish reply "$id" --idempotency-key "$key")
  if [[ -n "$file" ]]; then args+=(--file "$file"); else args+=(--text "$text"); fi
  run_forge "${args[@]}" || fail_forge "$key"
  jq --arg key "$key" '{ok: true, message_id: .id, wish_id, created_at, idempotency_key: $key}' <<<"$FORGE_OUT"
}

cmd_get() {
  local id="" last=5
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --last|-n) require_value "$@"; require_int "$1" "$2"; last="$2"; shift 2 ;;
      -*) usage_error "unknown get option: $1" ;;
      *) [[ -z "$id" ]] || usage_error "get takes one wish id"; id="$1"; shift ;;
    esac
  done
  [[ -n "$id" ]] || usage_error "get needs a wish id"
  need_tools
  run_forge wish get "$id" --last 0 || fail_forge
  jq --argjson stops "$STOP_STATES" --argjson last "$last" --arg base "$SHORT_LINK_BASE" "$JQ_DEFS"'
    {
      ok: true, id, short_id: (.id | short_id), short_url: ($base + (.id | short_id)),
      name, type, status,
      stop: (.status | is_stop), needs_reply: (.status == "waiting_for_input"),
      owner_name, repository_type, repositories,
      ticket: (if .ticket then {key: .ticket.key, url: .ticket.url, status: .ticket.status} else null end),
      pull_requests: prs,
      agents: [(.agents // [])[] | {state, activity}],
      agent_url, created_at, updated_at,
      messages: (if $last == 0 then [] else (chat | .[-$last:] | map(msg)) end)
    }' <<<"$FORGE_OUT"
}

cmd_list() {
  local -a args=(wish list)
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --status) require_value "$@"; args+=(--status "$2"); shift 2 ;;
      --query|-q) require_value "$@"; args+=(--query "$2"); shift 2 ;;
      --limit|-n) require_value "$@"; require_int "$1" "$2"; args+=(--limit "$2"); shift 2 ;;
      --cursor) require_value "$@"; args+=(--cursor "$2"); shift 2 ;;
      --all) args+=(--all); shift ;;
      *) usage_error "unknown list option: $1" ;;
    esac
  done
  need_tools
  run_forge "${args[@]}" || fail_forge
  jq --argjson stops "$STOP_STATES" --arg base "$SHORT_LINK_BASE" "$JQ_DEFS"'
    {
      ok: true,
      wishes: [(.wishes // [])[] | {
        id, short_id: (.id | short_id), short_url: ($base + (.id | short_id)),
        name, type, status, stop: (.status | is_stop), needs_reply: (.status == "waiting_for_input"),
        owner_name, created_at, updated_at
      }],
      next_cursor: (.next_cursor // null)
    }' <<<"$FORGE_OUT"
}

cmd_messages() {
  local id="" last=20 tools=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --last|-n) require_value "$@"; require_int "$1" "$2"; last="$2"; shift 2 ;;
      --tool-calls) tools=1; shift ;;
      -*) usage_error "unknown messages option: $1" ;;
      *) [[ -z "$id" ]] || usage_error "messages takes one wish id"; id="$1"; shift ;;
    esac
  done
  [[ -n "$id" ]] || usage_error "messages needs a wish id"
  [[ "$last" -ge 1 ]] || usage_error "--last must be at least 1"
  need_tools
  local -a args=(wish messages "$id" --last "$last")
  [[ "$tools" -eq 0 ]] || args+=(--tool-calls)
  run_forge "${args[@]}" || fail_forge
  jq --argjson tools "$tools" "$JQ_DEFS"'
    {
      ok: true, wish_id,
      messages: ([(.messages // [])[] | select($tools == 1 or .kind != "tool_call")] | sort_by(.created_at) | map(msg))
    }' <<<"$FORGE_OUT"
}

cmd_set_status() {
  local action="$1"; shift
  [[ $# -eq 1 && "$1" != -* ]] || usage_error "$action takes exactly one wish id"
  need_tools
  if [[ "$action" == "terminate" ]]; then
    # polaris-cli refuses to terminate without a TTY unless --yes is given.
    # The confirmation belongs to the agent and the user, before this call.
    run_forge wish terminate "$1" --yes || fail_forge
  else
    run_forge wish pause "$1" || fail_forge
  fi
  jq '{ok: true, id, status}' <<<"$FORGE_OUT"
}

cmd_metrics() {
  [[ $# -eq 1 && "$1" != -* ]] || usage_error "metrics takes exactly one wish id"
  need_tools
  run_forge wish metrics "$1" || fail_forge
  jq --arg id "$1" '
    (.agents // []) as $a
    | {
        ok: true, id: $id,
        agents: ($a | length),
        turns: ([$a[].turns] | add // 0),
        total_tokens: ([$a[].usage.total_tokens // 0] | add // 0),
        charged_usd: (([$a[].usage.charged_cents // 0] | add // 0) / 100),
        commits: (.commits // null),
        needs_human_entries: (.needs_human_entries // 0),
        owner_messages: ((.owner_messages // []) | length)
      }' <<<"$FORGE_OUT"
}

emit() {
  jq -c --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {at: $at}' <<<"$1"
}

cmd_watch() {
  local interval=60 timeout=540 maxtext=2000
  local -a ids=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --interval) require_value "$@"; require_int "$1" "$2"; interval="$2"; shift 2 ;;
      --timeout) require_value "$@"; require_int "$1" "$2"; timeout="$2"; shift 2 ;;
      --max-text) require_value "$@"; require_int "$1" "$2"; maxtext="$2"; shift 2 ;;
      -*) usage_error "unknown watch option: $1" ;;
      *) ids+=("$1"); shift ;;
    esac
  done
  [[ ${#ids[@]} -gt 0 ]] || usage_error "watch needs at least one wish id"
  [[ "$interval" -ge 5 ]] || usage_error "--interval must be at least 5 seconds"
  need_tools

  # Bash 3.2 (macOS) has no associative arrays, so per-Wish state lives in
  # parallel indexed arrays.
  local -a statuses=() seen=() finished=() finals=()
  local i n=${#ids[@]}
  for ((i = 0; i < n; i++)); do
    statuses[i]=""
    seen[i]="[]"
    finished[i]=0
  done

  local start remaining kind code events line elapsed first
  start="$(date +%s)"
  while :; do
    remaining=0
    for ((i = 0; i < n; i++)); do
      [[ "${finished[i]}" -eq 0 ]] || continue
      if ! run_forge wish get "${ids[i]}" --last 0; then
        read -r kind code <<<"$(classify_forge_error)"
        case "$kind" in
          auth)
            emit "$(jq -n --arg id "${ids[i]}" --arg e "$(forge_error_message)" \
              --arg hint "Run: $PROG login, then run watch again" \
              '{event: "auth_required", id: $id, error: $e, hint: $hint}')"
            exit 10 ;;
          ambiguous_id|not_found)
            emit "$(jq -n --arg id "${ids[i]}" --arg k "$kind" --arg e "$(forge_error_message)" \
              '{event: "error", id: $id, kind: $k, fatal: true, error: $e}')"
            finished[i]=1
            finals+=("$(jq -n --arg id "${ids[i]}" --arg k "$kind" '{id: $id, status: null, error: $k}')")
            continue ;;
          *)
            # A transient failure (network blip, 5xx) must not end a long
            # watch, so report it and try again on the next poll.
            emit "$(jq -n --arg id "${ids[i]}" --arg k "$kind" --arg e "$(forge_error_message)" \
              '{event: "error", id: $id, kind: $k, fatal: false, error: $e}')"
            remaining=$((remaining + 1))
            continue ;;
        esac
      fi

      # A Wish's first successful poll is its snapshot, even when earlier polls
      # failed, so state is tracked per Wish rather than per loop.
      first=0
      [[ -n "${statuses[i]}" ]] || first=1
      events="$(jq -c --argjson stops "$STOP_STATES" --arg base "$SHORT_LINK_BASE" \
        --arg prev "${statuses[i]}" --argjson seen "${seen[i]}" \
        --argjson first "$first" --argjson maxtext "$maxtext" "$JQ_DEFS"'
        def cut: if $maxtext > 0 and (.text | length) > $maxtext
                 then .text = .text[0:$maxtext] | .truncated = true
                 else .truncated = false end;
        . as $w
        | ($w | chat) as $msgs
        | {id: $w.id, short_id: ($w.id | short_id)} as $ref
        | (if $first == 1 then
             ($ref + {event: "snapshot", short_url: ($base + ($w.id | short_id)), name: $w.name, status: $w.status}),
             ($msgs | last // empty | $ref + {event: "message"} + (msg | cut))
           else
             ($msgs[] | select(.id as $mid | any($seen[]; . == $mid) | not) | $ref + {event: "message"} + (msg | cut)),
             (if $w.status != $prev then $ref + {event: "status", from: $prev, to: $w.status} else empty end)
           end),
          (if ($w.status | is_stop) then
             $ref + {event: "stop", status: $w.status, needs_reply: ($w.status == "waiting_for_input"),
                     short_url: ($base + ($w.id | short_id)), pull_requests: ($w | prs)}
           else empty end)
        ' <<<"$FORGE_OUT")"
      while IFS= read -r line; do
        [[ -n "$line" ]] && emit "$line"
      done <<<"$events"

      statuses[i]="$(jq -r '.status' <<<"$FORGE_OUT")"
      seen[i]="$(jq -c '[(.messages // [])[].id]' <<<"$FORGE_OUT")"
      if jq -e --argjson stops "$STOP_STATES" '.status as $s | ($stops | index($s)) != null' >/dev/null <<<"$FORGE_OUT"; then
        finished[i]=1
        finals+=("$(jq -c '{id, status, needs_reply: (.status == "waiting_for_input")}' <<<"$FORGE_OUT")")
      else
        remaining=$((remaining + 1))
      fi
    done

    if [[ "$remaining" -eq 0 ]]; then
      emit "$(printf '%s\n' ${finals[@]+"${finals[@]}"} | jq -s '{event: "done", wishes: .}')"
      exit 0
    fi

    elapsed=$(( $(date +%s) - start ))
    if [[ "$timeout" -gt 0 && $((elapsed + interval)) -gt "$timeout" ]]; then
      local running=()
      for ((i = 0; i < n; i++)); do
        [[ "${finished[i]}" -eq 1 ]] || running+=("$(jq -n --arg id "${ids[i]}" --arg s "${statuses[i]}" '{id: $id, status: $s}')")
      done
      emit "$(printf '%s\n' "${running[@]}" | jq -s --argjson secs "$elapsed" \
        '{event: "timeout", elapsed_seconds: $secs, running: ., hint: "run watch again to keep following"}')"
      exit 20
    fi
    sleep "$interval"
  done
}

# Can `gh` answer for GitHub pull requests? It needs to be installed and
# signed in; when it is not, the monitor keeps using FORGE's PR data.
gh_usable() {
  command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1
}

# Replace FORGE's view of each GitHub PR with GitHub's own, read through `gh`.
# FORGE refreshes PR status on its own schedule, so a merge or a failing check
# can take a while to show there; GitHub is the source of truth. Reads the
# Wish JSON on stdin and prints it back with `status`, `checks` and
# `status_source` set per PR. A PR gh cannot read keeps FORGE's values.
enrich_prs_with_gh() {
  local wish url view out
  wish="$(cat)"
  out="$wish"
  while IFS= read -r url; do
    [[ -n "$url" ]] || continue
    view="$(gh pr view "$url" --json state,statusCheckRollup 2>/dev/null)" || continue
    out="$(jq -c --arg url "$url" --argjson v "$view" '
      ($v.statusCheckRollup // []) as $checks
      | ($checks | map(
          if .__typename == "StatusContext" then (.state // "" | ascii_upcase)
          elif (.status // "" | ascii_upcase) != "COMPLETED" then "PENDING"
          else (.conclusion // "" | ascii_upcase) end)) as $states
      | (if ($states | length) == 0 then ""
         elif any($states[]; . == "FAILURE" or . == "ERROR" or . == "TIMED_OUT"
                  or . == "CANCELLED" or . == "ACTION_REQUIRED" or . == "STARTUP_FAILURE") then "failing"
         elif all($states[]; . == "SUCCESS" or . == "NEUTRAL" or . == "SKIPPED") then "passing"
         else "pending" end) as $bucket
      | .pull_requests = [(.pull_requests // [])[]
          | if .url == $url then
              .status = ($v.state | ascii_downcase) | .checks = $bucket | .status_source = "gh"
            else . end]' <<<"$out")"
  done < <(jq -r '(.pull_requests // [])[] | .url // empty | select(test("^https://github\\.com/[^/]+/[^/]+/pull/[0-9]+"))' <<<"$wish")
  printf '%s\n' "$out"
}

monitor_state_dir() {
  local dir="${WISH_IT_AWAY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/wish-it-away/monitor}"
  mkdir -p "$dir"
  printf '%s\n' "$dir"
}

# Turn one poll of a Wish, plus the state saved after the previous poll, into
# the milestone events the user should hear about. The saved state is what
# makes a restarted monitor stay quiet about milestones it already reported.
readonly JQ_MILESTONES='
  def lc: (. // "") | ascii_downcase;
  def checks_bucket: lc as $c
    | if $c == "" then "none"
      elif ($c | test("fail|error|cancel")) then "failing"
      elif ($c | test("pass|success")) then "passing"
      else "pending" end;
  def pr_key: "\(.repository)#\(.number // .url)";
  def pr_ref: "\(.repository)#\(.number // "?")";
  def pr_final: (.status == "merged" or .status == "closed");
  def ended_states: ["completed","cancelled","wont_do","duplicate","archived","terminated"];

  . as $w
  | ($w.id[0:10]) as $short
  | ($base + $short) as $link
  | ([($w.pull_requests // [])[] | {key: pr_key, value: {
        repository, number, title, url,
        status: (.status | lc), checks: (.checks | checks_bucket), source: (.status_source // "forge")}}] | from_entries) as $prs
  | {status: $w.status, prs: $prs} as $now
  | ($prev // {status: "", prs: {}}) as $before
  | {id: $w.id, short_id: $short, short_url: $link, name: $w.name} as $ref
  | [
      (if $prev == null then
         $ref + {event: "started", status: $w.status, pull_requests: [$prs[]],
                 title: "Monitoring \($short)", message: $w.name}
       else empty end),
      (if $now.status != $before.status then
         if $now.status == "waiting_for_input" then
           ([($w.messages // [])[] | select(.kind != "tool_call" and .owner_type != "person")]
            | sort_by(.created_at) | last | .text // "") as $q
           | $ref + {event: "needs_reply", question: $q,
                     title: "FORGE needs your reply: \($short)",
                     message: (if $q == "" then $w.name else $q[0:200] end)}
         elif $now.status == "blocked" then
           $ref + {event: "wish_blocked", title: "FORGE Wish blocked: \($short)", message: $w.name}
         elif $now.status == "completed" then
           $ref + {event: "wish_completed", pull_requests: [$prs[]],
                   title: "FORGE Wish completed: \($short)",
                   message: (if ($prs | length) == 0 then "No pull request. \($w.name)"
                             else "\($prs | length) pull request(s) to review. \($w.name)" end)}
         elif (ended_states | index($now.status)) != null then
           $ref + {event: "wish_ended", status: $now.status,
                   title: "FORGE Wish \($now.status): \($short)", message: $w.name}
         else empty end
       else empty end),
      ($prs | to_entries[] | .key as $k | .value as $pr | ($before.prs[$k] // null) as $old
        | ($ref + {pull_request: $pr}) as $pref
        | if $old == null and ($pr.status == "merged") then
            $pref + {event: "pr_merged", title: "PR merged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $old == null and ($pr.status == "closed") then
            $pref + {event: "pr_closed", title: "PR closed unmerged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $old == null then
            $pref + {event: "pr_opened", title: "PR opened: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $pr.status != $old.status and $pr.status == "merged" then
            $pref + {event: "pr_merged", title: "PR merged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $pr.status != $old.status and $pr.status == "closed" then
            $pref + {event: "pr_closed", title: "PR closed unmerged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          else empty end,
          (if ($pr | pr_final | not) and $pr.checks != ($old.checks // "none") then
             if $pr.checks == "failing" then
               $pref + {event: "pr_checks_failing", title: "PR checks failing: \($pr | pr_ref)", message: ($pr.title // $w.name)}
             elif $pr.checks == "passing" then
               $pref + {event: "pr_checks_passing", title: "PR checks passing: \($pr | pr_ref)", message: ($pr.title // $w.name)}
             else empty end
           else empty end)
      ),
      (if (ended_states | index($now.status)) != null and all($prs[]; pr_final) then
         $ref + {event: "final", status: $now.status, pull_requests: [$prs[]],
                 title: "Done monitoring \($short)",
                 message: (if ($prs | length) == 0 then "Wish \($now.status), no pull request"
                           elif all($prs[]; .status == "merged") then "Every pull request merged"
                           else "Every pull request merged or closed" end)}
       else empty end)
    ]
  | {state: $now, events: .}
'

cmd_monitor() {
  local id="" interval=60 timeout=0 once=0 cleanup=1 dir="" pr_source="auto"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --interval) require_value "$@"; require_int "$1" "$2"; interval="$2"; shift 2 ;;
      --timeout) require_value "$@"; require_int "$1" "$2"; timeout="$2"; shift 2 ;;
      --pr-source) require_value "$@"; pr_source="$2"; shift 2 ;;
      --once) once=1; shift ;;
      --no-cleanup) cleanup=0; shift ;;
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      -*) usage_error "unknown monitor option: $1" ;;
      *) [[ -z "$id" ]] || usage_error "monitor follows one wish; start one monitor per wish"; id="$1"; shift ;;
    esac
  done
  [[ -n "$id" ]] || usage_error "monitor needs a wish id"
  [[ "$interval" -ge 5 ]] || usage_error "--interval must be at least 5 seconds"
  [[ -z "$dir" ]] || cd "$dir" 2>/dev/null || usage_error "cannot enter directory: $dir"
  need_tools

  # Read PR status from GitHub through gh when it can, because FORGE refreshes
  # it on its own schedule and a merge or failing check can lag there.
  local use_gh=0
  case "$pr_source" in
    auto) ! gh_usable || use_gh=1 ;;
    gh) gh_usable || fail 2 missing_dependency "--pr-source gh needs gh installed and signed in (gh auth login)"; use_gh=1 ;;
    forge) ;;
    *) usage_error "--pr-source must be auto, gh or forge" ;;
  esac

  local state_dir state_file lock full_id="" start elapsed rc kind code result events state line
  state_dir="$(monitor_state_dir)"
  start="$(date +%s)"

  while :; do
    rc=0
    run_forge wish get "$id" --last 0 || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      read -r kind code <<<"$(classify_forge_error)"
      case "$kind" in
        auth)
          # The monitor cannot sign in by itself, so this ends it like a
          # milestone: without it the user would silently stop hearing news.
          emit "$(jq -n --arg id "${full_id:-$id}" --arg e "$(forge_error_message)" \
            --arg hint "Run: $PROG login, then start the monitor again" \
            '{event: "auth_required", id: $id, error: $e, hint: $hint}')"
          exit 10 ;;
        ambiguous_id|not_found) fail_forge ;;
        *)
          emit "$(jq -n --arg id "${full_id:-$id}" --arg k "$kind" --arg e "$(forge_error_message)" \
            '{event: "error", id: $id, kind: $k, fatal: false, error: $e}')" ;;
      esac
    else
      if [[ -z "$full_id" ]]; then
        full_id="$(jq -r .id <<<"$FORGE_OUT")"
        state_file="$state_dir/$full_id.json"
        lock="$state_dir/$full_id.lock"
        # One monitor per Wish, so a sub-agent and a background job started
        # for the same Wish cannot report the same milestone twice.
        if ! mkdir "$lock" 2>/dev/null; then
          local holder
          holder="$(cat "$lock/pid" 2>/dev/null || true)"
          if [[ -n "$holder" ]] && kill -0 "$holder" 2>/dev/null; then
            fail 23 already_monitored "another monitor (pid $holder) is already following $full_id"
          fi
          rm -rf "$lock"
          mkdir "$lock"
        fi
        printf '%s\n' "$$" >"$lock/pid"
        trap 'rm -rf "'"$lock"'"' EXIT
      fi

      local prev='null' wish_json="$FORGE_OUT"
      [[ ! -s "$state_file" ]] || prev="$(cat "$state_file")"
      [[ "$use_gh" -eq 0 ]] || wish_json="$(enrich_prs_with_gh <<<"$wish_json")"
      result="$(jq -c --argjson prev "$prev" --arg base "$SHORT_LINK_BASE" "$JQ_MILESTONES" <<<"$wish_json")"
      state="$(jq -c .state <<<"$result")"
      events="$(jq -c '.events[]' <<<"$result")"
      printf '%s\n' "$state" >"$state_file"

      local reported=0 finished=0 all_merged
      all_merged="$(jq -r '(.prs | length) > 0 and all(.prs[]; .status == "merged")' <<<"$state")"
      while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        case "$(jq -r .event <<<"$line")" in
          final) finished=1 ;;
          started) ;;
          *) reported=1 ;;
        esac
        emit "$line"
        # Every PR merged means the work is safe on the remote, so the stash
        # `away` left behind can go. cleanup re-checks this itself.
        if [[ "$cleanup" -eq 1 && "$all_merged" == "true" && "$(jq -r .event <<<"$line")" == "pr_merged" ]]; then
          local cleaned crc=0
          cleaned="$(bash "$SELF" cleanup --wish "$full_id")" || crc=$?
          if [[ "$crc" -eq 0 ]] && jq -e '(.dropped | length) > 0' >/dev/null <<<"$cleaned"; then
            line="$(jq -c --arg id "$full_id" '{event: "stash_dropped", id: $id, dropped,
              title: "Local stash dropped", message: "The PR merged, so the stashed local copy of \($id[0:10]) is gone"}' <<<"$cleaned")"
            emit "$line"
          fi
        fi
      done <<<"$events"

      if [[ "$finished" -eq 1 ]]; then
        rm -f "$state_file"
        exit 0
      fi
      if [[ "$once" -eq 1 && "$reported" -eq 1 ]]; then
        exit 22
      fi
    fi

    elapsed=$(( $(date +%s) - start ))
    if [[ "$timeout" -gt 0 && $((elapsed + interval)) -gt "$timeout" ]]; then
      emit "$(jq -n --arg id "${full_id:-$id}" --argjson secs "$elapsed" \
        '{event: "timeout", id: $id, elapsed_seconds: $secs, hint: "start the monitor again; it remembers what it already reported"}')"
      exit 20
    fi
    sleep "$interval"
  done
}

# Print a sub-step's JSON result unchanged and exit with its code, so a caller
# of `away` or `cleanup` sees the same failure documents as the sub-step's.
propagate() {
  printf '%s\n' "$1"
  exit "$2"
}

cmd_away() {
  local type="" instruction="" key="" repo="" repo_type="" dir="" max_bytes=""
  local include_sensitive=0 keep_local=0 dry_run=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --type|-t) require_value "$@"; type="$2"; shift 2 ;;
      --file|-f) require_value "$@"; instruction="$2"; shift 2 ;;
      --repo|-r) require_value "$@"; repo="$2"; shift 2 ;;
      --repo-type) require_value "$@"; repo_type="$2"; shift 2 ;;
      --idempotency-key) require_value "$@"; key="$2"; shift 2 ;;
      --max-bytes) require_value "$@"; require_int "$1" "$2"; max_bytes="$2"; shift 2 ;;
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      --include-sensitive) include_sensitive=1; shift ;;
      --keep-local) keep_local=1; shift ;;
      --dry-run) dry_run=1; shift ;;
      *) usage_error "unknown away option: $1" ;;
    esac
  done
  [[ "$type" == "feature" || "$type" == "bug_fix" ]] || usage_error "--type must be feature or bug_fix"
  [[ -n "$instruction" ]] || usage_error "give the instruction with --file"
  [[ "$instruction" == /* ]] || instruction="$PWD/$instruction"
  [[ -s "$instruction" ]] || usage_error "instruction file is missing or empty: $instruction"
  need_jq
  check_filled "$instruction"
  [[ -z "$repo" || "$repo" == */* ]] || usage_error "repository must be OWNER/NAME, got: $repo"
  [[ -z "$dir" ]] || cd "$dir" 2>/dev/null || usage_error "cannot enter directory: $dir"
  need_tools

  local workdir meta rc=0
  workdir="$(mktemp -d "$(tmp_root)/wish-it-away.XXXXXX")"
  local -a capture_args=(capture --out "$workdir")
  [[ "$include_sensitive" -eq 0 ]] || capture_args+=(--include-sensitive)
  [[ -z "$max_bytes" ]] || capture_args+=(--max-bytes "$max_bytes")
  meta="$(bash "$CHANGESET" "${capture_args[@]}")" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$meta" "$rc"
  printf '%s\n' "$meta" >"$workdir/meta.json"

  [[ -n "$repo" ]] || repo="$(jq -r '.repository // empty' <<<"$meta")"
  [[ -n "$repo_type" ]] || repo_type="$(jq -r '.repository_type // "github"' <<<"$meta")"
  [[ -n "$repo" ]] || fail 7 unknown_repo "could not tell the repository from the git remote; pass --repo OWNER/NAME"

  local composed
  composed="$(bash "$CHANGESET" compose --meta "$workdir/meta.json" --instruction "$instruction" --out "$workdir/wish.md")" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$composed" "$rc"

  local summary
  summary="$(jq -c --arg repo "$repo" --arg type "$repo_type" '{
      repository: $repo, repository_type: $type, base_sha, base_branch, base_is_tip,
      file_count, files, insertions, deletions, binary_files, bytes, sha256, patch_path
    }' <<<"$meta")"

  if [[ "$dry_run" -eq 1 ]]; then
    jq -n --argjson c "$summary" --arg body "$workdir/wish.md" \
      '{ok: true, dry_run: true, body_path: $body, changeset: $c}'
    return 0
  fi

  # The instruction was checked above; the appended patch may legitimately
  # contain the placeholder marker (for example when it edits these templates).
  local -a create_args=(create --type "$type" --repo "$repo" --repo-type "$repo_type" --file "$workdir/wish.md" --skip-fill-check)
  [[ -z "$key" ]] || create_args+=(--idempotency-key "$key")
  local created
  created="$(bash "$SELF" "${create_args[@]}")" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$(jq -c --arg body "$workdir/wish.md" '. + {body_path: $body}' <<<"$created")" "$rc"

  # The Wish now owns the work. Stash it, so the user does not keep editing the
  # same change in two places, but keep it recoverable until the PR merges.
  local wish_id local_state stashed
  wish_id="$(jq -r .id <<<"$created")"
  if [[ "$keep_local" -eq 1 ]]; then
    local_state='{"stashed": false, "reason": "--keep-local"}'
  else
    stashed="$(bash "$CHANGESET" stash --wish-id "$wish_id" --expect-sha256 "$(jq -r .sha256 <<<"$meta")")" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
      local_state="$(jq -c '{stashed: true, stash_sha, message, restore}' <<<"$stashed")"
    else
      local_state="$(jq -c '{stashed: false, error: .error, kind: .kind}' <<<"$stashed")"
    fi
  fi
  jq --argjson c "$summary" --argjson l "$local_state" --arg body "$workdir/wish.md" \
    '. + {changeset: $c, local: $l, body_path: $body}' <<<"$created"
}

# Drop the stashes `away` made once their Wish's pull requests are all merged.
# Anything else is kept and reported, because the stash may be the only copy
# of the work if the Wish ended without a merged PR.
cmd_cleanup() {
  local wish="" dir="" dry_run=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --wish) require_value "$@"; wish="$2"; shift 2 ;;
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      --dry-run) dry_run=1; shift ;;
      *) usage_error "unknown cleanup option: $1" ;;
    esac
  done
  [[ -z "$dir" ]] || cd "$dir" 2>/dev/null || usage_error "cannot enter directory: $dir"
  need_tools

  local stashes rc=0
  stashes="$(bash "$CHANGESET" stashes)" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$stashes" "$rc"

  local -a dropped=() kept=()
  local entry id sha got dropped_json
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    id="$(jq -r .wish_id <<<"$entry")"
    sha="$(jq -r .sha <<<"$entry")"
    if [[ -n "$wish" && "$id" != "$wish"* && "$wish" != "$id"* ]]; then
      continue
    fi
    rc=0
    got="$(bash "$SELF" get "$id" --last 0)" || rc=$?
    case "$rc" in
      0) ;;
      10) propagate "$got" 10 ;;
      *)
        kept+=("$(jq -n --arg id "$id" --arg sha "$sha" --arg e "$(jq -r '.error // "unknown error"' <<<"$got")" \
          '{wish_id: $id, stash_sha: $sha, reason: "could not read the Wish: \($e)"}')")
        continue ;;
    esac
    if jq -e '(.pull_requests | length) > 0 and all(.pull_requests[]; (.status // "" | ascii_downcase) == "merged")' >/dev/null <<<"$got"; then
      if [[ "$dry_run" -eq 1 ]]; then
        dropped+=("$(jq -n --arg id "$id" --arg sha "$sha" '{wish_id: $id, stash_sha: $sha, would_drop: true}')")
      else
        rc=0
        dropped_json="$(bash "$CHANGESET" drop --wish-id "$id")" || rc=$?
        if [[ "$rc" -eq 0 ]]; then
          dropped+=("$(jq -c '{wish_id, stash_sha}' <<<"$dropped_json")")
        else
          kept+=("$(jq -n --arg id "$id" --arg sha "$sha" --arg e "$(jq -r .error <<<"$dropped_json")" \
            '{wish_id: $id, stash_sha: $sha, reason: "drop failed: \($e)"}')")
        fi
      fi
    else
      kept+=("$(jq -c --arg sha "$sha" '{wish_id: .id, short_url, status, stash_sha: $sha,
        pull_requests: [.pull_requests[] | {url, status}],
        reason: (if (.pull_requests | length) == 0 and .stop then
                   "the Wish ended (\(.status)) without a pull request; restore with: git stash apply \($sha)"
                 elif (.pull_requests | length) == 0 then "no pull request yet"
                 else "pull request not merged yet" end)}' <<<"$got")")
    fi
  done < <(jq -c '.stashes[]' <<<"$stashes")

  local dry=false
  [[ "$dry_run" -eq 0 ]] || dry=true
  jq -n --argjson dry "$dry" \
    --argjson dropped "$(printf '%s\n' ${dropped[@]+"${dropped[@]}"} | jq -s .)" \
    --argjson kept "$(printf '%s\n' ${kept[@]+"${kept[@]}"} | jq -s .)" \
    '{ok: true, dry_run: $dry, dropped: $dropped, kept: $kept}'
}

main() {
  [[ $# -gt 0 ]] || { usage; exit 1; }
  local sub="$1"; shift
  case "$sub" in
    away) cmd_away "$@" ;;
    template) cmd_template "$@" ;;
    monitor) cmd_monitor "$@" ;;
    cleanup) cmd_cleanup "$@" ;;
    preflight) [[ $# -eq 0 ]] || usage_error "preflight takes no arguments"; cmd_preflight ;;
    login) cmd_login "$@" ;;
    repos) cmd_repos "$@" ;;
    create) cmd_create "$@" ;;
    reply) cmd_reply "$@" ;;
    get) cmd_get "$@" ;;
    list) cmd_list "$@" ;;
    messages) cmd_messages "$@" ;;
    pause) cmd_set_status pause "$@" ;;
    terminate) cmd_set_status terminate "$@" ;;
    metrics) cmd_metrics "$@" ;;
    watch) cmd_watch "$@" ;;
    -h|--help|help) usage ;;
    *) usage_error "unknown subcommand: $sub (try: $PROG help)" ;;
  esac
}

main "$@"
