#!/usr/bin/env bash
#
# changeset.sh - capture local uncommitted work as a patch FORGE can apply.
#
# LOCAL git operations only: this script never talks to FORGE or the network.
# It never changes the index or the working tree, except `stash` and `drop`,
# which exist to do exactly that.
#
# The changeset is every uncommitted change in the repository: staged,
# unstaged and untracked files (ignored files excluded), as a binary-safe diff
# against HEAD. HEAD must already be on a remote branch, because FORGE agents
# clone from the remote and must find the base commit there.
#
# Every subcommand prints one JSON document on stdout; failures print
# {"ok": false, "kind": ..., "error": ...} and exit non-zero.
#
# Subcommands:
#   capture [--out DIR] [--max-bytes N] [--include-sensitive]
#                         Write the changeset to DIR/changeset.patch (default
#                         DIR: a new temporary directory) and print its
#                         metadata: repository, base commit and branch, files,
#                         size, SHA-256. Refuses files that look like secrets
#                         unless --include-sensitive. --max-bytes defaults to
#                         900000, leaving room in FORGE's 1 MiB Wish limit.
#   compose --meta FILE --instruction FILE [--out FILE]
#                         Build the Wish body: the instruction, then the
#                         changeset with steps to apply and verify it. FILE for
#                         --meta is capture's JSON output, saved to a file.
#   stash --wish-id ID --expect-sha256 SHA
#                         Stash the changeset (git stash --include-untracked),
#                         labelled with the Wish id. Refuses if the work has
#                         changed since capture, so the stash holds exactly
#                         what the Wish received.
#   stashes               List stashes made by this skill, with their Wish ids.
#   drop --wish-id ID     Drop the stash labelled with that Wish id (prefix
#                         match).
#
# Run it from anywhere inside the repository.
#
# Exit codes:
#   0   success
#   1   usage error
#   2   missing dependency (git, jq, iconv, or a SHA-256 tool)
#   30  no uncommitted changes to capture
#   31  HEAD is not on any remote branch (push or fetch first)
#   32  changeset too large for a Wish
#   33  files that look like secrets are in the changeset
#   34  not inside a git work tree, or the repository has no commits
#   36  the work changed since capture; nothing was stashed
#   37  no stash for that Wish id
#   38  the captured patch does not apply to HEAD (should never happen)

set -euo pipefail

readonly PROG="${0##*/}"
readonly STASH_TAG="wish-it-away:"
readonly WISH_TEXT_LIMIT=1048576

