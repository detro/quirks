#!/usr/bin/env bash
#
# cdm-config.sh - configure chrome-devtools-mcp in Crush's global crushrc, so
# that Crush always drives an isolated, private, throwaway Chrome instance.
#
# This script performs LOCAL operations only: it never talks to the network.
# Installing the npm package is the agent's job (see SKILL.md).
#
# Subcommands:
#   check                       Report Node.js, npm, and the installed
#                               chrome-devtools-mcp version against the
#                               version of the vendored guides.
#   snippet [browser-options]   Print the managed crushrc block to stdout.
#   apply   [browser-options] [--crushrc PATH] [--dry-run]
#                               Write (or replace) the managed block in the
#                               crushrc, after backing it up. Prints a diff.
#                               With --dry-run, only prints the diff.
#   current [--crushrc PATH]    Print the options of the managed block that is
#                               in the crushrc now, in the form `apply` takes.
#                               Use it before a change, so that options the
#                               user did not ask to change are kept.
#   features                    List the optional tool groups (--feature).
#   remove  [--crushrc PATH] [--dry-run]
#                               Delete the managed block, after a backup.
#                               With --dry-run, only prints the diff.
#   verify  [--crushrc PATH]    Check that the managed block exists, keeps the
#                               isolation and privacy guarantees, and that no
#                               other line in the file redefines the server.
#   probe   [browser-options]   Start the server exactly as the block would
#                               and check that it answers an MCP `initialize`.
#                               It does not launch Chrome: the server starts
#                               the browser only on the first browser tool call.
#   vendor-sync [PACKAGE_DIR]   Refresh references/upstream from an installed
#                               package (default: $(npm root -g)/chrome-devtools-mcp).
#
# Browser options (all optional; every other option is fixed on purpose):
#   --headless true|false       Run Chrome without a window. Default: false.
#   --channel stable|beta|dev|canary
#                               Chrome release channel to launch. Default: stable.
#   --viewport WIDTHxHEIGHT     Initial viewport, e.g. 1280x720.
#   --executable-path PATH      Launch this Chrome binary instead of the
#                               channel's default install.
#   --command PATH              Server binary. Default: chrome-devtools-mcp.
#   --feature NAME              Turn on an optional tool group. Repeatable.
#                               Names: memory-debugging, webauthn, pwa,
#                               devtools-comments, vision, webmcp, third-party.
#                               Run `features` for what each one adds.
#
# Always set, never configurable (see SKILL.md for why):
#   --isolated=true  --no-usage-statistics  --no-performance-crux
#   CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS=1
#   CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS=1
#   CHROME_DEVTOOLS_MCP_NO_CONFIG_DISCOVERY=1
#
# Default crushrc: ${XDG_CONFIG_HOME:-$HOME/.config}/crush/crushrc
#
# Exit codes:
#   0  success
#   1  usage error or invalid option value
#   2  missing dependency
#   3  crushrc missing, or managed block missing (verify/remove)
#   4  verification failed (isolation or privacy guarantee broken)
#   5  probe failed (server did not answer initialize)
#   6  installed version differs from the vendored guides (check)

set -euo pipefail

readonly PROG="${0##*/}"
readonly SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
readonly SKILL_DIR="$(dirname "$SCRIPT_DIR")"
readonly UPSTREAM_DIR="$SKILL_DIR/references/upstream"
readonly SERVER_NAME="chrome-devtools"
readonly PACKAGE_NAME="chrome-devtools-mcp"
readonly BEGIN_MARK="# >>> chrome-devtools-mcp: managed by the crush-config-chrome-devtools-mcp skill >>>"
readonly END_MARK="# <<< chrome-devtools-mcp <<<"

readonly FIXED_ARGS=(--isolated=true --no-usage-statistics --no-performance-crux)
readonly FIXED_ENV=(
  CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS
  CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS
  CHROME_DEVTOOLS_MCP_NO_CONFIG_DISCOVERY
)

