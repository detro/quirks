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
#        [--repo-type github|gitlab] [--branch NAME] [--commit-message MSG]
#        [--idempotency-key KEY] [-C DIR] [--include-sensitive]
#        [--stay-on-branch] [--dry-run]
#                                   Wish local work away via a git branch:
#                                   if already on a feature branch, commits any
#                                   uncommitted changes and pushes it; if on
#                                   the default branch (or detached HEAD),
#                                   creates a new handover branch, commits, and
#                                   pushes it (never force-pushes). Builds a
#                                   short Wish pointing FORGE at that branch
#                                   (no inline diff), creates the Wish, and
#                                   tracks the branch for cleanup after merge.
#                                   The repository comes from the git remote
#                                   unless --repo. --dry-run inspects and
#                                   builds the Wish body without mutating git
#                                   or calling FORGE. -C runs in DIR.
#   cleanup [--wish ID] [--pr-source auto|gh|glab|forge] [--dry-run] [-C DIR]
#                                   Delete local handover branches created by
#                                   `away` (and any legacy stashes) once all
#                                   PRs of their Wish are merged (checked live
#                                   via gh/glab when available); report the
#                                   rest.
#   template list                   List the Wish templates and when to use
#                                   each one.
#   template new <name> [--out FILE] [--force]
#                                   Copy a template to FILE (default: a new
#                                   temporary file) for the agent to fill.
#                                   `create` and `away` refuse instructions
#                                   that still hold [[FILL: ...]] placeholders.
#   preflight [-C DIR]              Check polaris-cli, the FORGE session, and
#                                   gh and glab. `advice` lists each tool that
#                                   is missing or not signed in, with install_url
#                                   or sign_in_command and whether it matters for
#                                   the repository in DIR (default $PWD).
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
#                                   Steer a Wish or answer its question. Refuses
#                                   a message that still holds [[FILL: ...]].
#   get <wish-id> [--last N]        Compact Wish summary with the last N chat
#                                   messages (default 5, tool calls excluded).
#                                   Includes `table`, the Wish and its PRs as
#                                   Markdown links, ready to paste to the user.
#   list [--status S] [--query Q] [--limit N] [--all] [--cursor C]
#                                   Your Wishes (everyone's with --all).
#   recap <wish-id>... [--pr-source auto|gh|glab|forge]
#                                   One Markdown `table` for several Wishes: the
#                                   Wish and its PRs as links plus a few words on
#                                   each, with the Wishes listed alongside.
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
#   monitor <wish-id> [--once] [--pr-source auto|gh|glab|forge] [--interval SECS]
#           [--timeout SECS] [--no-cleanup] [-C DIR]
#                                   Report one Wish's milestones until it ends
#                                   and every PR is merged or closed:
#                                   needs_reply, wish_blocked, wish_completed,
#                                   wish_ended, pr_opened, pr_checks_failing,
#                                   pr_checks_passing, pr_ready_for_review (green,
#                                   not draft, no review yet; once per PR, see
#                                   review.sh mark), pr_changes_requested,
#                                   pr_feedback, pr_approved (these three need gh
#                                   or glab and carry the reviewer text in `feedback`),
#                                   pr_merged, pr_closed, branch_cleaned,
#                                   stash_dropped, then final. Every event
#                                   carries `table`. Prints JSON
#                                   Lines. --once exits after the first poll
#                                   that reported a milestone, so the agent
#                                   gets a turn to tell the user; that turn is
#                                   the notification. PR status comes from the
#                                   host CLI (gh for GitHub, glab for GitLab) when
#                                   installed and signed in (auto, the default), else from FORGE.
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
#   2   missing dependency (jq or polaris-cli); the output carries the link to get it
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
#   30-37  from changeset.sh, passed through by `away` and `cleanup`: see
#          `changeset.sh help` (no changes, files that look like secrets,
#          not a git repo, push failed, branch/stash not found)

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
    missing_dependency) hint="Tell the user what is missing and where to get it: the install_url of each entry in advice, or the link in the error" ;;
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
    printf '{"ok":false,"kind":"%s","error":"%s"}\n' "$kind" "jq is not installed (get it from $JQ_INSTALL_URL)"
  fi
  exit "$code"
}

usage_error() {
  fail 1 usage "$1"
}

readonly POLARIS_INSTALL_URL='https://github.com/snyk/polaris-cli'
readonly GH_INSTALL_URL='https://cli.github.com'
readonly GLAB_INSTALL_URL='https://gitlab.com/gitlab-org/cli'
readonly JQ_INSTALL_URL='https://jqlang.org/download/'

# One entry of `advice`: what the user should be told about a tool that is
# missing or not signed in, with the link to get it. $1 is polaris_cli, gh or
# glab; $2 is not_installed or not_signed_in; $3 is true when it matters for
# the repository at hand (the others are still listed, so the user knows);
# $4 optionally names the code host, for glab's per-host sign-in.
cli_advice() {
  local tool="$1" problem="$2" relevant="${3:-true}" host="${4:-}"
  local url sign_in effect required=false
  case "$tool" in
    polaris_cli)
      url="$POLARIS_INSTALL_URL"; required=true
      sign_in="$PROG login"
      effect="FORGE is reached only through polaris-cli, so nothing in this skill can reach FORGE without it" ;;
    gh)
      url="$GH_INSTALL_URL"
      sign_in="gh auth login"
      effect="reviews, comments, draft state and fresh check status of GitHub pull requests cannot be read: the monitor falls back to FORGE's PR status, which can lag, and reviewer feedback never reaches FORGE" ;;
    glab)
      url="$GLAB_INSTALL_URL"
      sign_in="glab auth login${host:+ --hostname $host}"
      effect="reviews, comments, draft state and fresh pipeline status of GitLab merge requests cannot be read: the monitor falls back to FORGE's MR status, which can lag, and reviewer feedback never reaches FORGE" ;;
  esac
  jq -nc --arg tool "$tool" --arg problem "$problem" --arg url "$url" --arg sign_in "$sign_in" \
    --arg effect "$effect" --argjson required "$required" --argjson relevant "$relevant" --arg host "$host" \
    '{tool: $tool, problem: $problem, required: $required, relevant: $relevant, effect: $effect}
     + (if $problem == "not_installed" then {install_url: $url} else {sign_in_command: $sign_in} end)
     + (if $host == "" then {} else {host: $host} end)'
}

