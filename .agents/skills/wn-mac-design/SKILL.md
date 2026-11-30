---
name: wn-mac-design
description: The main skill for White Noise Mac UI, UX, interaction and copy work. Use it for any screen, flow, sheet, pane, toolbar, menu, Settings page, chat list, transcript, composer or chat info change, and for screen plans. Native Mac components and APIs with the White Noise monochrome identity; builds to the design decisions in docs/macos-ui-patterns.md. Not for backend, MDK or protocol work.
---

# White Noise Mac design

Goal: screens that feel like Apple built them, wearing White Noise's monochrome identity. System
components first; custom UI only where the system has nothing, and then say why. This is a native
Mac app, not a Catalyst port or an enlarged iPhone screen: keep the iOS family resemblance
(terminology, feature organization, monochrome) and adapt to windows, menus, keyboard, pointer and
resizable layouts.

## 0. Setup check

Once per session, before design work:

- If `.agents/skills/swiftui-specialist/` is missing, say that Apple's Xcode skills aren't set up
  and offer to run `just agent-skills` (it only copies Apple's skills out of Xcode; no build).
- If the sosumi MCP tools aren't available, say so, point to the
  [first-time setup](../README.md#first-time-setup), and meanwhile read Apple's pages at
  `https://sosumi.ai/<developer.apple.com path>`.

Then carry on; neither blocks the work.

## 1. Read for the task

1. `AGENTS.md`, in full (architecture, MDK boundary, localization, previews).
2. [The patterns guide](../../../docs/macos-ui-patterns.md): only the sections for the surface you
   touch. It holds the design decisions; each entry is the rule for its topic.
3. [components.md](components.md): the existing component for each role.
4. Apple knowledge, only when a choice needs it:
   - HIG, API reference and WWDC transcripts through the **sosumi** MCP (`searchAppleDocumentation`,
     `fetchAppleDocumentation`); the guide's links open through it.
   - [swiftui-expert-skill](../swiftui-expert-skill/SKILL.md) (AvdLee): design and structure
     patterns: Mac scenes, windows, toolbars, sheets, focus, lists, Liquid Glass, layout.
   - Apple's Xcode skills, if you exported them (`just agent-skills`): `swiftui-specialist` for
     correct SwiftUI, `swiftui-whats-new-27` for new APIs, `app-resizability` for window and size
     adaptation.
   - The installed SDK's `.swiftinterface` files when availability or an overload matters.

## 2. Who wins when sources disagree

1. The current request.
2. `AGENTS.md`'s architecture and MDK rules. A design choice never justifies changing persistence,
   notifications, sync, lifecycle, networking or MDK ownership.
3. The patterns guide. Its design decisions (tagged `Decisions: M-…`) are the team's design rules,
   set by the designer.
4. The HIG and Apple's design guides.
5. AvdLee for design structure; Apple's Xcode skills for code correctness and new APIs.

Deployment floor: macOS 15.6. Newer APIs go behind `if #available` with the native fallback the
guide names.

**Decision status.** Build to approved and provisional decisions alike; the guide's introduction
says what each status means and how new decisions arrive. When a change depends on a provisional
decision, name it in the PR. If your work needs a choice no entry covers, suggest an entry in the PR
description; it isn't a rule until the designer approves it.

## 3. Identity and restraint

- **Monochrome.** State and emphasis are black in Light and white in Dark: switches, checkboxes,
  selected segments, primary buttons, badges, selection. Color only where it carries meaning:
  destructive red, system focus, links, avatars, emoji, media (F01, F07).
- Apple text styles, never fixed point sizes. Apple punctuation: "…", never three periods.
- Glass belongs to the control layer (toolbars, floating controls), never to content (bubbles, rows,
  cards), and never glass on glass except where the guide names an exception (F03, M10).

**Minimal: every element earns its place.** If removing an element loses no information and no
action, remove it. Typical filler: an explanation line that repeats its label, a header on a one-row
group, decorative icons or art, a subtitle that restates the title, extra dividers or cards, a button
that duplicates a toolbar or menu action on the same screen, a confirmation for a change the screen
already shows, placeholder or "coming soon" controls.

**Consistent: one pattern per role.** The same role looks the same on a screen: same component and
variant (see the role table in `components.md`), one control size per group, one text style per role,
one symbol per action across the app. No hand-picked corner radii. Before making a variant, copy the
nearest sibling that plays the same role; if a new one is truly needed, say why in the PR.

**Spacing and sizing.** Let containers space things: `Form`, `List`, `Section`, `LabeledContent`,
native control sizes, `.padding()` with no number, `.scenePadding()`, stacks without `spacing:`. When
a number is unavoidable, use 0, 4, 8, 12, 16, 20 or 24, and the same value for the same relationship
on the screen; repeated numbers belong in existing metrics (`MessagesLayout`, `WNButtonMetrics`), not
scattered literals. No fixed width or height for text or controls, except sizes the guide sets. Align
separators, footers and nested rows to the label text, as Apple does (F05, G06).

These apply to lines your change adds or edits. Existing code stays until its screen is the task.

## 4. Before code: screen plan

For a new screen, sheet, pane or flow (not a small tweak), write this first, in the PR or the chat:

- Surface and entry points; the existing actions and state owner (unchanged).
- Container and Apple component per region, with the guide entry and the HIG/API page you checked.
- Reused components from `components.md`; any custom view and the system gap that justifies it.
- States: empty, loading, error, long content, disabled.
- Interaction: keyboard and focus route, default and cancel, hover, menus and shortcuts, dismissal
  and where focus returns.
- The API list (§5) and open questions, including any provisional decision it depends on.

## 5. API list

For every Apple API new to the change that you are not certain of: the exact overload, its doc page
(via sosumi), availability, and the fallback below macOS 15.6. If you can't confirm an API exists,
say so; never invent one.

## 6. Polish checklist

- [ ] Every region is a system component or one from `components.md`.
- [ ] Nothing is filler; same role, same component, size and style.
- [ ] Spacing from containers or the 0–24 scale; no literal frames or radii without existing metrics
      or a guide entry.
- [ ] Empty, loading, error and disabled states exist and read well.
- [ ] Long names, long text and many items don't break the layout; narrow and wide windows work.
- [ ] Light and Dark both work with semantic colors only.
- [ ] macOS 15.6 fallbacks for every newer API.
- [ ] Keyboard route, default and cancel buttons, menu/toolbar/context-menu parity, hover, focus after
      dismissal.
- [ ] Copy follows the guide's copy rules (F08) and goes through the localization catalog.
- [ ] Every new view has a `#Preview` with sample data. When you choose to run the app, `just demo`
      opens it on realistic demo data (if your checkout has that recipe; otherwise the DEBUG
      fixture `-uiFixture heavy-chat` gives one large chat).
- [ ] Existing actions, consent and behavior unchanged.

## 7. Behavior stays put

A clearer button can call the same action; a redesign can't silently change consent, notifications,
sync, retention, keychain access, retries or MDK ownership. If the UI needs behavior that doesn't
exist, build the UI that doesn't depend on it, describe the missing contract in the PR, and don't ship
a control that pretends to work.

## 8. When done

Report what changed per region (component, guide entry, HIG/API page), the API list, provisional
decisions it relies on, and the checks you actually ran. For a review, use
[wn-mac-design-review](../wn-mac-design-review/SKILL.md); for a full code review on request,
[wn-mac-code-review](../wn-mac-code-review/SKILL.md).
