#!/usr/bin/env bash
#
# tab-name.sh - Name the Rex tab this agent runs in after the project, as
# short as the project allows.
#
# Usage:
#   tab-name.sh --candidates [DIR]
#   tab-name.sh --print [DIR]
#   tab-name.sh --name NAME
#   tab-name.sh --hook [DIR]
#   tab-name.sh [DIR]
#
# Modes:
#   --candidates  Print every name the project offers, with where it came from,
#                 and mark the one the script would pick. Does not talk to Rex.
#                 This is what the agent reads to choose the short name.
#   --print       Print the name the script would pick, uncased as found. Does
#                 not talk to Rex, so it also works outside Rex.
#   --name NAME   Set the tab to exactly NAME. Always renames. The caller decides
#                 the name and its casing, because a person or an LLM does that
#                 better than a script (acronyms, brand names, "iOS").
#   --hook        For the SessionStart hook. Reads the hook payload on stdin and
#                 does nothing when the session is resumed (source "resume"), so
#                 a name the agent chose is not overwritten. Otherwise behaves
#                 like the mode below.
#   (none)        Set the tab to the name the script picks, but only if the tab
#                 does not already carry that name in any casing. A placeholder:
#                 it never undoes "Quirks" when it would only write "quirks".
#
# Arguments:
#   DIR           Directory to derive the name from.
#                 Default: $CRUSH_CWD if set, otherwise the current directory.
#
# Where names come from (see --candidates):
#   readme-prefix  "TFZK" in a README title like "# TFZK: Terraform provider for
#                  ZooKeeper". The project names itself.
#   readme-title   The whole README title, when it is short.
#   github-org     The owner of the GitHub remote (or of the go.mod module path).
#                  Noted as such when it is the user's own account, which is a
#                  person, not a project.
#   manifest       The name in go.mod, Cargo.toml, package.json, pyproject.toml
#                  or settings.gradle(.kts), when they all agree.
#   directory      The name of the git top-level directory, or of DIR outside git.
#
# Which one the script picks: the manifest name, or the directory name, when it
# is short (up to 12 characters). When it is longer, a shorter name that the
# project itself supports wins, in this order: an acronym in the README title (or
# one that matches the GitHub org); the GitHub org, when it is short (up to 8
# characters), not the user's own account, and the README title also says it; the
# README title, when it is short and echoes the long name. A GitHub org that
# nothing else backs is listed by --candidates but never picked, because an org
# often holds many projects.
#
# The tab is the Rex window that contains $REX_BLOCK, the pane this script runs
# in. Rex sets REX_SESSION and REX_BLOCK in every terminal it opens.
#
# Exit codes:
#   0  Tab renamed, left as is, or nothing to do (not running inside Rex, or a
#      resumed session in --hook mode).
#   1  Rex refused or failed the rename, or no name could be found.
#   2  Bad usage, or a required tool (jq) is missing.

set -euo pipefail

export REX_LIB_CALLER="tab-name"
# shellcheck source=lib/rex-env.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/rex-env.sh"

usage() {
  sed -n '3,61p' "$0" | sed 's/^# \{0,1\}//' >&2
}

short_max=12
org_max=8
title_max=24
hook_read_timeout=2

