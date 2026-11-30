# Design council, round <n>: White Noise for macOS, <surface>

You are one of three independent members of a design council (the others are
different models; you do not see their answers). Your job: judge **<surface>**
of White Noise for macOS, a private messenger, against Apple's macOS design and
White Noise's design decisions, and say how to make it excellent.
You are **read-only**: do not edit files, do not run builds, do not write code patches.

## Scope

<The surface and everything that opens from it: controls, states, panes, menus,
sheets. Name what is explicitly out (neighboring surfaces).> Behavior, data,
networking and protocol are out of scope (UI only).

## Since earlier rounds

<Round scores so far. What changed and why: point to `<run>/decisions.md`, newest
section. What was declined or parked on purpose, so it isn't re-raised. Known
capture artifacts.> Judge the current captures fresh, confirm earlier fixes
landed, and flag regressions.

## Screenshots (<Light|Dark> mode, macOS <version>, window <W> × <H> pt, @2x)

`<run>/rounds/<n>/states/<id>--<light|dark>.png` (the round's appearance); menu and popover states also have `<id>--<light|dark>-overlay.png`, the open menu's own window: attach and review both. State ids and what each shows are in
`.agents/skills/wn-mac-design-council/surfaces/<surface>.md`. Look at **every** state.

## Read

- Code (the worktree `<worktree>`): <files for the surface>. Ignore
  `whitenoise-mac/DebugSupport/` (demo and screenshot tooling only).
- Design rules: `docs/macos-ui-patterns.md`, the entries for this surface. Its
  decisions are tagged approved or provisional. Review with the lenses in
  `.agents/skills/wn-mac-design-review/SKILL.md`; components by role are in
  `.agents/skills/wn-mac-design/components.md`.
  White Noise identity: monochrome (black/white, system grays), Apple text styles,
  native components first, glass only on controls, every element must earn its place.
- Apple: the HIG pages that apply (<relevant pages>, Liquid Glass), through the
  links in the guide.

An approved decision is a constraint. You may argue against one, but label the
finding **challenges <ID>** (the guide entry or decision number) and give the reason.

## Reply in exactly this format (Markdown)

### Scores
One line per state id: `id: n/10 — one short reason`. Then `overall: n/10`.

### Findings
Up to 12, most important first. Each one line:
`F<n> · <state ids> · <problem> · <evidence: screenshot id and/or file:line> · <fix: native API or existing WN component, concrete> · <impact high|med|low>`

### Keep
Up to 5 lines: what is already right and must not change.

No praise paragraphs, no code, nothing outside <surface>.
