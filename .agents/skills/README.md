# White Noise Mac agent skills

Skills are instruction packs for coding agents (Claude Code, Codex, Antigravity). An agent reads a
skill's one-line description, and loads the rest when a task matches or someone names the skill. All
of them are opt-in: use what helps.

## The design reference

[`docs/macos-ui-patterns.md`](../../docs/macos-ui-patterns.md) is the one answer to "what should White
Noise Mac look like and how should it behave". Each entry (F01, N02, T08…) is the rule for its topic:
Apple's pattern, or White Noise's design decision where the designer made one. Decisions carry a
number and a status, **approved** or **provisional**; the guide's introduction explains both and how
new decisions arrive.

## The skills

| Skill | What it does | When |
| --- | --- | --- |
| [`wn-mac-design`](wn-mac-design/SKILL.md) | The working method for Mac UI: screen plan, component lookup ([components.md](wn-mac-design/components.md)), identity and restraint, API check, polish checklist, and which source wins. | Any Mac UI, UX, interaction or copy work. The main design skill. |
| [`wn-mac-design-review`](wn-mac-design-review/SKILL.md) | One focused review of a screen or diff: native components, Mac fit, identity, restraint, states, APIs, unchanged behavior. Findings only. | On request, and as the first pass of a code review on UI changes. |
| [`wn-mac-code-review`](wn-mac-code-review/SKILL.md) | A sized review of a change: ready gate, frozen snapshot, design pass, then Codex (correctness), Claude (deep review) and Gemini (integration) in parallel; every finding verified before fixing; targeted re-review. Also triages PR feedback. | Only when someone asks. Costs time and tokens. |
| [`wn-mac-design-council`](wn-mac-design-council/SKILL.md) | Three models score screenshots of every state of one surface, findings get verified and applied, repeat until all give 9/10 or the round cap. Lasting choices become provisional decisions. | Only when someone asks, for a named surface. |
| [`wn-mac-issue-audit`](wn-mac-issue-audit/SKILL.md) | Splits an issue into claims and checks each against the code: confirmed, already fixed, misdiagnosed, different approach, out of scope, refuted or unverified. Read-only. | Before building from an issue or a parity claim. |
| [`swiftui-expert-skill`](swiftui-expert-skill/SKILL.md) | AvdLee's SwiftUI reference: scenes, windows, toolbars, sheets, focus, lists, Liquid Glass, layout. Pinned copy (MIT) with a few small Mac fixes listed in `PINNED.txt`. Its Instruments trace workflow isn't included (use Instruments or `xcrun xctrace` directly); where it disagrees with `AGENTS.md` or the guide, they win. | Read through `wn-mac-design` when a choice needs it. |

## First-time setup

On a new machine, once per checkout:

1. **sosumi** (Apple's docs, HIG and WWDC transcripts as Markdown). Claude Code: approve the
   `sosumi` server from `.mcp.json` when asked. Codex or Antigravity: add
   `https://sosumi.ai/mcp` to your agent's MCP config.
2. **Apple's Xcode skills**: run `just agent-skills` in the repo. Re-run after each Xcode update.
3. **Only for code review and the design council**: sign in to the `codex`, `claude` and `agy`
   CLIs.

Agents check 1 and 2 when design work starts (`wn-mac-design`) and tell you what's missing.

## Outside knowledge

| Source | How to get it |
| --- | --- |
| Apple's HIG, API reference, WWDC transcripts | The sosumi MCP. Claude Code reads it from `.mcp.json` (approve once); Codex and Antigravity: add `https://sosumi.ai/mcp` to your agent config. |
| Apple's Xcode skills (`swiftui-specialist`, `swiftui-whats-new-27`, `app-resizability`) | `just agent-skills` exports them from your Xcode into this folder (git-ignored). Re-run after each Xcode update. |
| Multi-model reviews | Signed-in CLIs: Codex (`codex`), Claude Code (`claude`), Antigravity (`agy`). |

## Who wins when sources disagree

The order is in [`wn-mac-design`](wn-mac-design/SKILL.md) §2: the request, then `AGENTS.md`'s
architecture and MDK rules, then the guide and its decisions, then Apple, then AvdLee and Apple's
Xcode skills.

## How they fit together

1. **Issue audit**: is the issue real, and is the fix UI-only or does it need MDK work?
2. **Design**: screen plan from the guide, then build with reused components.
3. **Design review**: does it look and behave right?
4. **Code review**, on request: does it work and break nothing?
5. PR, then **feedback triage** of CodeRabbit and colleague comments (part of the code review skill).

Separately, a **design council** lifts one whole surface, and the designer turns its proposals into
approved decisions in the guide, which every later step builds to.

## Adding a skill

Have a workflow that helps you on this repo (a performance check, a localization pass, an MDK-change
checklist, a release routine)? Share it here so everyone's agents can use it. Keep the folder useful:

1. **One skill per job.** If your skill does the same job as one here, improve that one instead of
   adding a second. A different job gets its own skill.
2. **Name it `wn-mac-<job>`** (`wn-ios-<job>` in the iOS repo), in its own folder with a `SKILL.md`.
   The front matter has `name:` (the folder name) and a one-line `description:` that says what it's
   for and when to use it. Add "Only when someone asks" for anything that costs real time or tokens,
   runs other models or operates the app. Quote the description if it contains `: `.
3. **Keep it neutral.** No personal permissions, paths, device choices or PR habits: write "the person
   who asked" and point to `AGENTS.md` for build, test and repository rules. Your own preferences stay
   in your personal agent setup, which applies on top of the repo.
4. **Keep it safe.** Scripts use paths relative to the skill or the repo, fail loudly when something
   fails, and never turn off an agent's approvals or sandbox by default.
5. **Add it by PR**, with a row in the table above and in the skills index in `AGENTS.md`.

Skills that only you use can stay in your home folder (`~/.claude/skills`, `~/.agents/skills`); the
repo is for the ones that help the team.

## Updating

- AvdLee's skill: copy a tagged release of
  [SwiftUI-Agent-Skill](https://github.com/AvdLee/SwiftUI-Agent-Skill) (`SKILL.md`, `references/`,
  `LICENSE`), update `PINNED.txt`, and re-apply its local changes unless upstream now has them.
- A skill here: change it by PR like any other file; keep it to one job.
