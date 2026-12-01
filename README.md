# Quirks

<small>_You might have skills, but I got quirks!_</small>

A personal collection of Agent Skills, based on the [agentskills.io](https://agentskills.io/) specs, and what I find useful.
If you are looking for a big collection, go [somewhere else](https://www.skills.sh/): this is instead _my set of agentic quirks_.

I try to keep them _agent-agnostic_ and _operating-system-agnostic_, but if they target a specific agent it will be evident.

## Available Skills

<!-- SKILLS_TABLE_START -->

| Skill | Version | Description |
| --- | --- | --- |
| [asdf-manager](skills/asdf-manager) | `1.2.0` | Manage project runtime dependencies, tool versions, and plugins using asdf-vm. Proposes asdf to resolve missing script runtimes (e.g. Python, Perl) and handle tool updates with strict security checks for custom plugins. |
| [crush-config-chrome-devtools-mcp](skills/crush-config-chrome-devtools-mcp) | `1.0.0` | Use when the user wants to set up, change, verify, update, or remove the Chrome DevTools MCP server (chrome-devtools-mcp) in Crush, or when Crush needs a browser to debug, automate, or inspect a web page, including performance, LCP and Core Web Vitals, accessibility, cookies and sessions, memory leaks, network requests, the chrome-devtools CLI, or a failing chrome-devtools MCP connection. Configures Crush to always launch an isolated, throwaway, logged-out Chrome with Google usage statistics, CrUX lookups and update checks turned off, and never to connect to the user's own Chrome. Bundles the upstream chrome-devtools-mcp guides for these tasks. |
| [crush-config-manage-models](skills/crush-config-manage-models) | `3.2.0` | Use when user wants to inspect or plan Crush model configuration, split provider definitions in crushrc from model definitions in crush.json, retrieve model catalogs from Catwalk or LiteLLM, or compare configured and available models before editing config through the built-in crush-config skill. |
| [crush-mcp-doctor](skills/crush-mcp-doctor) | `1.0.0` | Use when a Crush MCP server fails to connect, shows "error" in crush_info, reports expired or invalid OAuth tokens, dies with EOF or "client is closing", or when the user asks to inspect, clean, or repair the ephemeral MCP token store in Crush's data directory. |
| [crush-rex-integration](skills/crush-rex-integration) | `1.0.0` | Use whenever Crush runs inside the Rex terminal multiplexer (the REX_BLOCK or REX_SESSION environment variables are set), and at the start of every such session. A growing set of integrations that let Crush use the Rex API through scripts, hooks and conventions. Currently available - name the Rex tab after the project, as short as the project allows (a name the README or GitHub org already uses, such as an acronym, else the name in go.mod, Cargo.toml, package.json, pyproject.toml or Gradle settings, else the repo folder), with a capital first letter and acronyms in capitals. Also use when the user wants to add, wire, or change a Crush and Rex integration, or install the hooks in crushrc. |
| [dont-mind-me](skills/dont-mind-me) | `1.0.0` | Manages the creation and update of gitignore and other ignore files in repositories. It leverages templates from github/gitignore or other online sources, combines multiple technologies/IDEs, supports subdirectory-specific ignore files, and understands a wide range of famous ignore formats like .dockerignore, .npmignore, and more. |
| [ground-rules](skills/ground-rules) | `2.0.0` | Sets up, views, and edits "ground rules": the standing instructions an AI coding agent loads in every session. Use when the user wants to create, review, or change them, for all projects (the default) or for one. Offers Zio Ivan's Ground Rules as a starting point, or builds new rules through a short interview. |
| [keep-a-changelog](skills/keep-a-changelog) | `2.2.0` | Manages the project's CHANGELOG.md following the detected or requested format (e.g., Keep a Changelog or HashiCorp/Terraform format). Bootstraps a new changelog, creates entries for new releases, or updates in-progress entries in-place based on git history. |
| [quirks-curator](skills/quirks-curator) | `1.2.0` | Scaffolds, edits, and curates agent skills (quirks) for the Quirks repository conforming to the agentskills.io specification. Use when creating a new skill, updating an existing skill, generating or modifying SKILL.md files, managing semantic versions, or setting up skill directory structures. Handles frontmatter generation, version bumping, section templates, and validation. |
| [wish-it-away](skills/wish-it-away) | `1.0.0` | Use when the user wants to hand work to Snyk's FORGE software factory from a local agent, and above all to "wish away" local work - turn the uncommitted changes in the current repository into a FORGE Wish that applies them and opens the pull request, either as they are or after finishing what is left. Also use to turn a locally written prompt into a brand new Wish from a template that fits the request, to steer or answer a Wish, to monitor it and its pull requests in a sub-agent or background job and message the user (so the agent's own notifications reach them) when it needs a reply, completes, or its PR fails checks or merges, to pause or delete (terminate) it, to list Wishes or find repositories FORGE can work in, and to drop the local stash once the PR merges. Makes the local agent the user's interface to FORGE, replacing the FORGE UI. Wraps `polaris-cli forge` and git in scripts with stable JSON output. Agent-agnostic; needs polaris-cli, git, jq, and Zscaler Private Access. |

<!-- SKILLS_TABLE_END -->

## Install

I recommend installing skills under `~/.agents/skills/`: most Agents look into this location.

```shell
# Via `npx`  (works with Claude Code, Cursor, Copilot, Codex, 40+ agents)
npx skills add https://github.com/detro/quirks

# Manually (via Task, recommended)
git clone https://github.com/detro/quirks.git
cd quirks && task install

# Manually (copy)
git clone https://github.com/detro/quirks.git
mkdir -p ~/.agents/skills
for skill in quirks/skills/*; do
  [ -d "$skill" ] && cp -r "$skill" ~/.agents/skills/
done

# Manually (symlink)
git clone https://github.com/detro/quirks.git
mkdir -p ~/.agents/skills
ln -sfn $(pwd)/quirks/skills/* ~/.agents/skills/
```

## Development

A repository like this one doesn't really have a "development loop". But when making changes or adding a new
skill, an obvious next step is to _install_ them.

To do such thing I provide the following commands:
- `task install`: Deletes and copies (replaces) this repository's skill directories into the `~/.agents/skills/` folder, preserving any other external skill directories.
- `task uninstall`: Removes this repository's skills from the `~/.agents/skills/` folder, preserving any other external skill directories. Use `task uninstall -- <skill-name>` to remove a single installed skill (it fails with an error if that skill isn't installed).
- `task list`: Generates a Markdown table rendered with `glow` listing all skills in the repository, their repo version, installed version, and whether they are up-to-date or out-of-sync.

I recommend using [asdf](https://asdf-vm.com/) to install the [tools used in this repository](.tool-versions).

## License

[Apache 2.0](./LICENSE)
