---
name: crush-config-manage-models
description: Use when user wants to inspect configured Crush models, retrieve available model catalogs from Catwalk or LiteLLM, compare those datasets, or use them to plan model configuration changes through the built-in crush-config skill.
license: Apache-2.0
metadata:
  author: Ivan De Marino (http://github.com/detro)
  version: 2.0.0
---

# Inspect Crush Model Catalogs

> Authored and maintained by **Ivan De Marino**.
>
> **Scope:** Crush only. This skill retrieves and normalizes model data. It does
> not own, render, or edit Crush configuration.

Use three small Bash and jq scripts to answer three questions:

1. Which models are declared for each provider in selected `crushrc`?
2. Which models does downloaded Catwalk provider catalog expose?
3. Which models do one or more downloaded LiteLLM `/models` responses expose?

For any configuration creation, migration, update, or removal, load and follow
built-in `crush-config` skill. Separation keeps retrieval scripts stable while
`crush-config` remains authority for current config paths, syntax, merge
semantics, supported flags, validation, and safe editing.

## When to Use

- List configured model declarations by provider.
- Read available models from downloaded Catwalk provider JSON.
- Read and combine available models from downloaded LiteLLM `/models` responses.
- Compare configured and available model datasets.
- Gather model data before asking `crush-config` to modify Crush configuration.

## When Not to Use

- Editing `crushrc` or `crush.json` without loading built-in `crush-config`.
- Treating static `crushrc` parsing as effective runtime state.
- Editing Crush-owned JSON under data directories.
- Fetching provider catalogs inside helper scripts. Agent native network tools
  handle network access; scripts consume saved local responses.

## Dependencies

All scripts require Bash and jq only. They use `set -euo pipefail`, validate
input, print JSON on stdout, and report failures on stderr. They never execute
`crushrc`, access network, or print secrets.

Resolve scripts relative to installed skill:

```bash
SKILL_DIR=~/.agents/skills/crush-config-manage-models
```

## Scripts

### `configured-models.sh`

```bash
"$SKILL_DIR/scripts/configured-models.sh" <crushrc> [provider]
```

Statically reads explicit `model add <provider>/<id>` declarations. Optional
provider filter is exact and case-sensitive. Output:

```json
[
  {"provider":"Gemini","id":"gemini-3-flash"},
  {"provider":"LiteLLM","id":"claude-sonnet-4"}
]
```

Supported input forms include multiline commands ending in backslash and
single- or double-quoted model references. First `/` separates provider from
model, so model IDs may contain `/`. Results are unique and sorted.

Static parsing cannot resolve conditionals, variables, command substitutions,
sourced files, discovered models, or merged runtime state. State this limitation
whenever user asks for active/effective models.

### `catwalk-models.sh`

```bash
"$SKILL_DIR/scripts/catwalk-models.sh" <provider.json>
```

Reads Catwalk JSON already downloaded by agent. Accepts provider object with
`.models` array or model array. Validates every model has non-empty string `id`
and prints model array unchanged, preserving metadata needed by `crush-config`.

Discover valid Catwalk provider filename instead of guessing, then download
with native `fetch` or `download` tool. Known layout:

```text
https://raw.githubusercontent.com/charmbracelet/catwalk/main/internal/providers/configs/<provider>.json
```

### `litellm-models.sh`

```bash
"$SKILL_DIR/scripts/litellm-models.sh" [response.json ...]
```

Reads one or more saved LiteLLM `/models` responses, or stdin when no files are
provided. Accepts top-level array, `.data` array, or `.models` array. String
entries become `{ "id": "..." }`; object entries retain metadata. Duplicate
IDs are combined with later response winning. Output is sorted JSON model array.

Use native authenticated network tool to fetch every required LiteLLM endpoint.
Base URL and token may come from environment, but never execute `crushrc` to
recover secrets. Never print token or response headers. Multiple files support
multiple LiteLLM endpoints:

```bash
"$SKILL_DIR/scripts/litellm-models.sh" \
  /tmp/litellm-primary.json \
  /tmp/litellm-secondary.json > /tmp/litellm-models.json
```

## Workflow

### Step 1: Locate Inputs

For configuration path discovery and precedence, load built-in `crush-config`
and follow its current rules. Read selected config before reporting. Never read
machine-owned data JSON as user configuration.

Determine required availability source:

- Catwalk provider catalog for Crush-supported provider metadata.
- Live LiteLLM `/models` response for user-specific proxy deployments.

### Step 2: Fetch External Data

Use native agent network tools and save responses to temporary files. Scripts
must not perform network requests because high-level tools provide clearer
permissions, errors, and credential handling.

### Step 3: Normalize Datasets

Run one or more scripts. Keep JSON output for reasoning and transformations:

```bash
"$SKILL_DIR/scripts/configured-models.sh" ~/.config/crush/crushrc \
  > /tmp/configured.json
"$SKILL_DIR/scripts/catwalk-models.sh" /tmp/gemini.json \
  > /tmp/gemini-available.json
"$SKILL_DIR/scripts/litellm-models.sh" /tmp/litellm-response.json \
  > /tmp/litellm-available.json
```

Use jq for selection, joins, counts, and reshaping. Never use `--slurpfile`;
some jq builds reject it. Load local JSON with `--argjson`.

### Step 4: Report or Configure

For reporting, render Markdown directly from normalized JSON using examples
below as layouts, not fixed scripts. Adapt columns to requested providers and
always cite source and static-parsing limitation.

For any config change, load built-in `crush-config` and let it determine format,
commands, supported model flags, insertion/removal behavior, and validation.
This skill supplies model data only. Do not recreate managed-block or rendering
logic here.

## Visualization Examples

These are output shapes, not shell utilities. Build requested table from JSON
with jq or agent reasoning.

### Example 1: Configured vs Available for One Provider

| Model | Configured | Available |
|-------|------------|-----------|
| `gemini-3-flash` | ✓ | ✓ |
| `gemini-3-pro` |  | ✓ |
| `gemini-2-retired` | ✓ |  |

Rows are union of configured and available IDs for provider. `Configured` comes
from `configured-models.sh`; `Available` comes from Catwalk or LiteLLM script.
Include counts in prose or headers when useful. Name exact availability source.

### Example 2: Model Activation by Configured Provider

| Model | Gemini | LiteLLM | VertexAI |
|-------|--------|---------|----------|
| `gemini-3-flash` | ✓ | ✓ | ✓ |
| `claude-sonnet-4` |  | ✓ | ✓ |
| `gpt-5` |  | ✓ |  |

Rows are union of IDs from `configured-models.sh`; provider columns come from
its unique provider values. Mark explicit declaration only. Do not imply model
availability or runtime activation.

## Configuration Handoff

When user requests add, update, remove, migrate, or refresh:

1. Retrieve configured and available datasets with this skill.
2. Load built-in `crush-config` skill.
3. Follow its config discovery, Bash/JSON syntax, provider-before-model rule,
   supported flags, merge semantics, and validation instructions.
4. Present model diff before editing.
5. Validate using `crush-config` procedure and report changed model IDs.

Catwalk metadata may map to `model add` fields, but mapping belongs to current
`crush-config` guidance. Do not hard-code or guess flags in retrieval scripts.

## Validation Checklist

- [ ] Version is `2.0.0`.
- [ ] Only three scripts exist: configured, Catwalk, LiteLLM retrieval.
- [ ] Scripts use Bash and jq only.
- [ ] Network access happens through native agent tools.
- [ ] Script stdout is valid JSON model data.
- [ ] Static parsing limitation is disclosed.
- [ ] Availability source is named.
- [ ] Built-in `crush-config` is loaded before any config edit.
- [ ] Visualization is generated from JSON, not encoded in helper scripts.

## Common Pitfalls

| Pitfall | Resolution |
|---------|------------|
| Treating parser output as runtime state | Call it explicit static declarations and state limitations. |
| Guessing Catwalk URL or provider filename | Discover provider catalog first, then download known URL. |
| Executing `crushrc` to find secrets or models | Read declarations statically; use existing environment for API credentials. |
| Adding networking to scripts | Fetch with native agent tools and pass local files. |
| Returning plain text IDs from one script and objects from another | Keep JSON arrays with `id`; configured records also include `provider`. |
| Encoding every report as helper script | Use documented table shapes and adapt with jq/reasoning. |
| Editing config with this skill's scripts | Hand off all edits to built-in `crush-config`. |
| Using jq `--slurpfile` | Use `--argjson` with local file content. |
