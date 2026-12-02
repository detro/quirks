#!/usr/bin/env bash
#
# changeset.sh - hand over local work to FORGE via a git branch.
#
# Instead of pasting a large diff into the FORGE prompt (which bloats chat
# context, risks truncation, and fails on large/binary changes), this script
# puts local work on a branch, pushes it to the remote, and writes a short
# handover section naming the branch and commit SHA for FORGE to fetch.
#
# Every subcommand prints one JSON document on stdout; failures print
# {"ok": false, "kind": ..., "error": ...} and exit non-zero.
#
# Subcommands:
#   inspect [--branch NAME] [--slug TEXT] [--include-sensitive]
#                         Read-only inspection of the repository: detects
#                         uncommitted changes and local commits ahead of the
#                         base branch, chooses or validates the handover
#                         branch, and checks for secret-like files. Never
#                         modifies git state or contacts the network.
#   push [--branch NAME] [--slug TEXT] [--commit-message MSG]
#        [--include-sensitive] [--stay-on-branch]
#                         Create the handover branch if on the default branch
#                         or detached HEAD, commit uncommitted changes if any,
#                         and push the branch to the remote (never force-push).
#                         Returns to the default branch when a new handover
#                         branch was created from a clean base tip (unless
#                         --stay-on-branch).
#   compose --meta FILE --instruction FILE [--out FILE]
#                         Build the Wish body: the instruction, followed by a
#                         short section pointing FORGE at the handover branch
#                         and commit SHA (no inline diff).
#   track --wish-id ID --branch NAME --created-branch true|false
#         --base-branch NAME --head-sha SHA
#                         Record a handover branch for later cleanup.
#   branches              List tracked handover branches for this repository.
#   drop-branch --wish-id ID
#                         Untrack a handover branch and delete it locally if
#                         this skill created it and it is not checked out.
#   stashes               List legacy wish-it-away stashes in this repository.
#   drop --wish-id ID     Drop a legacy wish-it-away stash by Wish id.
#
# Run it from anywhere inside the repository.
#
# Environment:
#   WISH_IT_AWAY_STATE_DIR  where handover branch tracking is stored (shared
#                           with wish.sh monitor; default:
#                           ~/.local/state/wish-it-away/monitor).
#
# Exit codes:
#   0   success
#   1   usage error
#   2   missing dependency (git or jq)
#   7   repository has no git remote
#   30  no uncommitted changes or local commits ahead of the base branch
#   33  files that look like secrets are in the changeset
#   34  not inside a git work tree, or the repository has no commits
#   35  git push failed (network, auth, or non-fast-forward)
#   37  no tracked branch or legacy stash for that Wish id

set -euo pipefail

readonly PROG="${0##*/}"
readonly STASH_TAG="wish-it-away:"

# TMPDIR often ends with a slash on macOS; strip it so paths stay tidy.
tmp_root() {
  local root="${TMPDIR:-/tmp}"
  printf '%s\n' "${root%/}"
}

state_dir() {
  local dir="${WISH_IT_AWAY_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/wish-it-away/monitor}"
  mkdir -p "$dir"
  printf '%s\n' "$dir"
}

branches_file() {
  printf '%s/handover-branches.json\n' "$(state_dir)"
}

usage() {
  awk 'NR < 3 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
}

fail() {
  local code="$1" kind="$2" msg="$3" extra="${4:-}"
  [[ -n "$extra" ]] || extra='{}'
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg kind "$kind" --arg error "$msg" --argjson extra "$extra" \
      '{ok: false, kind: $kind, error: $error} + $extra'
  else
    printf '{"ok":false,"kind":"%s","error":"%s"}\n' "$kind" "jq is not installed"
  fi
  exit "$code"
}

usage_error() {
  fail 1 usage "$1"
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || usage_error "$1 needs a value"
}

need_tools() {
  command -v jq >/dev/null 2>&1 || fail 2 missing_dependency "jq is not installed"
  command -v git >/dev/null 2>&1 || fail 2 missing_dependency "git is not installed"
}

