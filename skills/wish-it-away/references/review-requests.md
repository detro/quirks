# Asking a team to review a PR in Slack

Read this on `pr_ready_for_review` (Step 9 of `SKILL.md`). FORGE cannot post to Slack, so the local agent posts via whatever Slack tool it has (MCP server, CLI, or API client); nothing here is tied to a specific agent.

The goal is to put the pull request where that repository's reviewers expect to be asked so it does not sit unseen, without posting noise under the user's name in the wrong channel. That is why you find the channel with evidence and get user confirmation before posting.

## 1. Find the channel

Work down this list and stop at the first channel backed by evidence:

1. **Remembered channel.** Run `review.sh channel get --repo owner/name`. If set, verify the channel still exists before posting (archived or renamed channels fail).
2. **Repository clues.** Run `review.sh hints -C <repo-dir>` to inspect owner and Slack lines in `catalog-info.yaml`, teams in `CODEOWNERS`, and README, CONTRIBUTING, and docs lines mentioning Slack (or `#channel`) alongside reviews (for example, "post review requests in #team-reviews").
3. **Polaris catalog.** When a Snyk Polaris catalog tool is available (such as `polaris_list_applications`), look up the owning team and its Slack channel. Treat that channel as a lead for step 4, because a team's general channel is not always its review channel.
4. **Slack search and history.** Search channels for the team name plus `review`, `pr`, or `code-review` (`slack_search_channels` or equivalent). Read the candidate's topic, purpose, and recent messages: if people post PR links for review there, follow their local wording convention. Never post in a channel to ask whether it is the right place.
5. **Ask the user.** Present the best one or two candidates with their evidence and let the user pick another. If nothing turned up, say so; never guess a channel.

Once the user confirms a channel, save it with `review.sh channel set --repo owner/name --id <channel-id> --name <#name>` (or clear a wrong entry later with `review.sh channel forget --repo owner/name`). If a Wish opened PRs across repositories with different channels, group PRs by channel and send one message per channel.

## 2. Know whose name goes on it

The message posts from the user's Slack account and must mention their Slack member id (`<@U012AB3CD>`) so reviewers know who is behind it and whom to reply to. Read the id from your Slack tool's profile or "who am I" call; if unavailable, ask for their Slack handle and look it up via user search. `review.sh message` refuses to compose without a real id so every request stays accountable.

## 3. Compose, show, then post

```bash
<skill-dir>/scripts/review.sh message --user-id U012AB3CD --agent "<this agent's name>" \
  --pr <pr-url> --title "<PR title>" [--pr <other-url> --title "..."] \
  --wish-url <short_url> --summary "<one sentence on what the change does>" [--update]
```

This returns `text` in Markdown, opening and closing by stating that an AI agent wrote and posted it on behalf of the user. Keep those lines intact so reviewers never mistake it for the user's own words; convert to `mrkdwn` (`<url|label>`, `*bold*`) if your Slack tool requires it.

Show the channel and `text` via your agent's question tool and offer to post, save as a Slack draft (when supported), edit the wording, switch channels, or skip. Never post automatically, because posting speaks publicly in the user's name.

Pass `--update` for a follow-up after FORGE addresses review feedback and checks are green again; reply in the original request's thread when you have its timestamp, or post a new message in the channel otherwise.

## 4. Record the outcome

After posting, drafting, or skipping, run:

```bash
<skill-dir>/scripts/review.sh mark --wish-id <full-wish-id> --pr <pull_request.key> --outcome posted|declined [--channel <channel-id>]
```

This stops `monitor` from offering the same PR again when checks turn green after a rerun. Share the message link when the Slack tool returns one.

## Without a Slack tool

Give the user the composed `text` and channel to post manually, then run `review.sh mark` once they say what they did.
