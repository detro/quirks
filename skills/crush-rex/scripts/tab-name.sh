#!/usr/bin/env bash
#
# tab-name.sh - Derive short project names and dynamically label Crush's Rex tab.
#
# Usage:
#   tab-name.sh --candidates [DIR]
#   tab-name.sh --print [DIR]
#   tab-name.sh --project PROJECT [--task TASK]
#   tab-name.sh --task TASK [DIR]
#   tab-name.sh --name LABEL
#   tab-name.sh --hook [DIR]
#   tab-name.sh [DIR]
#
# Modes:
#   --candidates  Print every project name candidate with its source and mark
#                 (*) the script's fallback pick. Does not talk to Rex.
#   --print       Print the script's uncased fallback pick. Does not talk to Rex.
#   --project P   Set the tab to "P" (when --task is omitted) or "P · TASK".
#                 TASK is enforced in code to be 1 to 4 words maximum. Records P
#                 in a per-pane temp file so later --task updates can omit --project.
#   --task TASK   Update the active 1-4 word task using the stored project name
#                 (or the fallback project name when none was stored yet).
#   --name LABEL  Set the tab to the exact literal LABEL (for explicit user
#                 requests that intentionally bypass the "Project · Task" format).
#   --hook        For the SessionStart hook. Reads hook JSON on stdin and skips
#                 when `.source == "resume"` so resumed tabs keep their dynamic
#                 label. On fresh sessions, sets the fallback pick unless the
#                 tab already begins with that project name (ignoring case and
#                 separators).
#   (none)        Set the fallback project placeholder without reading stdin
#                 (safe to call at crushrc load time; preserves existing labels
#                 for the same project).
#
# Candidate sources (local files only; no network calls):
#   readme-prefix  Short prefix in "# TFZK: Terraform provider for ZooKeeper".
#   readme-title   Short top-level README heading.
#   github-org     GitHub remote owner (or go.mod github.com owner), flagged if
#                  it matches the user's personal account.
#   manifest       Agreed name across go.mod, Cargo.toml, package.json,
#                  pyproject.toml, or settings.gradle(.kts).
#   directory      Git top-level folder name, else DIR basename.
#
# Exit codes:
#   0  Tab renamed, left unchanged, or no-op (outside Rex / resumed session).
#   1  Rex failed to rename the tab, or no project name could be derived.
#   2  Invalid arguments (e.g. --task over 4 words), or missing `jq`.

set -euo pipefail

export REX_LIB_CALLER="tab-name"
# shellcheck source=lib/rex-env.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/rex-env.sh"

usage() {
  sed -n '3,44p' "$0" | sed 's/^# \{0,1\}//' >&2
}

short_max=12
org_max=8
title_max=24
hook_read_timeout=2
separator=" · "

