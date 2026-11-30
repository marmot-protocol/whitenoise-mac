# PR feedback triage

Evaluate CodeRabbit, colleague or reviewer comments, and fix the ones that hold up when asked.
Comments are proposals, not authority.

## Decide which comments hold up

For each substantive comment, inspect the affected behavior, callers, helpers and tests, then
classify:

- **address**: real, in scope, worth fixing
- **disagree**: wrong premise or bad trade-off; name it, offer a smaller fix if one is warranted
- **needs evidence**: can't be settled from code; say what would settle it

Combine duplicates. Separate correctness and user impact from style. A real symptom can have the
wrong diagnosis; a useful goal can have an overly broad fix. A changed line is not a resolved
comment. Read the specific Marmot operations and released bindings before accepting claims about
latency, threading, cancellation or ownership. For UI, check `docs/macos-ui-patterns.md` and
reuse existing WN components (`wn-mac-design`).

## Act within the request

- Assessment only: report in chat, edit nothing, post nothing.
- "Address the comments": implement supported fixes within the PR's scope. Classify each accepted
  item as an in-scope correction or a backend/MDK dependency first. Addressing comments does not
  approve new persistent state, notification policy, lifecycle, retries, networking or MDK
  changes.
- For scope creep from the PR's own work, prefer removing it while keeping what was asked for.
  A valid fix that needs broader scope: do the independent part, explain the dependency.
- Commit and push only when the requester asks. Then re-run the ready gate and a targeted
  re-review (`SKILL.md` §5).

## Replying on the PR

Post replies only when the requester asks. Then reply in each original thread: what changed, how
it addresses the concern, the commit, and validation or remaining limits. For declined,
already-addressed, blocked or unverified items, give the evidence or dependency and the next
step. Read the latest thread first, avoid duplicate replies, never call local-only work shipped,
and don't resolve threads or change review status unless asked. If posting fails, give the reply
text in chat and say it was not posted.