# Flags that attach to an existing browser or profile, re-enable telemetry, or
# load a config file that could set either. Matched case-insensitively against
# the managed block and against any other line mentioning the server.
readonly FORBIDDEN_RE='auto-?connect|browser-?url|ws-?endpoint|ws-?headers|user-?data-?dir|--no-isolated|isolated=false|usage-?statistics=true|performance-?crux=true|--config|watch-?config|remote-debugging'

# Optional tool groups: name, then the server flags it adds (space separated).
# WebMCP also needs a Chrome feature switch, which the server passes to the
# Chrome it launches; without it the WebMCP tools list nothing.
readonly FEATURES=(
  "memory-debugging|--memoryDebugging"
  "webauthn|--categoryWebauthn"
  "pwa|--categoryPwa"
  "devtools-comments|--devtools-comments"
  "vision|--experimentalVision"
  "webmcp|--categoryExperimentalWebmcp --chromeArg=--enable-features=WebMCP"
  "third-party|--categoryExperimentalThirdParty"
)
readonly FEATURE_SUMMARIES=(
  "memory-debugging|13 tools to load, query and compare heap snapshots (find memory leaks)"
  "webauthn|1 tool: a virtual passkey / security key authenticator for testing sign-in flows"
  "pwa|4 tools: install, launch, uninstall Progressive Web Apps and read their OS state"
  "devtools-comments|4 tools: open DevTools, reveal elements, read and resolve user comments (Chrome 159+, headed, internal WIP)"
  "vision|1 tool: click_at(x, y) by screen coordinates, for models that read screenshots"
  "webmcp|2 tools: list and run WebMCP tools that the page itself defines (Chrome 150+)"
  "third-party|2 tools: list and run developer tools that the page itself exposes"
)

die() {
  local code="$1"; shift
  printf '%s: %s\n' "$PROG" "$*" >&2
  exit "$code"
}

usage() {
  sed -n '3,64p' "$0" | sed 's/^# \{0,1\}//'
}

need() {
  command -v "$1" >/dev/null 2>&1 || die 2 "required tool not found: $1"
}

default_crushrc() {
  printf '%s/crush/crushrc\n' "${XDG_CONFIG_HOME:-$HOME/.config}"
}

# Undo the quoting `printf %q` adds (backslash escapes, or one pair of single
# quotes) without `eval`, which would run whatever the crushrc line contains.
unquote() {
  local s="$1"
  if [[ "$s" == \'*\' ]]; then
    s="${s#\'}"; s="${s%\'}"
    printf '%s' "$s"
    return
  fi
  printf '%s' "$s" | sed -E 's/\\(.)/\1/g'
}

vendored_version() {
  if [[ -f "$UPSTREAM_DIR/VERSION" ]]; then
    tr -d '[:space:]' <"$UPSTREAM_DIR/VERSION"
  else
    printf 'unknown'
  fi
}

# Browser options, filled by parse_browser_opts.
OPT_HEADLESS="false"
OPT_CHANNEL=""
OPT_VIEWPORT=""
OPT_EXECUTABLE=""
OPT_COMMAND="$PACKAGE_NAME"
OPT_CRUSHRC=""
OPT_DRY_RUN="false"
OPT_FEATURES=()

feature_flags() {
  local entry
  for entry in "${FEATURES[@]}"; do
    if [[ "${entry%%|*}" == "$1" ]]; then
      printf '%s\n' "${entry#*|}"
      return 0
    fi
  done
  return 1
}

parse_opts() {
  local allow_browser="$1"; shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --crushrc)  [[ $# -ge 2 ]] || die 1 "--crushrc needs a value"; OPT_CRUSHRC="$2"; shift 2 ;;
      --dry-run)  OPT_DRY_RUN="true"; shift ;;
      --headless|--channel|--viewport|--executable-path|--command|--feature)
        [[ "$allow_browser" == "true" ]] || die 1 "$1 is not valid for this subcommand"
        [[ $# -ge 2 ]] || die 1 "$1 needs a value"
        case "$1" in
          --headless)
            [[ "$2" == "true" || "$2" == "false" ]] || die 1 "--headless must be true or false"
            OPT_HEADLESS="$2" ;;
          --channel)
            [[ "$2" =~ ^(stable|beta|dev|canary)$ ]] || die 1 "--channel must be stable, beta, dev or canary"
            OPT_CHANNEL="$2" ;;
          --viewport)
            [[ "$2" =~ ^[0-9]+x[0-9]+$ ]] || die 1 "--viewport must look like 1280x720"
            OPT_VIEWPORT="$2" ;;
          --executable-path)
            [[ -x "$2" ]] || die 1 "--executable-path is not an executable file: $2"
            OPT_EXECUTABLE="$2" ;;
          --command)
            OPT_COMMAND="$2" ;;
          --feature)
            feature_flags "$2" >/dev/null || die 1 "unknown feature: $2 (run: $PROG features)"
            if [[ " ${OPT_FEATURES[*]-} " != *" $2 "* ]]; then
              OPT_FEATURES+=("$2")
            fi ;;
        esac
        shift 2 ;;
      *)
        if printf '%s' "$1" | grep -Eqi -- "$FORBIDDEN_RE"; then
          die 1 "refused: $1 breaks the isolation or privacy guarantee of this skill"
        fi
        die 1 "unknown option: $1 (only the browser options listed in --help are accepted)" ;;
    esac
  done
  [[ -n "$OPT_CRUSHRC" ]] || OPT_CRUSHRC="$(default_crushrc)"
  if [[ "$OPT_HEADLESS" == "true" && " ${OPT_FEATURES[*]-} " == *" devtools-comments "* ]]; then
    printf '%s: warning: devtools-comments needs a visible browser; its tools fail with --headless true\n' "$PROG" >&2
  fi
}

