---
name: ground-rules
description: 'Sets up, views, and edits "ground rules": the standing instructions an AI coding agent loads in every session. Use when the user wants to create, review, or change them, for all projects (the default) or for one. Offers Zio Ivan''s Ground Rules as a starting point (loaded directly from skill assets or copied), builds new rules through an interview, and offers optional extras such as ASD-STE100 Simplified Technical English writing rules and Rex startup context in Crush.'
license: Apache-2.0
metadata:
  author: Ivan De Marino (http://github.com/detro)
  version: 3.0.0
---

# Ground Rules

Ground rules are standing instructions that an AI coding agent loads at the start of every session: how to communicate, how much autonomy to take, which conventions to follow. Each agent keeps them in a different place, and some accept them only through their UI. This skill finds the right place for the agent it runs in, helps the user write the rules, and saves them there without overwriting what already exists.

## When to Use

- Setting up ground rules for the first time.
- Viewing or editing existing ground rules.
- Keeping one shared rules file (e.g. `~/.agents/global-context.md`) or loading built-in presets directly from this skill's `assets/` folder so updates stay in sync.
- Adding ground rules to a single project instead of globally.
- Setting up or updating optional extras, such as ASD-STE100 Simplified Technical English writing rules or Rex startup context in Crush.

## When Not to Use

- Writing project documentation for agents (architecture, build commands, codebase guides), such as a repository's `AGENTS.md` guide. This skill manages behavior rules, not project knowledge.
- Configuring other agent features (models, MCP servers, hooks, permissions). Use the agent's own config tooling; for Crush, the built-in `crush-config` skill.

## Inputs

| Input                 | Required | Description                                                                                                                               |
|-----------------------|----------|-------------------------------------------------------------------------------------------------------------------------------------------|
| `action`              | Yes      | `setup` (write or wire new rules), `edit` (change existing rules or extras), or `view` (show active rules). Infer it from the request.    |
| `scope`               | No       | `global` (all projects; default) or `project` (current project only). Ask when not stated.                                                |
| `source`              | No       | For `setup`: `zio-ivan` (default), `scratch` (interview), or `own` (the user's text). Ask when not stated.                                |
| `delivery`            | No       | For global scope with built-in assets on agents that support arbitrary paths: `asset` (load directly from skill `assets/`) or `copy`.     |
| `extras`              | No       | Optional extras selected via multi-select: `asd-ste100` (all agents), `rex-startup-context` (Crush, global scope, inside Rex only).       |
| `agent_name`          | No       | Target agent. Detected when omitted (Step 1).                                                                                             |
| `custom_path`         | No       | A standalone rules file outside the agent's own folders (e.g. `~/.agents/global-context.md`), so several agents can share it.             |

## Workflow

`view` runs Steps 1 and 3, then shows each active file with its path, including direct skill-asset references and files wired in through Step 7 (Crush registered paths and optional extras such as Rex startup context, Claude Code imports, OpenCode `instructions`, Antigravity includes). `setup` and `edit` run every step.

### Step 1: Identify the running agent and environment

The target files depend on the agent, so detect it before anything else. Check these signals in order and stop at the first clear answer:

1. **Your own instructions.** Your system prompt usually names the agent ("You are Crush", "You are Claude Code").
2. **Environment variables.** List names only, because values can hold secrets: `env | cut -d= -f1`. Compare them with the "Detect" column of the [agent reference](#agent-reference). Some agents also set `AI_AGENT=<name>`. While inspecting the variable names, also note whether `REX_BLOCK` is present (used to detect a Rex terminal for [optional extras](#optional-extras)).
3. **Tool names.** Agent-specific tools, such as `crush_info` (Crush) or `AskUserQuestion` (Claude Code), are strong hints.
4. **Ask the user** if the signals are missing or conflict.

Also note the absolute path to this skill's installed `assets/` directory (derived from the path where this `SKILL.md` was loaded, e.g. `/Users/<you>/.agents/skills/ground-rules/assets`). You will need it if the user chooses to load built-in presets directly from skill assets.

If the agent is not in the reference table, read its official documentation (with your fetch or web search tools) and look for the pages about rules, memory, custom instructions, or `AGENTS.md`. You need three facts: the global file, the project file, and any include or import mechanism. If the docs don't settle them, ask the user. Never guess a path: a file the agent never reads gives the user false confidence.

### Step 2: Ask for scope, content source, delivery mode, and optional extras

Ask the questions the user hasn't answered yet, in one batch. Use your platform's question tool (`question` in Crush and OpenCode, `AskUserQuestion` in Claude Code), or plain text if there is none.

- **Scope** (single choice): offer "Global (all projects)" first, as the default, because ground rules are usually personal preferences that apply everywhere. "This project only" is the alternative.
- **Content source** (`setup` only, single choice): offer "Zio Ivan's Ground Rules" first, as the default, then "Build from scratch" (a short interview) and "Use my own text".
- **Optional extras** (`setup` and `edit`, **multi-select**): use the agent's multi-select question type (`multi_choice` in Crush's `question`, `multiSelect: true` in Claude Code's `AskUserQuestion`, or a numbered checklist in plain text) so the user can enable any combination at once. Include every extra that applies:
  - **ASD-STE100 Simplified Technical English** (always offered): loads `assets/asd-ste100-writing.md` to instruct the agent to write in Simplified Technical English.
  - **Rex startup context** (Crush, global scope, `REX_BLOCK` in environment, and `rex` on `PATH` only): adds a managed `crushrc` block that runs `rex __internal session-start` on launch.
  On `edit`, inspect the current config first (without printing secrets) and tell the user in the question description which extras are currently enabled, so they know what checking or unchecking each item will keep, add, or remove. If the user selects **Rex startup context** (and hasn't already specified session naming), follow up with a single yes/no question asking whether Crush should automatically rename the Rex session (`--feature-session-naming`, on by default).
- **Delivery mode for built-in assets** (global scope only, single choice): when the agent supports arbitrary global context paths (Crush, Claude Code, OpenCode, Antigravity, or Codex when only one asset file is selected) and at least one built-in skill asset is selected (`zio-ivan` or `asd-ste100`), offer:
  1. **Load directly from the skill's assets (recommended for unmodified presets):** wire the agent straight to the installed `assets/*.md` file(s). Future updates to this skill flow into every session automatically with no duplicate copies. Note the tradeoff: uninstalling or moving the skill breaks the link, and edits must not be made inside the installed skill folder because reinstalling overwrites it.
  2. **Copy to a standalone file:** copy the asset content into the agent's global file or `custom_path` (e.g. `~/.agents/global-context.md`). Best when the user plans to customize the text or wants full independence from the skill installation.
  Skip this question if the user chose `project` scope (never link committed project files to machine-local skill paths), `Cursor` (no file path support), or neither built-in asset.

Skip any question the request already answers, e.g. "set up ground rules for this project" or "install Zio Ivan's rules". On `edit`, if the user only wants to add, change, or remove optional extras (or switch to loading directly from skill assets) without editing custom rules text, skip Step 4 and Step 6 as needed and proceed to Step 5 and Step 7.

### Step 3: Resolve the target file(s)

Use the [agent reference](#agent-reference):

- **Load directly from skill assets (global scope):** use the absolute paths inside the installed skill's `assets/` directory (for example, `<skill_dir>/assets/zio-ivan-global-context.md` and `<skill_dir>/assets/asd-ste100-writing.md`). Verify that `<skill_dir>` is an installed skill directory (such as `~/.agents/skills/ground-rules` or `~/.claude/skills/ground-rules`), not a temporary checkout, and expand `~` to `$HOME`. Agents that support multiple paths or includes (Crush, Claude Code, OpenCode, Antigravity) can wire each selected asset separately. Codex supports only one symlink target, so fall back to a combined copy when two or more files are needed, and explain why.
- **Standalone global file:** the "Global file" column, or `custom_path` wired in Step 7 (expand `~` to the absolute home path first, because some config formats don't expand it).
- **Mixed (custom/interview rules + direct asset extra):** on multi-path agents, write the user's own rules to their standalone global file and wire the built-in extra (e.g. `assets/asd-ste100-writing.md`) directly from skill assets alongside it.
- **Project scope:** the "Project file" column, at the project root. Project files are usually committed, so teammates' agents read them too. Always copy selected asset content into the project file instead of linking to a local skill path. For personal rules, use the agent's personal file where one exists (and check that it is gitignored); otherwise tell the user the rules will be shared.

Special cases:

- **Crush, global scope:** registering any custom path (including a direct skill-asset path or the Rex startup context block) disables Crush's default global files. Follow [Crush: global rules](#crush-global-rules) to choose the file(s).
- **Codex:** while `~/.codex/AGENTS.override.md` exists, Codex ignores `~/.codex/AGENTS.md`. Write to or symlink the override file, or ask the user to remove it.
- **Cursor, global scope:** there is no file. Prepare the combined content, then ask the user to paste it into Customize → Rules → User Rules.

### Step 4: Prepare the content

- **`zio-ivan`:** read `assets/zio-ivan-global-context.md` from this skill's folder and show it in full, so the user sees exactly what their agents will be told. If the user asks for edits to the text while `delivery` is `asset`, switch to `copy` (a standalone file) and explain why: edits inside an installed skill folder are lost when the skill is reinstalled.
- **Selected asset extras (e.g. `asd-ste100`):** read `assets/asd-ste100-writing.md` and show it in full too. When copying into a single target file (standalone copy, project scope, Codex multi-file, or Cursor), append it below the main rules under its own heading. When loading directly from skill assets on a multi-path agent, keep it as a separate wired path.
- **`scratch`:** run the interview below.
- **`own`:** use the user's text as given; suggest cleanups only if asked.
- **`edit` action:** read the current file(s), show them (noting any files loaded directly from skill assets), and ask what to change. Start from the existing rules, because the user wants to adjust them, not rewrite them. If a file is loaded directly from skill assets and the user wants to edit its wording, offer to switch to a standalone copy first.

#### Interview

Ask about these topics, up to five questions per batch, each with concrete options plus free text. They cover what users most often want to change in agent behavior:

1. **Communication:** tone, length, formatting, language.
2. **Autonomy:** what the agent may do without asking (edit files, run commands, install packages, commit, push).
3. **Workflow:** clarifying questions, plans before big changes, tests after changes, task lists.
4. **Code conventions:** comments, naming, tests, commit messages.
5. **Hard limits:** things the agent must never do.

Draft the rules from the answers:

- Write concrete, checkable instructions ("Run the tests after each change", not "Be careful"), because agents follow specific rules more reliably.
- Add the reason behind non-obvious rules in a few words, so agents can handle cases the rule doesn't name.
- Group related rules under short headings, and keep the file well under 200 lines: rules load in every session, and long files lower adherence.

Show the draft and revise it until the user approves.

### Step 5: Preview and confirm

Before changing anything, show the user every path that will be written or wired (including direct skill-asset paths, standalone files, and any config changes or extra additions/removals from Step 7) and the final content. Proceed only after they confirm, so no file changes behind their back.

If a file you are about to write exists and isn't empty, also show its current content, and ask a single question with three answers: **replace** it, **merge** (add the new rules, e.g. under a "Ground rules" heading, without duplicates), or **cancel**. Don't ask "OK to write?" first: it is the same decision, and two questions in a row only slow the user down. Recommend:

- **Merge** for project files, which often hold project documentation.
- **Replace** when the existing file is an older version of the same rules (e.g. an earlier copy of Zio Ivan's Ground Rules), because a merge would keep old rules that contradict the new ones. Name one or two contradictions, so the user sees why.

### Step 6: Write the file

Skip this step for files loaded directly from this skill's `assets/` folder (never edit files inside the installed skill directory). For every standalone or project file being created or modified:

1. Back up any file you change (e.g. `<file>.bak-<timestamp>`), so the user can undo.
2. Create missing parent directories, then write.

### Step 7: Wire the file(s) into the agent

Skip wiring the main rules file when it is a file the agent reads by default and no extra requires config registration (remember that in Crush, registering any `global-context-path`, including a direct skill asset or Rex startup context, disables Crush's defaults unless the main rules file is registered too). Otherwise, follow the "Shared file" column for each path to register (and remove any previously wired extra the user unchecked during `edit`):

- **Crush:** register each path with its own `option global-context-path "<abs-path>"` line (or `global_context_paths` entry in `crush.json`), and add, update, or remove any chosen `crushrc` extras in the same backed-up edit; see [Crush: global rules](#crush-global-rules) and [Optional extras](#optional-extras).
- **Claude Code:** add one import line per path, `@/abs/path/to/file.md` (or `@~/path/to/file.md`), to `~/.claude/CLAUDE.md`. Imports in user-level files load without an approval prompt.
- **OpenCode:** add each absolute path to the `instructions` array in `~/.config/opencode/opencode.json`.
- **Antigravity:** add one include line per path, `@[<Label>](/abs/path/to/file.md)`, to `~/.gemini/GEMINI.md`. It inlines each file.
- **Codex:** there is no include syntax. Symlink `~/.codex/AGENTS.md` to the target file when there is a single file (if `~/.codex/AGENTS.md` doesn't exist, or the user agrees to replace it). When multiple files are combined (e.g. Zio Ivan's rules plus ASD-STE100), write a combined copy and warn that it will not auto-update with the skill.
- **Cursor:** not possible; the user pastes the combined content into User Rules.

Add or remove only the managed lines next to existing content; never replace a config file just to wire it. Edit JSON with `jq` through a temporary file, and avoid `--slurpfile`, which some `jq` builds lack.

### Step 8: Verify

- Confirm that every directly wired skill-asset path exists and is readable.
- Read any written file back and compare it with the approved content.
- Check that changed config files still parse: `jq empty <file>.json`, `bash -n crushrc` (parses without running it).
- Tell the user to start a new session: agents load ground rules (and any dynamic `crushrc` extras like Rex startup context) at session start, so the current session won't see the change. Point to the agent's check where one exists: `/context` or `/memory` in Claude Code; in Codex, ask it which instruction files are active.

## Crush: global rules

Crush loads its default global files, `CRUSH.md` in its config directory and `AGENTS.md` one level up (`~/.config/AGENTS.md` by default), only while no global context path is registered. Registering any path replaces both defaults. Handle this explicitly:

1. **Find the config directory:** `$CRUSH_GLOBAL_CONFIG` if set, else `${XDG_CONFIG_HOME:-$HOME/.config}/crush`. Ignore `~/.local/share/crush/crush.json`: it holds machine-owned state, not user config.
2. **See which config files exist there:** `crushrc`, `crush.json`, both, or neither.
3. **List the registered paths.** Both files can hold API keys, so query only these keys and never print whole files:
   ```bash
   grep -n 'global-context-path' "$CRUSH_DIR/crushrc"
   jq -r '.options.global_context_paths // [] | .[]' "$CRUSH_DIR/crush.json"
   ```
   `crushrc` is Bash and may `source` other files; check those too.
4. **Choose the target file:**
   - Paths registered: the defaults aren't loaded. Write to one of the registered files (ask which, if there are several), or register the new path.
   - Nothing registered, no custom path: write `CRUSH.md` in the config directory. No registration needed.
   - Nothing registered, custom path: register it, and warn that the defaults stop loading. If they hold content, register them too.
5. **Choose the config file to edit:**
   - `crushrc` exists (alone or next to `crush.json`): edit `crushrc`. It is Crush's preferred format and wins over `crush.json` on conflicts. If `crush.json` also lists paths, copy them into `crushrc` as well, so the whole list lives in one place (Crush drops duplicates).
   - Only `crush.json` exists: edit `crush.json`.
   - Neither exists: create `crushrc`. If the running Crush predates `crushrc` (its built-in `crush-config` skill doesn't mention it), create `crush.json` instead.
6. **Edit, after a backup, using absolute paths:**
   - `crushrc`: add one line next to the other `option` lines, or at the end. A new `crushrc` starts with `#!/usr/bin/env bash`.
     ```bash
     option global-context-path "/Users/me/.agents/global-context.md"
     ```
   - `crush.json`: append with `jq`, keeping everything else intact. Writing back with `cat` keeps the file's permissions.
     ```bash
     cfg="$CRUSH_DIR/crush.json"
     jq --arg p "/Users/me/.agents/global-context.md" \
       '.options.global_context_paths = ((.options.global_context_paths // []) as $a | if any($a[]; . == $p) then $a else $a + [$p] end)' \
       "$cfg" > "$cfg.tmp" && cat "$cfg.tmp" > "$cfg" && rm "$cfg.tmp"
     ```
     A new `crush.json` contains only `{"$schema": "https://charm.land/crush.json", "options": {"global_context_paths": ["<path>"]}}`.

## Optional extras

Optional extras are offered together in a single **multi-select** question during Step 2 (`setup` and `edit`). Present only the extras that apply to the detected agent, scope, and environment.

### ASD-STE100 Simplified Technical English

**Asset:** `assets/asd-ste100-writing.md` (paraphrased from the rule categories in [mflux's ASD-STE100 reference](https://github.com/mflux-community/mflux/blob/main/.cursor/skills/asd-ste100/references/writing-rules.md), MIT; official ASD-STE100 Issue 9 standard is free at [asd-ste100.org](https://www.asd-ste100.org/)).

**Why this exists:** ASD-STE100 (Simplified Technical English) is a controlled writing standard built to eliminate ambiguity in technical instructions: short sentences, six permitted verb forms, active voice, one word per meaning, no phrasal verbs, no semicolons, and max three-word noun clusters. Offering it as a modular add-on lets users opt into stricter technical prose alongside any base ground rules (Zio Ivan's, interview-built, or their own).

**When to offer it:**
- Always offer it on `setup` and `edit`, for any agent and either scope (`global` or `project`).

**How to wire or apply it:**
- **Global scope, direct asset mode (Crush, Claude Code, OpenCode, Antigravity):** register `<skill_dir>/assets/asd-ste100-writing.md` as an additional context path, import, or include alongside the main rules file. Future updates to the asset take effect automatically.
- **Standalone copy, project scope, Codex (when combined with another file), or Cursor:** append the contents of `assets/asd-ste100-writing.md` to the target file under its `## Simplified Technical English (ASD-STE100)` heading.
- **Removing on `edit`:** remove the wired path/import/include line, or remove the `## Simplified Technical English (ASD-STE100)` section from a standalone copy.

**Check existing state (for `edit` and `view`):** look for `asd-ste100-writing.md` in the agent's wired paths/imports, or the `## Simplified Technical English (ASD-STE100)` heading inside the active rules file.

### Rex startup context (Crush)

**Why this exists:** Rex's `rex skill setup` installs a `SessionStart` hook for Claude Code and Codex that injects `REX_SERVER`, `REX_BLOCK`, a short `rex` CLI summary, and optional session-naming instructions at startup. Crush does not need a hook for Rex session restore (it reports `crush --session <uuid>` natively), and Crush treats `SessionStart` hooks as observe-only, so a hook cannot inject that text into the model's context. Because `crushrc` is an executable Bash script and `option global-context-path` is repeatable, `crushrc` can generate the same startup context on launch and register it alongside the user's ground rules.

**When to offer it:**
- Running agent is **Crush**, scope is **global**, and action is `setup` or `edit` (including "update the ground-rules").
- `REX_BLOCK` is present in the environment (`env | cut -d= -f1 | grep -qx REX_BLOCK`) and `rex` is on `PATH` (`command -v rex >/dev/null 2>&1`).
- Do **not** offer this block for Claude Code or Codex: `rex skill setup` already installs native `SessionStart` hooks for them.

**Check existing state** (never print the whole `crushrc`, because it can hold API keys):
```bash
grep -nE 'rex-startup-context|__internal session-start' "$CRUSH_DIR/crushrc"
```

**Session naming preference:**
- Include **Rex startup context** as one item in Step 2's multi-select question.
- If the user selects it (and hasn't already stated a preference), ask a single yes/no follow-up: whether to keep Rex's default automatic session naming (`--feature-session-naming` on by default) or turn it off (`--feature-session-naming=false`).
- If the user unchecks it on `edit`, remove the entire `# >>> rex-startup-context ... # <<< rex-startup-context <<<` block from `crushrc`.

**Config requirements and defaults trap:**
- This extra requires `crushrc`, because static `crush.json` cannot run `rex` at startup. If only `crush.json` exists, offer to create `crushrc` and carry over any `global_context_paths` from `crush.json`, or skip the extra if the user wants to stay on JSON only.
- Registering *any* `option global-context-path` disables Crush's default global files (`$CRUSH_DIR/CRUSH.md` and `~/.config/AGENTS.md`). Always ensure the user's ground-rules file (and `~/.config/AGENTS.md` if it exists and is non-empty) is explicitly registered with `option global-context-path` **before** the Rex block, so enabling this extra never silently drops their rules.

**Managed block to place in `crushrc`** (right after the static `option global-context-path` lines; wrap in marker comments so future updates can find, replace, or remove it cleanly):

```bash
# >>> rex-startup-context: managed by ground-rules >>>
if [[ -n "${REX_BLOCK:-}" ]] && command -v rex >/dev/null 2>&1; then
  _rex_ctx="${TMPDIR:-/tmp}"
  _rex_ctx="${_rex_ctx%/}/crush-rex-context-${REX_BLOCK##*:}.md"
  if rex --timeout 5s __internal session-start </dev/null >"$_rex_ctx" 2>/dev/null && [[ -s "$_rex_ctx" ]]; then
    option global-context-path "$_rex_ctx"
    hook add SessionEnd --name rex-context-cleanup --command "rm -f '$_rex_ctx'"
  else
    rm -f "$_rex_ctx"
  fi
  unset _rex_ctx
fi
# <<< rex-startup-context <<<
```

If the user opted out of automatic session naming, pass `--feature-session-naming=false` after `session-start`.

**Why each detail matters:**
- **No `--agent` flag:** omits Claude-specific `/rex` or Codex-specific `$rex` slash syntax and skips Claude resume reporting, while keeping the rest of Rex's startup context verbatim.
- **Per-pane file in `$TMPDIR` (`${REX_BLOCK##*:}`):** prevents concurrent Crush instances in different Rex panes from overwriting each other's context, keeps the file in the user's private temp directory, and strips any trailing slash from `$TMPDIR` (which macOS includes).
- **`--timeout 5s`, `</dev/null`, and `if` guard:** matches Rex's 5s hook timeout, prevents blocking on stdin, and ensures a missing `rex` binary or unreachable server never aborts `crushrc` loading (`$(...)` failures abort `crushrc`). `[[ -s "$_rex_ctx" ]]` avoids registering an empty file.
- **`SessionEnd` cleanup hook:** deletes the temp file once when Crush exits.
- **Dynamic generation:** calling `rex __internal session-start` on every launch means upgrading Rex updates the injected context automatically.

During `view` on Crush, also check for the `rex-startup-context` markers in `crushrc` and report whether Rex startup context is enabled (and whether `--feature-session-naming=false` is set).

## Agent reference

Checked against each agent's docs on 2026-10-17. Paths change between releases: if a file doesn't load, re-check the docs link before changing anything else.

| Agent        | Detect                                                                                                    | Global file                                                                                           | Project file                                                                                     | Shared file                                                | Docs                                                                                  |
|--------------|-----------------------------------------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------|------------------------------------------------------------|---------------------------------------------------------------------------------------|
| Crush        | `CRUSH=1` or `AI_AGENT=crush`; `crush_info` tool                                                          | `~/.config/crush/CRUSH.md`, unless paths are registered ([Crush: global rules](#crush-global-rules)) | `AGENTS.md` (shared) or `CRUSH.local.md` (personal)                                              | Register the path in `crushrc` or `crush.json`             | [README](https://github.com/charmbracelet/crush), built-in `crush-config` skill      |
| Claude Code  | `CLAUDECODE=1`; `AskUserQuestion` tool                                                                    | `~/.claude/CLAUDE.md`                                                                                 | `CLAUDE.md` or `.claude/CLAUDE.md` (shared), `CLAUDE.local.md` (personal)                        | Import line: `@~/path/to/rules.md`                         | [Memory](https://code.claude.com/docs/en/memory)                                      |
| OpenAI Codex | `CODEX_SANDBOX`, `CODEX_CI` or `CODEX_THREAD_ID` set                                                      | `~/.codex/AGENTS.md` (`$CODEX_HOME/AGENTS.md` when set)                                               | `AGENTS.md` at the repository root                                                               | Symlink or copy                                            | [AGENTS.md](https://learn.chatgpt.com/docs/agent-configuration/agents-md)             |
| OpenCode     | `OPENCODE_CLIENT` set                                                                                     | `~/.config/opencode/AGENTS.md`                                                                        | `AGENTS.md`                                                                                      | `instructions` array in `~/.config/opencode/opencode.json` | [Rules](https://opencode.ai/docs/rules/)                                              |
| Antigravity  | `ANTIGRAVITY_AGENT` set                                                                                   | `~/.gemini/GEMINI.md` (Gemini CLI reads it too)                                                       | `AGENTS.md` or `GEMINI.md`; or `.agents/rules/<name>.md` with `trigger: always_on` frontmatter   | Include line: `@[Ground rules](~/path/to/rules.md)`        | [Rules](https://antigravity.google/docs/rules)                                        |
| Cursor       | `CURSOR_AGENT` set or `CURSOR_EXTENSION_HOST_ROLE=agent-exec`; `CURSOR_TRACE_ID` in any Cursor terminal   | None: User Rules in Customize → Rules (the user pastes them)                                          | `AGENTS.md`, or `.cursor/rules/<name>.mdc` with `alwaysApply: true` frontmatter                  | Not possible                                               | [Rules](https://cursor.com/docs/rules)                                                |

The "Detect" hints come from the Claude Code docs, Crush's own environment, and Vercel's `@vercel/detect-agent` list for the other agents.

Precedence quirks to keep in mind:

- **Claude Code** reads a project `AGENTS.md` only when no `CLAUDE.md`, `.claude/CLAUDE.md` or `CLAUDE.local.md` exists in the working directory or above it. Creating one of those in an `AGENTS.md` project hides `AGENTS.md`; start the new file with `@AGENTS.md` to keep it.
- **OpenCode** reads `~/.claude/CLAUDE.md` as its global file while `~/.config/opencode/AGENTS.md` is missing. Creating the OpenCode file stops that fallback; merge the Claude rules in if the user relied on them.
- **Codex** reads `AGENTS.override.md` instead of `AGENTS.md` in the same folder, and caps project instructions at 32 KiB by default.
- **Antigravity** truncates rule files over 24,000 bytes, and silently drops `.agents/rules/*.md` files without a valid `trigger`.
- **Cursor** ignores plain `.md` files in `.cursor/rules/`; they need the `.mdc` extension. User Rules apply to Agent (chat), not to Inline Edit.

## Validation

- [ ] The target file(s) are ones the running agent actually loads (agent reference or the agent's docs), and any directly wired skill-asset path points to an installed skill folder (never a project-scope repo file or temporary checkout).
- [ ] The user confirmed scope, content, delivery mode, extras, and target before anything was written or wired.
- [ ] Existing content was replaced only with the user's consent, and a backup exists.
- [ ] Changed config files still parse and contain absolute paths (no unexpanded `~`).
- [ ] For Crush: the path is registered in `crushrc` when it exists, otherwise in `crush.json`; the user was warned if the defaults stop loading.
- [ ] For Crush with Rex startup context: the user's ground-rules file is also explicitly registered via `option global-context-path`, the managed block uses the marker comments, and `bash -n crushrc` passes.
- [ ] The user knows to start a new session.

## Common Pitfalls

| Pitfall                                                                                          | Solution                                                                                                                                           |
|--------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------|
| Writing a file the agent never reads (e.g. Crush's `CRUSH.md` while custom paths are registered) | Resolve the target with the agent reference and, for Crush, the registered paths.                                                                  |
| Overwriting a project `AGENTS.md` full of project documentation                                  | Merge by default at project scope; replace only on request.                                                                                        |
| Personal rules committed to a shared repository                                                  | Use the agent's personal file (`CLAUDE.local.md`, `CRUSH.local.md`) and gitignore it, or warn the user.                                            |
| Printing secrets while inspecting config                                                         | `crushrc`, `crush.json` and similar files can hold API keys; query the keys you need, don't print whole files.                                     |
| Corrupting a JSON config                                                                         | Edit with `jq` through a temporary file; JSON with comments (JSONC) needs a careful hand edit.                                                     |
| Rules don't show up after writing                                                                | Agents load rules at session start; start a new session.                                                                                           |
| Enabling Rex startup context drops Crush's default `CRUSH.md`                                    | Registering any `global-context-path` disables Crush's defaults. Always register the user's ground-rules file explicitly before the Rex block.     |
| Editing a file inside the installed skill's `assets/` folder                                     | Reinstalling the skill overwrites installed assets. Switch to a standalone copy whenever the user wants custom edits.                              |
| Linking a project-scope rules file to a local `~/.agents/skills/...` asset path                  | Project files are shared with teammates whose machines may not have the skill installed. Always copy asset content into project-scope files.       |
