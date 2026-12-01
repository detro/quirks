---
name: wish-it-away
description: Use when the user wants to hand work to Snyk's FORGE software factory from a local agent, and above all to "wish away" local work - turn the uncommitted changes in the current repository into a FORGE Wish that applies them and opens the pull request, either as they are or after finishing what is left. Also use to turn a locally written prompt into a brand new Wish from a template that fits the request, to steer or answer a Wish, to monitor it and its pull requests in a sub-agent or background job and message the user (so the agent's own notifications reach them) when it needs a reply, completes, or its PR fails checks or merges, to pause or delete (terminate) it, to list Wishes or find repositories FORGE can work in, and to drop the local stash once the PR merges. Makes the local agent the user's interface to FORGE, replacing the FORGE UI. Wraps `polaris-cli forge` and git in scripts with stable JSON output. Agent-agnostic; needs polaris-cli, git, jq, and Zscaler Private Access.
license: Apache-2.0
metadata:
  author: Ivan De Marino (http://github.com/detro)
  version: 1.0.0
---

# Wish It Away

FORGE is Snyk's cloud software factory: you describe a change as a **Wish**, a cloud agent works on it in the background, and the result is usually a pull request. This skill makes the local agent (Crush, Claude Code, Cursor, Codex, Gemini CLI, and others) the user's interface to FORGE, so they can do everything from the conversation instead of the FORGE UI.

Its key feature is **wishing local work away**: take the uncommitted changes in the current repository and hand them to FORGE as the starting point of a Wish. FORGE applies them and then does what the request says. When the changes are finished, that is just "open the PR". When they are partial, FORGE finishes the work from where it stopped. The user's request and the conversation decide which; there is no mode to pick.

It also turns a prompt the user writes locally into a **fresh Wish**, with no starting point: new work that FORGE does from the repository as it is on the remote.

Because FORGE has no notifications, the agent also **monitors every Wish it creates**, and its pull requests, in a sub-agent or background job, and messages the user when something needs them, so the agent's own notifications reach them when they look away: a question, a finished Wish, a failing check, a merge.

Each kind of Wish has its own template in `assets/templates/` (`feature`, `bug-fix`, `away-complete`, `away-continue`), so the agent asks for what that kind needs and FORGE gets a consistent structure.

Two scripts do every operation, so results don't depend on how an agent improvises a command:

- `scripts/wish.sh` drives FORGE through `polaris-cli forge`, which acts as the signed-in user. It also runs `away` (capture, build, create, stash), `cleanup` (drop stashes after merge) and `template` (copy a Wish template to fill).
- `scripts/changeset.sh` does the local git work only: capture the changeset as a patch, build the Wish body, stash and drop. It never contacts FORGE.

Use them instead of calling `polaris-cli forge` or hand-writing diffs, because:

- **One output contract.** Every subcommand prints exactly one JSON document on stdout (`watch` prints one per line). Failures are JSON too, with `"ok": false`, a `kind` and often a `hint`. Exit codes say what went wrong.
- **The changeset arrives intact.** The patch includes untracked files and binary files (as base85), is checked to apply to `HEAD`, and carries a SHA-256 that the FORGE agent verifies before applying it.
- **Safe retries.** Every write gets an idempotency key that the output returns, so retrying after a timeout can never create a second Wish.

Resolve `scripts/` and `assets/` relative to the directory that contains this `SKILL.md`, and call the scripts by absolute path.

## When to Use

- The user wants to send their local changes to FORGE: "wish it away", "send this to FORGE", "let FORGE open the PR", "let FORGE finish this".
- The user writes a prompt (in the conversation or a local file) and wants it to become a brand new Wish, with no local changes involved: "make a wish", "send this task to FORGE".
- The user wants to know how a Wish is doing, see its messages or PRs, or be told when it finishes or needs an answer.
- A Wish is waiting for input, or the user wants to redirect a running Wish.
- The user wants to pause, stop, terminate or "delete" a Wish.
- The user asks which repositories FORGE can work in, or wants to list their Wishes.

## When Not to Use

- The user wants the local FORGE plugin (`/forge`) to work inside this session. That runs locally; this skill sends work to the cloud.
- The repository is public, or outside the `snyk` GitHub org or the `probely` GitLab group. FORGE refuses those; see Common Pitfalls.
- The user wants to commit and push themselves. This skill hands the work to FORGE and does not push.

## Inputs

| Input | Required | Description |
|-------|----------|-------------|
| The user's request | Always | What they want FORGE to do. For local work: open the PR as is, or what is left to finish. For a fresh Wish: the prompt they wrote, in the conversation or in a file. |
| Local changes | For wishing away | Uncommitted changes (staged, unstaged and untracked) on top of a `HEAD` that is on the remote. Ignored files are left out. |
| Repositories | For a fresh Wish | `owner/name`, all on one code host. Wishing away uses the current repository's remote. |
| Wish type | For any new Wish | `bug_fix` for fixing broken behaviour, `feature` for anything else (new behaviour, refactors, chores, docs). |
| Wish id | After creation | `w-` plus at least 7 hex characters, from `away`, `create` or `list` output. |

## Exit codes

| Code | `kind` | Meaning and what to do |
|------|--------|------------------------|
| 0 | | Success. For `watch`: every Wish reached a stop state. |
| 1 | `usage` | Bad arguments. Fix the call; do not retry unchanged. |
| 2 | `missing_dependency` | `jq`, `git`, `iconv`, a SHA-256 tool or `polaris-cli` is missing, or `monitor --pr-source gh` found no signed-in `gh`. See Step 1. |
| 3 | `forge_error` | Any other FORGE error. Report `error` to the user. |
| 4 | `ambiguous_id` | The id prefix matches several Wishes. Use a longer id. |
| 5 | `not_found` | No such Wish. Check the id with `list`. |
| 6 | `network` | FORGE unreachable, almost always Zscaler Private Access (ZPA). Ask the user to authenticate ZPA, then retry. |
| 7 | `unknown_repo` | FORGE cannot work in the repository, or it couldn't be read from the git remote. |
| 8 | `unfilled_template` | The instruction still holds `[[FILL: ...]]` placeholders, listed with line numbers in `unfilled`. Fill or delete them, then retry. |
| 10 | `auth` | Not signed in, or the session expired. Go to Step 2. |
| 20 | | `watch` or `monitor` timed out while still following. Run it again. |
| 22 | | `monitor --once` reported milestones and the Wish still needs following. Start the next round. |
| 23 | `already_monitored` | Another monitor already follows that Wish. Nothing to do. |
| 30 | `no_changes` | Nothing uncommitted to wish away. Use a fresh Wish (Step 6) if the request still makes sense. |
| 31 | `base_not_on_remote` | `HEAD` has commits the remote lacks. See Step 5. |
| 32 | `too_large` | The changeset does not fit in a Wish (about 1 MiB). See Step 5. |
| 33 | `sensitive_files` | Files that look like secrets are in the changeset. See Step 5. |
| 34 | `not_a_repo` | Not inside a git work tree, or the repository has no commits. |
| 36 | `changed_since_capture` | The work changed between capture and stash. The Wish exists; nothing was stashed. |
| 37 | `stash_not_found` | No stash made by this skill for that Wish. |
| 38 | `patch_check_failed` | The patch failed its own checks. Report it; do not work around it. |

## Workflow

### Step 1: Preflight

```bash
<skill-dir>/scripts/wish.sh preflight
```

- **Exit 0**: signed in; note `user.email` so you can tell the user which account acts.
- **Exit 2**: install what is missing. `polaris-cli` comes from `github.com/snyk/polaris-cli` (`go install github.com/snyk/polaris-cli@latest`, or the release binary). The rest come from the system package manager. `gh` is optional: when it is installed and signed in, `monitor` reads PR status from GitHub instead of FORGE. If `polaris-cli` is outside `PATH`, set `WISH_IT_AWAY_POLARIS_CLI` to its path.
- **Exit 10**: go to Step 2.
- **Exit 6**: ask the user to authenticate Zscaler Private Access (the ZPA tile must say *Authenticated*), then rerun.

Run it once per task, and again whenever a later command exits 10. When working in a repository, also run `cleanup` (Step 10) at this point if `changeset.sh stashes` lists any stash, so merged work does not pile up.

### Step 2: Sign in when needed

The session saved by `polaris-cli` lasts about **one hour**, even though the expiry it reports says eight: the Okta token inside expires and FORGE does not refresh it yet. Expect to sign in again during long work.

Sign-in needs a human, because Okta runs in a browser. Tell the user that a Chrome window is about to open and that they need to finish the Okta sign-in there, then run:

```bash
<skill-dir>/scripts/wish.sh login --timeout 5m
```

It blocks until the user signs in or the timeout passes. Give it a command timeout longer than `--timeout`, or run it as a background job, because many agents kill foreground commands sooner. On exit 0 it prints the same document as `preflight`. On exit 10 the user did not finish in time: ask whether to try again.

If no browser can open (a remote or headless machine), ask the user to sign in to the FORGE UI, copy the `forge.sid` cookie from the browser's developer tools, and pipe it into `polaris-cli forge login --cookie-stdin` themselves. Do not ask them to paste the cookie into the conversation; it is a credential.

### Step 3: Decide what to send

The request and the working tree decide the kind of Wish, and the kind decides the template (Step 4):

| Situation | Kind of Wish | Template | Command |
|-----------|--------------|----------|---------|
| Local changes are finished; the user wants the PR | Wish away, complete | `away-complete` | `away` (Step 5) |
| Local changes are partial; FORGE should finish them | Wish away, continue | `away-continue` | `away` (Step 5) |
| No local work; the prompt asks for new behaviour, a refactor, a chore or docs | Fresh Wish | `feature` | `create` (Step 6) |
| No local work; the prompt asks to fix broken behaviour | Fresh Wish | `bug-fix` | `create` (Step 6) |
| No local work; the user's prompt is already a complete Wish and they want it sent as written | Fresh Wish, verbatim | none | `create` (Step 6) |

- **Wish away** whenever the user refers to "this", "my changes", "the work so far", or says "wish it away", and `git status --short` shows the changes.
- **Fresh Wish** whenever the user brings a prompt for new work. A fresh Wish never takes local changes: `create` leaves the working tree alone even when it is dirty, so uncommitted work stays out of it.
- **Local changes exist but are unrelated** to what the user asks FORGE to do: ask whether to wish them away too or send a fresh Wish. The changeset always takes every uncommitted change, so unrelated work would ride along with `away`.
- **Verbatim** applies when the user says to send their prompt "as is", or hands over a prompt that already states the goal, scope and how to check the result. Rewriting it would replace their judgement with yours, so send it unchanged and only point out anything FORGE cannot use, such as a link to a page its agents cannot open.

### Step 4: Write the instruction

FORGE agents start with no knowledge of this conversation or the user's machine. A vague Wish wastes a cloud run and comes back with questions, so shape it from the template chosen in Step 3. Each template asks only for what that kind of Wish needs: a bug fix asks for the symptom and how to reproduce it, a complete changeset asks for the PR title and the why, a partial one asks what is done and what is left.

```bash
<skill-dir>/scripts/wish.sh template list          # names, when to use each, Wish type
<skill-dir>/scripts/wish.sh template new <name>    # copies it to a new temporary file; prints "path"
```

Edit the file at `path`:

1. Replace every `[[FILL: ...]]` placeholder from the user's prompt, the conversation, and the code, or delete the line or section when it does not apply. `create` and `away` refuse a file that still holds one (exit 8), because a FORGE agent would treat the placeholder text as the request. Read the relevant files so you can name files, functions and commands precisely.
2. Keep the user's own words where they wrote a prompt: put it in the goal or problem section and add what they left out, rather than paraphrasing it away.
3. For `away-continue`, list what is left from the user's request and what you know is unfinished (failing tests, TODOs you added, steps of a plan not yet done). For `away-complete`, give a PR title and the why, so FORGE's description is accurate.
4. Write concrete **acceptance checks**: commands to run or behaviour to observe. They are how the FORGE agent knows it is done.
5. Say what is **out of scope**. FORGE tends to add extra tests or clean-ups when the boundary is unclear.
6. Paste in the content of anything the agent must read. A link in a Wish is just text: FORGE agents can read Jira, Confluence, Linear, public Slack channels, Datadog and the Wish's repositories, but not arbitrary URLs.
7. Ask the user only when a missing decision would change the scope or the result. Otherwise make a reasonable choice and record it in the instruction.

For a verbatim Wish, skip the template: save the user's prompt to a temporary file unchanged, or pass their file directly. Files avoid shell quoting problems with multi-line text and backticks. Never paste a diff into an instruction: `away` appends the patch with the steps to apply and verify it.

### Step 5: Wish local work away

```bash
<skill-dir>/scripts/wish.sh away --type feature|bug_fix --file <filled-template-path> \
  [-C <repo-dir>] [--repo owner/name] [--repo-type gitlab]
```

Pick `--type` by what the changes do: `bug_fix` when they fix broken behaviour, `feature` otherwise.

`away` runs in the current directory (or `-C`) and does four things:

1. **Capture** every uncommitted change as one patch against `HEAD`, without touching the index or the working tree. It refuses when there is nothing to capture, when `HEAD` is not on any remote branch, when the patch is too large, or when files look like secrets.
2. **Build** the Wish: your instruction, then a section with the repository, base commit, base branch, steps to apply the patch, and the patch with its SHA-256.
3. **Create** the Wish in the repository read from the git remote, after checking FORGE can work in it.
4. **Stash** the local changes (`git stash --include-untracked`) with a message naming the Wish, once the Wish exists. The Wish now owns the work, and a stash avoids the user editing the same change in two places. It stays recoverable until the PR merges (Step 10).

Do not ask for confirmation first; the user asked for the Wish. On success, tell the user:

- the `short_url` and `short_id` of the Wish, and which files went (`changeset.files`) on top of which commit and branch;
- that their local changes are stashed, with the `local.restore` command to bring them back, or the reason in `local` when they were not.

Then start monitoring it (Step 7). Use `--dry-run` to build the Wish without creating it, when the user wants to see it first (`body_path` is the file); `--keep-local` skips the stash when the user wants to keep working locally.

Handle failures by `kind`:

| `kind` | What to do |
|--------|------------|
| `base_not_on_remote` | The user has local commits FORGE cannot see. Run `git fetch` first if the remote-tracking branches may be stale, then retry. If it still fails, tell the user: the commits must be pushed, or included by resetting them into uncommitted changes (`git reset --soft <upstream>`). Never push or reset without their explicit go-ahead. |
| `sensitive_files` | Show `sensitive_files` and ask. The Wish text is stored in FORGE and its ticket, so a secret in it leaks. Prefer adding the files to `.gitignore`; pass `--include-sensitive` only when the user confirms they are not secrets. |
| `too_large` | Usually generated or binary files. Suggest ignoring them, or splitting the work. |
| `no_changes` | Nothing to send; create a fresh Wish if the request still makes sense. |
| `network`, `forge_error` with `idempotency_key` | The Wish may exist. Retry `away` with the same arguments plus `--idempotency-key <key>`; nothing was stashed, so the changeset is the same. |
| `auth` | Step 2, then retry. Nothing was created or stashed. |
| `unfilled_template` | Fill or delete each line listed in `unfilled`, then retry. Nothing was created. |
| `local.kind` is `changed_since_capture` | The Wish was created, but the work changed during the run, so it was not stashed. Tell the user, and let them decide what to do with the local changes. |

### Step 6: Create a fresh Wish

For a prompt that does not start from local changes, with the instruction from Step 4 (a filled `feature` or `bug-fix` template, or the user's prompt verbatim):

```bash
<skill-dir>/scripts/wish.sh create --type feature|bug_fix \
  --repo owner/name [--repo owner/other] [--repo-type gitlab] \
  --file <instruction-path>
```

Use the Wish type the template names (`template list` shows it); for a verbatim prompt, `bug_fix` when it asks to fix broken behaviour, `feature` otherwise. If the user names no repository, use the current one (from `git remote get-url origin`, as `owner/name`). To check one, run `wish.sh repos <name>` and look for the exact `owner/name`; `create` also checks before submitting. Do not ask for confirmation first, and retry failures as in Step 5, with the returned `idempotency_key`. On success, give the user the `short_url` and `short_id`, then start monitoring it (Step 7).

### Step 7: Monitor and notify

FORGE has no notifications: nothing tells the user when a Wish needs an answer, finishes, or when its PR fails checks or merges. This agent provides that, and **the notification is your own message to the user**. When the user is looking elsewhere and you post a message, the agent's native notification reaches them (for example Crush's desktop notifications, or Claude Code's notification settings), so the skill needs no notifier of its own. Its job is to make sure you get a turn, and post a message, at every milestone.

**Start a monitor for every Wish you create, right after `away` or `create` succeeds**, without asking, and tell the user it is running.

```bash
<skill-dir>/scripts/wish.sh monitor <wish-id> --once -C <repo-dir>
```

`monitor` follows one Wish **and its pull requests**, until the Wish has ended and every PR is merged or closed (or the Wish ended without one). That can take days, because a PR waits for CI and human review after FORGE is done. It prints milestones only, one JSON object per line, each with a ready `title` and `message`. With `--once` it exits after the first poll that found a milestone (exit 22); that exit is what hands you the turn.

PR status comes from GitHub through `gh` when `gh` is installed and signed in (`--pr-source auto`, the default; each PR in an event carries `source: "gh"`). FORGE refreshes PR status on its own schedule, so without `gh` a merge or a failing check can show up late. Use `--pr-source forge` to skip `gh`, or `--pr-source gh` to fail (exit 2) rather than fall back. GitLab merge requests always use FORGE's status.

| `event` | Tell the user, and offer |
|---------|--------------------------|
| `started` | Monitoring began; current status and PRs. Not a milestone: `--once` keeps going. |
| `needs_reply` | FORGE asks `question`. Offer to answer it (Step 8). |
| `wish_blocked` | The Wish is blocked. Show its latest messages (`get`) and offer to steer. |
| `wish_completed` | FORGE finished; list the PRs to review. |
| `wish_ended` | It was terminated, cancelled, closed as won't do or duplicate. |
| `pr_opened` | A PR exists: link and title. |
| `pr_checks_failing` / `pr_checks_passing` | CI changed. On failure, offer to ask FORGE to fix it (Step 8). |
| `pr_merged` / `pr_closed` | The PR merged, or closed without merging. |
| `stash_dropped` | Every PR merged, so the stash `away` left was dropped (Step 10). |
| `final` | Monitoring is over (exit 0). |
| `auth_required` | The FORGE session expired, which happens about hourly (exit 10). Ask the user to sign in (Step 2), then start the monitor again. |

When a round ends, **post a message to the user** even if they did not ask anything: lead with the milestone's `title` (a notification shows the first line), then the details and what they can do. Then start the next round if the exit code was 22. Exit 0 means done; 10, sign-in needed; 23, another monitor already follows that Wish; 20, a `--timeout` passed, so run it again.

Run the rounds the way your agent allows, in this order of preference:

1. **Sub-agents** (for example Crush's `agent_dispatch`, Claude Code's Task tool): dispatch one per Wish, on a small, fast model if you can choose, with permission to run shell commands. Its report wakes you, which is exactly what a milestone needs. Give it this prompt, with the paths and id filled in:

   > Run this command and wait for it to exit; it can take hours: `<skill-dir>/scripts/wish.sh monitor <wish-id> --once -C <repo-dir>`. If your shell kills long commands, add `--timeout 540` and run it again each time it exits with code 20. Stop when the exit code is 0, 10, 22 or 23. Report the exit code and every JSON line it printed, unchanged. Do nothing else.

   For the next round, dispatch again or send the same sub-agent a follow-up to run the command again.
2. **Background jobs** (for example Crush's `run_in_background`, Claude Code's background Bash): start the same `--once` command as a job. Agents that wake you when a job ends give the same result as a sub-agent. Agents that do not will surface the milestone at your next turn only, so tell the user that notifications wait for their next message, and check the job's output at the start of every turn.
3. **Neither**: monitoring cannot run unattended. Give the user the command without `--once`, to keep running in a terminal themselves, and offer to run a round whenever they ask.

The monitor saves what it has reported per Wish (under `~/.local/state/wish-it-away/monitor/`), so a restarted monitor carries on without repeating old milestones, and a lock stops two monitors following the same Wish. When the user asks about earlier Wishes, start a monitor for any that is still open (`list`).

#### Looking at a Wish on demand

Use **get** for a one-off look:

```bash
<skill-dir>/scripts/wish.sh get <wish-id> [--last N]
```

It returns the status, the `stop` and `needs_reply` flags, the ticket, pull requests with their checks, agent state, and the last N chat messages (tool calls excluded). Use `messages <wish-id> --last 50 [--tool-calls]` for more history, and `list [--status waiting_for_input]` to find Wishes.

Use **watch** when the user wants to follow a Wish's conversation live, message by message. It stops when each Wish reaches a stop state (`waiting_for_input`, `completed`, `cancelled`, `wont_do`, `duplicate`, `archived` or `terminated`), and does not follow PRs; the monitor does that. Run it as a background job with `--timeout 0`, or in the foreground with the default `--timeout 540` (9 minutes, under the usual 10-minute limit) and again on exit 20:

```bash
<skill-dir>/scripts/wish.sh watch <wish-id> [<wish-id>...] --interval 60 [--timeout 0]
```

`watch` prints one JSON object per line:

| `event` | Meaning |
|---------|---------|
| `snapshot` | First successful look at a Wish: name, status, link. |
| `message` | A new chat message (`from` is `agent` or `person`). Text over `--max-text` characters is cut, with `"truncated": true`; read it in full with `messages`. |
| `status` | The status changed, `from` → `to`. |
| `stop` | The Wish reached a stop state. `needs_reply: true` means it waits for the user; `pull_requests` lists its PRs. |
| `error` | `fatal: false` is transient and retried; `fatal: true` (bad id) drops that Wish from the watch. |
| `auth_required` | The session expired (exit 10). Step 2, then watch again. |
| `done` / `timeout` | The last line: every Wish stopped (exit 0), or the time limit passed (exit 20). |

Completed does not mean merged: the PR still needs a human review, which the monitor keeps following.

### Step 8: Steer or answer a Wish

A Wish's original text cannot be edited. To change course, send a message: it reaches the running agent as a steer, or answers the question a waiting Wish asked.

```bash
<skill-dir>/scripts/wish.sh reply <wish-id> --file "$TMPDIR/reply.md"   # or --text "..."
```

Only the Wish's owner can reply. Retry failures with the returned `idempotency_key`. The monitor keeps running across a reply, so there is nothing to restart.

Typical steers: "Use the existing retry helper in `internal/retry`", "Please update this PR from main, resolve conflicts and make sure CI is green", "Drop the extra test file; this is a dependency bump only".

### Step 9: Pause, terminate or delete

```bash
<skill-dir>/scripts/wish.sh pause <wish-id>       # stop the run for now
<skill-dir>/scripts/wish.sh terminate <wish-id>   # stop the run for good
```

FORGE has no delete. **When the user asks to delete a Wish, terminate it.** Terminating is irreversible: the run cannot be resumed, though the Wish, its ticket and any PR remain. Confirm before terminating, with your agent's question tool when it has one, unless the user's request already named that specific Wish and said to delete, terminate or kill it; that request is the confirmation. Never terminate a Wish you only inferred, such as "the old ones".

After terminating a Wish that came from local work, tell the user its stash is still there and how to restore it (Step 10 lists it). Use `metrics <wish-id>` when the user asks what a Wish cost.

### Step 10: Clean up after merge

```bash
<skill-dir>/scripts/wish.sh cleanup [-C <repo-dir>] [--wish <wish-id>] [--dry-run]
```

`cleanup` looks at every stash `away` made in the repository and drops it only when all of its Wish's pull requests are merged; then the work is safe on the remote. It keeps the rest and says why in `kept`. When the Wish ended without a PR (terminated, cancelled), the stash may be the only copy of the work: tell the user, with the restore command from `reason`, and let them decide.

The monitor runs it for its Wish as soon as every PR is merged, and reports `stash_dropped`. Run it yourself when the user asks about their Wishes, and at the start of work in a repository that has such stashes (`changeset.sh stashes` lists them), to catch Wishes whose monitor was not running when the PR merged.

## Validation

- [ ] `preflight` exits 0 before any other FORGE operation, and again after any exit 10.
- [ ] The user was told about the Chrome window before `login` ran.
- [ ] Local changes were sent with `away`, never by pasting a diff by hand; a fresh Wish was sent with `create` and took no local changes.
- [ ] The template matched the kind of Wish (Step 3), or the user's prompt was sent verbatim because they asked for it or it was already complete.
- [ ] The instruction has no `[[FILL: ...]]` left, keeps the user's own words, and has acceptance checks.
- [ ] The user received the Wish's `short_url`; for `away`, also the files sent and the stash restore command.
- [ ] Nothing was pushed, reset or included as sensitive without the user's explicit go-ahead.
- [ ] Retries reused the returned `idempotency_key`.
- [ ] A monitor was started for every Wish created, in a sub-agent or background job, and its milestones were relayed to the user.
- [ ] Long watches ran in the background, or were bounded and resumed after exit 20.
- [ ] `terminate` ran only for a Wish the user named or confirmed.
- [ ] Stashes were dropped only through `cleanup`.

## Common Pitfalls

| Pitfall | Solution |
|---------|----------|
| Exit 10 about an hour after signing in | Expected: the Okta token lasts 1 hour (tracked in Linear `FRG-36`). Step 2, then retry. |
| Exit 6, "no such host", timeouts, or TLS EOF errors | FORGE is only reachable over Zscaler Private Access. Ask the user to authenticate ZPA. Chrome's "Use secure DNS" can also bypass ZPA. |
| `base_not_on_remote` although the branch was pushed | Remote-tracking refs are stale. Run `git fetch` and retry. |
| Unrelated local edits ended up in the Wish | The changeset takes every uncommitted change. Check `git status` in Step 3 and ask first. |
| A Wish came back asking what a placeholder means | Template text reached FORGE. `create` and `away` refuse `[[FILL: ...]]` lines, so this only happens when placeholders were reworded instead of replaced: fill the template from the request, not around it. |
| `unknown_repo` for a repo the user owns | FORGE lists only private and internal repos in the `snyk` GitHub org (and the `probely` GitLab group). Public repos are disabled on purpose; private ones need ProdSec approval via `/prodsec-ops`. A newly internal repo can take a day to appear. |
| The user wants their stashed changes back | `git stash apply <stash_sha>` from `local.restore`, or `changeset.sh stashes` to find it. `apply` keeps the stash, so `cleanup` can still drop it after merge. |
| Retrying a failed `away` or `create` without the key | It can create a duplicate Wish. Pass `--idempotency-key` from the failure output. |
| A foreground `watch` killed by the agent's command timeout | Use a background job with `--timeout 0`, or keep `--timeout` below the agent's limit and rerun on exit 20. |
| Notifications stop after about an hour | The FORGE session expired and the monitor exited 10 (and you tell the user, so they know why it stopped). Sign in again (Step 2) and restart the monitor; it does not repeat old milestones. |
| No notification reaches the user while they look away | Notifications come from the agent itself. Check they are enabled in the agent (for example Crush's `notifications` option) and allowed by the OS. Make sure each milestone ends with a message to the user. |
| A PR merged on GitHub but the monitor has not said so | Without `gh`, the monitor reads PR status from FORGE, which can lag behind GitHub. Install and sign in to `gh` (`gh auth login`), then restart the monitor. |
| The Wish ignored a linked page | Links are plain text to FORGE agents. Paste the content into the instruction or a reply. |
| The Wish needs Docker or a local test stack | FORGE cloud agents cannot run Docker today. List the checks the agent can run, and leave the rest for the user. |