server_args() {
  local args=("${FIXED_ARGS[@]}" "--headless=$OPT_HEADLESS")
  [[ -n "$OPT_CHANNEL" ]] && args+=("--channel=$OPT_CHANNEL")
  [[ -n "$OPT_VIEWPORT" ]] && args+=("--viewport=$OPT_VIEWPORT")
  [[ -n "$OPT_EXECUTABLE" ]] && args+=("--executablePath=$OPT_EXECUTABLE")
  local entry name flag
  # Walk FEATURES, not OPT_FEATURES, so the block has a stable order however
  # the options were given, and re-applying the same choice gives no diff.
  for entry in "${FEATURES[@]}"; do
    name="${entry%%|*}"
    if [[ " ${OPT_FEATURES[*]-} " == *" $name "* ]]; then
      for flag in ${entry#*|}; do args+=("$flag"); done
    fi
  done
  printf '%s\n' "${args[@]}"
}

render_block() {
  local arg var
  printf '%s\n' "$BEGIN_MARK"
  printf '# Isolated, private Chrome for Crush. Regenerate with the skill instead of\n'
  printf '# editing by hand: `verify` rejects flags that reach the user'"'"'s own Chrome.\n'
  # Exported so the `chrome-devtools` CLI, run through Crush's bash tool, gets
  # the same privacy settings as the MCP server.
  for var in "${FIXED_ENV[@]}"; do
    printf 'export %s=1\n' "$var"
  done
  printf 'mcp add %s --type stdio \\\n' "$SERVER_NAME"
  printf '  --command %q' "$OPT_COMMAND"
  while IFS= read -r arg; do
    printf ' \\\n  --args %q' "$arg"
  done < <(server_args)
  for var in "${FIXED_ENV[@]}"; do
    printf ' \\\n  --env %s 1' "$var"
  done
  printf '\n%s\n' "$END_MARK"
}

# Print the crushrc with the managed block removed (to stdout).
strip_block() {
  awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$1"
}

extract_block() {
  awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
    $0 == b { inside = 1 }
    inside { print }
    $0 == e { inside = 0 }
  ' "$1"
}

has_block() {
  grep -Fqx -- "$BEGIN_MARK" "$1" && grep -Fqx -- "$END_MARK" "$1"
}

# Write $2 (a temp file) over $1 atomically, keeping $1's permissions, after
# backing $1 up. `cat new > old` would truncate on failure; `mv` in the same
# directory is atomic.
replace_file() {
  local target="$1" new="$2" backup n=0
  backup="$target.bak.$(date +%Y%m%d%H%M%S)"
  while [[ -e "$backup" ]]; do
    n=$((n + 1))
    backup="$target.bak.$(date +%Y%m%d%H%M%S).$n"
  done
  cp -p "$target" "$backup"
  chmod "$(stat -f '%Lp' "$target" 2>/dev/null || stat -c '%a' "$target")" "$new"
  mv "$new" "$target"
  printf 'backup: %s\n' "$backup"
}

cmd_check() {
  local rc=0 installed vendored
  vendored="$(vendored_version)"
  if command -v node >/dev/null 2>&1; then
    printf 'node:      %s\n' "$(node --version 2>&1 || printf 'shim present but no version selected')"
  else
    printf 'node:      NOT FOUND\n'; rc=2
  fi
  if command -v npm >/dev/null 2>&1; then
    printf 'npm:       %s\n' "$(npm --version 2>&1 || printf 'shim present but no version selected')"
  else
    printf 'npm:       NOT FOUND\n'; rc=2
  fi
  if command -v "$PACKAGE_NAME" >/dev/null 2>&1; then
    installed="$("$PACKAGE_NAME" --version 2>/dev/null | tr -d '[:space:]' || true)"
    printf 'server:    %s (%s)\n' "${installed:-unknown}" "$(command -v "$PACKAGE_NAME")"
  else
    installed=""
    printf 'server:    NOT FOUND (install: npm i -g %s@%s)\n' "$PACKAGE_NAME" "$vendored"
    [[ $rc -eq 0 ]] && rc=2
  fi
  printf 'vendored:  %s (references/upstream)\n' "$vendored"
  if [[ -n "$installed" && "$installed" != "$vendored" && $rc -eq 0 ]]; then
    printf 'MISMATCH: the guides describe %s but %s is installed.\n' "$vendored" "$installed"
    printf 'Either install %s@%s, or run vendor-sync to refresh the guides.\n' "$PACKAGE_NAME" "$vendored"
    rc=6
  fi
  return "$rc"
}

cmd_features() {
  local entry
  for entry in "${FEATURE_SUMMARIES[@]}"; do
    printf '%-18s %-60s %s\n' "${entry%%|*}" "$(feature_flags "${entry%%|*}")" "${entry#*|}"
  done
}

# Translate the managed block back into `apply` options, so a change to one
# option does not silently drop the others.
cmd_current() {
  parse_opts false "$@"
  local rc_file="$OPT_CRUSHRC" line value entry name flags out=() cmd=""
  [[ -f "$rc_file" ]] || die 3 "crushrc not found: $rc_file"
  has_block "$rc_file" || die 3 "no managed block in $rc_file"
  local seen=" "
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%" \\"}"
    case "$line" in
      "--command "*) cmd="${line#--command }" ;;
      "--args "*)
        value="$(unquote "${line#--args }")"
        seen+="$value "
        case "$value" in
          --headless=*)       out+=(--headless "${value#*=}") ;;
          --channel=*)        out+=(--channel "${value#*=}") ;;
          --viewport=*)       out+=(--viewport "${value#*=}") ;;
          --executablePath=*) out+=(--executable-path "${value#*=}") ;;
        esac ;;
    esac
  done < <(extract_block "$rc_file")
  for entry in "${FEATURES[@]}"; do
    name="${entry%%|*}"
    flags="${entry#*|}"
    if [[ "$seen" == *" ${flags%% *} "* ]]; then
      out+=(--feature "$name")
    fi
  done
  if [[ -n "$cmd" && "$(unquote "$cmd")" != "$PACKAGE_NAME" ]]; then
    out+=(--command "$(unquote "$cmd")")
  fi
  printf '%q ' "${out[@]}"
  printf '\n'
}