# All git commands run from the top level, so paths and `git add -A` cover the
# whole repository whatever the caller's working directory.
REPO_ROOT=""
enter_repo() {
  REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" \
    || fail 34 not_a_repo "not inside a git work tree"
  cd "$REPO_ROOT"
  git rev-parse --verify --quiet HEAD >/dev/null \
    || fail 34 not_a_repo "the repository has no commits, so there is no base commit for FORGE"
}

# Turn a remote URL into "type<TAB>owner/name", or nothing when the host is not
# a recognisable GitHub or GitLab host.
parse_remote_url() {
  local url="$1" host path type
  url="${url%.git}"
  case "$url" in
    *://*) host="${url#*://}"; host="${host#*@}"; path="${host#*/}"; host="${host%%/*}"; host="${host%%:*}" ;;
    *@*:*) host="${url#*@}"; path="${host#*:}"; host="${host%%:*}" ;;
    *) return 0 ;;
  esac
  case "$host" in
    *github*) type=github ;;
    *gitlab*) type=gitlab ;;
    *) return 0 ;;
  esac
  [[ "$path" == */* ]] || return 0
  printf '%s\t%s\n' "$type" "$path"
}

resolve_remote() {
  local cur="$1" r=""
  if [[ -n "$cur" ]]; then
    r="$(git config "branch.$cur.remote" 2>/dev/null || true)"
  fi
  if [[ -z "$r" ]] && git remote get-url origin >/dev/null 2>&1; then
    r="origin"
  fi
  if [[ -z "$r" ]]; then
    r="$(git remote | head -n 1 || true)"
  fi
  [[ -n "$r" ]] || fail 7 unknown_repo "repository has no git remote; cannot push a handover branch for FORGE"
  printf '%s\n' "$r"
}

resolve_default_branch() {
  local remote="$1" ref=""
  ref="$(git symbolic-ref --quiet --short "refs/remotes/$remote/HEAD" 2>/dev/null || true)"
  if [[ -n "$ref" ]]; then
    printf '%s\n' "${ref#"$remote/"}"
    return 0
  fi
  local candidate
  for candidate in main master; do
    if git show-ref --verify --quiet "refs/remotes/$remote/$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  for candidate in main master; do
    if git show-ref --verify --quiet "refs/heads/$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  printf 'main\n'
}

slugify() {
  local raw="$1" s
  s="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
  s="${s:0:36}"
  s="${s%-}"
  [[ -n "$s" ]] || s="handover"
  printf '%s\n' "$s"
}

rand_hex4() {
  od -An -N2 -tx1 /dev/urandom | tr -d ' \n'
}

generate_branch_name() {
  local remote="$1" slug="$2" candidate i
  slug="$(slugify "$slug")"
  for i in 1 2 3 4 5 6 7 8 9 10; do
    candidate="wish/${slug}-$(rand_hex4)"
    if ! git show-ref --verify --quiet "refs/heads/$candidate" \
      && ! git show-ref --verify --quiet "refs/remotes/$remote/$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  fail 1 usage "could not generate a unique handover branch name; pass --branch NAME"
}

# Basenames that usually hold credentials. Example and template files are
# allowed because they are meant to be committed.
is_sensitive() {
  local name
  name="$(basename "$1" | tr '[:upper:]' '[:lower:]')"
  case "$name" in
    *.example|*.sample|*.template|*.dist) return 1 ;;
    .env|.env.*|*.env|*.pem|*.key|*.p12|*.pfx|*.jks|*.keystore|*.kdbx|*.tfstate|*.tfstate.*|*.tfvars) return 0 ;;
    id_rsa*|id_dsa*|id_ecdsa*|id_ed25519*|.npmrc|.pypirc|.netrc|.git-credentials|kubeconfig) return 0 ;;
    *credential*|*secret*|*.token|token.json|service-account*.json) return 0 ;;
  esac
  return 1
}

# Collect repository and changeset facts without modifying the index or
# working tree. Sets globals used by cmd_inspect and cmd_push.
INSPECT_JSON=""
INSPECT_REMOTE=""
INSPECT_BASE_BRANCH=""
INSPECT_BASE_SHA=""
INSPECT_CURRENT_BRANCH=""
INSPECT_BRANCH=""
INSPECT_WILL_CREATE=0
INSPECT_HAS_UNCOMMITTED=0
INSPECT_COMMITS_AHEAD=0

inspect_repo() {
  local req_branch="$1" slug="$2" include_sensitive="$3"
  enter_repo

  local cur=""
  cur="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  local remote base_branch
  remote="$(resolve_remote "$cur")"
  base_branch="$(resolve_default_branch "$remote")"

  local on_default=false
  if [[ -z "$cur" || "$cur" == "$base_branch" ]]; then
    on_default=true
  fi

  local target_branch="" will_create=0
  if [[ -n "$req_branch" ]]; then
    git check-ref-format --branch "$req_branch" >/dev/null 2>&1 \
      || usage_error "invalid git branch name: $req_branch"
    [[ "$req_branch" != "$base_branch" ]] \
      || usage_error "refusing to use default branch '$base_branch' as a handover branch; pick a feature branch name"
    target_branch="$req_branch"
    if [[ "$cur" == "$req_branch" ]]; then
      will_create=0
    elif git show-ref --verify --quiet "refs/heads/$req_branch"; then
      usage_error "branch '$req_branch' already exists locally and is not checked out; check it out first or pick another name"
    else
      will_create=1
    fi
  elif [[ "$on_default" == "false" ]]; then
    target_branch="$cur"
    will_create=0
  else
    target_branch="$(generate_branch_name "$remote" "${slug:-handover}")"
    will_create=1
  fi

  local url parsed repo_type="" repository="" warnings='[]'
  url="$(git remote get-url "$remote" 2>/dev/null || true)"
  parsed="$(parse_remote_url "$url")"
  if [[ -n "$parsed" ]]; then
    repo_type="${parsed%%$'\t'*}"
    repository="${parsed#*$'\t'}"
  else
    warnings="$(jq -c --arg r "$remote" '. + ["remote \($r) is not a recognisable GitHub or GitLab URL; pass the repository explicitly"]' <<<"$warnings")"
  fi

  local base_ref="refs/remotes/$remote/$base_branch"
  local base_sha="" merge_base="" commits_ahead=0 has_base_ref=0
  if git show-ref --verify --quiet "$base_ref"; then
    has_base_ref=1
    base_sha="$(git rev-parse "$base_ref")"
    commits_ahead="$(git rev-list --count "${base_ref}..HEAD")"
    merge_base="$(git merge-base "$base_ref" HEAD 2>/dev/null || printf '%s' "$base_sha")"
  else
    base_sha="$(git rev-parse HEAD)"
    merge_base="$base_sha"
    warnings="$(jq -c --arg r "$base_ref" '. + ["remote tracking ref \($r) not found locally; run git fetch if commits ahead look wrong"]' <<<"$warnings")"
  fi

  # Use a throwaway index to inspect HEAD + uncommitted changes without
  # touching the real index or working tree.
  local tmpdir
  tmpdir="$(mktemp -d)"
  GIT_INDEX_FILE="$tmpdir/index" git read-tree HEAD
  GIT_INDEX_FILE="$tmpdir/index" git add -A -- . >/dev/null 2>&1

  GIT_INDEX_FILE="$tmpdir/index" git -c core.quotePath=false diff --cached --name-status --no-renames HEAD >"$tmpdir/uncommitted.names"
  local has_uncommitted=0
  [[ ! -s "$tmpdir/uncommitted.names" ]] || has_uncommitted=1

  local diff_base="$merge_base"
  [[ "$has_base_ref" -eq 1 ]] || diff_base="HEAD"
  GIT_INDEX_FILE="$tmpdir/index" git -c core.quotePath=false diff --cached --name-status --no-renames "$diff_base" >"$tmpdir/all.names"
  GIT_INDEX_FILE="$tmpdir/index" git -c core.quotePath=false diff --cached --numstat --no-renames "$diff_base" >"$tmpdir/all.numstat"

  if [[ "$has_uncommitted" -eq 0 && "$commits_ahead" -eq 0 ]]; then
    rm -rf "$tmpdir"
    fail 30 no_changes "there are no uncommitted changes or local commits ahead of $base_branch to wish away"
  fi

  local files sensitive='[]' status path
  files="$(jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {status: .[0], path: .[1]})' <"$tmpdir/all.names")"
  while IFS=$'\t' read -r status path; do
    [[ -n "$path" && "$status" != "D" ]] || continue
    if is_sensitive "$path"; then
      sensitive="$(jq -c --arg p "$path" 'if index($p) then . else . + [$p] end' <<<"$sensitive")"
    fi
  done <"$tmpdir/all.names"

  local numstat
  numstat="$(jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t"))
    | {insertions: (map(select(.[0] != "-") | .[0] | tonumber) | add // 0),
       deletions: (map(select(.[1] != "-") | .[1] | tonumber) | add // 0),
       binary_files: map(select(.[0] == "-") | .[2])}' <"$tmpdir/all.numstat")"
  rm -rf "$tmpdir"

  if [[ "$include_sensitive" -eq 0 ]] && [[ "$(jq 'length' <<<"$sensitive")" -gt 0 ]]; then
    fail 33 sensitive_files \
      "the changeset includes files that look like secrets; refusing to commit and push them to a remote branch. Remove or ignore them, or confirm with the user and pass --include-sensitive" \
      "$(jq -n --argjson f "$sensitive" '{sensitive_files: $f}')"
  fi

  INSPECT_REMOTE="$remote"
  INSPECT_BASE_BRANCH="$base_branch"
  INSPECT_BASE_SHA="$base_sha"
  INSPECT_CURRENT_BRANCH="$cur"
  INSPECT_BRANCH="$target_branch"
  INSPECT_WILL_CREATE="$will_create"
  INSPECT_HAS_UNCOMMITTED="$has_uncommitted"
  INSPECT_COMMITS_AHEAD="$commits_ahead"

  local will_create_json=false has_uncommitted_json=false
  [[ "$will_create" -eq 0 ]] || will_create_json=true
  [[ "$has_uncommitted" -eq 0 ]] || has_uncommitted_json=true

  INSPECT_JSON="$(jq -n \
    --arg root "$REPO_ROOT" --arg repository "$repository" --arg repo_type "$repo_type" \
    --arg remote "$remote" --arg remote_url "$url" \
    --arg base_branch "$base_branch" --arg base_sha "$base_sha" \
    --arg cur "$cur" --argjson on_default "$on_default" \
    --arg branch "$target_branch" --argjson will_create "$will_create_json" \
    --argjson has_uncommitted "$has_uncommitted_json" --argjson commits_ahead "$commits_ahead" \
    --arg head_sha "$(git rev-parse HEAD)" \
    --argjson files "$files" --argjson stats "$numstat" --argjson sensitive "$sensitive" \
    --argjson warnings "$warnings" '
    {
      ok: true,
      repo_root: $root,
      repository: (if $repository == "" then null else $repository end),
      repository_type: (if $repo_type == "" then null else $repo_type end),
      remote: $remote,
      remote_url: $remote_url,
      base_branch: $base_branch,
      base_sha: $base_sha,
      current_branch: (if $cur == "" then null else $cur end),
      on_default_branch: $on_default,
      branch: $branch,
      will_create_branch: $will_create,
      has_uncommitted: $has_uncommitted,
      commits_ahead: $commits_ahead,
      head_sha: (if $has_uncommitted then null else $head_sha end),
      file_count: ($files | length),
      files: $files,
      insertions: $stats.insertions,
      deletions: $stats.deletions,
      binary_files: $stats.binary_files,
      sensitive_files: $sensitive,
      warnings: $warnings
    }')"
}

cmd_inspect() {
  local req_branch="" slug="" include_sensitive=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --branch|-b) require_value "$@"; req_branch="$2"; shift 2 ;;
      --slug) require_value "$@"; slug="$2"; shift 2 ;;
      --include-sensitive) include_sensitive=1; shift ;;
      *) usage_error "unknown inspect option: $1" ;;
    esac
  done
  need_tools
  inspect_repo "$req_branch" "$slug" "$include_sensitive"
  printf '%s\n' "$INSPECT_JSON"
}

cmd_push() {
  local req_branch="" slug="" commit_msg="" include_sensitive=0 stay_on_branch=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --branch|-b) require_value "$@"; req_branch="$2"; shift 2 ;;
      --slug) require_value "$@"; slug="$2"; shift 2 ;;
      --commit-message|-m) require_value "$@"; commit_msg="$2"; shift 2 ;;
      --include-sensitive) include_sensitive=1; shift ;;
      --stay-on-branch) stay_on_branch=1; shift ;;
      *) usage_error "unknown push option: $1" ;;
    esac
  done
  need_tools
  inspect_repo "$req_branch" "$slug" "$include_sensitive"

  local original_branch="$INSPECT_CURRENT_BRANCH"
  local original_head
  original_head="$(git rev-parse HEAD)"

  local created_branch=false created_commit=false
  if [[ "$INSPECT_WILL_CREATE" -eq 1 ]]; then
    git checkout -b "$INSPECT_BRANCH" >/dev/null 2>&1
    created_branch=true
  fi

  if [[ "$INSPECT_HAS_UNCOMMITTED" -eq 1 ]]; then
    git add -A -- .
    if [[ -z "$commit_msg" ]]; then
      if [[ -n "$slug" ]]; then
        commit_msg="wip: $(slugify "$slug") (hand off to FORGE)"
      else
        commit_msg="wip: hand off to FORGE"
      fi
    fi
    # Use --no-verify because partial handovers (away-continue) may have
    # unfinished checks or lint issues that FORGE is being asked to complete.
    # Secret-like files were already checked in inspect_repo above.
    local commit_err rc=0
    commit_err="$(git commit --no-verify -m "$commit_msg" 2>&1 >/dev/null)" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      fail 35 push_failed "git commit failed while preparing handover branch '$INSPECT_BRANCH': $commit_err" \
        "$(jq -n --arg b "$INSPECT_BRANCH" --argjson cb "$created_branch" '{branch: $b, created_branch: $cb}')"
    fi
    created_commit=true
  fi

  local head_sha
  head_sha="$(git rev-parse HEAD)"

  # Never force-push: if the remote branch diverged, stop and let the user decide.
  local push_err rc=0
  push_err="$(git push -u "$INSPECT_REMOTE" "$INSPECT_BRANCH" 2>&1 >/dev/null)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    fail 35 push_failed "git push to $INSPECT_REMOTE/$INSPECT_BRANCH failed: $push_err" \
      "$(jq -n --arg b "$INSPECT_BRANCH" --arg r "$INSPECT_REMOTE" --arg sha "$head_sha" \
        --argjson cb "$created_branch" --argjson cc "$created_commit" \
        '{branch: $b, remote: $r, head_sha: $sha, created_branch: $cb, created_commit: $cc}')"
  fi

  local commits_ahead="$INSPECT_COMMITS_AHEAD"
  if git show-ref --verify --quiet "refs/remotes/$INSPECT_REMOTE/$INSPECT_BASE_BRANCH"; then
    commits_ahead="$(git rev-list --count "refs/remotes/$INSPECT_REMOTE/$INSPECT_BASE_BRANCH..$head_sha")"
  elif [[ "$created_commit" == "true" ]]; then
    commits_ahead=$(( commits_ahead + 1 ))
  fi

  # When we created a fresh handover branch from a clean default branch tip,
  # switch back so the user's working tree stays clean on the default branch.
  # When they were already on a feature branch (or had local commits on default),
  # stay on the handover branch so no local commits are hidden.
  local returned_to="" extra_warn=""
  if [[ "$created_branch" == "true" && "$stay_on_branch" -eq 0 && -n "$original_branch" && "$original_branch" == "$INSPECT_BASE_BRANCH" && "$original_head" == "$INSPECT_BASE_SHA" ]]; then
    git checkout "$original_branch" >/dev/null 2>&1
    returned_to="$original_branch"
  elif [[ "$created_branch" == "true" && "$original_branch" == "$INSPECT_BASE_BRANCH" && "$original_head" != "$INSPECT_BASE_SHA" ]]; then
    extra_warn="local $original_branch still has unpushed commits; stayed on $INSPECT_BRANCH so nothing is hidden"
  fi

  jq \
    --arg head_sha "$head_sha" \
    --argjson created_branch "$created_branch" \
    --argjson created_commit "$created_commit" \
    --argjson commits_ahead "$commits_ahead" \
    --arg returned_to "$returned_to" \
    --arg extra_warn "$extra_warn" \
    --arg restore "git checkout $INSPECT_BRANCH" '
    . + {
      head_sha: $head_sha,
      created_branch: $created_branch,
      created_commit: $created_commit,
      commits_ahead: $commits_ahead,
      returned_to_branch: (if $returned_to == "" then null else $returned_to end),
      restore: $restore,
      warnings: (if $extra_warn == "" then .warnings else .warnings + [$extra_warn] end)
    } | del(.will_create_branch, .has_uncommitted)' <<<"$INSPECT_JSON"
}

cmd_compose() {
  local meta="" instruction="" out=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --meta) require_value "$@"; meta="$2"; shift 2 ;;
      --instruction) require_value "$@"; instruction="$2"; shift 2 ;;
      --out) require_value "$@"; out="$2"; shift 2 ;;
      *) usage_error "unknown compose option: $1" ;;
    esac
  done
  [[ -n "$meta" && -s "$meta" ]] || usage_error "--meta must name inspect or push JSON output file"
  [[ -n "$instruction" && -s "$instruction" ]] || usage_error "--instruction must name a non-empty file"
  need_tools
  jq -e '.ok == true and (.branch | type == "string")' "$meta" >/dev/null 2>&1 \
    || usage_error "--meta is not a successful inspect/push result"

  local repository remote branch base_branch head_sha commits_ahead files ins del
  repository="$(jq -r '.repository // "the repository"' "$meta")"
  remote="$(jq -r '.remote // "origin"' "$meta")"
  branch="$(jq -r .branch "$meta")"
  base_branch="$(jq -r '.base_branch // "main"' "$meta")"
  head_sha="$(jq -r '.head_sha // empty' "$meta")"
  commits_ahead="$(jq -r '.commits_ahead // 0' "$meta")"
  files="$(jq -r '.file_count // 0' "$meta")"
  ins="$(jq -r '.insertions // 0' "$meta")"
  del="$(jq -r '.deletions // 0' "$meta")"
  if [[ -z "$out" ]]; then
    out="$(mktemp "$(tmp_root)/wish-body.XXXXXX")"
    mv "$out" "$out.md"
    out="$out.md"
  fi

  local commit_line verify_step
  if [[ -n "$head_sha" ]]; then
    commit_line="- Head commit: \`$head_sha\` ($commits_ahead commit(s) ahead of \`$base_branch\`)"
    verify_step="2. Confirm \`git rev-parse HEAD\` is \`$head_sha\`. If it does not match, stop and ask the requester."
  else
    commit_line="- Head commit: pending push (dry run)"
    verify_step="2. Confirm the branch contains the requester's changes before making further edits."
  fi

  {
    cat "$instruction"
    printf '\n\n---\n\n'
    cat <<EOF
## Starting branch

The requester's code changes are already pushed to a branch on the remote. Start
from that branch, then do what the instructions above ask. If the instructions
only ask for a pull request, the changes are complete: open the PR from this
branch without changing the code, except to fix failing checks.

- Repository: \`$repository\`
- Handover branch: \`$branch\` (pushed to \`$remote\`)
- Base branch: \`$base_branch\`
$commit_line
- Scope of changes: $files file(s), +$ins -$del lines

### How to pick it up

1. Fetch and check out the handover branch:
   \`git fetch origin $branch && git checkout -B $branch origin/$branch\`
$verify_step
3. If \`$base_branch\` has moved on, rebase onto \`origin/$base_branch\` (or merge) and resolve any conflicts while keeping the intent of the requester's changes.
4. Treat the commits on \`$branch\` as the requester's work: keep them unless the instructions above say otherwise, push your updates to \`$branch\`, and open the pull request against \`$base_branch\`.
EOF
  } >"$out"

  local total
  total="$(wc -c <"$out" | tr -d ' ')"
  jq -n --arg p "$out" --argjson b "$total" '{ok: true, body_path: $p, bytes: $b}'
}

read_tracked_branches() {
  local file
  file="$(branches_file)"
  if [[ -s "$file" ]] && jq -e 'type == "array"' "$file" >/dev/null 2>&1; then
    cat "$file"
  else
    printf '[]\n'
  fi
}

cmd_track() {
  local wish_id="" branch="" created_branch="" base_branch="" head_sha=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --wish-id) require_value "$@"; wish_id="$2"; shift 2 ;;
      --branch) require_value "$@"; branch="$2"; shift 2 ;;
      --created-branch) require_value "$@"; created_branch="$2"; shift 2 ;;
      --base-branch) require_value "$@"; base_branch="$2"; shift 2 ;;
      --head-sha) require_value "$@"; head_sha="$2"; shift 2 ;;
      *) usage_error "unknown track option: $1" ;;
    esac
  done
  [[ "$wish_id" =~ ^w-[0-9a-fA-F]+$ ]] || usage_error "--wish-id must look like w-1a2b3c4d"
  [[ -n "$branch" ]] || usage_error "--branch is required"
  [[ "$created_branch" == "true" || "$created_branch" == "false" ]] || usage_error "--created-branch must be true or false"
  need_tools
  enter_repo

  local cur_json updated file now
  cur_json="$(read_tracked_branches)"
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  updated="$(jq -c \
    --arg repo "$REPO_ROOT" --arg wish "$wish_id" --arg branch "$branch" \
    --argjson created "$created_branch" --arg base "${base_branch:-main}" \
    --arg sha "$head_sha" --arg now "$now" '
    map(select(.repo_root != $repo or .wish_id != $wish))
    + [{repo_root: $repo, wish_id: $wish, branch: $branch, created_branch: $created,
        base_branch: $base, head_sha: $sha, created_at: $now}]' <<<"$cur_json")"
  file="$(branches_file)"
  printf '%s\n' "$updated" >"$file"
  jq -n --arg wish "$wish_id" --arg branch "$branch" --argjson created "$created_branch" \
    '{ok: true, tracked: true, wish_id: $wish, branch: $branch, created_branch: $created}'
}

cmd_branches() {
  [[ $# -eq 0 ]] || usage_error "branches takes no arguments"
  need_tools
  enter_repo
  local cur_branch=""
  cur_branch="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
  local all entries='[]' item branch exists is_cur
  all="$(read_tracked_branches)"
  while IFS= read -r item; do
    [[ -n "$item" ]] || continue
    branch="$(jq -r .branch <<<"$item")"
    exists=false
    ! git show-ref --verify --quiet "refs/heads/$branch" || exists=true
    is_cur=false
    [[ "$cur_branch" != "$branch" ]] || is_cur=true
    entries="$(jq -c --argjson e "$item" --argjson ex "$exists" --argjson cur "$is_cur" \
      '. + [$e + {exists_locally: $ex, is_current: $cur}]' <<<"$entries")"
  done < <(jq -c --arg repo "$REPO_ROOT" '.[] | select(.repo_root == $repo)' <<<"$all")
  jq -n --argjson b "$entries" '{ok: true, branches: $b}'
}

cmd_drop_branch() {
  local wish_id=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --wish-id) require_value "$@"; wish_id="$2"; shift 2 ;;
      *) usage_error "unknown drop-branch option: $1" ;;
    esac
  done
  [[ "$wish_id" =~ ^w-[0-9a-fA-F]+$ ]] || usage_error "--wish-id must look like w-1a2b3c4d"
  need_tools
  enter_repo

  local all matches count
  all="$(read_tracked_branches)"
  matches="$(jq -c --arg repo "$REPO_ROOT" --arg id "$wish_id" \
    '[.[] | select(.repo_root == $repo and ((.wish_id | startswith($id)) or ($id | startswith(.wish_id))))]' <<<"$all")"
  count="$(jq 'length' <<<"$matches")"
  [[ "$count" -gt 0 ]] || fail 37 branch_not_found "no tracked handover branch for $wish_id"
  [[ "$count" -eq 1 ]] || usage_error "$wish_id matches $count tracked branches; use a longer wish id"

  local full_wish branch created_branch cur_branch deleted_local=false reason=""
  full_wish="$(jq -r '.[0].wish_id' <<<"$matches")"
  branch="$(jq -r '.[0].branch' <<<"$matches")"
  created_branch="$(jq -r '.[0].created_branch' <<<"$matches")"
  cur_branch="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"

  if [[ "$created_branch" != "true" ]]; then
    reason="kept pre-existing feature branch '$branch'"
  elif ! git show-ref --verify --quiet "refs/heads/$branch"; then
    reason="local branch '$branch' was already gone"
  elif [[ "$cur_branch" == "$branch" ]]; then
    reason="local branch '$branch' is currently checked out; switch branches to delete it"
  else
    git branch -D "$branch" >/dev/null
    deleted_local=true
    reason="deleted local handover branch '$branch'"
  fi

  local updated file
  updated="$(jq -c --arg repo "$REPO_ROOT" --arg wish "$full_wish" \
    'map(select(.repo_root != $repo or .wish_id != $wish))' <<<"$all")"
  file="$(branches_file)"
  printf '%s\n' "$updated" >"$file"

  jq -n --arg wish "$full_wish" --arg branch "$branch" --argjson deleted "$deleted_local" --arg reason "$reason" \
    '{ok: true, wish_id: $wish, branch: $branch, deleted_local: $deleted, untracked: true, reason: $reason}'
}

# Legacy v1.0/v1.1 stash helpers, kept so upgrading users can still clean up
# older stashes made before branch handover.
list_stashes() {
  git stash list --format='%gd%x09%H%x09%gs' \
    | jq -R -s -c --arg tag "$STASH_TAG" '
        split("\n") | map(select(length > 0) | split("\t")
          | select(.[2] | contains($tag))
          | {ref: .[0], sha: .[1], message: .[2],
             wish_id: ((.[2] | capture($tag + "(?<id>w-[0-9a-fA-F]+)") | .id) // null)})'
}

cmd_stashes() {
  [[ $# -eq 0 ]] || usage_error "stashes takes no arguments"
  need_tools
  enter_repo
  jq -n --argjson s "$(list_stashes)" '{ok: true, stashes: $s}'
}

cmd_drop() {
  local wish_id=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --wish-id) require_value "$@"; wish_id="$2"; shift 2 ;;
      *) usage_error "unknown drop option: $1" ;;
    esac
  done
  [[ "$wish_id" =~ ^w-[0-9a-fA-F]+$ ]] || usage_error "--wish-id must look like w-1a2b3c4d"
  need_tools
  enter_repo

  local matches count
  matches="$(list_stashes | jq -c --arg id "$wish_id" '[.[] | select(.wish_id != null and ((.wish_id | startswith($id)) or ($id | startswith(.wish_id))))]')"
  count="$(jq 'length' <<<"$matches")"
  [[ "$count" -gt 0 ]] || fail 37 stash_not_found "no wish-it-away stash for $wish_id"
  [[ "$count" -eq 1 ]] || usage_error "$wish_id matches $count stashes; use a longer wish id"

  local ref sha
  ref="$(jq -r '.[0].ref' <<<"$matches")"
  sha="$(jq -r '.[0].sha' <<<"$matches")"
  [[ "$(git rev-parse "$ref")" == "$sha" ]] || fail 37 stash_not_found "the stash list changed while dropping; run drop again"
  git stash drop "$ref" >/dev/null
  jq -c '.[0] | {ok: true, dropped: true, wish_id, stash_sha: .sha, message}' <<<"$matches"
}

main() {
  [[ $# -gt 0 ]] || { usage; exit 1; }
  local sub="$1"; shift
  case "$sub" in
    inspect) cmd_inspect "$@" ;;
    push) cmd_push "$@" ;;
    compose) cmd_compose "$@" ;;
    track) cmd_track "$@" ;;
    branches) cmd_branches "$@" ;;
    drop-branch) cmd_drop_branch "$@" ;;
    stashes) cmd_stashes "$@" ;;
    drop) cmd_drop "$@" ;;
    -h|--help|help) usage ;;
    *) usage_error "unknown subcommand: $sub (try: $PROG help)" ;;
  esac
}

main "$@"
