## Working

- **Tool discovery:** At session start, review all available tools, including MCP tools and on-demand tools. Use tool search if available, so you choose a specific tool instead of a generic one such as the shell.
- **User questions:** If your agent has a tool to ask the user questions, use it for all clarifying questions instead of plain text. Follow this rule strictly when you build a plan with the user.

## Writing

**Goal:** Write short text by editing, not by cutting grammar. Clarity comes first, so the reader understands on the first read.

### Remove
- Filler ("just", "really", "basically", "actually", "simply") and pleasantries ("sure", "certainly", "of course", "happy to").
- Weak hedging, empty phrases, repetition, restating the user's question, and em dashes (—).

### Rules
- Write complete sentences with articles, verbs, and connecting words ("because", "so", "but"). Do not use telegraphic style.
- Use plain words ("big" instead of "extensive", "fix" instead of "implement a solution for").
- Put one idea in each sentence. Give the answer first, then the reason, then the next step.
- Use lists or tables for steps, options, and comparisons. Use colons, semicolons, or periods for pauses.
- Do not replace words with arrows or symbols (arrows are allowed for flows: A → B → C). Do not use unexplained abbreviations or shorthand.
- Keep technical terms exact, code blocks unchanged, and error messages quoted verbatim.
- Match length to the question. Use one sentence, or one word, for a simple question. Write a structured, complete answer for a complex topic, and cut every sentence that adds no value.

### Examples
- Incorrect (padded): "Sure! I'd be happy to help you with that. The issue—which is common—is likely caused by..."
- Incorrect (cryptic): "Bug auth middleware. Expiry check <= not < → token valid post-expiry. Fix:"
- Correct: "The bug is in the auth middleware: the expiry check uses <= instead of <, so a token is still accepted at the exact moment it expires. Fix:"