# Host of the origin remote in the current directory, or nothing: github.com,
# gitlab.com, a self-managed host, whatever the remote URL (https or ssh) says.
origin_host() {
  local url
  url="$(git remote get-url origin 2>/dev/null)" || return 0
  url="${url#*://}"
  url="${url#*@}"
  printf '%s\n' "${url%%[:/]*}"
}

need_jq() {
  command -v jq >/dev/null 2>&1 || fail 2 missing_dependency "jq is not installed. Get it from $JQ_INSTALL_URL"
}

need_tools() {
  need_jq
  command -v "$POLARIS" >/dev/null 2>&1 \
    || fail 2 missing_dependency "polaris-cli not found (looked for: $POLARIS). Get it from $POLARIS_INSTALL_URL" "" \
      "$(jq -n --argjson a "[$(cli_advice polaris_cli not_installed true)]" '{advice: $a}')"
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

# The recap table: one row per pull request (one row for a Wish without any),
# each with the Wish and PR links in Markdown, so the user can click from
# whatever message carries it instead of hunting through the chat.
readonly JQ_RECAP='
  def md_cell: tostring | gsub("[\\r\\n]+"; " ") | gsub("\\|"; "\\|");
  def clip($n): if length > $n then .[0:($n - 3)] + "..." else . end;
  def pr_ref: "\(.repository // "?")#\(.number // "?")";
  def pr_state: [
      ((.status // "") | ascii_downcase),
      ((.checks // "") | ascii_downcase | if . == "" or . == "none" then "" else "checks " + . end)
    ] | map(select(. != "")) | join(", ");
  def recap_rows($id; $name; $base; $prs):
    ($id[0:10]) as $short
    | "[\($short)](\($base)\($short))" as $wish
    | if ($prs | length) == 0 then
        ["| \($wish) | none yet | \(($name // "") | clip(60) | md_cell) |"]
      else
        [$prs[] | "| \($wish) | [\(pr_ref | md_cell)](\(.url)) (\(pr_state)) | \(((.title // $name // "") | clip(60)) | md_cell) |"]
      end;
  def recap_table($rows): (["| Wish | Pull request | What |", "|---|---|---|"] + $rows) | join("\n");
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
     use_when: "Local changes are partial: FORGE finishes the work from where it stopped."},
    {name: "review-feedback", wish_type: null, used_with: "reply",
     use_when: "A reviewer commented on or asked for changes to a pull request: hand the feedback back to FORGE."}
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
  local dir=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      *) usage_error "unknown preflight option: $1" ;;
    esac
  done
  need_jq
  [[ -z "$dir" ]] || cd "$dir" 2>/dev/null || usage_error "cannot enter directory: $dir"

  # Which code host does this repository live on? That decides which of gh and
  # glab matters; with no origin remote, both are reported as relevant.
  local host gh_relevant=true glab_relevant=true
  host="$(origin_host)"
  if [[ -n "$host" ]]; then
    case "$host" in
      *github*) glab_relevant=false ;;
      *) gh_relevant=false ;;
    esac
  fi

  local -a advice=()
  local polaris_ok=true
  if ! command -v "$POLARIS" >/dev/null 2>&1; then
    polaris_ok=false
    advice+=("$(cli_advice polaris_cli not_installed true)")
  fi
  if ! command -v gh >/dev/null 2>&1; then
    advice+=("$(cli_advice gh not_installed "$gh_relevant")")
  elif ! gh auth status >/dev/null 2>&1; then
    advice+=("$(cli_advice gh not_signed_in "$gh_relevant")")
  fi
  if ! glab_installed; then
    advice+=("$(cli_advice glab not_installed "$glab_relevant")")
  elif [[ "$glab_relevant" == "true" && -n "$host" ]] && ! glab_usable "$host"; then
    advice+=("$(cli_advice glab not_signed_in true "$host")")
  elif [[ -z "$host" ]] && ! glab auth status >/dev/null 2>&1; then
    advice+=("$(cli_advice glab not_signed_in "$glab_relevant")")
  fi
  local advice_json
  advice_json="$(printf '%s\n' ${advice[@]+"${advice[@]}"} | jq -s .)"

  if [[ "$polaris_ok" != "true" ]]; then
    fail 2 missing_dependency "polaris-cli not found (looked for: $POLARIS). Get it from $POLARIS_INSTALL_URL" "" \
      "$(jq -n --argjson a "$advice_json" '{advice: $a}')"
  fi
  need_tools
  if run_forge status; then
    jq --arg cli "$POLARIS" --arg host "$host" --argjson advice "$advice_json" '{ok: true, signed_in: true, polaris_cli: $cli,
      user: (.user // null), base_url, expires_at: (.expires_at // null),
      code_host: (if $host == "" then null else $host end),
      advice: $advice,
      note: "FORGE sessions really end about 1 hour after login, whatever expires_at says. Each advice entry names a tool that is missing or not signed in, with install_url or sign_in_command: tell the user, at least for the entries marked relevant"}' <<<"$FORGE_OUT"
    return 0
  fi
  if jq -e 'has("signed_in")' >/dev/null 2>&1 <<<"$FORGE_OUT"; then
    fail 10 auth "Not signed in to FORGE, or the session expired" "" "$(jq -n --argjson a "$advice_json" '{advice: $a}')"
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
  local title
  title="$(awk 'NF { sub(/^#+[[:space:]]*/, ""); print; exit }' "$file")"
  jq --arg key "$key" --arg title "$title" --arg base "$SHORT_LINK_BASE" "$JQ_RECAP"'
    {ok: true, id, short_id: .id[0:10], url, short_url, idempotency_key: $key,
     table: recap_table(recap_rows(.id; $title; $base; []))}' <<<"$FORGE_OUT"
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
  if [[ -n "$text" ]]; then check_filled <(printf '%s\n' "$text"); elif [[ "$file" != "-" ]]; then check_filled "$file"; fi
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
  jq --argjson stops "$STOP_STATES" --argjson last "$last" --arg base "$SHORT_LINK_BASE" "$JQ_DEFS$JQ_RECAP"'
    {
      ok: true, id, short_id: (.id | short_id), short_url: ($base + (.id | short_id)),
      table: recap_table(recap_rows(.id; .name; $base; prs)),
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

# One table for any number of Wishes: the Wish and its PRs as links, plus a
# few words on what each is. It is what a message to the user should carry, so
# they can click instead of fishing ids and URLs out of the conversation.
cmd_recap() {
  local pr_source="auto"
  local -a ids=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --pr-source) require_value "$@"; pr_source="$2"; shift 2 ;;
      -*) usage_error "unknown recap option: $1" ;;
      *) ids+=("$1"); shift ;;
    esac
  done
  [[ ${#ids[@]} -gt 0 ]] || usage_error "recap needs at least one wish id"
  need_tools
  resolve_pr_source "$pr_source"

  local id wish_json
  local -a entries=()
  for id in "${ids[@]}"; do
    run_forge wish get "$id" --last 0 || fail_forge
    wish_json="$FORGE_OUT"
    [[ "$USE_GH" -eq 0 && "$USE_GLAB" -eq 0 ]] || wish_json="$(enrich_prs 0 <<<"$wish_json")"
    entries+=("$(jq -c --argjson stops "$STOP_STATES" --arg base "$SHORT_LINK_BASE" "$JQ_DEFS$JQ_RECAP"'
      {id, short_id: (.id | short_id), short_url: ($base + (.id | short_id)), name, status,
       stop: (.status | is_stop), pull_requests: prs,
       rows: recap_rows(.id; .name; $base; prs)}' <<<"$wish_json")")
  done
  printf '%s\n' "${entries[@]}" | jq -s "$JQ_RECAP"'
    {ok: true, table: recap_table(map(.rows[])), wishes: map(del(.rows))}'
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

glab_installed() {
  command -v glab >/dev/null 2>&1
}

# Can `glab` answer for a GitLab host? Sign-in is per host, so each host is
# checked once per enrichment and remembered in these two lists.
GLAB_HOSTS_OK=" "
GLAB_HOSTS_BAD=" "
glab_usable() {
  local host="$1"
  glab_installed || return 1
  case "$GLAB_HOSTS_OK" in *" $host "*) return 0 ;; esac
  case "$GLAB_HOSTS_BAD" in *" $host "*) return 1 ;; esac
  if glab auth status --hostname "$host" >/dev/null 2>&1; then
    GLAB_HOSTS_OK+="$host "
    return 0
  fi
  GLAB_HOSTS_BAD+="$host "
  return 1
}

# Read one GitHub PR through `gh` and print it in the shape every source shares:
#   {status, checks, draft, mergeable, review_decision, author, feedback, source}
# `feedback` is null when it was not asked for or could not be read in full
# ("unknown"); otherwise it lists the reviews, review comments and PR comments
# written by people other than the PR's author and bots, oldest first, each
# {kind, id, author, state, body, path, line, url, at}. Leaving the author out
# keeps FORGE's own replies on the PR from looking like new feedback.
# Returns 1 when gh cannot read the PR.
fetch_pr_gh() {
  local url="$1" with_feedback="$2" view inline='null'
  view="$(gh pr view "$url" --json state,statusCheckRollup,isDraft,mergeable,reviewDecision,author,reviews,comments 2>/dev/null)" || return 1
  if [[ "$with_feedback" == "1" && "$url" =~ ^https://github\.com/([^/]+/[^/]+)/pull/([0-9]+) ]]; then
    inline="$(gh api "repos/${BASH_REMATCH[1]}/pulls/${BASH_REMATCH[2]}/comments" --paginate \
      --jq '.[] | {id: (.id | tostring), author: (.user.login // ""), bot: (.user.type == "Bot"),
                   body: (.body // ""), path, line: (.line // .original_line), url: .html_url, at: .created_at}' \
      2>/dev/null | jq -cs . 2>/dev/null)" || inline='null'
    [[ -n "$inline" ]] || inline='null'
  fi
  jq -nc --arg url "$url" --argjson v "$view" --argjson inline "$inline" --argjson withfb "$with_feedback" '
    def is_bot: ((.login // "") | test("\\[bot\\]$")) or (.is_bot // false);
    def feedback($me):
      if $withfb != 1 or $inline == null then null
      else (
        [($v.reviews // [])[]
          | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED"
                   or (.state == "COMMENTED" and ((.body // "") != "")))
          | {kind: "review", id: (.id | tostring), author: (.author.login // ""), bot: (.author | is_bot),
             state, body: (.body // ""), url: $url, at: .submittedAt}]
        + [($v.comments // [])[]
          | select((.isMinimized // false) | not)
          | {kind: "comment", id: (.id | tostring), author: (.author.login // ""), bot: (.author | is_bot),
             body: (.body // ""), url: (.url // $url), at: .createdAt}]
        + [$inline[] | {kind: "inline", id, author, bot, body, path, line, url, at}]
        | map(select((.bot | not) and .author != $me) | del(.bot))
        | sort_by(.at)
      ) end;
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
    | ($v.author.login // "") as $me
    | {status: ($v.state | ascii_downcase), checks: $bucket, draft: ($v.isDraft // false),
       mergeable: ($v.mergeable // ""), review_decision: ($v.reviewDecision // ""),
       author: $me, feedback: feedback($me), source: "gh"}'
}

# The same for one GitLab merge request, through `glab api` (GitLab's REST
# API v4, so it works on gitlab.com and self-managed hosts alike):
#   - state, draft, conflicts and the head pipeline come from the MR itself;
#   - an approval counts as `review_decision: approved`;
#   - feedback is the MR's notes: replies and diff comments from people other
#     than the MR's author and bots, plus the system notes GitLab writes when
#     someone approves or requests changes, which become review items so they
#     travel the same way as GitHub reviews.
# Returns 1 when glab is missing, not signed in to the host, or cannot read it.
fetch_pr_glab() {
  local url="$1" with_feedback="$2" host path iid enc mr approvals='{}' notes='null'
  [[ "$url" =~ ^https://([^/]+)/(.+)/-/merge_requests/([0-9]+) ]] || return 1
  host="${BASH_REMATCH[1]}"
  path="${BASH_REMATCH[2]}"
  iid="${BASH_REMATCH[3]}"
  glab_usable "$host" || return 1
  enc="${path//\//%2F}"
  mr="$(glab api --hostname "$host" "projects/$enc/merge_requests/$iid" 2>/dev/null)" || return 1
  jq -e 'type == "object" and has("state")' >/dev/null 2>&1 <<<"$mr" || return 1
  approvals="$(glab api --hostname "$host" "projects/$enc/merge_requests/$iid/approvals" 2>/dev/null)" || approvals='{}'
  jq -e 'type == "object"' >/dev/null 2>&1 <<<"$approvals" || approvals='{}'
  if [[ "$with_feedback" == "1" ]]; then
    notes="$(glab api --hostname "$host" --paginate "projects/$enc/merge_requests/$iid/notes?per_page=100" 2>/dev/null \
      | jq -cs 'map(if type == "array" then . else [.] end) | add // []' 2>/dev/null)" || notes='null'
    [[ -n "$notes" ]] || notes='null'
  fi
  jq -nc --argjson mr "$mr" --argjson approvals "$approvals" --argjson notes "$notes" --argjson withfb "$with_feedback" '
    def is_bot: (.bot // false) or ((.username // "") | test("^(project|group)_[0-9]+_bot|\\[bot\\]$"));
    def note_item($kind; $state; $body): {
      kind: $kind, id: (.id | tostring), author: (.author.username // ""), bot: (.author | is_bot),
      state: $state, body: $body, path: (.position.new_path // .position.old_path // null),
      line: (.position.new_line // .position.old_line // null),
      url: (($mr.web_url // "") + "#note_" + (.id | tostring)), at: .created_at};
    def feedback($me):
      if $withfb != 1 or $notes == null then null
      else (
        [$notes[] | select(((.system // false) | not) and ((.body // "") != ""))
          | note_item(if .type == "DiffNote" or .position != null then "inline" else "comment" end; null; .body)]
        + [$notes[] | select((.system // false) and ((.body // "") | test("^approved this merge request")))
          | note_item("review"; "APPROVED"; "")]
        + [$notes[] | select((.system // false) and ((.body // "") | test("^requested changes")))
          | note_item("review"; "CHANGES_REQUESTED"; "")]
        | map(select((.bot | not) and .author != $me) | del(.bot) | if .state == null then del(.state) else . end)
        | sort_by(.at)
      ) end;
    ($mr.head_pipeline.status // "" | ascii_downcase) as $pipeline
    | ($mr.author.username // "") as $me
    | {status: ({"opened": "open", "locked": "open"}[$mr.state] // $mr.state),
       checks: (if $pipeline == "" or $pipeline == "skipped" then ""
                elif $pipeline == "success" then "passing"
                elif $pipeline == "failed" or $pipeline == "canceled" or $pipeline == "canceling" then "failing"
                else "pending" end),
       draft: ($mr.draft // $mr.work_in_progress // false),
       mergeable: (if ($mr.has_conflicts // false) then "CONFLICTING" else "MERGEABLE" end),
       review_decision: (if (($approvals.approved_by // []) | length) > 0 then "approved" else "" end),
       author: $me, feedback: feedback($me), source: "glab"}'
}

# Replace FORGE's view of each PR with the code host's own, read through `gh`
# (GitHub) or `glab` (GitLab), whichever resolve_pr_source switched on. FORGE
# refreshes PR status on its own schedule, so a merge or a failing check can
# take a while to show there; the host is the source of truth, and only the host
# can say who reviewed or commented. Reads the Wish JSON on stdin and prints it
# back with `status`, `checks`, `draft`, `mergeable`, `review_decision`,
# `author` and `status_source` set per PR, and with $1 = 1 (the default) also
# `feedback` (see fetch_pr_gh). A PR the CLI cannot read keeps FORGE's values.
enrich_prs() {
  local with_feedback="${1:-1}" wish url out norm
  wish="$(cat)"
  out="$wish"
  while IFS= read -r url; do
    [[ -n "$url" ]] || continue
    norm=""
    if [[ "$url" =~ ^https://github\.com/[^/]+/[^/]+/pull/[0-9]+ ]]; then
      [[ "$USE_GH" -eq 0 ]] || norm="$(fetch_pr_gh "$url" "$with_feedback")" || continue
    elif [[ "$url" =~ /-/merge_requests/[0-9]+ ]]; then
      [[ "$USE_GLAB" -eq 0 ]] || norm="$(fetch_pr_glab "$url" "$with_feedback")" || continue
    fi
    [[ -n "$norm" ]] || continue
    out="$(jq -c --arg url "$url" --argjson n "$norm" '
      .pull_requests = [(.pull_requests // [])[]
        | if .url == $url then . + ($n | del(.source)) + {status_source: $n.source} else . end]' <<<"$out")"
  done < <(jq -r '(.pull_requests // [])[] | .url // empty' <<<"$wish")
  printf '%s\n' "$out"
}

# The tools a Wish's pull requests would need but cannot use right now, as a
# JSON array of cli_advice entries, so the monitor can tell the user at the
# moment it matters: when it starts, and when a PR appears. $2 limits it to one
# PR's URL. Empty when --pr-source asked for something other than auto, because
# then the user already chose.
pr_tool_notices() {
  local wish="$1" only="${2:-}" url host
  local -a items=()
  if [[ "$PR_SOURCE_MODE" == "auto" ]]; then
    while IFS= read -r url; do
      [[ -n "$url" ]] || continue
      if [[ "$url" =~ ^https://github\.com/ ]]; then
        if [[ "$USE_GH" -eq 0 ]]; then
          if command -v gh >/dev/null 2>&1; then
            items+=("$(cli_advice gh not_signed_in true)")
          else
            items+=("$(cli_advice gh not_installed true)")
          fi
        fi
      elif [[ "$url" =~ ^https://([^/]+)/.+/-/merge_requests/[0-9]+ ]]; then
        host="${BASH_REMATCH[1]}"
        if ! glab_installed; then
          items+=("$(cli_advice glab not_installed true "$host")")
        elif ! glab_usable "$host"; then
          items+=("$(cli_advice glab not_signed_in true "$host")")
        fi
      fi
    done < <(jq -r --arg only "$only" '(.pull_requests // [])[] | .url // empty | select($only == "" or . == $only)' <<<"$wish")
  fi
  printf '%s\n' ${items[@]+"${items[@]}"} | jq -sc 'unique_by([.tool, .problem, .host])'
}

monitor_state_dir() {
  local dir="${WISH_IT_AWAY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/wish-it-away/monitor}"
  mkdir -p "$dir"
  printf '%s\n' "$dir"
}

# Turn one poll of a Wish, plus the state saved after the previous poll, into
# the milestone events the user should hear about. The saved state is what
# makes a restarted monitor stay quiet about milestones it already reported.
# $asked is the review requests already handled (see review.sh mark), so a PR
# is offered for review once, not every time its checks turn green again.
# Every event carries `table`, the recap of the Wish and its PRs, ready to be
# pasted into the message to the user.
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
  def newest: (map(.at) | max) // "";
  def trunc($n): if length > $n then .[0:$n] + "..." else . end;
  def fb_out: map({kind, author, state: (.state // null), path: (.path // null), line: (.line // null),
                   url, at, body: ((.body // "") | trunc(2000))});

  . as $w
  | ($w.id[0:10]) as $short
  | ($base + $short) as $link
  | ($prev // {status: "", prs: {}}) as $before
  | ($w.pull_requests // []) as $raw
  | ([$raw[] | . as $p | pr_key as $k | ($before.prs[$k] // null) as $old | ($p.feedback) as $f
      | {key: $k, value: {
          key: $k, repository, number, title, url,
          status: (.status | lc), checks: (.checks | checks_bucket), source: (.status_source // "forge"),
          draft: ((.draft // false) or ((.status | lc) == "draft")),
          conflicting: ((.mergeable | lc) == "conflicting"),
          review_decision: (.review_decision | lc),
          feedback_at: (if $f == null then ($old.feedback_at // null)
                        elif ($old.feedback_at // null) == null then ($f | newest)
                        else ([$old.feedback_at, ($f | newest)] | max) end)}}]
     | from_entries
     | map_values(. + {ready: ($w.status == "completed" and (pr_final | not) and .checks == "passing"
                               and (.draft | not) and (.conflicting | not))})) as $prs
  | ([$raw[] | . as $p | pr_key as $k | ($before.prs[$k] // null) as $old
      | {key: $k, value: (if $p.feedback == null or ($old.feedback_at // null) == null then []
                          else [$p.feedback[]
                                | select((.body // "") | startswith("[FORGE]") | not)
                                | select(.at > $old.feedback_at)] end)}]
     | from_entries) as $fbnew
  | {status: $w.status, prs: $prs} as $now
  | {id: $w.id, short_id: $short, short_url: $link, name: $w.name} as $ref
  | ([$prs[]] | map(del(.feedback_at))) as $pr_list
  | recap_table(recap_rows($w.id; $w.name; $base; $pr_list)) as $table
  | [
      (if $prev == null then
         $ref + {event: "started", status: $w.status, pull_requests: $pr_list,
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
           $ref + {event: "wish_completed", pull_requests: $pr_list,
                   title: "FORGE Wish completed: \($short)",
                   message: (if ($prs | length) == 0 then "No pull request. \($w.name)"
                             else "\($prs | length) pull request(s) to review. \($w.name)" end)}
         elif (ended_states | index($now.status)) != null then
           $ref + {event: "wish_ended", status: $now.status,
                   title: "FORGE Wish \($now.status): \($short)", message: $w.name}
         else empty end
       else empty end),
      ($prs | to_entries[] | .key as $k | .value as $pr | ($before.prs[$k] // null) as $old
        | ($ref + {pull_request: ($pr | del(.feedback_at))}) as $pref
        | ($pr | pr_final | not) as $open
        | ($fbnew[$k] // []) as $nf
        | ($nf | map(select(.kind == "review" and .state == "CHANGES_REQUESTED"))) as $cr
        | ($nf | map(select(.kind == "review" and .state == "APPROVED"))) as $ap
        | ($nf | map(select((.kind == "review" and (.state == "APPROVED" or .state == "CHANGES_REQUESTED")) | not))) as $other
        | ($pr.ready and (($old.ready // false) | not) and (($asked[$k] // null) == null)
           and ($pr.review_decision == "" or $pr.review_decision == "review_required")) as $fire
        | (if $old == null and ($pr.status == "merged") then
            $pref + {event: "pr_merged", title: "PR merged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $old == null and ($pr.status == "closed") then
            $pref + {event: "pr_closed", title: "PR closed unmerged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $old == null then
            $pref + {event: "pr_opened", title: "PR opened: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $pr.status != $old.status and $pr.status == "merged" then
            $pref + {event: "pr_merged", title: "PR merged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          elif $pr.status != $old.status and $pr.status == "closed" then
            $pref + {event: "pr_closed", title: "PR closed unmerged: \($pr | pr_ref)", message: ($pr.title // $w.name)}
          else empty end),
        (if $open and $pr.checks != ($old.checks // "none") then
           if $pr.checks == "failing" then
             $pref + {event: "pr_checks_failing", title: "PR checks failing: \($pr | pr_ref)", message: ($pr.title // $w.name)}
           elif $pr.checks == "passing" and ($fire | not) then
             $pref + {event: "pr_checks_passing", title: "PR checks passing: \($pr | pr_ref)", message: ($pr.title // $w.name)}
           else empty end
         else empty end),
        (if $open and $fire then
           $pref + {event: "pr_ready_for_review", title: "PR ready for review: \($pr | pr_ref)",
                    message: "Checks are green and nobody has reviewed it yet. \($pr.title // $w.name)"}
         else empty end),
        (if $open and ($cr | length) > 0 then
           $pref + {event: "pr_changes_requested", feedback: ($cr + $other | sort_by(.at) | fb_out),
                    title: "Changes requested on \($pr | pr_ref)",
                    message: "\($cr | map(.author) | unique | join(", ")) asked for changes on: \($pr.title // $w.name)"}
         elif $open and ($other | length) > 0 then
           $pref + {event: "pr_feedback", feedback: ($other | fb_out),
                    title: "New comments on \($pr | pr_ref)",
                    message: "\($other | map(.author) | unique | join(", ")) commented on: \($pr.title // $w.name)"}
         else empty end),
        (if $open and ($ap | length) > 0 then
           $pref + {event: "pr_approved", approved_by: ($ap | map(.author) | unique), feedback: ($ap | fb_out),
                    title: "PR approved: \($pr | pr_ref)",
                    message: "Approved by \($ap | map(.author) | unique | join(", ")): \($pr.title // $w.name)"}
         else empty end)
      ),
      (if (ended_states | index($now.status)) != null and all($prs[]; pr_final) then
         $ref + {event: "final", status: $now.status, pull_requests: $pr_list,
                 title: "Done monitoring \($short)",
                 message: (if ($prs | length) == 0 then "Wish \($now.status), no pull request"
                           elif all($prs[]; .status == "merged") then "Every pull request merged"
                           else "Every pull request merged or closed" end)}
       else empty end)
    ]
  | {state: $now, events: map(. + {table: $table})}
'

# Decide which code hosts PR data is read from (sets USE_GH and USE_GLAB to 1
# or 0): GitHub through gh, GitLab through glab. A host's own answer is
# preferred when it can give one, because FORGE refreshes PR status on its own
# schedule, so a merge or a failing check can lag there, and only the host can
# say who reviewed, approved or commented. `auto` switches on every CLI that is
# usable; glab's sign-in is per host, so it is checked when a GitLab MR shows
# up, and an MR it cannot read keeps FORGE's status.
USE_GH=0
USE_GLAB=0
PR_SOURCE_MODE=auto
resolve_pr_source() {
  PR_SOURCE_MODE="$1"
  USE_GH=0
  USE_GLAB=0
  case "$1" in
    auto)
      ! gh_usable || USE_GH=1
      ! glab_installed || USE_GLAB=1 ;;
    gh) gh_usable || fail 2 missing_dependency "--pr-source gh needs gh installed and signed in (get it from $GH_INSTALL_URL, then: gh auth login)"; USE_GH=1 ;;
    glab) glab_installed || fail 2 missing_dependency "--pr-source glab needs glab installed and signed in (get it from $GLAB_INSTALL_URL, then: glab auth login)"; USE_GLAB=1 ;;
    forge) ;;
    *) usage_error "--pr-source must be auto, gh, glab or forge" ;;
  esac
}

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

  resolve_pr_source "$pr_source"

  local state_dir state_file asked_file lock full_id="" start elapsed rc kind code result events state line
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
        asked_file="$state_dir/$full_id.asked.json"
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

      local prev='null' asked='{}' wish_json="$FORGE_OUT"
      [[ ! -s "$state_file" ]] || prev="$(cat "$state_file")"
      [[ ! -s "$asked_file" ]] || asked="$(cat "$asked_file")"
      jq -e 'type == "object"' >/dev/null 2>&1 <<<"$asked" || asked='{}'
      [[ "$USE_GH" -eq 0 && "$USE_GLAB" -eq 0 ]] || wish_json="$(enrich_prs 1 <<<"$wish_json")"
      result="$(jq -c --argjson prev "$prev" --argjson asked "$asked" --arg base "$SHORT_LINK_BASE" \
        "$JQ_RECAP$JQ_MILESTONES" <<<"$wish_json")"
      state="$(jq -c .state <<<"$result")"
      events="$(jq -c '.events[]' <<<"$result")"
      printf '%s\n' "$state" >"$state_file"

      local reported=0 finished=0 all_merged
      all_merged="$(jq -r '(.prs | length) > 0 and all(.prs[]; .status == "merged")' <<<"$state")"
      while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        local ev notices=""
        ev="$(jq -r .event <<<"$line")"
        if [[ "$ev" == "started" || "$ev" == "pr_opened" ]]; then
          notices="$(pr_tool_notices "$wish_json" "$(jq -r '.pull_request.url // ""' <<<"$line")")"
          if [[ "$notices" == "[]" ]]; then notices=""; else line="$(jq -c --argjson n "$notices" '. + {notices: $n}' <<<"$line")"; fi
        fi
        case "$ev" in
          final) finished=1 ;;
          started) [[ -z "$notices" ]] || reported=1 ;;
          *) reported=1 ;;
        esac
        emit "$line"
        # Every PR merged means the work is safe on the default branch, so
        # any local handover branch (or legacy stash) `away` created can go.
        if [[ "$cleanup" -eq 1 && "$all_merged" == "true" && "$(jq -r .event <<<"$line")" == "pr_merged" ]]; then
          local cleaned crc=0
          cleaned="$(bash "$SELF" cleanup --wish "$full_id" --pr-source "$pr_source")" || crc=$?
          if [[ "$crc" -eq 0 ]] && jq -e '(.branches_dropped | length) > 0' >/dev/null <<<"$cleaned"; then
            line="$(jq -c --arg id "$full_id" '{event: "branch_cleaned", id: $id, branches_dropped,
              title: "Local handover branch cleaned up",
              message: "The PR merged, so the local handover branch for \($id[0:10]) was cleaned up"}' <<<"$cleaned")"
            emit "$line"
          fi
          if [[ "$crc" -eq 0 ]] && jq -e '(.dropped | length) > 0' >/dev/null <<<"$cleaned"; then
            line="$(jq -c --arg id "$full_id" '{event: "stash_dropped", id: $id, dropped,
              title: "Local stash dropped", message: "The PR merged, so the stashed local copy of \($id[0:10]) is gone"}' <<<"$cleaned")"
            emit "$line"
          fi
        fi
      done <<<"$events"

      if [[ "$finished" -eq 1 ]]; then
        rm -f "$state_file" "$asked_file"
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
  local type="" instruction="" key="" repo="" repo_type="" dir="" branch="" commit_msg=""
  local include_sensitive=0 stay_on_branch=0 dry_run=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --type|-t) require_value "$@"; type="$2"; shift 2 ;;
      --file|-f) require_value "$@"; instruction="$2"; shift 2 ;;
      --repo|-r) require_value "$@"; repo="$2"; shift 2 ;;
      --repo-type) require_value "$@"; repo_type="$2"; shift 2 ;;
      --branch|-b) require_value "$@"; branch="$2"; shift 2 ;;
      --commit-message|-m) require_value "$@"; commit_msg="$2"; shift 2 ;;
      --idempotency-key) require_value "$@"; key="$2"; shift 2 ;;
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      --include-sensitive) include_sensitive=1; shift ;;
      --stay-on-branch) stay_on_branch=1; shift ;;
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

  local slug
  slug="$(awk 'NF { sub(/^#+[[:space:]]*/, ""); print; exit }' "$instruction")"

  local workdir meta rc=0
  workdir="$(mktemp -d "$(tmp_root)/wish-it-away.XXXXXX")"
  local -a inspect_args=(inspect)
  [[ -z "$branch" ]] || inspect_args+=(--branch "$branch")
  [[ -z "$slug" ]] || inspect_args+=(--slug "$slug")
  [[ "$include_sensitive" -eq 0 ]] || inspect_args+=(--include-sensitive)
  meta="$(bash "$CHANGESET" "${inspect_args[@]}")" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$meta" "$rc"
  printf '%s\n' "$meta" >"$workdir/meta.json"

  [[ -n "$repo" ]] || repo="$(jq -r '.repository // empty' <<<"$meta")"
  [[ -n "$repo_type" ]] || repo_type="$(jq -r '.repository_type // "github"' <<<"$meta")"
  [[ -n "$repo" ]] || fail 7 unknown_repo "could not tell the repository from the git remote; pass --repo OWNER/NAME"

  if [[ "$dry_run" -eq 1 ]]; then
    local composed
    composed="$(bash "$CHANGESET" compose --meta "$workdir/meta.json" --instruction "$instruction" --out "$workdir/wish.md")" || rc=$?
    [[ "$rc" -eq 0 ]] || propagate "$composed" "$rc"
    local preview
    preview="$(jq -c --arg repo "$repo" --arg type "$repo_type" '{
        repository: $repo, repository_type: $type, remote, base_branch, base_sha,
        current_branch, branch, will_create_branch, has_uncommitted, commits_ahead,
        file_count, files, insertions, deletions, binary_files, warnings
      }' <<<"$meta")"
    jq -n --argjson h "$preview" --arg body "$workdir/wish.md" \
      '{ok: true, dry_run: true, body_path: $body, handover: $h}'
    return 0
  fi

  # Check FORGE auth and repo support BEFORE creating a branch, committing, or
  # pushing, so auth expiry (exit 10) or unsupported repos (exit 7) never leave
  # local git changes behind.
  verify_repos "$repo_type" "$repo"

  local target_branch
  target_branch="$(jq -r .branch <<<"$meta")"
  local -a push_args=(push --branch "$target_branch")
  [[ -z "$slug" ]] || push_args+=(--slug "$slug")
  [[ -z "$commit_msg" ]] || push_args+=(--commit-message "$commit_msg")
  [[ "$include_sensitive" -eq 0 ]] || push_args+=(--include-sensitive)
  [[ "$stay_on_branch" -eq 0 ]] || push_args+=(--stay-on-branch)
  local pushed
  pushed="$(bash "$CHANGESET" "${push_args[@]}")" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$pushed" "$rc"
  printf '%s\n' "$pushed" >"$workdir/pushed.json"

  local composed
  composed="$(bash "$CHANGESET" compose --meta "$workdir/pushed.json" --instruction "$instruction" --out "$workdir/wish.md")" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$composed" "$rc"

  local summary
  summary="$(jq -c --arg repo "$repo" --arg type "$repo_type" '{
      repository: $repo, repository_type: $type, remote, base_branch,
      branch, head_sha, created_branch, created_commit, commits_ahead,
      returned_to_branch, restore, file_count, files, insertions, deletions,
      binary_files, warnings
    }' <<<"$pushed")"

  local -a create_args=(create --type "$type" --repo "$repo" --repo-type "$repo_type" --file "$workdir/wish.md" --no-verify-repos --skip-fill-check)
  [[ -z "$key" ]] || create_args+=(--idempotency-key "$key")
  local created
  created="$(bash "$SELF" "${create_args[@]}")" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$(jq -c --arg body "$workdir/wish.md" --argjson h "$summary" '. + {body_path: $body, handover: $h}' <<<"$created")" "$rc"

  local wish_id
  wish_id="$(jq -r .id <<<"$created")"
  bash "$CHANGESET" track \
    --wish-id "$wish_id" \
    --branch "$(jq -r .branch <<<"$pushed")" \
    --created-branch "$(jq -r .created_branch <<<"$pushed")" \
    --base-branch "$(jq -r .base_branch <<<"$pushed")" \
    --head-sha "$(jq -r .head_sha <<<"$pushed")" >/dev/null || true

  jq --argjson h "$summary" --arg body "$workdir/wish.md" \
    '. + {handover: $h, body_path: $body}' <<<"$created"
}

# Fetch a Wish with live PR status (enriched via gh/glab when available) so
# cleanup sees merged PRs immediately rather than waiting for FORGE to sync.
get_wish_live() {
  local id="$1" rc=0 wish_json
  run_forge wish get "$id" --last 0 || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    local kind code
    read -r kind code <<<"$(classify_forge_error)"
    [[ "$kind" != "auth" ]] || fail 10 auth "$(forge_error_message)"
    forge_error_message
    return "$rc"
  fi
  wish_json="$FORGE_OUT"
  [[ "$USE_GH" -eq 0 && "$USE_GLAB" -eq 0 ]] || wish_json="$(enrich_prs 0 <<<"$wish_json")"
  jq --argjson stops "$STOP_STATES" --arg base "$SHORT_LINK_BASE" "$JQ_DEFS"'
    {id, short_url: ($base + (.id | short_id)), status, stop: (.status | is_stop), pull_requests: prs}' <<<"$wish_json"
}

# Clean up local handover branches created by `away` (and any legacy stashes)
# once all PRs of their Wish are merged. Pre-existing feature branches and
# unmerged work are kept and reported.
cmd_cleanup() {
  local wish="" dir="" pr_source="auto" dry_run=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --wish) require_value "$@"; wish="$2"; shift 2 ;;
      --pr-source) require_value "$@"; pr_source="$2"; shift 2 ;;
      -C) require_value "$@"; dir="$2"; shift 2 ;;
      --dry-run) dry_run=1; shift ;;
      *) usage_error "unknown cleanup option: $1" ;;
    esac
  done
  [[ -z "$dir" ]] || cd "$dir" 2>/dev/null || usage_error "cannot enter directory: $dir"
  need_tools
  resolve_pr_source "$pr_source"

  local branches stashes rc=0
  branches="$(bash "$CHANGESET" branches)" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$branches" "$rc"
  stashes="$(bash "$CHANGESET" stashes)" || rc=$?
  [[ "$rc" -eq 0 ]] || propagate "$stashes" "$rc"

  local -a branches_dropped=() branches_kept=() dropped=() kept=()
  local entry id sha branch got dropped_json

  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    id="$(jq -r .wish_id <<<"$entry")"
    branch="$(jq -r .branch <<<"$entry")"
    if [[ -n "$wish" && "$id" != "$wish"* && "$wish" != "$id"* ]]; then
      continue
    fi
    rc=0
    got="$(get_wish_live "$id")" || rc=$?
    case "$rc" in
      0) ;;
      10) propagate "$got" 10 ;;
      *)
        branches_kept+=("$(jq -n --arg id "$id" --arg b "$branch" --arg e "${got:-unknown error}" \
          '{wish_id: $id, branch: $b, reason: "could not read the Wish: \($e)"}')")
        continue ;;
    esac
    if jq -e '(.pull_requests | length) > 0 and all(.pull_requests[]; (.status // "" | ascii_downcase) == "merged")' >/dev/null <<<"$got"; then
      if [[ "$dry_run" -eq 1 ]]; then
        branches_dropped+=("$(jq -n --arg id "$id" --arg b "$branch" '{wish_id: $id, branch: $b, would_drop: true}')")
      else
        rc=0
        dropped_json="$(bash "$CHANGESET" drop-branch --wish-id "$id")" || rc=$?
        if [[ "$rc" -eq 0 ]]; then
          branches_dropped+=("$(jq -c '{wish_id, branch, deleted_local, reason}' <<<"$dropped_json")")
        else
          branches_kept+=("$(jq -n --arg id "$id" --arg b "$branch" --arg e "$(jq -r .error <<<"$dropped_json")" \
            '{wish_id: $id, branch: $b, reason: "cleanup failed: \($e)"}')")
        fi
      fi
    else
      branches_kept+=("$(jq -c --arg b "$branch" '{wish_id: .id, short_url, status, branch: $b,
        pull_requests: [.pull_requests[] | {url, status}],
        reason: (if (.pull_requests | length) == 0 and .stop then
                   "the Wish ended (\(.status)) without a pull request; inspect or resume with: git checkout \($b)"
                 elif (.pull_requests | length) == 0 then "no pull request yet"
                 else "pull request not merged yet" end)}' <<<"$got")")
    fi
  done < <(jq -c '.branches[]' <<<"$branches")

  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    id="$(jq -r .wish_id <<<"$entry")"
    sha="$(jq -r .sha <<<"$entry")"
    if [[ -n "$wish" && "$id" != "$wish"* && "$wish" != "$id"* ]]; then
      continue
    fi
    rc=0
    got="$(get_wish_live "$id")" || rc=$?
    case "$rc" in
      0) ;;
      10) propagate "$got" 10 ;;
      *)
        kept+=("$(jq -n --arg id "$id" --arg sha "$sha" --arg e "${got:-unknown error}" \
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
    --argjson branches_dropped "$(printf '%s\n' ${branches_dropped[@]+"${branches_dropped[@]}"} | jq -s .)" \
    --argjson branches_kept "$(printf '%s\n' ${branches_kept[@]+"${branches_kept[@]}"} | jq -s .)" \
    --argjson dropped "$(printf '%s\n' ${dropped[@]+"${dropped[@]}"} | jq -s .)" \
    --argjson kept "$(printf '%s\n' ${kept[@]+"${kept[@]}"} | jq -s .)" \
    '{ok: true, dry_run: $dry, branches_dropped: $branches_dropped, branches_kept: $branches_kept, dropped: $dropped, kept: $kept}'
}

main() {
  [[ $# -gt 0 ]] || { usage; exit 1; }
  local sub="$1"; shift
  case "$sub" in
    away) cmd_away "$@" ;;
    template) cmd_template "$@" ;;
    monitor) cmd_monitor "$@" ;;
    cleanup) cmd_cleanup "$@" ;;
    preflight) cmd_preflight "$@" ;;
    login) cmd_login "$@" ;;
    repos) cmd_repos "$@" ;;
    create) cmd_create "$@" ;;
    reply) cmd_reply "$@" ;;
    get) cmd_get "$@" ;;
    recap) cmd_recap "$@" ;;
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