cmd_snippet() {
  parse_opts true "$@"
  render_block
}

cmd_apply() {
  parse_opts true "$@"
  local rc_file="$OPT_CRUSHRC" tmp
  [[ -f "$rc_file" ]] || die 3 "crushrc not found: $rc_file (create it first, or pass --crushrc)"
  tmp="$(mktemp "$rc_file.tmp.XXXXXX")"
  trap "rm -f '$tmp'" EXIT
  {
    strip_block "$rc_file"
    printf '\n'
    render_block
  } | awk 'NF { blank = 0; print; next } !blank++ { print }' >"$tmp"

  printf -- '--- diff for %s ---\n' "$rc_file"
  diff -u "$rc_file" "$tmp" || true
  if [[ "$OPT_DRY_RUN" == "true" ]]; then
    printf 'dry run: nothing written\n'
    return 0
  fi
  replace_file "$rc_file" "$tmp"
  trap - EXIT
  printf 'written. Restart Crush: it reads crushrc only at startup.\n'
}

cmd_remove() {
  parse_opts false "$@"
  local rc_file="$OPT_CRUSHRC" tmp
  [[ -f "$rc_file" ]] || die 3 "crushrc not found: $rc_file"
  has_block "$rc_file" || die 3 "no managed block in $rc_file"
  tmp="$(mktemp "$rc_file.tmp.XXXXXX")"
  trap "rm -f '$tmp'" EXIT
  strip_block "$rc_file" >"$tmp"
  diff -u "$rc_file" "$tmp" || true
  if [[ "$OPT_DRY_RUN" == "true" ]]; then
    printf 'dry run: nothing written\n'
    return 0
  fi
  replace_file "$rc_file" "$tmp"
  trap - EXIT
  printf 'removed. Restart Crush to drop the server.\n'
}

