# Feature: Dynamic Tab Naming (`tab-name`)

Labels the Rex tab (`window`) that holds Crush's pane (`$REX_BLOCK`) with a short project name and an optional **1-to-4-word** active task: `<Project>` at idle, and `<Project> · <Task>` during work.

- **Script:** `scripts/tab-name.sh`
- **Startup + Hook:** `scripts/crushrc.sh` sets an initial tab label from the foreground process's directory basename at config load, and registers `SessionStart` (`crush-rex-tab-name`) to run `tab-name.sh --hook` when a session starts
- **Startup prompt:** `assets/startup-rules.md` (injected by `scripts/crushrc.sh`) drives turn-1 and task-pivot updates even when `SKILL.md` is unloaded
- **Rex CLI used:** `rex whoami --json`, `rex block call process`, `rex window inspect --json`, `rex window rename`

## When to Use

- Turn 1 of any Crush session inside Rex (`REX_BLOCK` set).
- Whenever a later user prompt pivots to a different task or topic in the same session.
- When the user explicitly asks to rename or refresh the Rex tab title.

## When Not to Use

- `REX_BLOCK` is unset or `CRUSH_REX_DISABLED=1` is set.
- Naming a **Rex session** (`rex session rename`). Sessions represent persistent workspace groups, so leave them untouched unless the user explicitly asks to rename the session.

## Workflow

### Step 1: Read project candidates (once per session)

Run `--candidates` before or alongside your first response:

```bash
scripts/tab-name.sh --candidates
```

Paths are relative to the installed `crush-rex` directory (`~/.agents/skills/crush-rex/`). `--candidates` inspects local files only and never contacts Rex or the network:

```text
PICK  SOURCE         NAME                          NOTE
*     readme-prefix  TFZK                          named by the README title
-     github-org     tfzk                          owner of the GitHub remote (mentioned in README title)
-     manifest       terraform-provider-zookeeper  all manifests agree
```

| Source | Meaning | Trust rules |
|--------|---------|-------------|
| `readme-prefix` | Short token before `:`, `-`, or `\|` in `# Title` | High: the project explicitly names itself (`TFZK`). |
| `readme-title` | Short top-level `# Title` in `README` | High when it matches the repository identity. |
| `github-org` | Owner from GitHub remote or `go.mod` | Use only when the org exists for this single project (`tfzk`), never for multi-repo orgs (`hashicorp`) or personal accounts (`detro`). |
| `manifest` | Agreed name across `go.mod`, `Cargo.toml`, `package.json`, `pyproject.toml`, or `settings.gradle(.kts)` | Reliable canonical project name. |
| `directory` | Git top-level folder name, else working directory basename | Fallback when manifests are absent or disagree. |

### Step 2: Choose and case `<Project>`

1. **Pick the shortest name the project itself backs** (target 12 characters or fewer when available, longer only when no shorter authentic name exists).
2. **Never invent acronyms** from initials (`terraform-provider-widgets` is not `TPW` unless the project calls itself `TPW`).
3. **Never use personal GitHub accounts** or bare generic words (`sdk`, `app`, `core`) when a specific folder name exists.
4. **Apply human casing:**
   - Capitalize leading letters (`quirks` -> `Quirks`).
   - Put true acronyms in capitals (`tfzk` -> `TFZK`, `http-proxy` -> `HTTP Proxy`).
   - Preserve established brand casing (`macOS`, `iOS`, `GitHub`, `PostgreSQL`).
   - Convert `-` and `_` separators into spaces.

Why the agent cases `<Project>` instead of the script: distinguishing an acronym (`cli`, `tfzk`) from an ordinary word stem takes language context that fixed regexes get wrong.

### Step 3: Set `<Project>` or `<Project> · <Task>`

- **Bare greeting / no task yet:** Set `<Project>` alone:
  ```bash
  scripts/tab-name.sh --project "Quirks"
  ```
- **Active task known:** Set `<Project>` plus a **1-to-4-word** capitalized task summary:
  ```bash
  scripts/tab-name.sh --project "Quirks" --task "Crush Rex"
  ```
  Result in the Rex tab bar: `Quirks · Crush Rex`.

`tab-name.sh` enforces the 1-4 word limit in code and exits `2` if `--task` exceeds four words. Keeping `<Task>` to at most four words prevents tab bar truncation when several tabs sit side by side.

### Step 4: Update dynamically on task pivots

`tab-name.sh` caches your chosen `<Project>` in a per-pane temp file (`$TMPDIR/crush-rex-tab-<pane>.json`). Whenever a later user prompt switches to a new task, update the task suffix immediately (you can pass `--task` alone or both `--project` and `--task`):

```bash
scripts/tab-name.sh --task "Docs Cleanup"
```

If the user asks for an exact custom tab label that intentionally omits the `Project · Task` structure, pass `--name "<Exact Label>"`.

## Startup and Hook Behavior

- Crush evaluates `crushrc` from its config directory (`~/.config/crush`) without `CRUSH_CWD`, and fires `SessionStart` lazily on the first user prompt. `scripts/crushrc.sh` therefore inspects the foreground process's working directory (`rex block call -b "$REX_BLOCK" process`) at config load and sets the initial tab label to that directory's basename, replacing `shell` or `crush` immediately on launch.
- On fresh sessions (`source != "resume"`), `SessionStart` runs `tab-name.sh --hook` with `CRUSH_CWD` set, deriving the canonical project name (`README`, GitHub org, manifests, or git root) for the first prompt and any `/new` sessions inside the same Crush process.
- On resumed sessions (`source == "resume"`), `--hook` exits `0` without touching the tab so the existing `<Project> · <Task>` label stays intact.
- Both the `crushrc.sh` startup rename and `tab-name.sh --hook` preserve an existing tab whose project prefix already matches (ignoring case and punctuation/separators such as `-` or `_` vs spaces).

## Validation

- [ ] `scripts/tab-name.sh --candidates` ran before picking `<Project>`.
- [ ] `<Task>` has 1 to 4 words maximum (`--task` exits `0`).
- [ ] `rex window inspect --json | jq -r '.label'` shows the updated label on Crush's own window.
- [ ] `rex session inspect --json | jq -r '.label'` confirms the Rex session label did not change.

## Common Pitfalls

| Pitfall | Solution |
|---------|----------|
| `--task` fails with exit `2` | Reduce the task phrase to 1 to 4 words (`"Auth Fix"`, `"Test Suite"`, `"Fix Auth Token Bug"`). |
| Renamed the user's focused tab instead of Crush's tab | Always use `scripts/tab-name.sh`, which resolves `$REX_BLOCK` via `rex whoami --json`. |
| Tab shows the user's GitHub username | `--candidates` marks personal accounts. Pick the README title, manifest, or folder instead. |
| Mentioned every automatic rename in chat | Keep automatic renames silent so responses stay concise. Confirm in chat only when the user asked to rename the tab. |
