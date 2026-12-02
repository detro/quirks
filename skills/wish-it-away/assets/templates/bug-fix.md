# [[FILL: one-line title naming the broken behaviour, e.g. "Login fails for users with a plus sign in their email"]]

## Problem

- **Symptom:** [[FILL: what goes wrong and for whom]]
- **Expected:** [[FILL: what should happen instead]]
- **How to reproduce:** [[FILL: steps, failing command or test, or request and response]]
- **Since when:** [[FILL: version, commit, deploy, or date if known; or "unknown"]]

[[FILL: paste relevant error messages, stack traces, or logs (FORGE agents can search Datadog, but cannot open arbitrary links); or delete this paragraph]]

## Likely cause

[[FILL: known or suspected cause with file and function names; or "unknown, investigate first"]]

## Scope

- Reproduce the bug with a test that fails before the fix.
- [[FILL: the fix, as far as it is known]]

## Out of scope

- [[FILL: what must NOT change, e.g. "no refactoring beyond the fix", "no dependency upgrades"]]

## Acceptance checks

- The new regression test fails without the fix and passes with it.
- [[FILL: other commands or behaviour proving the fix, e.g. "`make test` passes", "reproduction steps now give the expected result"]]
