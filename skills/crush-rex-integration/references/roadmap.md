# Roadmap: proposed features

Features that are **not built yet**. When one is built, give it its own `references/<feature>.md`, add it to the Features table in `SKILL.md`, and delete it from here.

Nothing here has been agreed. Each entry says what it would do, which Rex API it needs, how it would fire, and what is still unknown. Entries marked **Spike** depend on something that has not been tested yet.

## What the Rex API gives us

Checked against Rex `0.1.0-preview.14` (API revision 12), and Crush `0.100.0`.

| Capability | Rex API | Notes |
|------------|---------|-------|
| Name tabs, sessions, panes | `window rename`, `session rename`, `session.set_block_label` | Tab is already used by `tab-name`. |
| Report what a program is doing | Program Status Protocol (OSC 7501): `idle`, `working`, `done`, `blocked`, `error`, with `kind`, `msg`, `progress` | Rex shows it in the session picker and on unfocused tab headers. **Crush already reports it**: this pane has a `state=working app=crush` record. |
| Run work in visible panes | `run`, `split`, `window new`, `session.new_layer` (floating) | Panes can be labelled, kept open after exit, and left unfocused. |
| Read a pane | `capture`, `block call format/process/pwd/title/program_status` | Read-only. Output is untrusted data. |
| Wait for things | `rex wait`, `rex events` | `wait` returns a terminal's exit status. |
| Look around | `session inspect`, `session.view`, `block ls`, `target.resolve` | Layout, labels, what runs in each pane. |
| Drive the app UI | `rex -C CLIENT do session.select / client.tab.goto / ...` | Needs Remote Control, which is off by default and which only the user turns on. |
| Other machines | `-S HOST` | Covered by the `rex` skill. |

Crush hook events available: `SessionStart`, `SessionEnd`, `TurnStart`, `TurnEnd`, `StopFailure`, `Interrupt`, `PreCompact`, `PostCompact`, `PermissionRequest`, `PermissionResult`, plus the tool events. Only `PreToolUse`, `PostToolUse`, `PostToolUseFailure` and `PreCompact` can influence Crush; the rest are observe-only, so **a `SessionStart` hook cannot inject context**.

## Tier 1: cheap and well-grounded

### 1. `show-diff`: review tab on request

**What:** when the user asks to review what Crush changed, open a Diff tab (`git --no-pager diff`, or `jj` in a Jujutsu repo) with `--keep-open --focus=false`.

**API:** `window new`.

**Fires:** the agent, on request. This is the example already in the `rex` skill, so it is mostly a convention (always unfocused, always labelled, right VCS) rather than new code.

**Open:** worth building only if the `rex` skill's own example is not enough. Low priority.

## Tier 2: promising, needs a spike first

### 2. `turn-status`: richer status from hooks (**Spike**)

**What:** make Rex's status display tell the truth about Crush, beyond the plain `working` Crush already sends:

| Crush event | Status to report |
|-------------|------------------|
| `PermissionRequest` | `blocked`, `kind=permission`, `msg` naming the tool |
| `PermissionResult` (denied or cancelled), `Interrupt` | `idle` |
| `TurnEnd` | `done` |
| `StopFailure` | `error`, `msg` with a short reason |
| `SessionEnd` | `clear` |

This is what makes the Rex sidebar useful when several agents run in several tabs: you see which one is waiting for you.

**API:** OSC 7501 written to the pane.

**Spike questions (do these before building):**

1. **Does Crush already send `blocked` on a permission prompt?** The pane shows `state=working app=crush` while a turn runs, so Crush has some native support. Compare what it sends across a permission prompt, a finished turn, an interrupt and an error, using `rex block call ... program_status`. If native coverage is complete, **do not build this feature**.
2. **Can a hook reach the pane's terminal?** A hook is a subprocess; it may have no controlling terminal. The pane's tty exists (`ps` shows it on the shell and `login` ancestors), so writing the escape sequence to that device may work, but this is untested. Rex's API has `block call write`, which *types* into the pane as if by the user, so it is not a substitute and must not be used for this.
3. **Does a second writer fight Crush's native records?** A report replaces its record completely, so a hook writing the root record could overwrite Crush's. A distinct `id` (a child record) avoids that.

**Rules:** `msg` is untrusted-input territory in the protocol (single line, base64, no control characters, max 2048 decoded). Never put secrets, file contents or model output in it; use fixed wording plus a tool name.

### 3. `cleanup`: leave no mess behind (**Spike**, depends on 2)

**What:** on `SessionEnd`, clear the status records Crush set, and close finished panes that Crush itself created (tracked in a small state file keyed by `CRUSH_SESSION_ID`).

**API:** `block close`, OSC 7501 `clear`, a state file under the Crush data directory.

**Spike:** what `SessionEnd` carries, and whether it fires on a hard quit. If it does not fire reliably, cleanup cannot depend on it.

**Rules:** only close panes recorded as created by Crush, only if their process has exited, and never a pane the user has since typed into. When in doubt, leave it.

## Tier 3: opt-in only, or probably not worth it

### 4. `attention`: bring the user back

**What:** when Crush is blocked on the user and they are in another tab, session or app window, switch the Rex app to it (`session.select`, `client.tab.goto`).

**Why not default:** it moves the user's screen while they are working in something else, which is hostile. The status display in feature 2 already shows who is waiting, without moving anything. It also needs Remote Control, which only the user can turn on.

**If built:** opt-in per user, off by default, and only for `blocked` states, never for `done`.

### 5. Tab name that follows the working directory

**What:** re-run `tab-name` when the pane's directory changes (`terminal.pwd_changed`), for example after `cd` into a sibling repo.

**Why probably not:** it needs a long-running watcher (`rex do` with `rex.on`), which is a whole new moving part, and it fights the rule that a user's hand-set name must stick. Crush rarely changes repos mid-session.

### 6. Naming the session after the task

**Not proposed.** The `rex` skill already tells the agent to name the *session* after the task, and `tab-name` deliberately names the *tab* after the project. Doing both here would duplicate guidance that Rex maintains and ships.

## Suggested order

1. Run the `turn-status` spike. It decides whether `turn-status` and `cleanup` exist at all.
2. `show-diff` only if the `rex` skill's example proves insufficient.
3. Leave `attention` and the rest until someone asks.

`tab-name`, `pane-awareness` and `side-pane` are built; see `SKILL.md`.
