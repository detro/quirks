# Feature: Tab name

Names the Rex tab Crush runs in after the project, **as short as the project allows**, as early as possible in a new session. A repository called `terraform-provider-zookeeper` that calls itself TFZK gets a tab called `TFZK`.

- **Script:** `scripts/tab-name.sh`
- **Hook:** `SessionStart`, placeholder name only, skipped on resume (see [Hook](#hook))
- **Rex API used:** `rex block inspect`, `rex session inspect`, `rex window rename`

## When to Use

- A new Crush session starts and `REX_BLOCK` is set.
- The user asks to rename the Rex tab after the project, or to re-run the naming.

## When Not to Use

- Crush is not inside Rex (`REX_BLOCK` unset). Do nothing and do not look for a Rex server.
- The user asked for a specific tab name. Use that name with `rex window rename` or `tab-name.sh --name`.
- You want to name the **session**, not the tab. The `rex` skill covers session naming and uses a different rule (a short label for the task, not the project).

## Workflow

### Step 1: Look at what the project offers

Do this before answering the user's first message, even if it is only a greeting. The name does not depend on what the user asks, and an early rename means the tab is labelled while the user is still looking at it.

```bash
scripts/tab-name.sh --candidates
```

Paths are relative to the skill's directory. When installed, that is `~/.agents/skills/crush-rex-integration/`. It does not talk to Rex.

It lists every name the project supports, where it came from, and marks (`*`) the one the script would pick on its own:

```text
PICK  SOURCE         NAME                          NOTE
*     readme-prefix  TFZK                          named by the README title
-     github-org     tfzk                          owner of the GitHub remote; the README title mentions it
-     manifest       terraform-provider-zookeeper  all manifests agree
```

| Source | What it is | How far to trust it |
|--------|------------|---------------------|
| `readme-prefix` | A short name at the start of the README title: "# TFZK: Terraform provider for ZooKeeper". | High. The project names itself. |
| `readme-title` | The whole README title, when it is short. | Good, if it echoes the project name. |
| `github-org` | The owner of the GitHub remote, or of the `go.mod` module path. | Good for an org that exists for this project (`tfzk`). Poor for an org that holds many projects (`hashicorp`, `google`): every one of them would get the same tab. The NOTE says whether the README mentions it. |
| `manifest` | The name in `go.mod`, `Cargo.toml`, `package.json`, `pyproject.toml` or `settings.gradle(.kts)`, when they all agree. | Good. This is the project's own name. |
| `directory` | The repository folder. | Last resort: it is often a checkout, a worktree or a ticket. |

An org marked "your own account: a person, not a project" is the user (`detro`), not a name for the project. Never use it.

### Step 2: Choose the shortest name the project supports

The script's pick is a good default and is right most of the time. Override it when you can do better, with these rules:

1. **Prefer a name the project itself uses**: a README acronym, a short org that exists for the project, a short manifest name. These are the project's own words.
2. **Short means roughly 12 characters or fewer.** A longer name is acceptable when nothing shorter is supported: a long tab name wastes space in the tab bar, but a wrong short one misleads.
3. **Do not invent a name.** Taking the initials of `terraform-provider-widgets` to make `TPW` is a guess. Use an acronym only when the README, the org, or the code already uses it. When in doubt, take the script's pick.
4. **Drop filler words only when the rest still identifies the project.** `terraform-provider-zookeeper` is not shortened to `Zookeeper` (it would read as ZooKeeper itself); it is `TFZK` because the project says so.
5. **Never use the user's own account**, and never use a generic word (`app`, `core`, `sdk`) when something more specific exists: prefer the directory over a bare `sdk`.

### Step 3: Case the name, then set the tab

The raw name is often lowercase (`my-tool`, `tfzk`). Turn it into the label you want to see, then set it:

```bash
scripts/tab-name.sh --name "TFZK"
```

The casing rules:

- The first letter is a capital: `quirks` becomes `Quirks`.
- An acronym is written entirely in capitals: `tfzk` becomes `TFZK`, `quirks-cli` becomes `Quirks CLI`, `http-proxy` becomes `HTTP Proxy`.
- Separators (`-`, `_`) become spaces, so the label reads as words.
- Keep a name's own styling when it has one: `iOS`, `GitHub`, `macOS`, `PostgreSQL`. Do not "fix" a brand into plain capital case.
- Do not invent words or expand abbreviations. Only change case and separators.

Why the agent does this and not the script: telling an acronym (`cli`, `sdk`, `tfzk`) from a word (`cli` in `climb`, `api` in `rapid`) takes judgment about language and context, and a fixed list in a script is either too short or wrong. When unsure whether a short token is an acronym, leave it as a plain capitalized word; a slightly dull label beats a wrong one.

The script renames the tab that contains `$REX_BLOCK` (Crush's own pane). Do not rename the tab the user is currently looking at: they may be viewing another tab, and the work belongs to the tab Crush lives in.

### Step 4: Do it once

Name the tab once per session start. Do not rename it again later: if the user renames the tab by hand, that is a deliberate choice and overriding it is surprising. Re-run only when the user asks.

An existing tab label is replaced at session start, even one the user set earlier. That is the intended behavior; Rex's default labels are random letters, so there is nothing worth keeping.

## How the script picks

Used by `--print`, by the hook and by a bare `tab-name.sh`. The agent normally overrides it with `--name`.

1. The **manifest** name, when the manifests agree; otherwise the **directory** name. This is the base.
2. If the base is **12 characters or fewer**, that is the pick. A short name does not need help.
3. Otherwise a shorter name the project itself supports wins, in this order:
   1. An **acronym in the README title** (2 to 8 capitals or digits, like `TFZK`), or a title prefix that matches the GitHub org.
   2. The **GitHub org**, when it is 8 characters or fewer, not the user's own account, **and the README title also mentions it**. An org often holds many projects, so it is not trusted on its own.
   3. A short **README title** that echoes the base name.
4. If none apply, the base stays.

The GitHub org is read from the `origin` remote (or the first remote), or from the `go.mod` module path, and only for `github.com`: other hosts have other ideas of what an owner is. The user's own accounts are read from local files only (`$USER`, `git config github.user`, and the `gh` config under `~/.config/gh`); nothing here uses the network.

Where the base comes from:

| Source | Where the name comes from |
|--------|---------------------------|
| Go | `module` line of `go.mod`: last path element, ignoring a `/vN` major version suffix |
| Rust | `name` under `[package]` in `Cargo.toml` |
| Node | `name` in `package.json`, without the `@scope/` prefix |
| Python | `name` under `[project]` or `[tool.poetry]` in `pyproject.toml` |
| JVM | `rootProject.name` in `settings.gradle` or `settings.gradle.kts` |
| Fallback | Name of the git top-level directory; the working directory's name when not in a git repo |

If two manifests disagree (a Go service with a Node frontend, say), the folder name is used: picking one would be a guess. If a project uses a manifest the script does not know (a `pom.xml`, a `.csproj`, a `mix.exs`), extend the script rather than special-casing it in conversation, so the behavior stays the same on every machine.

## Hook

A skill only loads when Crush decides it matches the task, which is not guaranteed on a bare greeting. A `SessionStart` hook runs the script deterministically. A hook runs no model, so it cannot make the judgment calls above: it sets the script's pick as a **placeholder**, and the agent then replaces it with the chosen, cased name (Steps 1 to 3).

The hook runs `tab-name.sh --hook`, wired in `scripts/hooks/crushrc.sh`; see the main `SKILL.md` for how to install it. The relevant behavior:

- **Resume is skipped.** `SessionStart` also fires when a session is resumed (`source` is `resume` in its payload). By then the agent has already chosen a name, such as `Quirks CLI`, which the script's pick (`quirks`) would overwrite. `--hook` reads the payload and does nothing on resume.
- **A placeholder never undoes a cased name.** Without `--name`, the script only writes when the tab does not already carry that name in any casing, so `Quirks` is left alone when the script would only write `quirks`.
- The script exits `0` outside Rex, so the hook is harmless in terminals that are not Rex panes.
- A `crush run` started from a Rex pane also fires the hook, and renames that tab. Anything this skill starts as a sub-agent sets `CRUSH_REX_INTEGRATION_DISABLED=1` to prevent that.

## Validation

- [ ] `[ -n "$REX_BLOCK" ]` was checked before touching Rex.
- [ ] `scripts/tab-name.sh --candidates` was read, and the chosen name is one the project supports.
- [ ] The label has a capital first letter, acronyms are all capitals, and separators are spaces.
- [ ] `rex session inspect "$REX_SESSION" --json | jq '.windows[] | {window_id, label}'` shows the new label on the window that contains `$REX_BLOCK`.
- [ ] Outside Rex, the script exits `0` and prints nothing.

## Common Pitfalls

| Pitfall | Solution |
|---------|----------|
| The session was renamed instead of the tab | Use `rex window rename` (tab). `rex session rename` changes the session label, which the `rex` skill manages separately. |
| The wrong tab was renamed | Rename the window containing `$REX_BLOCK`. The "focused" or "active" tab is wherever the user is looking, not where Crush runs. |
| The label is all lowercase after a session start | Only the hook ran (it sets the script's pick). Do Steps 1 to 3 so the agent sets the cased name with `--name`. |
| An ordinary word was capitalized as an acronym (`CLIMB`) | Treat a token as an acronym only when it clearly is one. When unsure, use a plain capitalized word. |
| Every project of one org gets the same tab name | The org was used as the name. The script only picks an org the README also mentions; if you chose one yourself, check that the org exists for this one project (`tfzk`), not for many (`hashicorp`). |
| The tab says `detro` (the user's own name) | The user's own account is a person, not a project. Choose another source. |
| The tab name is the folder name, not a short name | The README has no short name, the org is long or not backed, and the manifest is long. That is correct: do not invent one. |
| An acronym was made up from initials | Rule 3 of Step 2: only use acronyms the project itself uses. |
| The agent's name was replaced by a lowercase one | The hook ran on a resumed session. Check that `crushrc` loads the current `scripts/hooks/crushrc.sh` (with `--hook`), then reinstall the skill. |
| Many panes in one tab | One tab has one name. It takes the name from whichever Crush session started last. |
