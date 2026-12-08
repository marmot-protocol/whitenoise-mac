---
name: wn-mac-design-review
description: "Review a White Noise Mac screen, flow or UI diff against the patterns guide and its design decisions: native components, Mac interaction, monochrome identity, restraint, states and unchanged behavior. Use for a requested design review, and as the design pass of a code review on UI changes. Reviews only; does not fix, build or run the app unless asked."
---

# White Noise Mac design review

A focused review of UI against [the patterns guide](../../../docs/macos-ui-patterns.md), its design
decisions and [wn-mac-design](../wn-mac-design/SKILL.md) (identity, restraint, polish checklist).
Read `AGENTS.md` and the request first. A review request authorizes inspection. Fixes, GitHub comments, builds, app launches and
screenshot capture each need authorization from the requester.

## Evidence

- For a change, read the complete diff, relevant new files and surrounding views. For a screen review, read the views and interaction paths that make up the requested screen.
- The screen plan and the issue, if there are any.
- Screenshots only when someone supplied them. Say what an image shows and what only code or running
  the app can establish. Without screenshots, review the source and say so; don't launch or capture
  the app to fill the gap.

## Lenses

Choose the guide entries for the requested screen or change.

| Change touches | Review against |
| --- | --- |
| Shared styling | F01–F08: monochrome roles, type, spacing, symbols, copy |
| Shell and navigation | Organization table, N01–N11, K01–K10: panes, toolbar, search, selection, commands |
| Forms, Settings, chat info | G01–G08, C01–C15, S01–S08: sections, control semantics, parent relationships |
| Sheets and editors | P01–P07, E02–E04: ownership, default and cancel, focus, truthful completion |
| Conversation and media | T01–T14, D01–D08: rows, bubbles, composer, files and consent |
| Motion and feedback | M01–M10, E01–E08: native motion, notices, empty states, download feedback |

Apply these checks to the changed lines or to the named screen when reviewing it directly.

1. **Native first.** Is each region a system component or one from `components.md`? For each custom
   control: which system or White Noise component does it imitate, and why wasn't that used?
2. **Mac fit.** Keyboard route, menus and shortcuts, hover, focus and its return, windows and resizing;
   action and enablement parity across menu, toolbar and context menu.
3. **Identity.** Monochrome roles, text styles, glass only on controls.
4. **Restraint and consistency** (`wn-mac-design` §3): filler; one role with two looks; spacing off the
   0–24 scale or the same relationship spaced two ways; literal frames or radii without existing
   metrics or a guide entry.
5. **States and polish:** the `wn-mac-design` checklist items the change affects.
6. **APIs.** Each new Apple API has its availability checked (the guide's availability table). One
   that is newer than macOS 15.6 needs a fallback for the supported versions below its availability;
   one already available on 15.6 needs none. Check doubtful ones in Apple's API reference.
7. **Behavior unchanged:** same actions, consent, account target, drafts, attachments and data.

A documented Mac adaptation in the guide is not an iOS consistency defect. Use F07 for permitted colors, including the red recording, failed-send and urgent-fix states. Old mockups and
existing code are evidence of the current state, not requirements. Native controls keep their
existing accessibility support.

## Findings

For each verified finding: the screen and element, what is non-native, inconsistent or unfinished,
the applicable guide entry and decision number, or the relevant checklist item or API availability row, the evidence (file:line or
the supplied capture), and the smallest fix within scope. Keep defects apart from taste and from what
only the running app can show. One finding per shared cause. Say plainly when nothing actionable
remains, and list only checks you actually ran.

If fixes are requested, make bounded changes and re-review only what changed.
