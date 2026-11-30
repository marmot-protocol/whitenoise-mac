---
name: wn-mac-design-council
description: Three-model design council for one White Noise Mac surface. Members from three providers review screenshots of every state plus the code, score each state and the surface overall, and the loop repeats until all three score the surface 9/10 overall. Heavy (builds the app, calls three models, many rounds); run only when someone asks for a council on a named surface.
---

# White Noise Mac design council

Three strong models from three providers review the same surface, the
coordinator verifies and applies the agreed fixes, and the loop repeats until
they are satisfied, without scope creep. It is `wn-mac-design-review` done by
three models, on screenshots of every state, in rounds. Adapted from Theo
Browne's `council` skill (t3dotgg/tstack, MIT).

## When

- **Only when someone asks for a council on a named surface** ("run the council
  on the composer"). Never start one from another skill, a review, a plan, or
  because a design pass looks weak. Suggesting one in a sentence is fine.
- One surface per run: a pane, a flow or a window region and everything that
  opens from it. The request defines it; ask once if the boundary is unclear.
- The request covers, for this run only: building White Noise Dev from the run's
  worktree, launching it with the demo fixture, capturing its own windows, and
  calling the members. Never the installed White Noise, never a phone. Follow
  `AGENTS.md` for build flavors and the one-instance rule.

## Where

- Work in a task worktree and branch for the surface, cut as `AGENTS.md` says.
- Capture needs the showcase demo (`whitenoise-mac/DebugSupport/ShowcaseFixtureWorkspace.swift`,
  `just demo`) and the DEBUG council launcher
  (`whitenoise-mac/DebugSupport/CouncilStateLauncher.swift`), which takes
  `-uiFixture showcase -councilState <id> -councilAppearance light|dark
  -councilWindowIdFile <file>`. Check both files exist in the run's tree. If either
  is missing, have someone supply the captures and run the council on those.
- Round outputs (screenshots, briefs, member reviews, decision sheets, the
  decision log) go outside the repo or in a git-ignored folder. Never commit
  them; screenshots never go into the repo.

## Members

Defaults, all at high effort. The person asking may choose others. Report an
unavailable member; never substitute one silently.

| Member | How | Images |
|---|---|---|
| GPT-6.2 Astra | `codex exec -s read-only --ephemeral -m gpt-6.2-astra -c model_reasoning_effort="high" -C <worktree> -i <png>… --output-last-message <round>/astra.md "$(cat <round>/brief.md)"` | `-i` per screenshot |
| Claude Opus 5.5 | A fresh read-only agent (`model: opus`, effort high) with the brief as its prompt, told to write nothing | reads the PNGs |
| Gemini 4 Neon | `../wn-mac-code-review/reviewers/run-gemini-review.sh <round>/brief.md <round>/neon.md <round> <worktree> <run>` (`<run>` is the folder holding the run's `decisions.md`; pass every folder the brief points to) | reads the PNGs, code and decisions from the added dirs |

Members are read-only and run in parallel. Don't edit the tree while a member is
still reviewing; verify returned findings meanwhile. A member that fails: retry
once, then run the round without it and write `no score`. Because the stop rule needs
every member's score, pause and ask the requester whether to continue with the
remaining members and a different stopping rule, rather than running to the
round cap.

## The packet (same for every member, one folder per round)

`<output>/<surface>/rounds/<n>/`:
- `states/<id>--light.png`: one screenshot per state in `surfaces/<surface>.md`,
  Light unless Dark is asked for, window at a fixed size, from the demo, captured
  by window id (`capture/`). Never screen rectangles, which can show other apps.
- `brief.md` from `brief-template.md`: scope, state list, what changed since the
  last round, what was declined on purpose (so it isn't re-raised), and the
  reading list: the surface's code, `docs/macos-ui-patterns.md` (the guide, with
  the design decisions), `wn-mac-design-review` (the lenses), the component
  table in `wn-mac-design/components.md`, the run's `decisions.md`, and the HIG
  pages that apply.

Approved decisions in the guide are constraints. A member may argue against one,
labeled **challenges <ID>** with the reason. Challenges go to the designer, never
applied. Provisional decisions may be challenged the same way.

## Member output (fixed format)

1. Score out of 10 for each state, then overall.
2. Up to 12 findings, most important first, each:
   `F<n> · state(s) · problem · evidence (screenshot and/or file:line) ·
   fix (native API or existing WN component) · impact high|med|low`.
3. Up to 5 lines that are already right and must not change.

No praise paragraphs, no code patches, nothing outside the surface.

## Coordinator loop

One round = one full review by all members.

1. Build, launch, capture every state into the round folder.
2. Run the members in parallel with the same brief.
3. Verify each finding against the screenshots and code; drop wrong ones and say why.
4. Write one decision sheet: findings grouped by agreement (**3/3**, **2/3**,
   **1/3**), plus the scores table.
5. Round 1: show the sheet to the person who asked; they pick. From round 2 on,
   unless they say otherwise: apply every 2/3+ finding and every verified,
   clearly right 1/3 finding within the surface; park anything that needs
   behavior, data or MDK changes or challenges an approved decision. Log every
   applied, parked and declined finding with its reason in `decisions.md`.
6. The next round reviews the new captures and flags regressions.
7. **Stop** when every member scores ≥ 9/10 overall, or after **12 rounds**,
   whichever comes first. These are defaults; the person asking may set others.
   At the cap, stop and report what is still below 9.

The council is a design aid, not the approval: a 9/10 means nothing big is left
by Apple's rules and the guide. The designer does the final polish.

## Scope guard

The surface is the only scope. Behavior, data, MDK, persistence and other
surfaces are out; a finding that needs them is parked. A round reviews only what
changed and what the previous round flagged, plus regressions. Private AppKit or
SwiftUI API is never applied to get a look; park the finding with the public
options.

## After the run

1. Add the run's lasting design choices to `docs/macos-ui-patterns.md` as
   **provisional** decisions in the entries they belong to, numbered after the
   highest decision in use, in the run's PR. They take effect when the designer
   approves that PR, and the designer promotes them to approved later.
2. Report:

```markdown
## Council review: <surface>

Rounds: N

| Member | R1 | R2 | … |
| --- | --- | --- | --- |
| GPT-6.2 Astra | 8 | … | … |
| Claude Opus 5.5 | … | … | … |
| Gemini 4 Neon | … | … | … |
```

Plus: what changed, what was parked or declined and why, and the open findings
of the last round (they become the designer's polish backlog).

Optional: the designer may review a full capture of every surface (Light and
Dark, `capture/capture-all.sh`) on the offline review board in the private
`marmot-protocol/app-design-review` repo. That is separate from the council's
rounds.