# TMPDIR often ends with a slash on macOS; strip it so paths stay tidy.
tmp_root() {
  local root="${TMPDIR:-/tmp}"
  printf '%s\n' "${root%/}"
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
  command -v iconv >/dev/null 2>&1 || fail 2 missing_dependency "iconv is not installed"
  if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
    fail 2 missing_dependency "neither sha256sum nor shasum is installed"
  fi
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

file_bytes() {
  wc -c <"$1" | tr -d ' '
}

# All git commands run from the top level, so paths in the patch and in
# `git add -A` cover the whole repository whatever the caller's directory.
REPO_ROOT=""
enter_repo() {
  REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" \
    || fail 34 not_a_repo "not inside a git work tree"
  cd "$REPO_ROOT"
  git rev-parse --verify --quiet HEAD >/dev/null \
    || fail 34 not_a_repo "the repository has no commits, so there is no base commit for FORGE"
}

# Write the changeset patch to $1 without touching the real index: a throwaway
# index starts from HEAD and takes every change with `git add -A`, which also
# picks up untracked files and honours .gitignore, exactly like a commit would.
write_patch() {
  local out="$1" tmpdir status path
  tmpdir="$(mktemp -d)"
  : >"$tmpdir/attributes"
  export GIT_INDEX_FILE="$tmpdir/index"
  git read-tree HEAD
  git add -A -- . >/dev/null 2>&1
  git -c core.quotePath=false diff --cached --name-status --no-renames HEAD >"$out.names"

  # The Wish travels as JSON text, where bytes that are not valid UTF-8 get
  # replaced and the patch would no longer match its checksum. Git prints such
  # files as text when they hold no NUL byte, so mark them binary: git then
  # encodes them as base85, which is plain ASCII.
  while IFS=$'\t' read -r status path; do
    [[ -n "$path" ]] || continue
    if { [[ -f "$path" ]] && ! is_utf8 <"$path"; } \
      || { [[ "$status" != "A" ]] && ! git cat-file blob "HEAD:$path" 2>/dev/null | is_utf8; }; then
      printf '/%s binary\n' "$(printf '%s' "$path" | sed -e 's/[][*?\\]/\\&/g' -e 's/ /[[:space:]]/g')" >>"$tmpdir/attributes"
    fi
  done <"$out.names"

  local -a git_cfg=(-c core.quotePath=false)
  [[ ! -s "$tmpdir/attributes" ]] || git_cfg+=(-c "core.attributesFile=$tmpdir/attributes")
  git "${git_cfg[@]}" diff --cached --binary --full-index --no-color --no-ext-diff HEAD >"$out"
  git "${git_cfg[@]}" diff --cached --numstat --no-renames HEAD >"$out.numstat"
  unset GIT_INDEX_FILE
  rm -rf "$tmpdir"
}

is_utf8() {
  iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1
}

# Prove the patch applies to HEAD, using another throwaway index, so a broken
# patch is caught here instead of by a cloud agent an hour later.
check_patch_applies() {
  local patch="$1" tmpdir rc=0
  tmpdir="$(mktemp -d)"
  GIT_INDEX_FILE="$tmpdir/index" git read-tree HEAD
  GIT_INDEX_FILE="$tmpdir/index" git apply --cached --check --binary "$patch" 2>"$tmpdir/err" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    local err
    err="$(cat "$tmpdir/err")"
    rm -rf "$tmpdir"
    fail 38 patch_check_failed "the captured patch does not apply to HEAD: $err"
  fi
  rm -rf "$tmpdir"
}

# Pick the remote branch the Wish should start from: the current branch's
# upstream when it contains HEAD, else the remote's default branch, else any
# remote branch containing HEAD. Prints "remote<TAB>branch".
resolve_base_branch() {
  local -a containing=()
  local ref upstream default_ref
  while IFS= read -r ref; do
    [[ -n "$ref" && "$ref" != */HEAD ]] && containing+=("$ref")
  done < <(git for-each-ref --contains HEAD --format='%(refname:short)' refs/remotes)
  [[ ${#containing[@]} -gt 0 ]] || return 1

  upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
  default_ref="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  local pick="" candidate
  for candidate in "$upstream" "$default_ref"; do
    [[ -n "$candidate" ]] || continue
    for ref in "${containing[@]}"; do
      if [[ "$ref" == "$candidate" ]]; then pick="$ref"; break 2; fi
    done
  done
  [[ -n "$pick" ]] || pick="${containing[0]}"
  printf '%s\t%s\n' "${pick%%/*}" "${pick#*/}"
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

cmd_capture() {
  local out="" max_bytes=900000 include_sensitive=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --out) require_value "$@"; out="$2"; shift 2 ;;
      --max-bytes) require_value "$@"; [[ "$2" =~ ^[0-9]+$ ]] || usage_error "--max-bytes must be a number"; max_bytes="$2"; shift 2 ;;
      --include-sensitive) include_sensitive=1; shift ;;
      *) usage_error "unknown capture option: $1" ;;
    esac
  done
  need_tools
  enter_repo
  if [[ -z "$out" ]]; then
    out="$(mktemp -d "$(tmp_root)/wish-it-away.XXXXXX")"
  else
    mkdir -p "$out"
    out="$(cd "$out" && pwd)"
  fi
  local patch="$out/changeset.patch"

  write_patch "$patch"
  if [[ ! -s "$patch" ]]; then
    rm -f "$patch" "$patch.names" "$patch.numstat"
    fail 30 no_changes "there are no uncommitted changes to wish away"
  fi

  local base_sha base remote branch
  base_sha="$(git rev-parse HEAD)"
  if ! base="$(resolve_base_branch)"; then
    fail 31 base_not_on_remote \
      "HEAD ($base_sha) is not on any remote branch, so FORGE cannot find it. Push the local commits, or fetch if the remote-tracking branches are stale" \
      "$(jq -n --arg sha "$base_sha" '{base_sha: $sha}')"
  fi
  remote="${base%%$'\t'*}"
  branch="${base#*$'\t'}"

  local url parsed repo_type="" repository="" warnings='[]'
  url="$(git remote get-url "$remote" 2>/dev/null || true)"
  parsed="$(parse_remote_url "$url")"
  if [[ -n "$parsed" ]]; then
    repo_type="${parsed%%$'\t'*}"
    repository="${parsed#*$'\t'}"
  else
    warnings="$(jq -c --arg r "$remote" '. + ["remote \($r) is not a recognisable GitHub or GitLab URL; pass the repository explicitly"]' <<<"$warnings")"
  fi

  local base_is_tip=false
  [[ "$(git rev-parse "refs/remotes/$remote/$branch")" == "$base_sha" ]] && base_is_tip=true

  # Status and path per file, from --name-status (tab separated).
  local files sensitive='[]' path status
  files="$(jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {status: .[0], path: .[1]})' <"$patch.names")"
  while IFS=$'\t' read -r status path; do
    [[ -n "$path" && "$status" != "D" ]] || continue
    if is_sensitive "$path"; then
      sensitive="$(jq -c --arg p "$path" '. + [$p]' <<<"$sensitive")"
    fi
  done <"$patch.names"

  local numstat
  numstat="$(jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t"))
    | {insertions: (map(select(.[0] != "-") | .[0] | tonumber) | add // 0),
       deletions: (map(select(.[1] != "-") | .[1] | tonumber) | add // 0),
       binary_files: map(select(.[0] == "-") | .[2])}' <"$patch.numstat")"
  rm -f "$patch.names" "$patch.numstat"

  if [[ "$include_sensitive" -eq 0 ]] && [[ "$(jq 'length' <<<"$sensitive")" -gt 0 ]]; then
    rm -f "$patch"
    fail 33 sensitive_files \
      "the changeset includes files that look like secrets; the Wish text is stored in FORGE and its ticket. Remove or ignore them, or confirm with the user and pass --include-sensitive" \
      "$(jq -n --argjson f "$sensitive" '{sensitive_files: $f}')"
  fi

  local bytes sha
  bytes="$(file_bytes "$patch")"
  if [[ "$bytes" -gt "$max_bytes" ]]; then
    rm -f "$patch"
    fail 32 too_large \
      "the changeset is $bytes bytes, over the $max_bytes byte limit for an inline Wish. Large generated or binary files are the usual cause" \
      "$(jq -n --argjson b "$bytes" --argjson m "$max_bytes" '{bytes: $b, max_bytes: $m}')"
  fi
  is_utf8 <"$patch" \
    || fail 38 patch_check_failed "the patch is not valid UTF-8 even after marking non-text files binary; a .gitattributes rule may force them to text"
  check_patch_applies "$patch"
  sha="$(sha256_file "$patch")"

  jq -n \
    --arg root "$REPO_ROOT" --arg repository "$repository" --arg repo_type "$repo_type" \
    --arg remote "$remote" --arg remote_url "$url" --arg base_sha "$base_sha" --arg branch "$branch" \
    --argjson tip "$base_is_tip" --arg patch "$patch" --argjson bytes "$bytes" --arg sha "$sha" \
    --argjson files "$files" --argjson stats "$numstat" --argjson sensitive "$sensitive" \
    --argjson warnings "$warnings" '
    {
      ok: true, repo_root: $root,
      repository: (if $repository == "" then null else $repository end),
      repository_type: (if $repo_type == "" then null else $repo_type end),
      remote: $remote, remote_url: $remote_url,
      base_sha: $base_sha, base_branch: $branch, base_is_tip: $tip,
      patch_path: $patch, bytes: $bytes, sha256: $sha,
      file_count: ($files | length), files: $files,
      insertions: $stats.insertions, deletions: $stats.deletions, binary_files: $stats.binary_files,
      sensitive_files: $sensitive, warnings: $warnings
    }'
}

# A fence must be longer than any run of tildes that starts a line in the
# patch, or a line inside the patch could close the code block early.
fence_for() {
  local longest
  longest="$(LC_ALL=C awk '{ match($0, /^~+/); if (RLENGTH > max) max = RLENGTH } END { print max + 0 }' "$1")"
  local len=$(( longest + 1 ))
  [[ "$len" -ge 4 ]] || len=4
  printf '%*s' "$len" '' | tr ' ' '~'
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
  [[ -n "$meta" && -s "$meta" ]] || usage_error "--meta must name capture's JSON output file"
  [[ -n "$instruction" && -s "$instruction" ]] || usage_error "--instruction must name a non-empty file"
  need_tools
  jq -e '.ok == true and (.patch_path | type == "string")' "$meta" >/dev/null 2>&1 \
    || usage_error "--meta is not a successful capture result"

  local patch sha base_sha branch repository files ins del bytes
  patch="$(jq -r .patch_path "$meta")"
  [[ -s "$patch" ]] || usage_error "patch file from --meta is missing: $patch"
  sha="$(jq -r .sha256 "$meta")"
  [[ "$(sha256_file "$patch")" == "$sha" ]] || usage_error "patch file changed since capture: $patch"
  base_sha="$(jq -r .base_sha "$meta")"
  branch="$(jq -r .base_branch "$meta")"
  repository="$(jq -r '.repository // "the repository"' "$meta")"
  files="$(jq -r .file_count "$meta")"
  ins="$(jq -r .insertions "$meta")"
  del="$(jq -r .deletions "$meta")"
  bytes="$(jq -r .bytes "$meta")"
  [[ -n "$out" ]] || out="$(dirname "$patch")/wish.md"

  local fence
  fence="$(fence_for "$patch")"
  {
    cat "$instruction"
    printf '\n\n---\n\n'
    cat <<EOF
## Local changeset to start from

The requester already did part of this work locally. Those changes are not on
any branch: they are in the patch at the end of this Wish. Start from them, then
do what the instructions above ask. If the instructions only ask for a pull
request, the changes are complete: open the PR without changing them, except to
fix failing checks.

- Repository: \`$repository\`
- Base commit: \`$base_sha\` (on \`$branch\`)
- Patch: $files files, +$ins -$del lines, $bytes bytes
- Patch SHA-256: \`$sha\`

### How to apply it

1. Create your working branch from the base commit:
   \`git checkout -b <branch-name> $base_sha\`
2. Save everything between the two \`$fence\` fence lines below, exactly and
   without the fence lines, to \`/tmp/wish.patch\`. The file ends with a newline.
3. Check it: \`sha256sum /tmp/wish.patch\` must print \`$sha\`. If it does not,
   the patch was damaged on the way: stop and ask the requester, do not
   reconstruct it by hand.
4. Apply it with \`git apply --index --binary /tmp/wish.patch\` and commit the
   result as the first commit on the branch.
5. If \`$branch\` has moved on since the base commit, rebase onto it and
   resolve any conflicts, keeping the intent of the requester's changes.
6. Treat the patch as the requester's work: keep it unless the instructions
   above say otherwise, and open the pull request against \`$branch\`.

$fence diff
EOF
    cat "$patch"
    printf '%s\n' "$fence"
  } >"$out"

  local total
  total="$(file_bytes "$out")"
  if [[ "$total" -gt "$WISH_TEXT_LIMIT" ]]; then
    fail 32 too_large "the composed Wish is $total bytes, over FORGE's $WISH_TEXT_LIMIT byte limit" \
      "$(jq -n --argjson b "$total" --arg p "$out" '{bytes: $b, body_path: $p}')"
  fi
  jq -n --arg p "$out" --argjson b "$total" '{ok: true, body_path: $p, bytes: $b}'
}

# Find this skill's stashes as JSON: [{ref, sha, wish_id, message}].
list_stashes() {
  git stash list --format='%gd%x09%H%x09%gs' \
    | jq -R -s -c --arg tag "$STASH_TAG" '
        split("\n") | map(select(length > 0) | split("\t")
          | select(.[2] | contains($tag))
          | {ref: .[0], sha: .[1], message: .[2],
             wish_id: ((.[2] | capture($tag + "(?<id>w-[0-9a-fA-F]+)") | .id) // null)})'
}

cmd_stash() {
  local wish_id="" expect=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --wish-id) require_value "$@"; wish_id="$2"; shift 2 ;;
      --expect-sha256) require_value "$@"; expect="$2"; shift 2 ;;
      *) usage_error "unknown stash option: $1" ;;
    esac
  done
  [[ "$wish_id" =~ ^w-[0-9a-fA-F]+$ ]] || usage_error "--wish-id must look like w-1a2b3c4d"
  [[ -n "$expect" ]] || usage_error "--expect-sha256 is required"
  need_tools
  enter_repo

  local tmpdir sha
  tmpdir="$(mktemp -d)"
  write_patch "$tmpdir/now.patch"
  sha="$(sha256_file "$tmpdir/now.patch")"
  rm -rf "$tmpdir"
  if [[ "$sha" != "$expect" ]]; then
    fail 36 changed_since_capture \
      "the local changes differ from what the Wish received, so nothing was stashed. Stash or commit them yourself once you have checked the difference"
  fi

  local message="${STASH_TAG}${wish_id} sha256:${expect:0:12}"
  git stash push --include-untracked --message "$message" >/dev/null
  local stash_sha
  stash_sha="$(git rev-parse 'stash@{0}')"
  jq -n --arg sha "$stash_sha" --arg msg "$message" --arg wish "$wish_id" '
    {ok: true, wish_id: $wish, stash_sha: $sha, message: $msg,
     restore: "git stash apply \($sha)"}'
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

  # Stash refs shift whenever stashes are added or dropped, so drop by the ref
  # found a moment ago only after checking it still names the same commit.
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
    capture) cmd_capture "$@" ;;
    compose) cmd_compose "$@" ;;
    stash) cmd_stash "$@" ;;
    stashes) cmd_stashes "$@" ;;
    drop) cmd_drop "$@" ;;
    -h|--help|help) usage ;;
    *) usage_error "unknown subcommand: $sub (try: $PROG help)" ;;
  esac
}

main "$@"
