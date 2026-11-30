---
name: wn-mac-code-review
description: Multi-model code review of a White Noise Mac change, run only when someone asks for a code review. A design pass for UI changes, then independent Codex (correctness), Claude (deep review) and Gemini (integration) passes on one frozen snapshot, verified findings, scoped fixes when asked, targeted re-review; also triage of CodeRabbit or colleague PR feedback.
---

# White Noise Mac code review

The agent that was asked coordinates: it prepares one snapshot, runs the passes, verifies every
finding and reports. A review request authorizes the reviewer runs below. It does not authorize
fixes (unless asked), commits, pushes, PR actions, app launches or builds beyond the ready-gate
compile check. Repository rules, build and test commands live in `AGENTS.md`.

## 1. Pick the tier

| Change | Passes |
|---|---|
| Copy or localization only | Repo lint and `just locales`; design pass on the copy |
| Small UI or styling change | Design pass + Claude deep review |
| UI feature or flow | Design pass, then Codex + Claude + Gemini |
| Lifecycle, MDK, persistence, concurrency, or anything complex | Codex + Claude + Gemini, plus the design pass if UI changed |

The requester can name a different tier or reviewers; that wins. When unsure, pick the higher
tier and say why in one line.

## 2. Ready gate (before any pass)

- `git diff --check` clean; repo lint as `AGENTS.md` and the `justfile` document.
- When the requester's workflow allows a build: one quiet build-only compile check of the changed
  target (the Debug build command in `AGENTS.md`), filtered to errors and warnings the change
  introduced. It never launches the app or runs tests. Report what it finds; fix it first only
  when fixes were asked for. Otherwise say the compile check didn't run.
- For UI changes: the `wn-mac-design` polish checklist and API check.

## 3. Freeze one snapshot

- Resolve the real base, head and merge base. This repo integrates into `develop`; never assume
  `master`.
- Include the complete diff, surrounding code and relevant tests; for local work include staged,
  unstaged and relevant untracked files.
- Keep briefs, bundles and results outside the repository (a temporary folder).
- One common brief for every reviewer: the request and its approved scope, the requester's
  validation limits, the relevant design decisions and pattern IDs from
  `docs/macos-ui-patterns.md`, the API list, actual check results.
- First passes are blind: no implementation history, suspicions or other reviewers' findings.

## 4. Passes

1. **Design pass** (UI changes): `wn-mac-design-review`, as a fresh agent. Normally first: apply
   its fixes if fixes were asked for, then freeze the snapshot for the code passes. For a very
   large change it may run in parallel on the same snapshot; say so in the report.
2. **Codex (GPT-6.2 Astra, high): correctness.**
   `reviewers/run-codex-review.sh <brief> <out> <repo>`. Regressions, preserved behavior,
   presentation state, loading and errors, cancellation, stale account or chat completions,
   meaningful test gaps.
3. **Claude (Opus 5.5, high): deep review.** `reviewers/claude/` (see its `HOW-TO-RUN.md`):
   `prepare`, with `--worktree` for local changes, then `run`. Method: `deep-review-method.md`.
   Scope, callers and invariants, plus maintainability. This reviewer reads only its bundle: its
   `--context` file must hold the brief, the relevant decisions in full text, the full content of
   new untracked files, and for a re-review the earlier findings with their verdicts.
4. **Gemini (Gemini 4 Neon, high): integration.**
   `reviewers/run-gemini-review.sh <brief> <out> <repo> [<other readable dirs>]`. The flow across
   entry points, windows (main window, Settings), menus and keyboard commands, focus return,
   toolbar and context-menu parity, account switches, shared state, and macOS 15.6 fallbacks.
   Pass every folder the brief points to as a readable dir.

Model and effort overrides for the two shell runners: `CODEX_MODEL`/`CODEX_EFFORT` and
`GEMINI_MODEL`/`GEMINI_EFFORT` (and `GEMINI_COMPLETE_PATTERN` when a brief uses an unusual reply format). Both runners exit non-zero on a failed, empty or unfinished review; treat that as
no review, never as a clean one.

Run passes 2–4 in parallel when possible. The models are defaults: the requester may choose
others. Never substitute a model silently or count a failed or empty review as clean; report an
unavailable reviewer. Check each result reviews the intended snapshot.

## 5. Verify, fix, re-review

- Each finding needs a narrow file and line, a reachable trigger, the consequence and evidence.
  Deduplicate. Check callers, existing guards and tests yourself; another model agreeing is not
  proof.
- Keep uncertain questions and optional suggestions separate.
- When fixes are asked for: only verified findings within the request's scope. A finding never
  justifies a behavior or MDK change the request didn't cover; report it as a dependency instead.
  Prefer removing an accidental behavior change over guarding it.
- After material fixes: re-run the ready gate, then re-review only with the reviewers whose area
  the fix touched. A full round only if the fix invalidates earlier coverage. Stop when no
  supported in-scope findings remain; never re-run an unchanged diff to fish for issues.

## 6. PR feedback

For CodeRabbit or colleague comments, use `pr-feedback-triage.md`: the same verify, fix and
targeted re-review rules. If CodeRabbit is unavailable, rate-limited or out of quota, skip it,
say so, and use feedback already posted.

## 7. Report

Tier and passes run (actual models and effort), reviewed revision, verified findings and fixes,
rejected material claims with the reason, checks actually executed, remaining limits.
Distinguish tests added, compiled and run, and the requester's own testing from agent checks.
Report in chat or in a PR description, never as a file in the repo.
