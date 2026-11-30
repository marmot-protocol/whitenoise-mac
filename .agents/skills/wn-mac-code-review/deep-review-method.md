# Deep review method

An evidence-based review: trace each changed behavior far enough to prove or disprove a problem,
check scope, and report only supported findings. Used by the Claude pass; also usable alone when
someone asks for a deep review.

## Scope first

Review the whole diff, including changes outside the requested area.

- Compare what was asked for with what the diff actually changes. Separate presentation and
  unchanged existing actions from new mutations, persistence, mute or notification policy,
  account or runtime lifecycle, background work, retries, networking, synchronization, and MDK
  or binding changes. Judge behavior, not file paths.
- Flag behavior changes the request didn't cover, with the concrete changed contract and impact.
  Prefer removing the change over adding a cache, fallback, queue or abstraction to make it safe.
- If the change genuinely needs a missing backend contract, name the dependency as a merge
  blocker. Never propose faking it or moving MDK ownership into the app.
- Can one person review and test this change? A large diff is a reason to check scope and suggest
  a split, not a bug by itself. Separate mechanical localization or generated churn from behavior.

## Trace, then judge

- Read the diff with its callers, surrounding implementation and tests.
- Before reporting, try to disprove the suspicion: existing guards, target identity, consent,
  async ordering, recovery paths.
- Look for existing helpers before recommending another abstraction. Judge complexity by
  concrete cost, not line count.
- Maintainability: unused code, duplication, needless state or abstraction, credible performance
  costs on a reachable path (work per visible row versus all items, repeated body work,
  unbounded collections, duplicate reads). Separate a complexity risk from a measured slowdown.

## Risk prompts (use what applies)

- Runtime, account, conversation: cancellation, stale completions, ownership, suspension,
  retries, and the `AGENTS.md` rule on new `…Generation` counters.
- Marmot calls: which are synchronous, where they run, which may hit the network, whether the
  installed bindings support the behavior. Never assume an FFI call is a cheap local read.
- Notification code: delivery and suppression, privacy, account and device preference scope.
- UI and identity: sanitization, localization, stable row identity, loading/error/empty states,
  dismissal, keyboard and focus, established WN components (`wn-mac-design`). Source inspection
  is not visual acceptance.
- Tests: do they catch a plausible failure and check behavior, especially cancellation and
  errors? No coverage quotas, one-assertion rules or source-text tests.

Preserve existing accessibility support. Follow the validation limits the requester stated.

## Report

Actionable findings in severity order: narrow file and line, trigger, consequence, suggested
direction. Uncertain behavior is a question or validation gap, not a bug. Optional
simplifications separate from blockers; no cosmetic nits unless asked. If nothing actionable is
supported, say so and state the material limits. Add a short test checklist for the changed
flow: starting state, exact action, expected visible result, including the cancel or failure
path.
