# Feature: Native Sub-Agent Viewer (`subagent-peek`)

Opens, focuses, collapses (hides), or closes a live read-only Rex viewer for Crush's native sub-agents (`agent_dispatch` and `agent`).

- **Script:** `scripts/subagent-peek.sh`
- **Hooks:** `PostToolUse` on `^agent_dispatch$` (`--hook-record`) and `SessionEnd` (`--hook-cleanup`)
- **Data source:** Crush's SQLite WAL database (`.crush/crush.db`), opened in `-readonly` mode
- **Rex API used:** `session.new_layer`, `session.set_layer_state`, `session.close_layer`, `rex split`, `session.detach_block`, `session.move_block`, `rex block close`

## Why This Design Works

Crush runs native sub-agents inside its own process and writes every child session (`sessions.parent_session_id`) and live message part (`text`, `reasoning`, `tool_call`, `tool_result`, `finish`) into `.crush/crush.db`. Opening an interactive `crush --session <child>` client against an active sub-agent could contend with the running turn, whereas tailing `.crush/crush.db` in `-readonly` mode is completely passive:

- **Zero risk to background work:** Hiding or closing the Rex viewer never stops, interrupts, or alters the sub-agent. `agent_dispatch` still finishes in the background and wakes Crush with `<subagent-report>`.
- **Instant collapse and restore:** In the default `float` mode, Rex minimizes the floating overlay layer (`state: "minimized"`) while the watcher stays warm with its scrollback intact, and restores it with focus (`state: "normal", focus: true`) in one API call.
- **Works with or without hooks:** The `PostToolUse` hook records `agent_dispatch` labels per pane, and `subagent-peek.sh` also extracts `Started subagent "<name>"` directly from parent `messages` in `.crush/crush.db`.

## When to Use

- The user asks to peek at, watch, inspect, show, or focus what a native Crush sub-agent is doing.
- The user asks to hide, minimize, collapse, or put away a sub-agent viewer while letting the sub-agent continue in the background.
- The user asks which sub-agents ran in this session or wants to close finished viewer panes.

## When Not to Use

- Automatically opening a viewer every time `agent_dispatch` runs. Keep sub-agents quiet in the background unless the user asks to see one.
- Running ordinary commands (tests, servers, linters) in a pane. Use the `rex` skill instead.

## Workflow

### Step 1: List sub-agents (optional when label is already known)

```bash
scripts/subagent-peek.sh list
```

Prints every child sub-agent of the current Crush session, newest first:

```text
LABEL         ID   STATE     MSGS  VIEWER           TITLE
athena-probe  r84  running   4     closed           Inspect auth middleware callers
betty-tests   r81  finished  8     minimized (float) Run unit tests
```

### Step 2: Open or restore the viewer (`peek`)

```bash
# Default: centered floating overlay (84%x84%), focused immediately for reading/scrolling
scripts/subagent-peek.sh peek athena-probe

# Peek at the latest running (or most recent) sub-agent when TARGET is omitted
scripts/subagent-peek.sh peek

# Open without taking keyboard focus away from Crush
scripts/subagent-peek.sh peek athena-probe --no-focus

# Use a 30% right split instead of a floating overlay
scripts/subagent-peek.sh peek athena-probe --mode split
```

If a viewer for that sub-agent already exists in `minimized (float)` or `detached (split)` state, `peek` restores and raises the existing viewer instead of opening a duplicate pane.

Inside the viewer pane, the user can scroll normally or press `q` (or `Ctrl+C`) at any time to close the viewer without affecting the sub-agent.

### Step 3: Collapse to background (`hide`)

When the user says "hide it", "collapse it", or "let it keep working in the background":

```bash
# Hide a specific sub-agent viewer (or omit TARGET to hide all visible viewers for this pane)
scripts/subagent-peek.sh hide athena-probe
scripts/subagent-peek.sh hide
```

- **Float mode:** Calls `session.set_layer_state` with `state: "minimized"`, returning focus to Crush while keeping the stream alive.
- **Split mode:** Calls `session.detach_block`, removing the split so Crush reclaims full width while keeping the block alive for instant re-attachment via `peek`.

### Step 4: Close finished viewers (`close`)

```bash
scripts/subagent-peek.sh close athena-probe
scripts/subagent-peek.sh close --all
```

`SessionEnd` (`--hook-cleanup`) also closes any remaining viewers opened by this Crush pane automatically when Crush exits.

## Validation

- [ ] `scripts/subagent-peek.sh list` resolves the child session and shows accurate `STATE` and `VIEWER` columns.
- [ ] `peek` opens with `shell: "none"` (no shell startup banner noise) and streams `[PROMPT]`, `[TOOL ->]`, `[TOOL <-]`, and `[AGENT]` entries.
- [ ] `hide` transitions `VIEWER` to `minimized (float)` or `detached (split)` without stopping the sub-agent.
- [ ] Subsequent `peek` returns `"action": "restored"` instead of creating a duplicate layer or split.

## Common Pitfalls

| Pitfall | Solution |
|---------|----------|
| Confusing `hide` with stopping the sub-agent | `hide` and `close` affect only the Rex viewer pane. To stop a running sub-agent itself, use Crush's `agent_stop` tool. |
| Matching label is ambiguous across multiple runs | Run `subagent-peek.sh list` and pass the exact `ID` column value (such as `r84`). |
| `.crush/crush.db` lives in a custom `--data-dir` | Pass `--db /path/to/crush.db` or ensure `CRUSH_DATA_DIR` is exported. |
