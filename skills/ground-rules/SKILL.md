---
name: ground-rules
description: 'Sets up, views, and edits "ground rules": the standing instructions an AI coding agent loads in every session. Use when the user wants to create, review, or change them, for all projects (the default) or for one. Offers Zio Ivan''s Ground Rules as a starting point, or builds new rules through a short interview.'
license: Apache-2.0
metadata:
  author: Ivan De Marino (http://github.com/detro)
  version: 2.0.0
---

# Ground Rules

Ground rules are standing instructions that an AI coding agent loads at the start of every session: how to communicate, how much autonomy to take, which conventions to follow. Each agent keeps them in a different place, and some accept them only through their UI. This skill finds the right place for the agent it runs in, helps the user write the rules, and saves them there without overwriting what already exists.

## When to Use

- Setting up ground rules for the first time.
- Viewing or editing existing ground rules.
- Keeping one shared rules file (e.g. `~/.agents/global-context.md`) and pointing one or more agents at it.
- Adding ground rules to a single project instead of globally.

## When Not to Use

- Writing project documentation for agents (architecture, build commands, codebase guides), such as a repository's `AGENTS.md` guide. This skill manages behavior rules, not project knowledge.
- Configuring other agent features (models, MCP servers, hooks, permissions). Use the agent's own config tooling; for Crush, the built-in `crush-config` skill.

## Inputs

| Input         | Required | Description                                                                                                          |
|---------------|----------|----------------------------------------------------------------------------------------------------------------------|
| `action`      | Yes      | `setup` (write new rules), `edit` (change existing rules), or `view` (show active rules). Infer it from the request. |
| `scope`       | No       | `global` (all projects; default) or `project` (current project only). Ask when not stated.                           |
| `source`      | No       | For `setup`: `zio-ivan` (default), `scratch` (interview), or `own` (the user's text). Ask when not stated.           |
| `agent_name`  | No       | Target agent. Detected when omitted (Step 1).                                                                        |
| `custom_path` | No       | A rules file outside the agent's own folders (e.g. `~/.agents/global-context.md`), so several agents can share it.   |

## Workflow

`view` runs Steps 1 and 3, then shows each active file with its path, including files wired in through Step 7 (Crush registered paths, Claude Code imports, OpenCode `instructions`, Antigravity includes). `setup` and `edit` run every step.

### Step 1: Identify the running agent

The target files depend on the agent, so detect it before anything else. Check these signals in order and stop at the first clear answer:

1. **Your own instructions.** Your system prompt usually names the agent ("You are Crush", "You are Claude Code").
2. **Environment variables.** List names only, because values can hold secrets: `env | cut -d= -f1`. Compare them with the "Detect" column of the [agent reference](#agent-reference). Some agents also set `AI_AGENT=<name>`.
3. **Tool names.** Agent-specific tools, such as `crush_info` (Crush) or `AskUserQuestion` (Claude Code), are strong hints.
4. **Ask the user** if the signals are missing or conflict.

If the agent is not in the reference table, read its official documentation (with your fetch or web search tools) and look for the pages about rules, memory, custom instructions, or `AGENTS.md`. You need three facts: the global file, the project file, and any include or import mechanism. If the docs don't settle them, ask the user. Never guess a path: a file the agent never reads gives the user false confidence.

### Step 2: Ask for scope and content source

Ask the questions the user hasn't answered yet, in one batch. Use your platform's question tool (`question` in Crush and OpenCode, `AskUserQuestion` in Claude Code), or plain text if there is none.

- **Scope:** offer "Global (all projects)" first, as the default, because ground rules are usually personal preferences that apply everywhere. "This project only" is the alternative.
- **Content source** (`setup` only): offer "Zio Ivan's Ground Rules" first, as the default, then "Build from scratch" (a short interview) and "Use my own text".

Skip a question when the request already answers it, e.g. "set up ground rules for this project" or "install Zio Ivan's rules".

### Step 3: Resolve the target file

Use the [agent reference](#agent-reference):

- **Global scope:** the "Global file" column.
- **Project scope:** the "Project file" column, at the project root. Project files are usually committed, so teammates' agents read them too. For personal rules, use the agent's personal file where one exists (and check that it is gitignored); otherwise tell the user the rules will be shared.
- **Custom path:** write the rules to `custom_path`, then wire the agent to it in Step 7. Expand `~` to the absolute home path first, because some config formats don't expand it.

Special cases:

- **Crush, global scope:** registering a custom path disables Crush's default global files. Follow [Crush: global rules](#crush-global-rules) to choose the file.
- **Codex:** while `~/.codex/AGENTS.override.md` exists, Codex ignores `~/.codex/AGENTS.md`. Write to the override file or ask the user to remove it.
- **Cursor, global scope:** there is no file. Prepare the content, then ask the user to paste it into Customize → Rules → User Rules.

### Step 4: Prepare the content

- **`zio-ivan`:** read `assets/zio-ivan-global-context.md` from this skill's folder and show it in full, so the user sees exactly what their agents will be told. Apply any changes they ask for.
- **`scratch`:** run the interview below.
- **`own`:** use the user's text as given; suggest cleanups only if asked.
- **`edit` action:** read the current file, show it, and ask what to change. Start from the existing rules, because the user wants to adjust them, not rewrite them.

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

Before writing, show the user the target path (and the shared file, if any), the final content, and any config change from Step 7. Write only after they confirm, so no file changes behind their back.

If the target exists and isn't empty, also show its current content, and ask a single question with three answers: **replace** it, **merge** (add the new rules, e.g. under a "Ground rules" heading, without duplicates), or **cancel**. Don't ask "OK to write?" first: it is the same decision, and two questions in a row only slow the user down. Recommend:

- **Merge** for project files, which often hold project documentation.
- **Replace** when the existing file is an older version of the same rules (e.g. an earlier copy of Zio Ivan's Ground Rules), because a merge would keep old rules that contradict the new ones. Name one or two contradictions, so the user sees why.

### Step 6: Write the file

1. Back up any file you change (e.g. `<file>.bak-<timestamp>`), so the user can undo.
2. Create missing parent directories, then write.

### Step 7: Wire the file into the agent

Skip this step when the target is a file the agent reads by default. Otherwise, follow the "Shared file" column:

- **Crush:** register the path; see [Crush: global rules](#crush-global-rules).
- **Claude Code:** add an import line, `@~/path/to/rules.md`, to `~/.claude/CLAUDE.md`. Imports in user-level files load without an approval prompt.
- **OpenCode:** add the absolute path to the `instructions` array in `~/.config/opencode/opencode.json`.
- **Antigravity:** add an include line, `@[Ground rules](~/path/to/rules.md)`, to `~/.gemini/GEMINI.md`. It inlines the file.
- **Codex:** there is no include syntax. Symlink `~/.codex/AGENTS.md` to the shared file (if it doesn't exist, or the user agrees to replace it), or copy the content and warn that the copies can drift apart.
- **Cursor:** not possible; the user pastes the content into User Rules.

Add lines next to the existing content; never replace a file just to wire it. Edit JSON with `jq` through a temporary file, and avoid `--slurpfile`, which some `jq` builds lack.

### Step 8: Verify

- Read the written file back and compare it with the approved content.
- Check that changed config files still parse: `jq empty <file>.json`, `bash -n crushrc` (parses without running it).
- Tell the user to start a new session: agents load ground rules at session start, so the current session won't see the change. Point to the agent's check where one exists: `/context` or `/memory` in Claude Code; in Codex, ask it which instruction files are active.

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

- [ ] The target file is one the running agent actually loads (agent reference or the agent's docs).
- [ ] The user confirmed scope, content and target before anything was written.
- [ ] Existing content was replaced only with the user's consent, and a backup exists.
- [ ] Changed config files still parse and contain absolute paths (no unexpanded `~`).
- [ ] For Crush: the path is registered in `crushrc` when it exists, otherwise in `crush.json`; the user was warned if the defaults stop loading.
- [ ] The user knows to start a new session.

## Common Pitfalls

| Pitfall                                                                                          | Solution                                                                                                       |
|--------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------|
| Writing a file the agent never reads (e.g. Crush's `CRUSH.md` while custom paths are registered) | Resolve the target with the agent reference and, for Crush, the registered paths.                             |
| Overwriting a project `AGENTS.md` full of project documentation                                  | Merge by default at project scope; replace only on request.                                                    |
| Personal rules committed to a shared repository                                                  | Use the agent's personal file (`CLAUDE.local.md`, `CRUSH.local.md`) and gitignore it, or warn the user.        |
| Printing secrets while inspecting config                                                         | `crushrc`, `crush.json` and similar files can hold API keys; query the keys you need, don't print whole files. |
| Corrupting a JSON config                                                                         | Edit with `jq` through a temporary file; JSON with comments (JSONC) needs a careful hand edit.                 |
| Rules don't show up after writing                                                                | Agents load rules at session start; start a new session.                                                       |
