## Crush + Rex Rules (`crush-rex`)

- **Protect Rex session names:** Do not run `rex session rename` unless the user explicitly asks to rename the Rex session. Sessions group persistent workspaces.
- **Name this tab dynamically:**
  1. **First turn of a session:** Run `"__CRUSH_REX_DIR__/scripts/tab-name.sh" --candidates` to inspect project name candidates.
  2. Pick the shortest name the project itself uses (a README acronym such as `TFZK`, a short repo-dedicated GitHub org, an agreed manifest name, else the folder name). Never invent acronyms from initials, and never use the user's personal account name.
  3. Format case cleanly: capitalize leading letters, preserve brand casing (`macOS`, `GitHub`), put acronyms in all capitals (`TFZK`, `HTTP Proxy`), and replace `-` or `_` with spaces.
  4. If the first message is only a greeting with no task yet, set `<Project>`:
     `"__CRUSH_REX_DIR__/scripts/tab-name.sh" --project "<Project>"`
  5. As soon as a task is known, set `<Project> · <Task>`, where `<Task>` has **1 to 4 capitalized words maximum** (for example `Quirks · Crush Rex` or `TFZK · Fix Auth Token Bug`):
     `"__CRUSH_REX_DIR__/scripts/tab-name.sh" --project "<Project>" --task "<Task>"`
  6. **Task shifts:** Whenever a later user prompt pivots to a different task or topic, update the tab immediately with `--project "<Project>" --task "<New Task>"` (1 to 4 words max). Do not mention automatic tab renames unless the user asked.
- **Load the `crush-rex` skill on demand** when the user asks to:
  - Peek, show, focus, or hide/collapse a Crush native sub-agent (`subagent-peek`).
  - Read or inspect another terminal pane in this tab (`pane-awareness`).
  - Install, inspect, or modify Crush and Rex integration in `crushrc`.