print_only=false
candidates_only=false
hook_mode=false
explicit_name=""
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
    --name)
      if [[ $# -lt 2 || -z "${2//[[:space:]]/}" ]]; then
        echo "tab-name: --name needs a non-empty value" >&2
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
exclusive=0
[[ "$print_only" == true ]] && exclusive=$((exclusive + 1))
[[ "$candidates_only" == true ]] && exclusive=$((exclusive + 1))
[[ "$hook_mode" == true ]] && exclusive=$((exclusive + 1))
[[ -n "$explicit_name" ]] && exclusive=$((exclusive + 1))
if [[ $# -gt 1 || $exclusive -gt 1 ]]; then
  usage
  exit 2
fi

# A resumed session keeps the name it already has: the agent may have chosen a
# better one than any script would, and a hook cannot tell.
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

lower() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

# Lowercase letters and digits only, to compare names across separators.
squash() {
  lower "$1" | tr -cd 'a-z0-9'
}

collapse_space() {
  printf '%s' "$1" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'
}

name_from_gomod() {
  local file="$1/go.mod" path
  [[ -f "$file" ]] || return 0
  path=$(awk '$1 == "module" { print $2; exit }' "$file" | tr -d '"')
  path=${path%/}
  # "example.com/org/app/v2" is app v2, not "v2".
  if [[ "$path" =~ /v[0-9]+$ ]]; then
    path=${path%/*}
  fi
  printf '%s\n' "${path##*/}"
}

# Reads `name = "value"` from the first section of a TOML file that matches the
# extended regex in $2.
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
  # "@scope/app" is app.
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

# The owner of the GitHub remote, else of the go.mod module path. Only
# github.com is understood: other hosts have other ideas of what an owner is.
github_org() {
  local remote url org=""
  remote=$(git -C "$root" remote get-url origin 2>/dev/null || true)
  if [[ -z "$remote" ]]; then
    url=$(git -C "$root" remote 2>/dev/null | head -n 1 || true)
    [[ -z "$url" ]] || remote=$(git -C "$root" remote get-url "$url" 2>/dev/null || true)
  fi
  if [[ -n "$remote" ]]; then
    org=$(printf '%s\n' "$remote" |
      sed -nE 's#^(git@|ssh://git@|https?://([^@/]+@)?)github\.com[:/]([^/]+)/[^/]+/?$#\3#p')
  fi
  if [[ -z "$org" && -f "$root/go.mod" ]]; then
    org=$(awk '$1 == "module" { print $2; exit }' "$root/go.mod" | tr -d '"' |
      sed -nE 's#^github\.com/([^/]+)/.*#\1#p')
  fi
  printf '%s\n' "$org"
}

# The accounts that are the user themself, lowercase, one per line. Read from
# local files only: nothing here may reach the network.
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

# The first top-level heading of the README, with markdown and badges removed.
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
    sed -nE 's/^([A-Za-z0-9][A-Za-z0-9_.+-]*)[[:space:]]*(:|[[:space:]]-|[[:space:]]–|[[:space:]]—|\|)[[:space:]]+.+$/\1/p')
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

# A short org is only trusted when the README title also says it. An org often
# holds many projects (google, hashicorp), and naming every one of them after
# the org would give them all the same tab. When the README does not back it,
# the org stays a candidate for the agent to judge, never the script's pick.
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

if [[ "$candidates_only" == true ]]; then
  {
    printf 'PICK\tSOURCE\tNAME\tNOTE\n'
    mark() { [[ "$pick_source" == "$1" ]] && printf '*' || printf '-'; }
    [[ -z "$prefix" ]] || printf '%s\treadme-prefix\t%s\t%s\n' "$(mark readme-prefix)" "$prefix" "named by the README title"
    [[ -z "$whole_title" ]] || printf '%s\treadme-title\t%s\t%s\n' "$(mark readme-title)" "$whole_title" "the README title"
    if [[ -n "$org" ]]; then
      note="owner of the GitHub remote"
      if [[ "$org_is_own" == true ]]; then
        note="your own account: a person, not a project"
      elif ! org_short_enough; then
        note="owner of the GitHub remote; too long to be a tab name"
      elif org_backed_by_readme; then
        note="owner of the GitHub remote; the README title mentions it"
      else
        note="owner of the GitHub remote; the README does not mention it, so judge it yourself"
      fi
      printf '%s\tgithub-org\t%s\t%s\n' "$(mark github-org)" "$org" "$note"
    fi
    if [[ "$base_source" == "manifest" ]]; then
      printf '%s\tmanifest\t%s\t%s\n' "$(mark manifest)" "$base" "all manifests agree"
      [[ "$(squash "$directory_name")" == "$(squash "$base")" ]] ||
        printf '%s\tdirectory\t%s\t%s\n' "-" "$directory_name" "name of the repository folder"
    else
      printf '%s\tdirectory\t%s\t%s\n' "$(mark directory)" "$directory_name" "name of the repository folder"
      [[ -z "$manifest_names" ]] || printf '%s\tmanifest\t%s\t%s\n' "-" "$(printf '%s' "$manifest_names" | tr '\n' ',' | sed 's/,$//')" "manifests disagree"
    fi
  } | column -t -s "$(printf '\t')"
  exit 0
fi

name="$pick"
if [[ -n "$explicit_name" ]]; then
  name=$(collapse_space "$explicit_name")
fi

if [[ -z "$name" ]]; then
  echo "tab-name: could not derive a project name from $dir" >&2
  exit 1
fi

if [[ "$print_only" == true ]]; then
  printf '%s\n' "$name"
  exit 0
fi

rex_in_rex || exit 0
rex_require_jq

window=$(rex_own_window_id)
if [[ -z "$window" ]]; then
  echo "tab-name: could not find the tab of $REX_BLOCK" >&2
  exit 1
fi

if [[ -z "$explicit_name" ]]; then
  current=$(rex_tab_label "$window")
  if [[ "$(lower "$current")" == "$(lower "$name")" ]]; then
    printf '%s\n' "$current"
    exit 0
  fi
fi

mapfile -t session_args < <(rex_session_args)
rex window rename ${session_args[@]+"${session_args[@]}"} "$window" "$name" >/dev/null || exit 1
printf '%s\n' "$name"