print_only=false
candidates_only=false
hook_mode=false
explicit_name=""
project_arg=""
task_arg=""
has_project=false
has_task=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --print)
      print_only=true
      shift
      ;;
    --candidates)
      candidates_only=true
      shift
      ;;
    --hook)
      hook_mode=true
      shift
      ;;
    --project)
      if [[ $# -lt 2 || -z "${2//[[:space:]]/}" ]]; then
        echo "tab-name: --project requires a non-empty value" >&2
        exit 2
      fi
      project_arg="$2"
      has_project=true
      shift 2
      ;;
    --task)
      if [[ $# -lt 2 || -z "${2//[[:space:]]/}" ]]; then
        echo "tab-name: --task requires a non-empty 1-4 word value" >&2
        exit 2
      fi
      task_arg="$2"
      has_task=true
      shift 2
      ;;
    --name)
      if [[ $# -lt 2 || -z "${2//[[:space:]]/}" ]]; then
        echo "tab-name: --name requires a non-empty value" >&2
        exit 2
      fi
      explicit_name="$2"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    --*)
      echo "tab-name: unknown option: $1" >&2
      usage
      exit 2
      ;;
    *)
      break
      ;;
  esac
done

structured_mode=false
if [[ "$has_project" == true || "$has_task" == true ]]; then
  structured_mode=true
fi

exclusive=0
[[ "$print_only" == true ]] && exclusive=$((exclusive + 1))
[[ "$candidates_only" == true ]] && exclusive=$((exclusive + 1))
[[ "$hook_mode" == true ]] && exclusive=$((exclusive + 1))
[[ -n "$explicit_name" ]] && exclusive=$((exclusive + 1))
[[ "$structured_mode" == true ]] && exclusive=$((exclusive + 1))

if [[ $# -gt 1 || $exclusive -gt 1 ]]; then
  usage
  exit 2
fi

collapse_space() {
  printf '%s' "$1" | tr -d '[:cntrl:]' | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'
}

lower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

squash() {
  lower "$1" | tr -cd 'a-z0-9'
}

# Validate --task word count early (1 to 4 words maximum).
if [[ "$has_task" == true ]]; then
  task_arg=$(collapse_space "$task_arg")
  # Strip accidental leading separator characters if passed.
  task_arg=$(printf '%s' "$task_arg" | sed -E 's/^[·:/-]+[[:space:]]*//')
  read -r -a task_words <<<"$task_arg"
  word_count=${#task_words[@]}
  if ((word_count < 1 || word_count > 4)); then
    echo "tab-name: --task must be 1 to 4 words maximum (got $word_count: '$task_arg')" >&2
    exit 2
  fi
fi

# Resumed sessions retain the label the agent already established.
if [[ "$hook_mode" == true && ! -t 0 ]]; then
  payload=""
  IFS= read -r -d '' -t "$hook_read_timeout" payload || true
  if command -v jq >/dev/null 2>&1 &&
    [[ "$(printf '%s' "$payload" | jq -r '.source // empty' 2>/dev/null || true)" == "resume" ]]; then
    exit 0
  fi
fi

dir="${1:-${CRUSH_CWD:-$PWD}}"
if [[ ! -d "$dir" ]]; then
  echo "tab-name: not a directory: $dir" >&2
  exit 2
fi

has_jq=true
command -v jq >/dev/null 2>&1 || has_jq=false

name_from_gomod() {
  local file="$1/go.mod" path
  [[ -f "$file" ]] || return 0
  path=$(awk '$1 == "module" { print $2; exit }' "$file" | tr -d '"')
  path=${path%/}
  if [[ "$path" =~ /v[0-9]+$ ]]; then
    path=${path%/*}
  fi
  printf '%s\n' "${path##*/}"
}

name_from_toml() {
  local file="$1" sections="$2"
  [[ -f "$file" ]] || return 0
  SECTIONS="$sections" awk '
    /^\[/ { wanted = ($0 ~ ENVIRON["SECTIONS"]) }
    wanted && /^name[[:space:]]*=/ {
      gsub(/^name[[:space:]]*=[[:space:]]*["'"'"']|["'"'"'].*$/, "")
      print
      exit
    }
  ' "$file"
}

name_from_package_json() {
  local file="$1/package.json" name
  [[ -f "$file" && "$has_jq" == true ]] || return 0
  name=$(jq -r '.name // empty' "$file" 2>/dev/null || true)
  printf '%s\n' "${name##*/}"
}

name_from_gradle() {
  local file
  for file in "$1/settings.gradle" "$1/settings.gradle.kts"; do
    [[ -f "$file" ]] || continue
    sed -nE "s/^rootProject\.name[[:space:]]*=[[:space:]]*[\"']([^\"']+)[\"'].*/\1/p" "$file" | head -n 1
    return 0
  done
}

github_org() {
  local remote url org=""
  remote=$(git -C "$root" remote get-url origin 2>/dev/null || true)
  if [[ -z "$remote" ]]; then
    url=$(git -C "$root" remote 2>/dev/null | head -n 1 || true)
    [[ -z "$url" ]] || remote=$(git -C "$root" remote get-url "$url" 2>/dev/null || true)
  fi
  if [[ -n "$remote" ]]; then
    org=$(printf '%s\n' "$remote" |
      sed -nE 's#^(git@|ssh://git@|https?://([^@/]+@)?)github\.com[:/]([^/]+)/[^/]+(\.git)?/?$#\3#p')
    if [[ -z "$org" ]]; then
      org=$(printf '%s\n' "$remote" |
        sed -nE 's#^(git@|ssh://git@|https?://([^@/]+@)?)github\.com[:/]([^/]+)/[^/]+/?$#\3#p')
    fi
    org=${org%.git}
  fi
  if [[ -z "$org" && -f "$root/go.mod" ]]; then
    org=$(awk '$1 == "module" { print $2; exit }' "$root/go.mod" | tr -d '"' |
      sed -nE 's#^github\.com/([^/]+)/.*#\1#p')
  fi
  printf '%s\n' "$org"
}

own_accounts() {
  local hosts="${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}/hosts.yml"
  {
    printf '%s\n' "${USER:-}"
    git config --get github.user 2>/dev/null || true
    if [[ -f "$hosts" ]]; then
      awk '
        /^[[:space:]]+users:[[:space:]]*$/ { in_users = 1; child = -1; next }
        in_users {
          if ($0 ~ /^[[:space:]]*$/) { next }
          match($0, /^[[:space:]]*/)
          indent = RLENGTH
          if (child < 0) { child = indent }
          if (indent < child) {
            in_users = 0
          } else {
            if (indent == child && $0 ~ /:[[:space:]]*$/) {
              key = $0
              gsub(/[[:space:]:]/, "", key)
              print key
            }
            next
          }
        }
        /^[[:space:]]+user:[[:space:]]/ { print $2 }
      ' "$hosts"
    fi
  } | sed '/^[[:space:]]*$/d' | tr '[:upper:]' '[:lower:]' | sort -u
}

readme_title() {
  local file raw
  for file in "$root/README.md" "$root/README.markdown" "$root/README" "$root/readme.md"; do
    [[ -f "$file" ]] || continue
    raw=$(awk '/^```/ { fence = !fence } !fence && /^# / { print; exit }' "$file" | head -n 1)
    [[ -n "$raw" ]] || continue
    printf '%s\n' "$raw" | sed -E '
      s/^#[[:space:]]+//
      s/!\[[^]]*\]\([^)]*\)//g
      s/\[([^]]*)\]\([^)]*\)/\1/g
      s/<[^>]*>//g
      s/[`*]//g
      s/^[(\[][^])]*[])][[:space:]]*//
      s/[[:space:]]+$//
    '
    return 0
  done
}

derive_project() {
  root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true)
  [[ -n "$root" ]] || root=$(cd "$dir" && pwd)

  manifest_names=$(
    {
      name_from_gomod "$root"
      name_from_toml "$root/Cargo.toml" '^\[package\]'
      name_from_package_json "$root"
      name_from_toml "$root/pyproject.toml" '^\[(project|tool\.poetry)\]'
      name_from_gradle "$root"
    } | sed '/^[[:space:]]*$/d' | sort -u
  )
  directory_name="${root##*/}"

  if [[ -n "$manifest_names" && "$(printf '%s\n' "$manifest_names" | wc -l)" -eq 1 ]]; then
    base="$manifest_names"
    base_source="manifest"
  else
    base="$directory_name"
    base_source="directory"
  fi
  base=$(collapse_space "$base")

  org=$(github_org)
  org_is_own=false
  if [[ -n "$org" ]] && own_accounts | grep -Fxq -- "$(lower "$org")"; then
    org_is_own=true
  fi

  title=$(collapse_space "$(readme_title)")
  prefix=""
  whole_title=""
  if [[ -n "$title" ]]; then
    prefix=$(printf '%s\n' "$title" |
      sed -nE 's/^([A-Za-z0-9][A-Za-z0-9_.+-]*)[[:space:]]*(:|[[:space:]]-|[[:space:]]\xe2\x80\x93|[[:space:]]\xe2\x80\x94|\|)[[:space:]]+.+$/\1/p' 2>/dev/null || true)
    if [[ -z "$prefix" ]]; then
      prefix=$(printf '%s\n' "$title" |
        sed -nE 's/^([A-Za-z0-9][A-Za-z0-9_.+-]*)[[:space:]]*(:|[[:space:]]-|\|)[[:space:]]+.+$/\1/p')
    fi
    if [[ -z "$prefix" && ${#title} -le $title_max ]]; then
      whole_title="$title"
    fi
  fi

  is_acronym() {
    [[ "$1" =~ ^[A-Z0-9]{2,8}$ && "$1" =~ [A-Z] ]]
  }

  org_short_enough() {
    [[ -n "$org" && "$org_is_own" == false && "$org" =~ ^[A-Za-z0-9][A-Za-z0-9-]{1,$((org_max - 1))}$ ]]
  }

  org_backed_by_readme() {
    [[ -n "$title" ]] && printf '%s\n' "$title" | grep -Eiq -- "(^|[^A-Za-z0-9])$(printf '%s' "$org" | sed 's/[][\.*^$/+?(){}|-]/\\&/g')([^A-Za-z0-9]|$)"
  }

  pick="$base"
  pick_source="$base_source"
  if ((${#base} > short_max)); then
    if [[ -n "$prefix" ]] && { is_acronym "$prefix" || { [[ -n "$org" ]] && [[ "$(lower "$prefix")" == "$(lower "$org")" ]]; }; }; then
      pick="$prefix"
      pick_source="readme-prefix"
    elif org_short_enough && org_backed_by_readme; then
      pick="$org"
      pick_source="github-org"
    elif [[ -n "$whole_title" && ${#whole_title} -le $short_max ]] &&
      { [[ "$(squash "$base")" == *"$(squash "$whole_title")"* ]] || [[ "$(squash "$whole_title")" == *"$(squash "$base")"* ]]; }; then
      pick="$whole_title"
      pick_source="readme-title"
    fi
  fi
}

if [[ "$candidates_only" == true ]]; then
  derive_project
  {
    printf 'PICK\tSOURCE\tNAME\tNOTE\n'
    mark() { [[ "$pick_source" == "$1" ]] && printf '*' || printf '-'; }
    [[ -z "$prefix" ]] || printf '%s\treadme-prefix\t%s\t%s\n' "$(mark readme-prefix)" "$prefix" "named by the README title"
    [[ -z "$whole_title" ]] || printf '%s\treadme-title\t%s\t%s\n' "$(mark readme-title)" "$whole_title" "the README title"
    if [[ -n "$org" ]]; then
      note="owner of the GitHub remote"
      if [[ "$org_is_own" == true ]]; then
        note="personal account, not a project name"
      elif ! org_short_enough; then
        note="owner of the GitHub remote (longer than $org_max chars)"
      elif org_backed_by_readme; then
        note="owner of the GitHub remote (mentioned in README title)"
      else
        note="owner of the GitHub remote (not in README title, verify it is single-project)"
      fi
      printf '%s\tgithub-org\t%s\t%s\n' "$(mark github-org)" "$org" "$note"
    fi
    if [[ "$base_source" == "manifest" ]]; then
      printf '%s\tmanifest\t%s\t%s\n' "$(mark manifest)" "$base" "all manifests agree"
      [[ "$(squash "$directory_name")" == "$(squash "$base")" ]] ||
        printf '%s\tdirectory\t%s\t%s\n' "-" "$directory_name" "repository folder name"
    else
      printf '%s\tdirectory\t%s\t%s\n' "$(mark directory)" "$directory_name" "repository folder name"
      [[ -z "$manifest_names" ]] || printf '%s\tmanifest\t%s\t%s\n' "-" "$(printf '%s' "$manifest_names" | tr '\n' ',' | sed 's/,$//')" "manifests disagree"
    fi
  } | column -t -s "$(printf '\t')"
  exit 0
fi

if [[ "$print_only" == true ]]; then
  derive_project
  if [[ -z "$pick" ]]; then
    echo "tab-name: could not derive a project name from $dir" >&2
    exit 1
  fi
  printf '%s\n' "$pick"
  exit 0
fi

rex_in_rex || exit 0
rex_require_jq

state_file="$(rex_tmp_dir)/crush-rex-tab-$(rex_pane_key).json"
stored_project=""
if [[ -f "$state_file" ]]; then
  stored_project=$(jq -r '.project // empty' "$state_file" 2>/dev/null || true)
fi

final_project=""
final_task=""
final_label=""

if [[ -n "$explicit_name" ]]; then
  final_label=$(collapse_space "$explicit_name")
elif [[ "$structured_mode" == true ]]; then
  if [[ "$has_project" == true ]]; then
    final_project=$(collapse_space "$project_arg")
  elif [[ -n "$stored_project" ]]; then
    final_project="$stored_project"
  else
    derive_project
    final_project="$pick"
  fi
  if [[ -z "$final_project" ]]; then
    echo "tab-name: could not determine project name; pass --project PROJECT" >&2
    exit 1
  fi
  if [[ "$has_task" == true ]]; then
    final_task="$task_arg"
    final_label="${final_project}${separator}${final_task}"
  else
    final_label="$final_project"
  fi
else
  derive_project
  if [[ -z "$pick" ]]; then
    echo "tab-name: could not derive a project name from $dir" >&2
    exit 1
  fi
  final_project="$pick"
  final_label="$pick"
fi

session=$(rex_own_session_id)
window=$(rex_own_window_id)
if [[ -z "$session" || -z "$window" ]]; then
  echo "tab-name: could not resolve the Rex window for $REX_BLOCK" >&2
  exit 1
fi

# Placeholder mode (hook / no flags) never overwrites a cased or task-suffixed
# label whose project portion already matches the derived project name.
if [[ -z "$explicit_name" && "$structured_mode" == false ]]; then
  current=$(rex_tab_label "$window" "$session")
  cur_project="${current%%"${separator}"*}"
  if [[ -n "$cur_project" && "$(squash "$cur_project")" == "$(squash "$final_label")" ]]; then
    printf '%s\n' "$current"
    exit 0
  fi
fi

rex window rename -s "$session" -- "$window" "$final_label" >/dev/null || exit 1

umask 077
jq -n \
  --arg project "${final_project:-$stored_project}" \
  --arg task "$final_task" \
  --arg label "$final_label" \
  --arg window "$window" \
  '{project: $project, task: $task, label: $label, window_id: $window}' \
  >"$state_file"

printf '%s\n' "$final_label"