cmd_verify() {
  parse_opts false "$@"
  local rc_file="$OPT_CRUSHRC" block outside failed=0 arg var
  [[ -f "$rc_file" ]] || die 3 "crushrc not found: $rc_file"
  has_block "$rc_file" || die 3 "no managed block in $rc_file"
  block="$(extract_block "$rc_file")"

  for arg in "${FIXED_ARGS[@]}"; do
    if ! printf '%s\n' "$block" | grep -Fq -- "--args $arg"; then
      printf 'FAIL: missing required server flag %s\n' "$arg"; failed=1
    fi
  done
  for var in "${FIXED_ENV[@]}"; do
    if ! printf '%s\n' "$block" | grep -Fq -- "--env $var 1"; then
      printf 'FAIL: missing required server env %s=1\n' "$var"; failed=1
    fi
    if ! printf '%s\n' "$block" | grep -Fqx -- "export $var=1"; then
      printf 'FAIL: missing export %s=1 (keeps the CLI private too)\n' "$var"; failed=1
    fi
  done
  # Allowlist: every server flag in the block must be one this script writes.
  # A denylist alone misses flags added upstream later, or added by hand.
  local line value entry flag known
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%" \\"}"
    [[ "$line" == "--args "* ]] || continue
    value="$(unquote "${line#--args }")"
    known=0
    case "$value" in
      --headless=true|--headless=false|--channel=*|--viewport=*|--executablePath=*) known=1 ;;
    esac
    for flag in "${FIXED_ARGS[@]}"; do [[ "$value" == "$flag" ]] && known=1; done
    for entry in "${FEATURES[@]}"; do
      for flag in ${entry#*|}; do [[ "$value" == "$flag" ]] && known=1; done
    done
    if [[ $known -eq 0 ]]; then
      printf 'FAIL: server flag not written by this skill: %s\n' "$value"; failed=1
    fi
  done < <(printf '%s\n' "$block")

  if printf '%s\n' "$block" | grep -Eqi -- "$FORBIDDEN_RE"; then
    printf 'FAIL: forbidden flag in managed block:\n'
    printf '%s\n' "$block" | grep -Ein -- "$FORBIDDEN_RE" | sed 's/^/  /'
    failed=1
  fi

  # crushrc statements run top to bottom and later ones win, so any other line
  # that mentions the server or package can silently override the block.
  outside="$(strip_block "$rc_file" | grep -En -- "$SERVER_NAME|$PACKAGE_NAME|CHROME_DEVTOOLS_MCP_" || true)"
  if [[ -n "$outside" ]]; then
    printf 'FAIL: lines outside the managed block mention the server (they can override it):\n'
    printf '%s\n' "$outside" | sed 's/^/  /'
    failed=1
  fi

  if [[ $failed -ne 0 ]]; then
    return 4
  fi
  printf 'OK: %s keeps Chrome isolated and private\n' "$rc_file"
}

