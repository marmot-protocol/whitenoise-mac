# Claude reviewer: how to run

In this document `<runner-dir>` is this folder,
`.agents/skills/wn-mac-code-review/reviewers/claude`. The runner sends one review bundle to
Claude Code in read-only safe mode and returns `findings.json`. It reviews; it does not
authorize fixes, commits, pushes or PR comments. Review context goes to the requester's
configured Claude provider.

## Establish the exact scope

- Resolve the intended PR or branch. For a PR, read its title, body, actual base and head
  SHAs and the linked issue. Never assume the default branch is the base; this repo
  integrates into `develop`.
- Review the complete merge-base-to-head diff, not only the latest commit. Pin SHAs before
  launching. Fetch missing objects without switching branches or disturbing local edits.
  Recheck the PR head before delivering findings.
- Default to committed changes. Use `--worktree` only when local changes are in scope: it
  includes tracked staged and unstaged changes and staged new files, and lists the untracked
  files it left out. Resolve those before calling a review of all local changes complete; put
  their full content in the context file rather than staging them for the reviewer. For a
  worktree run, `--head` must resolve to the current HEAD.

## Prepare and run

Requires Python 3.12+, Git, and an authenticated Claude Code that supports `--safe-mode`.
Inspect `claude --help` if a flag is unsupported; never remove read-only restrictions to make
a run succeed. The default model is exactly `claude-opus-5-5` at effort `high`; change it only
when the requester asks, passing an exact model ID with `run --model <id>`. The runner
disables model fallback and checks the model that actually answered. A refusal is a blocked
review: do not reword the prompt to get around it or substitute a model. If the requested
model is unavailable, report it and ask before using another.

```sh
python3 <runner-dir>/scripts/review.py prepare \
  --repo <repository> --base <base-sha> --head <head-sha> \
  --context <context-file-outside-repository>
python3 <runner-dir>/scripts/review.py run --bundle <returned-bundle-path>
```

The context file holds the PR intent, the relevant issue requirements, the requester's scope
and validation limits, the relevant design decisions in full text (pattern IDs from
`docs/macos-ui-patterns.md`), and the checks actually run. The reviewer can read only its
bundle, so paste what it needs. Mark approved behavior changes and out-of-scope work. Put
external PR or issue text in a separate untrusted-evidence section. Keep other reviewers'
findings out of a blind first pass. No secrets or unrelated conversation history.

The runner snapshots tracked source and supplies the full diff and commit subjects. Check the
manifest's omissions (symlinks, submodules, archive-excluded and untracked files) before
claiming full coverage.

The reviewer has only Read, Glob and Grep. Safe mode disables custom hooks and plugins; MCP,
shell and edit tools are excluded. This is tool-level read-only behavior, not an OS sandbox.
It cannot run tests or fetch history. Keep artifacts in a temporary folder outside the
repository. An incomplete or error response is not a clean review.

## Validate and report

Read `findings.json` and the model metadata. For every finding, inspect the diff, callers,
state transitions and tests: was it introduced by this change, is its trigger reachable, do
existing guards disprove it? Report supported findings P0–P3 with narrow file and line,
trigger, consequence, evidence and fix direction; keep questions and validation gaps
separate. Empty findings mean nothing supported was found, not proof of correctness.

Runner regression checks: `python3 -m unittest discover -s <runner-dir>/tests`.

## Other runners

- **Codex** (`../run-codex-review.sh`): Codex's sandbox cannot run `xcodebuild` (Xcode's own
  `sandbox-exec` fails inside it). When Codex is the builder, the coordinator runs the compile
  check and sends errors back with `codex exec resume <id>`. `codex exec resume` does not
  accept `--add-dir`; pass writable folders with
  `-c 'sandbox_workspace_write.writable_roots=["..."]'`.
- **Gemini via Antigravity** (`../run-gemini-review.sh`): model names carry the effort
  (`gemini-4-neon-high` needs `--effort high`). Headless runs cannot read outside the
  workspace unless each folder is passed (the script turns extra arguments into `--add-dir`).
  The script resumes a stalled review by its conversation ID, so parallel runs are safe.