cmd_probe() {
  parse_opts true "$@"
  need "$OPT_COMMAND"
  local req out rc args=()
  while IFS= read -r arg; do args+=("$arg"); done < <(server_args)
  req='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"cdm-config","version":"1"}}}'

  # No `timeout`: it is GNU coreutils and often absent on macOS. Closing stdin
  # through the pipe makes a well-behaved stdio server exit by itself.
  set +e
  out="$(printf '%s\n' "$req" | env \
    CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS=1 \
    CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS=1 \
    CHROME_DEVTOOLS_MCP_NO_CONFIG_DISCOVERY=1 \
    "$OPT_COMMAND" "${args[@]}" 2>&1)"
  rc=$?
  set -e

  if printf '%s' "$out" | grep -q '"serverInfo"'; then
    printf 'OK: %s answered initialize with: %s\n' "$OPT_COMMAND" "${args[*]}"
    return 0
  fi
  printf 'FAIL: %s did not answer initialize (exit %d)\n' "$OPT_COMMAND" "$rc" >&2
  printf -- '--- output ---\n%s\n' "$out" | head -c 4000 >&2
  return 5
}

cmd_vendor_sync() {
  need jq
  local pkg="${1:-}" version skill name
  if [[ -z "$pkg" ]]; then
    need npm
    pkg="$(npm root -g)/$PACKAGE_NAME"
  fi
  [[ -f "$pkg/package.json" && -d "$pkg/skills" ]] || die 3 "not an installed $PACKAGE_NAME package: $pkg"
  version="$(jq -r '.version' "$pkg/package.json")"

  rm -rf "$UPSTREAM_DIR"
  mkdir -p "$UPSTREAM_DIR"
  for skill in "$pkg"/skills/*/; do
    name="$(basename "$skill")"
    cp -R "$skill" "$UPSTREAM_DIR/$name"
    # Crush registers every SKILL.md it finds under a skills path, at any depth.
    # Renaming keeps the guides from appearing as separate skills that skip the
    # isolation rules in this skill's SKILL.md.
    mv "$UPSTREAM_DIR/$name/SKILL.md" "$UPSTREAM_DIR/$name/GUIDE.md"
  done
  [[ -f "$pkg/LICENSE" ]] && cp "$pkg/LICENSE" "$UPSTREAM_DIR/LICENSE"
  printf '%s\n' "$version" >"$UPSTREAM_DIR/VERSION"
  printf 'vendored guides from %s@%s:\n' "$PACKAGE_NAME" "$version"
  ls -1 "$UPSTREAM_DIR"
  printf 'Review the guides for new advice that conflicts with the isolation rules.\n'
}

main() {
  local sub="${1:-}"
  [[ $# -gt 0 ]] && shift || true
  case "$sub" in
    check)       cmd_check "$@" ;;
    snippet)     cmd_snippet "$@" ;;
    current)     cmd_current "$@" ;;
    features)    cmd_features ;;
    apply)       cmd_apply "$@" ;;
    remove)      cmd_remove "$@" ;;
    verify)      cmd_verify "$@" ;;
    probe)       cmd_probe "$@" ;;
    vendor-sync) cmd_vendor_sync "$@" ;;
    -h|--help|help|"") usage ;;
    *) die 1 "unknown subcommand: $sub" ;;
  esac
}

main "$@"
