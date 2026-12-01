# White Noise macOS UI patterns

**Apple's macOS Human Interface Guidelines and public SwiftUI/AppKit components
are the interface standard. White Noise keeps its iOS monochrome identity,
terminology, feature organization, and content hierarchy.** Adapt the container
and interaction where the Mac benefits: resizable windows, persistent panes,
menu commands, keyboard focus, pointer interaction, and native presentations.

This is the design reference for White Noise Mac: one rule per topic. Where the
designer has decided something, that decision is the rule; elsewhere the entry
applies Apple's guidance. Apple does not prescribe our bubble palette, feature
order, or product behavior. Use public controls rather than reverse-engineering
private implementations in Messages, Mail, Notes, or Settings. Existing
screenshots, wrappers, and issue mockups can depart from this target.

**Design decisions.** Entries end with the decisions they carry, for example
`Decisions: M-19 (approved), M-41 (provisional).`

- **Approved** decisions are settled.
- **Provisional** decisions (from a design council or a proposal) are built to the
  same way, but may change when the designer polishes that surface. Name the
  decision in the PR description when a change depends on one.
- **Redesign work only.** Provisional decisions, and any entry that describes a
  surface the Mac redesign hasn't landed on `develop` yet, are the redesign's
  target. Apply them when redesigning that surface. A bug fix or feature on
  `develop` keeps the surfaces it doesn't redesign as they are: don't restyle
  untouched screens ahead of the redesign PRs.
- Only the designer approves or changes a decision. New decisions arrive through
  a PR the designer reviews: a design council adds its choices as provisional
  entries; anyone else suggests an entry in the PR description. New numbers
  continue after the highest one in use. Numbers that later decisions replaced
  are listed under [Replaced decisions](#replaced-decisions).

Reference baseline: Mac `e2a6a00`, iOS `b4bd66bc`; Apple documentation consulted
2026-11-24. The Mac deployment floor is **15.6**. Check the current project and the
exact API overload before implementation; a current SDK example may require a
newer OS. A design reference never grants build, app-operation, or publication
permission. Follow [AGENTS.md](../AGENTS.md); the working method is the
[wn-mac-design](../.agents/skills/wn-mac-design/SKILL.md) skill.

For high-level composition, see the
[Figma layouts and common patterns](https://www.figma.com/design/6UkyXHp2ZioiNI7TBd5nhw):
main window, chat inspector, search, Settings, edit sheet, and common patterns.
These are early proposals for containment and grouping, not final visual
approval, exact metrics, or new feature requirements; where they differ from an
entry here, the entry wins.

## Find a pattern

- [iOS organization and Mac adaptations](#ios-organization-and-mac-adaptations)
- [Foundations and monochrome roles](#foundations-and-monochrome-roles) — F01–F08
- [Windows, navigation, and toolbars](#windows-navigation-and-toolbars) — N01–N11
- [Sections, groups, and content layout](#sections-groups-and-content-layout) — G01–G08
- [Buttons, choices, and text input](#buttons-choices-and-text-input) — C01–C14
- [Menus, keyboard, pointer, and focus](#menus-keyboard-pointer-and-focus) — K01–K10
- [Sheets, popovers, alerts, and panels](#sheets-popovers-alerts-and-panels) — P01–P07
- [Chat list, transcript, and composer](#chat-list-transcript-and-composer) — T01–T14
- [Settings, identity, and chat information](#settings-identity-and-chat-information) — S01–S08
- [Files, media, and system experiences](#files-media-and-system-experiences) — D01–D08
- [Feedback, progress, and recovery](#feedback-progress-and-recovery) — E01–E07
- [Transitions and animation](#transitions-and-animation) — M01–M10
- [API availability and native fallbacks](#api-availability-and-native-fallbacks)
- [Replaced decisions](#replaced-decisions)
- [Source map and implementation decisions](#source-map-and-implementation-decisions)

Read the organization and foundations first, then the relevant pattern entries.
Each ID is a stable review reference. Follow the linked HIG for the design and
the API link for actual behavior; a type name alone does not specify the UX.

## iOS organization and Mac adaptations

The pinned [iOS design guide][ios-design], [Settings][ios-settings],
[Group Details][ios-group], and [User Profile][ios-profile] establish the family
structure. They are source references, not a claim about the latest shipped app.
An iOS-only feature does not become a Mac requirement merely by appearing here.
Preserve supported Mac capabilities and their existing account/app scope.

| Area | Keep aligned with iOS | Explicit Mac adaptation |
| --- | --- | --- |
| Main experience | Chats → selected conversation → information about that conversation. Keep chat names, previews, unread meaning, drafts, and available filters recognizable. | Native sidebar beside transcript; trailing inspector for chat info (N01, N06). No phone tab bar, full-screen push for each chat, or swipe-only route. |
| Identity | Profile identity, public identifiers, sharing, profile switching, and Add Profile remain related. Keep the active identity obvious before an account-scoped action. | Profile switcher at the foot of the sidebar (N11); account actions remain reachable in Settings. Do not create another runtime for a Settings window. |
| Settings categories | Profile, Profile Keys, Notifications, Appearance, Privacy & Security, Data Usage, Manage Storage, Relays, AI Agents, then support/Donate/Developer Tools; preserve categories only where the Mac has the feature. | Separate `Settings` scene. For the current large category inventory, use a native category sidebar and grouped forms (S01), preserving this relative order. The explicit order is Profile, Profile Keys, Devices, Notifications, Appearance, Privacy & Security, Data Usage, Relays, AI Agents, Preferences, Support, Donate, Developer Tools, subject to existing capability gates. No settings takeover of the chat transcript. |
| Mac-only settings | Retain existing Devices, startup/window Preferences, and capability-gated tools. | Devices follows Profile Keys. Put Mac startup/window options in Preferences after the shared feature categories; keep nested technical tools under Developer Tools. Never invent iOS equivalents. |
| Nested settings | Blocked Users belongs to Privacy & Security; technical key packages and quarantine tools belong to Developer Tools. | Retain those parent relationships in selection/breadcrumbs. Manage Storage stays nested under Data Usage. Rename the existing Storage category to Data Usage and Developer mode category to Developer Tools as localized copy changes using separate keys; retain Storage section headings, the Developer mode preference and all stored values unchanged. Do not change its persistence scope to match a category name. |
| Destructive account actions | Keep Delete Profile, Sign Out, and Erase App Data distinct by object, scope, and confirmation. | Separate terminal action section associated with the active profile. An all-device-data action stays with privacy/device-data controls where already supported, never masquerades as Sign Out. |
| Group information | Identity → meaningful status → quick actions → shared content → chat settings → members → advanced information → destructive actions. Keep available moderation/developer capabilities gated. | Trailing inspector with `Form`/`Section`; frequent actions also in toolbar/Conversation menu. Editors open a sheet from the inspector. Status requiring a decision stays near identity, not buried below members. |
| Direct chat information | Person identity, About/contact actions, Shared in Chat, Chat Actions. Distinguish the person from the conversation. | Inspector for conversation information; a member/person detail destination preserves a return route to the originating group. No grid of enlarged phone action tiles. |
| Profile editing | Identity and privacy explanation → named editable fields → validation → Save/Cancel. Preserve the draft and existing visibility/consent statements. | Native fields and aligned form rows in a bounded sheet or Settings pane. No phone keyboard-dismiss backdrop gesture or compulsory full-width pill buttons. |
| Shared content | Preserve current Media/Files, chronology, and the selected chat. Links needs the separately scoped data contract in D04. | Inspector section leads to a larger library when needed; native segmented category choice and grid/list. Keep the transcript reachable and restore selection when returning. |
| Conversation content | Same sender, reply, reaction, delivery, retention, and failure meanings; same monochrome relationship between sent and received. | Desktop typography/density, selectable text, contextual commands, native scrolling and Find. Do not copy iPhone dimensions or touch overlay gestures. |
| Onboarding | Same supported sequence, decisions, terminology, consent, and recovery. | The first profile's welcome uses the full window. Adding a profile while signed in uses a content-sized sheet with native Back/Cancel where supported (S08). No simulated phone frame, pagination dots, or forced full-screen wizard. |

**Structure rule:** retain the iOS category/content relationship unless a specific
Mac container or interaction makes a different structure useful. The exceptions
above are intentional. For a new exception, name the iOS relationship, the Mac
replacement, and the benefit in the change description; do not introduce an
unrelated information architecture under the label “native.” This concerns UI
organization, not mirroring iOS source directories or changing Mac architecture.

## Foundations and monochrome roles

Apple references: [Designing for macOS][h-mac], [Layout][h-layout],
[Color][h-color], [Dark Mode][h-dark], [Typography][h-type],
[Materials][h-materials], [SF Symbols][h-symbols], [Accessibility][h-accessibility].

| ID / decision | White Noise rule and API |
| --- | --- |
| **F01 — One brand palette** | Monochrome in both light and dark, as on iOS. Everything that shows state or emphasis is monochrome: switches, checkboxes, radio buttons, selected segments, primary buttons and badges. Light appearance black, dark appearance white. The one exception is the selected chat row, a quiet gray fill rather than ink (T01); red only where F07 allows it. On macOS the app's `AccentColor` applies only when the user picks Multicolor, so set the monochrome tint on each control explicitly, and replace the hard-coded blue `AccentColor` with iOS's black/white one. No teal accent, colored outgoing bubbles, color presets, theme selector, theme model, or unused theme persistence. Keep the existing System/Light/Dark preference and saved selection; default System. Call it Appearance. iOS [button][ios-button] and [bubble palette][ios-bubbles] establish the relationship, not the Mac metrics. *Decisions: M-22 (approved).* |
| **F02 — Semantic surface pairs** | Use the role table below through existing `WNColor`/`WNNSColor` owners. Keep each custom surface and foreground together. Use [NSColor UI element colors][a-colors]; do not scatter literal grays, opacity recipes, or per-screen appearance branches. Selected list rows (chat list, search results, Settings sidebar) use one quiet gray fill, `unemphasizedSelectedContentBackgroundColor`, whatever has focus, never ink (T01). |
| **F03 — Native materials** | Let the window, sidebar, toolbar, menus, sheets, and inspector draw their own material. Content forms, transcript, cards, and fields inside cards stay content surfaces. No material on every rectangle, nested glass, custom blur behind native chrome, or extra glass circle behind a toolbar glyph. Accepted exceptions: the profile switcher's glass bar over the glass sidebar (N11), and the batch bar that takes its place while selecting (K10). See [Material][a-material] and the availability table for Liquid Glass. |
| **F04 — Type hierarchy** | Use [Font][a-font] semantic styles or `NSFont.preferredFont(forTextStyle:)`: `.body` for messages/ordinary reading, `.headline` for chat/section emphasis, `.subheadline`/`.caption` for supporting metadata, `.title3` for a standalone content heading. Native labels/controls keep their own font; never fixed point sizes. Do not copy the legacy fixed `WNTextStyle` ladder or apply one font to a whole Form. Use `.monospacedDigit()` only for changing time/count alignment, except chat-row times, which use the regular font (T01); keys, identifiers, paths and hashes may use monospaced text. |
| **F05 — Density and spacing** | Native controls own height, internal padding, baseline, focus ring, and shape. Use `.controlSize(.regular)` by default; `.small` for compact inspector accessories, never `.mini` anywhere on primary reading/action paths. Sheet footers and Settings text buttons use the capsule sizes in C01. Native containers own spacing first: let `Form`, `List`, `Grid`, `.scenePadding()` and native toolbars space things. When a number is unavoidable, use 0, 4, 8, 12, 16, 20 or 24, and the same value for the same relationship on a screen. Reuse existing composition metrics for bubbles/avatars; no universal iOS 44/50-point height, 20-point card inset, or fixed screen-width layout. *Decisions: M-79 (approved).* |
| **F06 — Symbols and identity** | Use [Label][a-label] and SF Symbols for actions: `plus.bubble` for New Chat everywhere (the iOS New Message symbol), `magnifyingglass` for search, `line.3.horizontal.decrease` for the chat filter, `info.circle` for information, `ellipsis` for more, `paperclip` for attachments. Sidebar, Settings, toolbar and menu symbols are unframed template symbols in the primary color: no accent tint, no colored tiles, no two-tone or hierarchical rendering. Verify the exact symbol's deployment availability. Keep labels in menus and `.help` for icon-only controls. Do not draw circular borders into every symbol. Photos/initials/brand artwork retain their existing owners and identity assignments. |
| **F07 — Meaning and state** | Keep system focus/selection/find/link colors, semantic destructive/error colors, avatar colors, media, and emoji. Monochrome is the app identity, not a pixel-level ban on color. Red marks destructive actions and the few states that need a fix now: a possibly compromised key (E07) or a required setup fix (S08). Keep native names, values, roles, focus, disabled/pressed drawing, Reduce Motion and transparency behavior. Do not remove semantics while restyling. This is an implementation rule, not authorization for dedicated accessibility QA. |
| **F08 — Copy and localization** | Match iOS feature names and consequence language; adapt physical actions to Mac (“click”, keyboard shortcuts, “this Mac”, never “this device”) where needed. Use concise action verbs and visible field labels. Apple punctuation: the ellipsis character “…”, never three periods, including in-progress labels (“Saving…”); an ellipsis on a command when a sheet or alert follows (K03). Title case for window and sheet titles, section and empty-state titles, notice titles and alert titles; Settings empty-list text reads “No …” in sentence case without a period. Byte sizes use numerals (“0 KB”); file kind and size in words (“PDF document · 14 KB”). Localize through the existing catalog and helpers. Never copy iPhone-specific permissions text or promise an unsupported action. [Writing][h-writing] and [Labels][h-labels]. |

| Surface / state | Native Mac mapping |
| --- | --- |
| Window / reading surface | `NSColor.windowBackgroundColor` / `controlBackgroundColor`; native containers may supply these themselves. |
| Sidebar / toolbar / inspector | System container material and chrome, including active/inactive window changes. |
| Primary brand control | Black in light appearance, white in dark, opposite foreground; tint only the intended control. Keep native disabled/pressed rendering. |
| Sent bubble | Neutral dark fill/light text in light appearance; neutral light fill/dark text in dark. Pair all text, symbols, links, metadata, quotes, and selection with that surface. |
| Received bubble | `NSColor.secondarySystemFill` with `labelColor` over the transcript surface. This is our semantic Mac translation of iOS gray, not an Apple-prescribed message color. |
| Secondary action in content | Neutral native `.bordered`/standard AppKit button with normal text; destructive role/text when applicable. Never black-tinted outline or glass inside a card. |
| Main / supporting / placeholder text | `labelColor`, `secondaryLabelColor`, `tertiaryLabelColor`, `placeholderTextColor`; outgoing-bubble metadata instead derives from the paired bubble foreground. |
| Dividers | Native separators or `separatorColor`; no decorative outline around every group. |
| Selected row | One quiet gray fill (`unemphasizedSelectedContentBackgroundColor`) in focused and unfocused lists, also on the row whose context menu is open; never ink (T01). |
| Selection / focus / find | Native text selection including inactive state; `keyboardFocusIndicatorColor` and `findHighlightColor` where bridging AppKit. Do not replace these with branding. |
| Links / status | Native link semantics and `linkColor` where legible; system error/destructive meaning plus text/symbol. An inverted bubble needs its own readable link treatment. |
| Switch on-state | Neutral tint only when it preserves thumb and state contrast; use a neutral gray instead of white when white would erase the native white thumb in dark appearance. |

Keep appearance changes to colors/materials. They must not change layout,
spacing, font sizes, or control placement. Preserve necessary neutral overlays on
media. Do not change avatar hashing to copy iOS; [identity color][ios-identity]
is distinct from app theming. The [iOS gray button][ios-gray] is the semantic
reference for secondary actions, not an instruction to import UIKit.

## Windows, navigation, and toolbars

| ID / pattern | Use in White Noise; interaction contract | Apple guidance / public API |
| --- | --- | --- |
| **N01 — Main window** | Retain the existing single main `Window`: a two-column `NavigationSplitView` with the chat list as the sidebar, the transcript as the detail, and chat info as `.inspector` (N06). No conversation-only window and no separate Info window. The minimum window size fits the chat list, the transcript and chat info. Use native title bar, traffic lights, resizing, full screen and window menus. Keep New Chat distinct from New Window; no `WindowGroup` conversion as part of styling. Do not draw fake traffic lights, force a screen size, or alter close/quit/session lifetime. *Decisions: M-19 (approved).* | [Windows][h-windows], [Full screen][h-fullscreen] · [Window][a-window], [NSWindow][a-nswindow] |
| **N02 — Sidebar and detail** | `NavigationSplitView` owns the sidebar/content divider. Conversation selection drives detail through stable IDs. For now the chat list has one fixed width of 300 pt and cannot be resized, collapsed or hidden: no sidebar toggle button, no View › Hide Sidebar, no avatar-only rail. This is a deliberate exception to Apple's hideable-sidebar guidance, to revisit later. Pin the width in AppKit too (`SplitColumnThicknessPin`): on macOS 26 `navigationSplitViewColumnWidth` alone never reaches the split item. On macOS 26 and later the system draws the sidebar as inset floating glass. The sidebar's foot (the profile switcher, or the batch bar while selecting) floats over the list: rows fade under it with the soft bottom scroll edge, no hairline above it, and an open switcher panel rises over the rows instead of cutting them. Empty states centre on the whole column, like the detail pane's. Preserve draft and scroll ownership; do not resize the app window to force all columns visible. *Decisions: M-41 (provisional).* | [Split views][h-split], [Sidebars][h-sidebars] · [NavigationSplitView][a-split] |
| **N03 — Chat list** | Native `List(selection:)` with sidebar styling; row artwork may be custom (T01). Top to bottom: the toolbar pill (N08), sidebar notices (E07), the active-filter row, the list; the profile switcher floats at the foot (N11). Use stable row identity. The app never selects a chat by itself, because opening a chat marks it read: on launch no chat is selected unless the user turned on Preferences › **Restore last selected chat** (off by default). With no chat open the detail shows one quiet `ContentUnavailableView`, title only: **No Chat Selected**; it also appears after leaving or deleting the open chat. Switching filters keeps the open chat; when a filter has no chats, the column names that cause in title case (“No Unread Chats”, “No Archived Chats”, “No Pending Invites”). The filter menu is a pull-down that opens below its control, never over the pill: text items, a checkmark on the active filter, a separator after Invites. An active filter shows one quiet row above the list: glyph in the avatar column, name on the title column, a regular Clear button, no divider. Preserve the existing batch-selection model and actions; the open conversation and bulk-selected set are distinct (K10). Native selection remains separate from unread emphasis. Arrow keys navigate the focused list. Preserve whole-query Select All, hidden search selection and paging semantics; do not replace them with selection of only loaded rows. Bind open-chat selection separately and route modifier-click/range/batch actions through the existing model. If native List cannot preserve that contract, retain working click routing and document the AppKit integration gap. *Decisions: M-25 (approved), M-44 (provisional).* | [Lists and tables][h-lists] · [List][a-list], [NSTableView][a-table], [ContentUnavailableView][a-unavailable] |
| **N04 — Window and conversation title** | Selected conversation name is the title, at the leading edge of the transcript's toolbar area: bold name, one secondary subtitle line for existing retention/status, no glass behind it (`sharedBackgroundVisibility(.hidden)`). The header avatar is 40 pt, the iOS header size, with 8 pt room on every side. On macOS 26 the transcript scrolls under the toolbar's glass with the native soft top edge; the band under the toolbar does not count as visible for read marking or paging, and every landing puts its message below it (T04). Under the Find or thread bar the transcript starts below them. macOS 15.6 keeps its current layout. Long titles truncate before commands disappear; full identity remains in info. Keep title selection separate from the Info action and do not render a second custom header beneath a native toolbar. *Decisions: M-38 (approved).* | [Toolbars][h-toolbars] · [navigationTitle][a-navigationtitle], [navigationSubtitle][a-navigationsubtitle] |
| **N05 — Toolbar grouping** | Items follow the columns. Over the chat list: one glass pill with Filter, New Chat and Search (N08). Over the transcript: the title at the leading edge (N04), then one trailing group: Find, Info, More. Three groups at most; unframed template symbols (F06); the system overflow handles narrow windows. The transcript runs under the toolbar with the soft scroll edge and no hairline. Use `ToolbarItem`, `ToolbarItemGroup`, and `ControlGroup`; related toolbar glyphs share one `ControlGroup`. Selection modes keep text actions apart from symbol groups, with one prominent completion action, trailing. No centered chip, no six- or seven-group toolbar, no permanent toolbar search field, no tab bar. *Decisions: M-11 (approved), M-20 (approved).* | [Toolbars][h-toolbars] · [ToolbarItem][a-toolbaritem], [ToolbarItemGroup][a-toolbargroup], [ControlGroup][a-controlgroup] |
| **N06 — Inspector** | Chat info is the standard native `.inspector(isPresented:)` on the conversation container, beside the transcript and never covering it, drawn the way the system draws it: edge-to-edge glass on macOS 26 and later, the normal side column on macOS 15.6. Never build a custom floating panel or inset card, and don't move chat info into a trailing sidebar to get one: Apple draws sidebars as inset glass and inspectors edge to edge. For now chat info has a fixed width of 300 pt (N02). Its data follows the selected conversation. Contents are a grouped `Form` in this order: identity and quick actions (Mute, Search, Edit), routine settings with current values (short fixed choices as a trailing pop-up), navigation rows, destructive section last and alone (S05). Inspector-local actions sit in its own top area; the toolbar toggle, Conversation menu and View menu share one visibility state. No header block above the transcript. The toolbar's glass belongs to the conversation, so the inspector fades its own top band: rows dissolve under the toolbar pill instead of meeting it in a hard line; resting content is never faded. Content scrolls within the inspector. Opening/hiding it does not clear the composer or navigate away. *Decisions: M-18 (approved), M-27 (approved), M-51 (provisional).* | [Panels][h-panels] · [inspector][a-inspector], [inspectorColumnWidth][a-inspectorwidth], [InspectorCommands][a-inspectorcommands] |
| **N07 — Nested destinations** | A member profile, relay detail, or complete media library has a named destination and return route to its parent. Use `NavigationStack` inside the owning pane for genuine hierarchy, with one exception: a member's profile is pushed inside the 300-pt inspector without a nested `NavigationStack`, which would hand the push to the split view. Chat info stays mounted and fades out underneath; Back returns to the same scroll position; Escape goes back while focus is in the profile (never a window-wide shortcut: the composer keeps Escape). A profile opened without chat info is the root and closes. Settings drill-ins go through the Settings window's history (S01). Selecting another chat is sibling selection, not a push. Avoid pushing a succession of modal sheets. *Decisions: M-50 (provisional).* | [Navigation and search][h-navigation] · [NavigationStack][a-stack], [NavigationLink][a-navigationlink] |
| **N08 — Global search** | One glass pill over the chat list holds Filter, New Chat and Search (`magnifyingglass`). Search morphs the pill in place into the one search field at the pill's height (Liquid Glass morph on macOS 26, material on 15.6); Escape, clearing it, or leaving it empty folds it back. No separate sidebar search field. The field ends on the rows' trailing inset; Paste and Clear glyphs at callout size. Capsule search fields show focus as a soft outer halo (about 2.5 pt, primary at about 18%), never a black ring. A field that opens on purpose takes focus when it appears, and the composer doesn't take the caret back while it is up. Results replace the list in place under **Chats** and **Messages**; the open chat stays; clearing restores the list and filter. Preserve the five filters: Chats, Unread, Invites, Archived, Left chats; distinguish chat filtering from message results and local Find; no Groups/DMs/Media scopes. A message result shows its chat's avatar in the avatar column, the chat name and date, and a one- or two-line excerpt cut at a word boundary, and opens the message in context; no mini bubble. The match is bold primary text with no yellow highlight (the transcript's Find keeps the find highlight); on a title the rest stays regular primary, in a snippet regular secondary. Section headers and results sit on the rows' columns. Your own messages say “You:” (decided by account, not name); a direct chat's results don't repeat the person's name. The keyboard target gets the quiet fill and loses it when focus leaves; truncated titles show the full name on hover. No results: `ContentUnavailableView.search(text:)` in the sidebar. No recent searches, suggestion galleries or scopes. *Decisions: M-10 (approved), M-16 (approved), M-26 (approved), M-34 (approved), M-42 (provisional), M-43 (provisional).* | [Searching][h-searching], [Search fields][h-searchfields] · [searchable][a-searchable], [glassEffect][a-glasseffect] |
| **N09 — In-conversation Find** | Command-F reveals the conversation's Find from anywhere in the window, disabled in an empty chat. Find is a bounded trailing group in the toolbar area (the field with an inline count, joined previous/next arrows disabled when nothing matches, and Done), toggled from the toolbar like Info; no dimming of the transcript. Matches are numbered in transcript order. Selection mode and Find are mutually exclusive. Keep existing async search/history semantics and message-ID navigation. Use `NSTextFinder` only if a real text/range client can describe the transcript; an `NSTableView` is not automatically a text document. Otherwise keep the search model and native search controls. *Decisions: M-70 (provisional).* | [Searching][h-searching] · [NSTextFinder][a-textfinder], [NSSearchField][a-searchfield] |
| **N10 — New Chat and New Group** | New Chat stays in the sidebar pane, as on iOS: the “Name or npub” search with Paste, a **New Group** row, and the people list. No Scan QR Code on the Mac, no To: field. New Group runs inside the same pane: a member picker (selected people, people list, search, Continue), then Set Up Group (photo, name, description, disappearing messages, people, Create). Back and the title sit where the pill was; the picker field is focused on appear. ↓/↑ move a keyboard target (a thin secondary outline while the field has focus); Return starts the chat or toggles the member. Picked people get the batch selection's fill and avatar check (K10). Chips are capsules sized to their content, truncating long names, scrolling only past two lines. The list fades above the footer; footer buttons are capsules (C01). Back keeps the selection; Cancel restores the prior chat and draft. *Decisions: M-32 (approved), M-48 (provisional).* | [Sidebars][h-sidebars], [Search fields][h-searchfields] · [List][a-list], [TextField][a-textfield] |
| **N11 — Profile switcher** | At the foot of the sidebar: the active profile's avatar in the chat rows' avatar column, the name, one `chevron.up`; no unread count on the bar. Clicking morphs the bar upward into a glass panel (macOS 26; a material panel on 15.6): one row per profile with avatar, name, and in the trailing slot a checkmark for the active profile or a `WNBadge` count for the others; then **Add Profile…** and Settings with leading symbols. Two-letter initials as in rows. Arrow keys, Return, Escape and click-outside work as in a menu; Escape returns focus to the bar. No highlight when opened by mouse; the keyboard highlight has concentric corners. The panel is capped at the sidebar's height and scrolls, on lightly tinted glass so rows don't read through. The glass bar over the glass sidebar is an accepted exception to F03. Opening the panel never switches profile; use the existing switch lifecycle. *Decisions: M-35 (approved), M-49 (provisional).* | [Menus][h-menus], [Materials][h-materials] · [Menu][a-menu], [glassEffect][a-glasseffect], [GlassEffectContainer][a-glasscontainer] |

## Sections, groups, and content layout

| ID / pattern | Exact selection rule and White Noise use | Apple guidance / public API |
| --- | --- | --- |
| **G01 — Grouped form section** | Settings and inspector preferences use `Form { Section { … } header/footer }` with `.formStyle(.grouped)`. One section answers one question: appearance, notifications, retention, membership, or identity. Rows are a label without a colon, an optional one-line subtitle, and the control trailing. Explanations sit under their control, aligned to the label text; keep help/consequence copy with that section. Dependent rows stay visible, disabled, and keep their values (S02). Do not draw a rounded background around every form row. | [Settings][h-settings], [Layout][h-layout] · [Form][a-form], [Section][a-section], [grouped form][a-groupedform] |
| **G02 — Labeled value** | Use `LabeledContent` for a noneditable value such as retention summary, app version, or public identifier. Editable values use real input controls. A copy command is an adjacent Button; selecting text must not trigger navigation. Keep labels aligned with their value column. | [Labels][h-labels] · [LabeledContent][a-labeledcontent], [Grid][a-grid] |
| **G03 — Group box** | Use `GroupBox` for a self-contained group outside a Form, such as a compact preview with related controls. Prefer a Section inside a Form. Never nest boxes to manufacture card hierarchy or place a whole Settings pane in one box. | [Boxes][h-boxes] · [GroupBox][a-groupbox], [NSBox][a-nsbox] |
| **G04 — Disclosure** | Use `DisclosureGroup` for optional advanced information in the same context, such as technical identifiers. It expands content; a navigation row changes destination. Don't use the same chevron for both meanings or hide errors/required choices in collapsed content. | [Disclosure controls][h-disclosure] · [DisclosureGroup][a-disclosure] |
| **G05 — Related controls** | `ControlGroup` represents related commands such as media actions. `Picker(.segmented)` represents one mutually exclusive value. `ToolbarItemGroup` is toolbar placement. `Group` only composes SwiftUI views; it creates no visual section. Choose by semantics, not by desired capsule shape. | [Toolbars][h-toolbars], [Segmented controls][h-segments] · [ControlGroup][a-controlgroup], [Picker][a-picker], [Group][a-group] |
| **G06 — Separators and row alignment** | Let native list/form containers draw boundaries. No separators between chat rows (T01). Use `Divider` between distinct custom content regions, not between every text label. Align row titles, supporting copy, fields, separators, footers and validation on the label text, not the container edge or unrelated avatar edges. Avoid separator plus border plus shadow for the same boundary. | [Layout][h-layout] · [Divider][a-divider], [Grid][a-grid] |
| **G07 — Collection versus table** | Media thumbnails use `LazyVGrid`/native collection behavior; files/links use lists. Use SwiftUI `Table` for genuinely comparable columns, not a chat list or form. Virtualized transcript stays `NSTableView`. Do not render all messages in a nonvirtualized stack for styling convenience. | [Collections][h-collections], [Lists and tables][h-lists] · [LazyVGrid][a-lazygrid], [Table][a-swifttable], [NSTableView][a-table] |
| **G08 — Scrolling and resize** | One vertical scroll owner per pane; multiline composer may scroll within its existing bounded height. Let native scroll indicators and elasticity work. No nested vertical ScrollViews around a Form/List and no geometry polling to fake a sidebar. Resizing changes available line width without resetting selection or scroll position. | [Scroll views][h-scroll] · [ScrollView][a-scrollview], [NSScrollView][a-nsscrollview] |

## Buttons, choices, and text input

| ID / control | White Noise selection and behavior | Apple guidance / public API |
| --- | --- | --- |
| **C01 — Primary action** | One dominant action for the task: Send, Save, Continue, or Create. Use native `.borderedProminent` in monochrome (F01) with the default-action shortcut (C05); Cancel is `.bordered` at the same size. Sheet footers use large native capsules of matching height; text buttons in Settings rows use regular capsules. Neutral and primary emphasis share one size; the native style supplies padding, with the native older-system fallback. A standalone elevated action may use `.glassProminent` on 26+ with the native fallback; do not put glass in grouped content. Keep label/size stable during progress and preserve native disabled states. *Decisions: M-4 (approved), M-23 (approved).* | [Buttons][h-buttons] · [Button][a-button], [borderedProminent][a-prominent], [glassProminent][a-glassprominent] |
| **C02 — Secondary action** | Cancel, Edit, Copy, Choose File and similar secondary content actions use native neutral `.bordered` or automatic AppKit treatment, at the same size as the primary beside them (C01). No black-outline substitute for iOS gray buttons. Do not add manual shadow, pressed-scale effect, or focus drawing. | [Buttons][h-buttons] · [bordered][a-bordered], [NSButton][a-nsbutton] |
| **C03 — Toolbar/icon action** | A native toolbar Button with `Label` and contextual symbol; `.help` supplies a short explanation. Native toolbar owns background, hover, hit target and grouping. For standalone icon actions use a real Button, not `Image.onTapGesture`. | [Toolbars][h-toolbars], [Buttons][h-buttons] · [Label][a-label], [help][a-help] |
| **C04 — Destructive action** | Use `Button(role: .destructive)` and a specific label. Preserve confirmation and scope: Delete for Me, Delete for Everyone, Leave, End Group, Sign Out and Delete Profile are different operations. Before deleting a message selection for everyone, confirm the number of eligible messages and who will lose them, and name the action **Delete for Everyone**; keep discarding failed sends and local deletion distinct. Do not make irreversible loss the Return default or bury it among benign quick actions. *Decisions: M-1 (approved).* | [Alerts][h-alerts], [Buttons][h-buttons] · [ButtonRole][a-buttonrole] |
| **C05 — Default and cancel** | `.keyboardShortcut(.defaultAction)` only on the valid, safe completion action in the active dialog; `.cancelAction` on Cancel. Native placement follows locale. Disabled Save cannot still execute through a keyboard handler. In the composer preserve Return/newline/IME rules rather than applying dialog defaults. | [Keyboards][h-keyboards], [Alerts][h-alerts] · [keyboardShortcut][a-keyboardshortcut] |
| **C06 — Toggle** | Binary preference: native `Toggle`. Switches for immediate independent on/off rows; checkboxes for option lists, grouped options or subordinate choices, and for an option inside a sheet. No `.mini` switches anywhere. Name the choice for the pane instead of forcing one style on every Toggle. Give a positive label and nearby explanation for scope; disabling a dependent row must not erase its saved value. No custom sliding thumb. | [Toggles][h-toggles] · [Toggle][a-toggle], [ToggleStyle][a-togglestyle] |
| **C07 — Pop-up choice** | Mutually exclusive setting with more than about four options: `Picker` with `.menu` (e.g. language). Current value stays visible; selection updates only through the existing setting action. A `Menu` containing arbitrary commands is not a replacement for a value picker. | [Pop-up buttons][h-popup] · [Picker][a-picker], [MenuPickerStyle][a-menupicker] |
| **C08 — Segmented choice** | Two or three short mutually exclusive modes, such as current Media/Files or an existing list filter (Links only after D04’s contract exists). Use `.pickerStyle(.segmented)` and retain selection. Do not use segments as independent action buttons, a multi-select filter, or tiny truncated labels. Appearance System/Light/Dark can use this when labels fit; no preview-tile Appearance chooser. | [Segmented controls][h-segments] · [SegmentedPickerStyle][a-segmentedpicker] |
| **C09 — Radio choice** | Two to five mutually exclusive options that need visible explanatory text, such as an existing notification policy. Use `.radioGroup` on Mac. Do not imitate iOS circle/check rows with tap gestures. Use a menu instead when a long option list would dominate the pane. | [Toggles][h-toggles] · [RadioGroupPickerStyle][a-radiopicker] |
| **C10 — Text field** | `TextField` for one line, `SecureField` for secrets. Use native field styling, persistent labels, appropriate input validation, standard selection/edit menus and undo. Use a filled semantic field in a custom content card; never glass there. Capsule search fields show focus as a soft halo, never a black ring (N08). Placeholder is an example, not the only label. Preserve the beginning of a pasted URL except during deliberate cursor navigation. | [Text fields][h-textfields], [Entering data][h-entry] · [TextField][a-textfield], [SecureField][a-securefield] |
| **C11 — Multiline editor** | `TextEditor` for ordinary long form content; retain the `NSTextView` composer bridge for rich desktop editing needs (T08). Preserve marked text, spelling, substitutions, selection, paste and undo. No root tap gesture that clears Mac focus as though dismissing an iPhone keyboard. | [Text views][h-textviews] · [TextEditor][a-texteditor], [NSTextView][a-textview] |
| **C12 — Numeric/date controls** | `Stepper` for bounded discrete values; `DatePicker` for a real date/time choice. Use only where the existing feature exposes that value. An editable number, its unit and its stepper stay together (Data Usage), keeping bounds, increments and Save. No new sliders. Retention presets use Picker; do not add unsupported arbitrary expiry dates. In Edit Group Info keep the Description label, with the localized placeholder **Add a description**. *Decisions: M-12 (approved).* | [Steppers][h-steppers], [Sliders][h-sliders], [Pickers][h-datepickers] · [Stepper][a-stepper], [Slider][a-slider], [DatePicker][a-datepicker] |
| **C13 — Search field** | A search field searches; an editable public identifier/URL remains a labeled TextField unless backed by search. Use native clear and cancel semantics; Escape first cancels the active search context, not the account flow behind it. Keep no-results distinct from loading/error. | [Search fields][h-searchfields] · [searchable][a-searchable], [NSSearchField][a-searchfield] |
| **C14 — Read-only text and links** | Selectable Text or the existing AppKit text renderer for copyable content; `Link` for a validated URL and the existing safe opener. Don't make a read-only key look editable or attach Open URL to an entire row that also contains Copy. Preserve verification and external-navigation consent. | [Labels][h-labels] · [Text][a-text], [Link][a-link], [textSelection][a-textselection] |

## Menus, keyboard, pointer, and focus

| ID / pattern | White Noise rule | Apple guidance / public API |
| --- | --- | --- |
| **K01 — Menu bar** | Retain native App, File, Edit, View, Window, Help structure. App owns Settings; File owns New Chat; Edit owns text editing/Find; View owns inspector visibility. A Conversation menu may expose selected-chat commands. Menu, toolbar and context menu must share action, account target, and enablement. Do not replace the entire menu bar to add one command. | [Menu bar][h-menubar] · [Commands][a-commands], [CommandGroup][a-commandgroup], [CommandMenu][a-commandmenu] |
| **K02 — Context menu** | Right-click/Control-click on a chat/message targets that item, not an unrelated previously selected one. Use `.contextMenu`/`NSMenu`; group related commands by frequency, with irreversible actions alone in the last group with the destructive role (K03), and preserve capability checks. Essential actions also have a visible/menu route. No phone long-press sheet. | [Context menus][h-context] · [contextMenu][a-contextmenu], [NSMenu][a-nsmenu] |
| **K03 — Menu content** | Action labels describe outcomes. Symbols only on the most-used actions, for now: message menu Reply, Copy Text, Forward, Edit, Delete; chat menu Pin, Mute, Mark as Read/Unread, Archive; everything else is text only, and destructive roles stay. Order groups by frequency; irreversible actions alone in the last group with the destructive role. Submenus only for three or more items sharing a verb (for example Mute durations), labeled without an ellipsis; an ellipsis only when a sheet or alert follows. Filter and view options are checkmark items; stateful Mute/Unmute labels. No share popover on chat content unless it uses an explicit `SharePreview` and the existing export or consent path. Keep useful shortcuts visible, unavailable actions consistently disabled, and dangerous actions separated. *Decisions: M-30 (approved).* | [Menus][h-menus] · [Menu][a-menu], [NSMenuItem][a-menuitem] |
| **K04 — Command routing** | Use `FocusedValue`/`FocusedSceneValue` or existing responder-chain integration for commands that depend on the key window/selection. Settings and modal text fields must retain their own editing commands. Do not install a global key monitor that steals typing, Escape, arrows, or Command-C. | [Keyboards][h-keyboards] · [FocusedValue][a-focusedvalue], [NSResponder][a-responder] |
| **K05 — Focus** | Use `@FocusState` for field focus and native focus traversal. Opening a sheet focuses nothing and selects no text (P01). A field that opens on purpose takes focus when it appears: the search pill's field (N08), the New Chat / New Group picker (N10), the private key field (S04). Command-comma brings the Settings window forward with its current control focused; when Settings closes and the originating chat window becomes key again, restore its previously focused control if available, preserving conversation and draft. Closing a sheet/popover returns focus to its initiating control/context. Model refreshes, errors and incoming messages must not repeatedly grab focus. | [Focus and selection][h-focus] · [FocusState][a-focusstate] |
| **K06 — Pointer feedback** | Native controls draw hover/pressed feedback and appropriate cursor. Hover-only message accessories remain reachable while moving into their popover/menu and also have keyboard/context-menu access. Don't close a reaction picker because the pointer left the originating row. Hover must not change selection or perform an action. | [Pointing devices][h-pointer] · [onHover][a-onhover], [NSCursor][a-cursor] |
| **K07 — Tooltips** | `.help` explains an icon in a few words, with the action name matching the command. Required warning/consent belongs visibly beside the decision, never only in a tooltip. No custom delayed floating tooltip system. | [Offering help][h-help] · [help][a-help] |
| **K08 — Drag/drop and paste** | Reuse the existing attachment/text validation and staging pipeline. Show a native permitted/prohibited destination; drop stages content and does not send it. Preserve file access/security-scoped lifetimes. Add `Transferable`, `.draggable`/`.dropDestination` only where the existing action supports the data type. | [Drag and drop][h-drag] · [Transferable][a-transferable], [NSDraggingDestination][a-dragdestination] |
| **K09 — Undo/redo** | Retain native text undo in composer and editors. Do not advertise Undo for a sent message, account operation, or deletion without a real existing reversible action. No UI-only rollback that lies about a completed remote mutation. | [Undo and redo][h-undo] · [UndoManager][a-undo] |
| **K10 — Multiple selection** | Preserve existing chat and message selection modes, cancellation, batch actions and capability limits. Chat batch selection: checked rows keep their geometry, with the same quiet selection fill plus a check badge at the avatar's bottom-leading corner (the pin badge hides while selecting). A row above the list holds one Select All / Deselect All button (mark and title), the count as plain text and a prominent Done. The batch bar takes the profile switcher's foot slot with the same glass and height: borderless text actions (Archive, Mute with its duration menu, **Leave…** or **Delete…**) in primary ink; Leave is red only in its confirmation. A batch keeps its checkmarks while message results are listed beside it. Message selection never moves bubbles: one outgoing inset in both modes; the marks sit in a fixed trailing column inside an inset rounded band, centred on the bubble and clickable; system and deleted rows aren't selectable; selection and Find are mutually exclusive (N09). Keep selection distinct from unread, focus and the open conversation. Do not remove working selection because its current presentation looks mobile, or add new bulk-delete semantics as styling. *Decisions: M-47 (provisional), M-70 (provisional).* | [Lists and tables][h-lists], [Focus and selection][h-focus] · [List][a-list], [NSTableView][a-table] |

### Command assignments

These are target routes, not permission to add an unavailable feature. Inspect
existing registrations and resolve collisions before assigning a shortcut.

| Command | Shortcut / routing |
| --- | --- |
| Settings… | Command-comma; native Settings scene, reuse its window (K05). |
| New Chat… | Command-N; existing compose/recipient flow (N10), never a new account/window lifecycle. |
| Find in Conversation… | Command-F from anywhere in the window while a conversation is open; disabled in an empty chat (N09). |
| Find Next / Previous | Command-G / Shift-Command-G in active conversation search. |
| Use Selection for Find | Command-E only when the transcript exposes a meaningful selected-text query. |
| Search All Chats | Option-Command-F opens the pill's search field (N08); keep Shift-Command-F as an alias only if it is already registered. Do not hijack text editing elsewhere. |
| Show/Hide Sidebar | None for now: the sidebar can't be hidden (N02). |
| Show/Hide Inspector | Native `InspectorCommands`, **Control-Command-I**. Do not substitute Command-I. |
| Back | Command-[ steps back in the Settings window's history (S01) and in onboarding (S08). |
| Copy/Paste/Cut/Select All/Undo/Redo | Native responder-chain commands in the focused editor or supported selection. |
| Escape / Return | Owned by the current menu, search, popover, sheet or editor; no app-wide unconditional interception. |

## Sheets, popovers, alerts, and panels

| ID / pattern | When to use it and how it ends | Apple guidance / public API |
| --- | --- | --- |
| **P01 — Sheet** | A bounded task tied to the current window: edit profile/group, add members, export keys with existing confirmation. Use `.sheet`, sized to its content: one 400–470-pt column for short editors; long lists scroll at a reasonable maximum. No title bar: the title is a `.title3` heading in the content, with no hairlines. The footer trails: Cancel, then the task verb (Create, Save, Add, Send Invite; never OK). The task verb is the `.defaultAction` and stays disabled until the form is valid; footer buttons are equal-width capsules of matching size. Read-only and fitted sheets (Edit History, Votes, Message Info, Report) have one Done or matched capsules; Report starts with no reason chosen; settings-style sheets with live toggles use a grouped `Form` and one Done. Opening a sheet focuses no field and selects no text, except Sign In in the Add Profile sheet, whose private-key field takes focus on arrival (S04, S08). Errors sit above the footer. A sheet that publishes stays open until the operation finishes and keeps its draft on failure; dismiss only on confirmed completion or intentional cancellation. No large app icon, Help button, bottom detents, swipe handle, full-screen cover, or fixed iPhone width. *Decisions: M-9 (approved), M-31 (approved), M-71 (provisional).* | [Sheets][h-sheets], [Modality][h-modality] · [sheet][a-sheet] |
| **P02 — Popover** | A small contextual choice/details view anchored to the invoking control: reaction picker, emoji and sticker pickers, compact retention information. Use `.popover` with a real attachment anchor; support keyboard dismissal and movement between anchor/content. A popover opens toward the available space and stays inside the window: composer pickers open upward (T08); reaction and emoji popovers from a message open sideways into the transcript, never over the sidebar (T05). Keep the system popover rim with an opaque page. Long staged forms belong in a sheet. Essential saving/consent must not depend on clicking outside. | [Popovers][h-popovers] · [popover][a-popover], [NSPopover][a-nspopover] |
| **P03 — Alert** | A blocking error or consequential decision requiring a response. Title: a question naming the object, in title case. Body: one consequence sentence, in the order of the buttons. Buttons: Cancel, then the specific verb; a destructive verb has the destructive role and is never the default (no Return default, Escape cancels), and only the irreversible scope is red. Cancel is safe. Use `.alert`/`NSAlert`, not a custom dimming overlay. Ordinary completion, Copy, and harmless toggles need no alert. Discard alerts for unsaved onboarding input: S08. *Decisions: M-71 (provisional).* | [Alerts][h-alerts] · [alert][a-alert], [NSAlert][a-nsalert]  |
| **P04 — Confirmation choice** | A short decision among existing actions can use `.confirmationDialog`. Preserve distinctions such as local/shared deletion and eligibility. Let macOS supply its presentation; do not reproduce an iOS action sheet. Multiple destructive choices still need unambiguous consequences. | [Alerts][h-alerts] · [confirmationDialog][a-confirmationdialog] |
| **P05 — Inspector versus panel** | Selected-chat details use N06's inspector. A separate utility `NSPanel` is reserved for a genuine independently useful nonmodal utility, not a substitute for chat info or a new floating window for every control. Do not change app activation/window lifetime for visual similarity. | [Panels][h-panels] · [NSPanel][a-nspanel] |
| **P06 — Open/save panel** | Let native import/export presentation choose files and destinations through the existing flow; preserve type restrictions, replacement confirmation and errors. Cancel leaves the draft/staged attachments unchanged. No bespoke Finder clone. | [File management][h-files] · [fileImporter][a-fileimporter], [fileExporter][a-fileexporter], [NSOpenPanel][a-openpanel], [NSSavePanel][a-savepanel] |
| **P07 — Presentation ownership** | One owning task presents its current sheet/alert/popover. On account/chat changes, preserve existing dismissal/invalidation rules so a destructive editor cannot act on a newly selected object. Back, Cancel, Close and Save are distinct. Avoid stacking a new sheet merely to escape a cramped form. | [Modality][h-modality], [Managing accounts][h-accounts] · [DismissAction][a-dismiss] |

## Chat list, transcript, and composer

Apple provides containers and interactions, not a complete reusable chat bubble
system. The custom content below is deliberately bounded and reuses White Noise
presentation/data owners. It does not authorize changes to MDK or projection logic.

| ID / pattern | Specific White Noise contract | Native basis / reference |
| --- | --- | --- |
| **T01 — Chat row anatomy** | Every row has one fixed height that always reserves two preview lines, truncated with an ellipsis. Bold name with the time trailing on the same line, in secondary text and the regular font (no monospaced digits; see F04): relative day words within a week, a numeric date after. A chat with no message shows its creation or invite time. The avatar is centred on the text; initials avatars carry a 1-pt hairline ring so gray ones don't vanish; no shadow under any avatar. Under the time on the second line: an unread count is a prominent `WNBadge` (filled monochrome capsule), a muted chat's count the quiet neutral badge, mentions always prominent; count, mention and `+` circles are 14 pt, and a single-digit count is the same circle. Status words such as "Signed out" use the neutral `WNBadge`. The pin badge is a 16-pt disc outside the initials; the delivery check and the hand-marked unread dot sit on the badges' centerline. No separators between rows. Selection is one quiet gray fill (`unemphasizedSelectedContentBackgroundColor`) whatever has focus, also on the row whose context menu is open, never ink (the system's context-menu ring may show with it until a public way to drop it exists; no private override). The row menu says **Pin**; unread emphasis stays independent of selection. Truncated titles show the full name on hover. Draft/invitation/failed states use words/symbols, not only color. Groups use native `Section` headers in title case. Preserve existing sorting, pinning and preview calculation; no row recreation on unread changes. No four-line rows, date headers or inline rename. *Decisions: M-21 (approved), M-24 (approved), M-36 (approved), M-46 (provisional).* | [Lists and tables][h-lists] · N03; `SidebarViews.swift` |
| **T02 — Message surface** | Incoming messages sit on the left and outgoing on the right across the whole transcript width. Pair sent/received colors from F02; bubble fills match iOS. Body is primary; timestamp/delivery secondary. Keep a readable maximum content width from existing bubble metrics while allowing the transcript to resize. In groups the avatar sits on the bubble's last line. Outgoing reply quotes fill the bubble; neutral reply inset and metadata must remain legible on either polarity. Attachment cards share the bubble radius family (14 pt); file kind and size are in words ("PDF document · 14 KB"). Clickable parts of a bubble show the pointer cursor. "Edited" is plain text when no earlier version is held. No arbitrary iOS pixel copy or colored theme variant. *Decisions: M-2 (approved), M-71 (provisional), M-72 (provisional).* | [Typography][h-type], [Color][h-color] · [iOS bubble palette][ios-bubbles] |
| **T03 — Sender runs** | Keep existing grouping boundaries for sender, day, system event, reply/attachment context, and delivery semantics. Show enough sender/name/avatar context in groups. Do not change timestamps or regroup stored messages to achieve a visual shape. | [Layout][h-layout] · existing transcript presentation owners |
| **T04 — Transcript behavior** | Retain `NSTableView` virtualization, row identity, anchoring, history load, unread boundary, and selection. On macOS 26 the transcript scrolls under the toolbar's glass with the native soft top edge: rows are invisible behind the toolbar (measured from the window, not the safe area) and fade in over a short ramp below the subtitle. That band doesn't count as visible for read marking or paging, and every landing puts its first row and sender name below the ramp. The bottom fades to zero at the composer's top edge over a matching ramp. Under the Find or thread bar the transcript starts below the bar, with the same short ramp. No blanket bands for floating controls: the jump-to-latest glass button floats over the ordinary edge. macOS 15.6 keeps its current edges. Incoming activity must not yank a person away from older messages. User-driven jump-to-latest and search navigation use existing scroll intent. No animated reload of the whole transcript. *Decisions: M-67 (provisional).* | [Scroll views][h-scroll] · [NSTableView][a-table], [NSScrollView][a-nsscrollview] |
| **T05 — Message actions** | Right-click anywhere on a bubble, text included, opens that message's menu. The menu starts with the quick-reaction row (T06), whose "+" (More Emoji) opens the full picker, then the actions; there is no React submenu. Pressing and holding a bubble shows the reaction bar above it. Reaction and emoji popovers open sideways into the transcript, opaque, never over the sidebar. Only the target bubble is highlighted while its menu or picker is open. Symbols and ellipses follow K03 ("Message Info…", "Set Group Image…"). Target the clicked message and retain its permissions; actions stay keyboard/menu reachable. Don't wrap selectable text in a giant Button. *Decisions: M-69 (provisional).* | [Context menus][h-context] · K02, K06 |
| **T06 — Reactions and details** | Use the iOS reaction component (`MessageActionsMenu`'s reaction row), adapted for the Mac, with the existing react action only. Reaction chips sit in their own row under the bubble, toward the middle of the transcript (under sent bubbles from the bubble's leading edge, under received ones to its trailing edge), hanging from the real bubble edge. iOS colors: light fill at rest, darker fill for your own, system hairline; no black outline. Emoji keep their own colors on no colored backing. Click invokes the existing action; details show who reacted through the existing model. Keep the pointer path into the picker open. Do not infer a new click/double-click contract or remove-reaction behavior from another app. *Decisions: M-29 (approved), M-39 (approved).* | [Popovers][h-popovers], [Buttons][h-buttons] · P02, C03 |
| **T07 — Replies and links** | Quoted sender/content stays distinct from the new message. Jump uses the original message ID and handles unavailable targets truthfully. Link previews retain consent/loading/error logic; a GitHub card is a separate feature if it needs new requests. No auto-fetch created by a visual component. | [Privacy][h-privacy], [Feedback][h-feedback] · existing reply and link-preview models |
| **T08 — Composer anatomy** | One glass field with a faint hairline holds the whole composition, as on iOS: `+` at the leading edge (its slot kept while editing), then the text, then Emoji, Dictate (microphone) and Send at the trailing edge. No hairline above the composer, no focus ring, no formatting row. Placeholder **Message**. Reply, edit and staged attachments sit inside the field above the text: reply shows "Replying to *name*", up to two quoted lines and an ✕; edit shows a pencil, "Editing message", a one-line quote and an ✕. Banners, staged tiles and text share one text column; marks sit in the `+` column and ✕ in Send's column. Controls inside the field are plain secondary template symbols with no glass of their own. Send appears only when there is something to send, or while editing, with a short transition; when shown it is always a disc, quiet when it can't send (an unchanged edit can't be saved, by button or Return). Voice recording and the recorded draft use the same field: pulse dot or Play in the `+` slot, Stop/Send in Send's frame, recorded bars growing from the leading edge, plain secondary controls, no red in the field. `+` opens a native AppKit menu that opens upward with visible template symbols: Files, GIFs, Stickers, Poll, then Voice Message (waveform), dimmed while the composer holds a draft; "…" only where a panel or sheet follows. Emoji, GIF and sticker pickers open upward and stay inside the window, keep the system popover rim with an opaque page, fade at their scroll edges, use the capsule search field with an ink caret, show Recently Used first and a rail that follows scrolling, with Emoji Sets apart after a divider. The mention picker floats over the transcript on the text column (about 300 pt, at most five compact rows, quiet highlight, no dividers) and never moves the transcript; identity text appears only to tell people apart. One Escape chain: marked text, then mentions, edit, reply, recording (Escape finishes the take). Content behind the composer gets the bottom scroll edge (availability table); the last message stays reachable as the composer changes height. Keep the existing `NSTextView` with text selection, native text menus, spelling and IME. Return follows the existing Send/newline setting; marked text confirmation never accidentally sends. Preserve the draft across opening the inspector or search. *Decisions: M-3 (approved), M-37 (approved), M-63 (provisional), M-64 (provisional), M-65 (provisional).* | [Text views][h-textviews] · [NSTextView][a-textview], [NSResponder][a-responder] |
| **T09 — Staged content** | Staged tiles share one surface inside the composer field; each tile's ✕ sits inside its corner; files show a centred icon, name and size; notices sit on a quiet backing aligned with the field. Attachment previews have filename/content identity, individual Remove, and real loading/error state. Remove affects staging, not stored files/messages. Reply Cancel clears the reply target, not the whole draft. Send eligibility follows current validation and pending work. | [Entering data][h-entry], [Feedback][h-feedback] · C01, E02 |
| **T10 — Polls and structured messages** | Use ordinary text and native choice controls inside the existing message card. Keep voting, submitting, results and participant details separate. Do not present results as editable settings or treat a local selection as a completed vote. | [Toggles][h-toggles], [Progress indicators][h-progress] · C06–C09 |
| **T11 — Retention and expiry** | Header shows the current retention summary; message expiry uses existing timing/state. A compact custom pie may be appropriate where no native control fits; on a bubble it follows the time (T13). Pair it with meaningful text/help; no ticking layout shift, per-row animation loop, or invented deletion countdown. | [Feedback][h-feedback], [Motion][h-motion] · M06 |
| **T12 — Notice versus system message** | Day separators and system events remain transcript content. System messages are plain centred secondary caption text: no capsule, icon or time; admin deletions are centred captions too. Day headers are plain centred text, no capsule: Today, Yesterday, the weekday, then the long date (year only when not this year). While scrolling, one glass date pill floats at the top of the transcript, in its own cleared strip, with the day of the topmost messages once that day's header has scrolled away; it shows only while scrolling. History-incomplete/recovery notices keep their visible explanation and existing dismissal action. Don't restyle a required acknowledgment into an auto-disappearing toast or imply missing history was recovered. *Decisions: M-40 (approved).* | [Feedback][h-feedback], [Alerts][h-alerts] · E03, E07; `GlassCapsuleBackground` |
| **T13 — Time in bubbles** | Bubbles show the time only, in the device's clock format, shortened; the full date is in help. Albums, stickers and caption-less files carry the time in a corner capsule. The retention pie follows the time. Day headers and the floating date: T12. *Decisions: M-68 (provisional).* | [Typography][h-type] · T02, T11, T12 |
| **T14 — Replaced composer and invitations** | When a chat can't take new messages, an unboxed centred footer replaces the composer: a symbol and title, then one consequence line. This covers pending invitations and left, ended and blocked chats. A pending invitation, in direct chats and groups, centres the inviter text and envelope above a bounded row of equal-width capsules: neutral **Decline** leading, primary **Accept** trailing, at most 360 pt for the whole row including the gap (it may shrink). Existing messages stay readable above it with the bottom scroll edge. Block User stays in the inviter's details. Chat Info for a pending invitation: S05. *Decisions: M-6 (approved), M-66 (provisional).* | [Feedback][h-feedback], [Buttons][h-buttons] · C01, C02, S05 |

## Settings, identity, and chat information

| ID / pattern | Structure and behavior | Apple guidance / public API |
| --- | --- | --- |
| **S01 — Settings window** | A `Settings` scene opens through App › Settings… / Command-comma and shares the current session/models; Command-comma brings the same window forward with its current control focused. When Settings closes and the originating chat window becomes key again, restore its previous focused control and preserve the conversation and draft. Model it on System Settings: `NavigationSplitView` with a native sidebar `List` and grouped form detail. The sidebar starts with the active profile's identity row, then the categories in the iOS order from the organization table, in clusters separated by space, no headers. Sidebar glyphs are monochrome outline template symbols of one width, with one regular weight on every row; the selected row gets the main sidebar's quiet gray fill; initials are two letters everywhere. "Add Profile…" and "Sign Out…" carry ellipses; Sign Out/Delete Profile stay separated below the categories, Delete Profile in standard selection text with destructive color only on the actual delete action. The version sits in a bottom inset the list scrolls above; the sidebar fits the opening size. Fixed window size; the detail scrolls; minimize and zoom are dimmed. Unified toolbar: history arrows at the leading edge beside the page title; the native toolbar background with a hard top scroll edge on the detail column (nothing reads through the band); the sidebar keeps the default edge. The window title is the selected category or nested page. Every drill-in (a relay's detail, Manage Storage's sub-pages, Blocked Users, Key Packages, Quarantined Groups) goes through the window's history: the title names the page, the parent stays selected, toolbar Back and ⌘[ step back, no inline back bar. Cancelling Add Profile returns to the exact location and history. The window reopens the last category within the same app session, in memory only; no new persistence for pane selection. No settings search, Help button, or `TabView` strip of every category. Map account-mutation destinations into this scene and retain Add Profile return context without changing account/phase decisions. Before enabling the second window, preserve conversation-window visibility/read attribution, focused command routing, shared session callbacks and existing sheet-local advisory hosts. Keep Settings unavailable during onboarding/no account; dismiss stale account editors and return to the existing main chooser/onboarding when its account disappears. *Decisions: M-5 (approved), M-33 (approved), M-57 (provisional), M-58 (provisional), M-59 (provisional).* | [Settings][h-settings], [Sidebars][h-sidebars] · [Settings][a-settings], [NavigationSplitView][a-split], [TabView][a-tabview] |
| **S02 — Preference groups** | Grouped `Form`, one question per Section. Purpose text shares the first section's header with its title; a compact purpose header appears only on Relays, Profile Keys and Developer Tools. Rows: a label without a colon, an optional one-line subtitle, the control trailing. Explanations sit under their control, aligned to the label text. Value rows stay on one line: label, then a middle-truncated value; identifiers, paths and hashes monospaced; full values available for selection and copy. Dependents stay visible when disabled, dim their labels too, and keep their values. Choices are native: a labelled radio group, trailing pop-ups, switches; an option inside a sheet is a checkbox (C06–C09). Nested destinations are whole-row links with the value or count before the chevron; a plain count there is trailing secondary text, not a capsule. List actions are regular neutral buttons trailing in the Section footer, with an ellipsis when a sheet follows. Add Photo is a resting neutral capsule opening a native menu ("Choose File…", "Find Image on Web…"). Quick reactions are one row of six bordered slots. Privacy groups remote GIFs, stickers and link previews under **Remote Content**, each privacy explanation beside its switch. Empty lists: one line ("No …", sentence case, no period), shown only after a successful read, with a button only if the action exists. Copy says "this Mac"; byte sizes use numerals ("0 KB"). Appearance contains the existing System/Light/Dark and Language. Notifications keeps account versus all-profiles/device scope explicit. Privacy retains blocked users/diagnostics relationships. Data Usage and Manage Storage remain discoverable separately. No colon-label forms, table editors or illustrations. A restyle doesn't add density, theme, synchronization, retention or auto-download preferences copied from iOS. *Decisions: M-60 (provisional), M-62 (provisional).* | [Settings][h-settings] · G01, C06–C09 |
| **S03 — Account selector** | The account selector is the profile switcher at the foot of the sidebar (N11). Use the existing switch lifecycle. Opening it must not switch profile; cancel leaves the selection unchanged. Add Profile and Settings sit apart from the profile rows. | [Managing accounts][h-accounts], [Menus][h-menus] · N11 |
| **S04 — Profile and keys** | Profile editor preserves iOS identity/privacy/fields/actions order. Public identifiers are selectable/copyable; private keys retain existing reveal/export authentication and warnings. Profile Keys offers "Back Up With a Password…", with the no-password export in its options menu; a revealed private key wraps. The private key field (sign-in): Paste/Clear and the reveal eye sit inside the field (hidden while signing in); a revealed key is monospaced and re-masked on submit; unfocused overflow fades instead of clipping; the field is focused on arrival and again after a failed attempt (through the AppKit first-responder bridge); failure copy says what to do next. Don't show a secret in a tooltip, automatic preview, search index, or screenshot fixture. *Decisions: M-75 (provisional).* | [Privacy][h-privacy], [Entering data][h-entry] · G02, C10, P01 |
| **S05 — Group/contact inspector** | Follow the iOS group/direct hierarchy as a grouped `Form`, in this order: identity and quick actions (Mute, Search, Edit), routine settings with current values, navigation rows, then the destructive section last and alone. A shared group's name shows once when its subtitle would duplicate it. Settings holds the timer (a trailing pop-up of presets, a divider, **Custom…**) and Archive, titled "Settings" in every chat; direct chats say **Archive Chat**. Reports is a normal navigation row. By chat type: direct chats show no roster, no Step Down and no End Group, and Add Members… (when allowed) is its own one-row section after Contact. Pending invitations show one status line (the decision stays in the transcript, T14), no Leave and no Shared Media. Your own profile has no Groups in Common; Groups in Common never lists direct chats. One terminal red section: the chat's own actions first (Leave, Delete Local, End Group), the person's last (Block); each row's explanation sits under that row. Neutral admin actions (Step Down as Admin…) live outside it, with their reason. End Group shows only when it can run, or when a reason explains why not. Plain counts before a chevron are trailing secondary text, no capsule (S02). Rows that open an alert or sheet end in "…"; in-progress titles use "…" and title case. Sheets from Chat Info follow P01. Add Members lists invitable people first and existing members plain and disabled with a trailing "Member" (no fill, no check), no empty selection ring on unpicked avatars, Paste in the field, recipients locked with a small spinner while this sheet invites; Cancel waits for a commit. Edit Group and the nickname editor focus nothing on open, use leading fields and equal-width footer capsules, and Save follows each editor's existing name rule. Edit Group Info keeps the Description label with the placeholder **Add a description**. Mute, retention and notifications show current values; no decorative grid of four oversized phone tiles. Admin/member/ended-group capability states govern action visibility/enablement. Editing opens a bounded sheet and commits only on success. *Decisions: M-8 (approved), M-52 (provisional), M-53 (provisional), M-56 (provisional).* | [Panels][h-panels], [Boxes][h-boxes] · [inspector][a-inspector], [Form][a-form] |
| **S06 — Member list** | Native rows with person identity, membership/role, and contextual existing moderation commands. The trailing ⋯ (no indicator) and the right-click menu share one text-only item list, with Remove from Group… last after a divider; no self-demotion in the menu. Roster and picker show the same two-letter initials. Open the person inside the inspector without losing the group context (N07); a pushed profile names the group above its role actions. Search/See All controls filter the member list, not global chats. Keep members, linked devices, shared groups, and technical identifiers in distinct sections. *Decisions: M-54 (provisional).* | [Lists and tables][h-lists] · [List][a-list], [NavigationStack][a-stack] |
| **S07 — Destructive sections** | Terminal section separated from routine settings, with precise consequences before confirmation. Keep leaving a group, deleting local history, ending a group, and removing a member distinct. **Delete Local Group** lives in group management with its eligibility, confirmation and local consequences. Delete Profile fits the opening size: a visible prompt naming the profile, a bordered field, and deletion only from its button (Return never deletes). Sign Out's erase option says what it removes in one fixed sentence; the button title shows the state. Progress/error belongs to the same operation. Do not change confirmation or add recovery claims as copy polish. *Decisions: M-61 (provisional).* | [Alerts][h-alerts], [Modality][h-modality] · C04, P03–P04 |
| **S08 — Onboarding and image selection** | Keep the supported sequence, decisions, terminology, consent and recovery. The first profile gets a full-window welcome under a clean titlebar (no title, no hairline). Adding a profile while signed in uses a content-sized Add Profile sheet with Sign In, Sign Up, Back and Cancel, preserving the chat and draft underneath; the sheet keeps its footer Back. In the window, the way out is a leading navigation toolbar item at native toolbar size (chevron Back with ⌘[, or × Cancel Sign-In), never a floating disc in the content; the ready screen has no exit. Large control size and capsule shape apply to the pane content only. Welcome: a ~150-pt mark, "White Noise" and one line on what it is, then Sign In (secondary) over Sign Up (primary). Panes with the mark use one `.title2` semibold heading; step screens and Sign Up ("Create Your Profile", window only) use `.title3`. No fixed 44-pt heights: `.controlSize(.large)` sets them. Fields use the soft capsule halo and an ink caret (onboarding only; `WNInput`'s default elsewhere is unchanged). A disabled prominent button shows the light bezel with a dimmed label, never full ink. Quiet alternatives ("Not Now") are borderless text under the full-width primary. Return is the default on each pane's single primary (About keeps its newline). Leaving a form with unsaved input asks first with a native alert (Discard This Profile? / Discard Changes? / Leave Profile Setup? once the profile exists / Cancel Sign-In?), no Return default, a destructive verb; untouched forms leave directly; Back, ⌘[ and Escape take the same path; stale alerts dismiss when their condition ends. Setup guide: a monochrome checklist (ink check done, gray minus skipped, arrow for optional review, red only for a required fix); "Step N of M" in plain secondary text counting the checklist's rows; title-case headings and notice titles; notices fill-only, lists stroked; the relay step has one full-width primary and its alternatives as equal secondaries in one row; relay URLs monospaced; "this Mac", not "this device". The profile photo source is the native menu ("Choose File…", "Find Image on Web…"), offering only existing sources. URL validation/download errors stay at the field; show a stable preview while loading. Decode successfully before opening Crop, retain selection on error, and preserve URL/image consent. Use native file/photo picking where the current permission contract supports it. No simulated phone frame, pagination dots or forced full-screen wizard. *Decisions: M-13 (approved), M-14 (approved), M-73 (provisional), M-74 (provisional), M-76 (provisional), M-77 (provisional), M-78 (provisional).* | [Onboarding][h-onboarding], [Entering data][h-entry] · C10, P06, D01 |

## Files, media, and system experiences

| ID / pattern | White Noise use and boundary | Apple guidance / public API |
| --- | --- | --- |
| **D01 — File/photo selection** | Native file importer/open panel for supported attachment types; `PhotosPicker` only for an existing photo-library flow. Use existing validation, image decode, metadata handling, security scope and staging. A native picker does not authorize broader library access or a new upload. | [File management][h-files], [Privacy][h-privacy] · [fileImporter][a-fileimporter], [NSOpenPanel][a-openpanel], [PhotosPicker][a-photospicker] |
| **D02 — File rows** | File-type icon from `NSWorkspace.icon(for:)`/`UTType`, filename, size/type and genuine transfer state. Keep progress/retry adjacent to that file. Never use a decorative generic thumbnail in place of a meaningful failed/download state. | [Lists and tables][h-lists] · [NSWorkspace][a-workspace], [UTType][a-uttype] |
| **D03 — Preview** | Quick Look for supported local content only when existing attachment handoff can safely retain the file for the preview lifetime. Keep current viewer where that contract is unavailable. Do not make a new plaintext cache, discard a lease early, or download content merely on hover. | [Quick Look][a-quicklookui] · [quickLookPreview][a-quicklook], [QLPreviewPanel][a-previewpanel] |
| **D04 — Shared library** | Native Media/Files segmented selector; thumbnails in grid and files in rows. At full width the gallery shows five or six thumbnails per row (2,560-pt window), fewer when narrower; two photos still take two slots. The library has one header strip (Back, title, Media \| Files), no hairline, scroll indicators on. Escape steps back: the viewer first, then the library. The viewer has an opaque backdrop, arrows in the gutter that hide at the ends, and **Save As…**. The inspector hides View Shared Media while the library is open. A load error says it once, with a trailing small Retry. Add Links only after a separately scoped complete link-history contract exists. Current attachment history supplies neither that inventory nor per-attachment expiry or complete category totals; omit unsupported adornments. Selecting opens the appropriate existing viewer/opener. Retain category, selected message/file and return context. For a large library use a content destination instead of squeezing everything into the inspector. *Decisions: M-55 (provisional).* | [Collections][h-collections], [Segmented controls][h-segments] · [LazyVGrid][a-lazygrid], [Picker][a-picker] |
| **D05 — Audio/video** | Prefer native playback controls (`VideoPlayer`/`AVPlayerView`) for full media viewing. Compact voice-message chrome can remain custom around the existing player. Show elapsed/duration and real play/pause/seek capability. Don't autoplay remote media or change audio/session behavior as a restyle. | [Playing audio][h-audio], [Playing video][h-video] · [VideoPlayer][a-videoplayer], [AVPlayerView][a-playerview] |
| **D06 — Sharing/export** | Native `ShareLink`/`NSSharingServicePicker` when the existing action can supply the transferable with the required lifetime; save/export uses existing handoff. Maintain what is shared and consent, especially identifiers/keys/decrypted attachments. No native share button that bypasses encryption/lifetime policy. | [Sharing][h-sharing] · [ShareLink][a-sharelink], [NSSharingServicePicker][a-sharepicker] |
| **D07 — Permissions/system settings** | Keep OS-owned camera, microphone, notifications and authentication prompts native. Explain the immediate need through existing consent flows; use existing supported Settings links. A UI task cannot request new permissions, change notification policy, or spoof Apple's prompt. | [Privacy][h-privacy], [Managing notifications][h-notifications] · [UNUserNotificationCenter][a-notificationcenter], [AVCaptureDevice][a-capturedevice] |
| **D08 — No speculative features** | Preserve the existing `DockBadgeController` and badge policy. Don't introduce Finder-style column browsing, web views, charts, color/font panels, printing, a menu-bar extra, Touch Bar controls, new badge behavior or extra main windows just to complete a component checklist. Revisit the relevant Apple component only for an explicitly scoped capability. Color pickers/themes are deferred. | [Component catalog][h-components], [Pattern catalog][h-patterns] |

## Feedback, progress, and recovery

| ID / state | Required presentation | Apple guidance / public API |
| --- | --- | --- |
| **E01 — Empty/no selection/no results** | Distinguish no conversations, no selected conversation, no search results, and failed loading. The app never selects a chat by itself, because opening a chat marks it read: on launch no chat is selected unless the user turned on Preferences › **Restore last selected chat** (off by default). With no chat open, including after leaving or deleting the open chat, the detail shows one quiet `ContentUnavailableView`, title only: **No Chat Selected**. Switching filters keeps the open chat; when a filter has no chats, the chat-list column names that cause in title case ("No Unread Chats", "No Archived Chats", "No Pending Invites"), centred on the whole column. Each empty state names its own cause, with at most one sentence and a button only if the action exists. Settings empty lists: S02. No art, mascots or colored glyphs, and no onboarding or empty art over recoverable existing content. | [Feedback][h-feedback] · [ContentUnavailableView][a-unavailable] |
| **E02 — Loading/progress** | `ProgressView`: indeterminate for unknown duration; determinate only with real progress. Keep it near the initiating task. Preserve button/form size and visible staged content. Don't simulate percentages, delay a fast completion, or animate an entire view with shimmer. Cancel is shown only if an existing action can actually cancel. | [Loading][h-loading], [Progress indicators][h-progress] · [ProgressView][a-progress] |
| **E03 — Validation/failure** | Persistent localized error by the field/action; keep draft and selected files. Separate field validation from save/network failure. Retry reuses the existing operation and eligibility. Blocking decision uses native alert; a transient toast must not be the sole explanation. | [Feedback][h-feedback], [Alerts][h-alerts] · [alert][a-alert] |
| **E04 — Save completion** | Disable duplicate submission; remain in editor until confirmed success, preserving entered content on failure. Successful content/navigation normally confirms the outcome. No redundant success modal or fake optimistic completion over an unresolved mutation. | [Feedback][h-feedback] · [Button][a-button], [ProgressView][a-progress] |
| **E05 — Copy feedback** | Show temporary Copied/checkmark at the initiating control, keeping repeated copy available and canceling delayed reset when the view disappears. Preserve existing announcement semantics. Don't use a global toast that obscures another window or expose copied secret contents. | [Feedback][h-feedback] · C02, M07 |
| **E06 — Offline/disabled** | Explain the relevant known state near the affected action. Keep reading and local editing usable where supported; no blanket disabled window. Retain system disabled appearance and capability checks. Do not add network probes/retry loops to decide a visual state. | [Feedback][h-feedback], [Buttons][h-buttons] · native `.disabled` with existing feature state |
| **E07 — Persistent notices** | Keep account/history/recovery/security notices visible for as long as their existing contract requires, with truthful dismissal. A presentation migration must not acknowledge a history loss automatically or turn a warning into decoration. In the sidebar, notices are the list's first rows: neutral and monochrome (red only for a possibly compromised key), a glyph in the avatar column, text on the title column wrapping in full, the action a small capsule under the body, no row-like fill. Titles are title case: "History May Be Incomplete", "Devices Out of Sync" with **Open Devices**. The catching-up line uses the same columns. *Decisions: M-45 (provisional).* | [Alerts][h-alerts], [Feedback][h-feedback] · existing notice models |

## Transitions and animation

Use Apple's own navigation/presentation/control motion by default. No app-wide
duration/easing recipe: Apple does not publish one fixed timing that reproduces
all of its apps. Custom motion must explain a specific state change and remain
interruptible; it must not change the operation's completion, timing, or lifetime.
[Motion][h-motion] · [SwiftUI animations and transitions][a-animations].

| ID / transition | White Noise motion rule | API / implementation boundary |
| --- | --- | --- |
| **M01 — Window/sheet/popover/menu** | Use native open/close presentation untouched. No second fade/scale/slide around system chrome, animation delay before dismissal, or custom easing intended to imitate a private Apple app. The approved custom glass morphs are listed in M10. | `.sheet`, `.popover`, `.alert`, native window/menu APIs; P01–P07. |
| **M02 — Sidebar/inspector** | Native split-view/inspector show-hide. Both columns have fixed widths (N02, N06), so there is no live resize to animate. Keep detail identity stable. Do not animate widths or slide an overlay over the conversation to simulate a column. | [NavigationSplitView][a-split], [inspector][a-inspector]. |
| **M03 — Navigation/selection** | Native navigation transition for child destinations. Selecting a sibling conversation replaces its content without a phone push, cross-window zoom, or sliding every row. Changing category/selection keeps its native feedback. | [NavigationStack][a-stack], [List][a-list]. |
| **M04 — Disclosure/local layout** | Native DisclosureGroup first. For a genuinely custom inline expansion, animate only its expanded state with `.smooth`; no extra bounce. Use `.animation(_:value:)` at the smallest owning view or `withAnimation` around the specific local change. Do not animate a feature's entire observed snapshot. | [smooth][a-smooth], [animation(value:)][a-animationvalue], [withAnimation][a-withanimation]. |
| **M05 — Message arrival/history** | Keep existing transcript insertion and anchor behavior. No slide/fade on all initial or paginated rows, no staggered reveal, no reanimation on read receipts. Scroll to latest only through existing permitted scroll intent. Motion must never delay rendering incoming messages. | `NSTableView` update/scroll owner; T04. |
| **M06 — Progress/expiry** | Use native progress motion for actual ongoing work. Refresh retention/expiry from existing presentation timing; no pulse, perpetual bounce, or per-row timer for decoration. Playback/progress is not a reason to animate surrounding layout. | [ProgressView][a-progress]; T11, E02. |
| **M07 — State feedback** | For Copy/checkmark or an existing play/pause glyph change, use an immediate update or a small native content transition; Send appearing in the composer uses a short transition (T08). A `symbolEffect` must be tied to a discrete meaningful event; no looping attention effect on ordinary toolbar buttons. Preserve stable bounds. | [contentTransition][a-contenttransition], [symbolEffect][a-symboleffect]. |
| **M08 — Pointer/direct manipulation** | Native hover and press feedback. Custom drag feedback follows the pointer without lag; no spring behind the cursor. Don't add scale-on-hover, lift-on-hover, or a rubber-band effect to every Mac button. | Native controls; [onHover][a-onhover], existing drag owner. |
| **M09 — Reduce Motion/interruption** | Respect `accessibilityReduceMotion` in custom animation: remove spatial travel/bounce, use an immediate change or brief opacity feedback where necessary. Native controls keep their system adaptation. Cancel/switch/typing remains available while animating. Final state and feedback cannot depend on animation completion firing. | [accessibilityReduceMotion][a-reducemotion], [Transaction][a-transaction]. This preserves support; dedicated QA still needs authorization. |
| **M10 — Glass continuity** | On 26+, native containers own their glass transitions. `GlassEffectContainer`/glass IDs are only for an approved custom floating group that genuinely needs coordinated glass, not form cards or message bubbles. The approved groups are the chat-list pill that morphs into the search field (N08) and the profile switcher bar that morphs into its panel (N11); on macOS 15.6 both use material instead. No matched-geometry “hero” transition by default and no glass imitation on older OS versions. | [Liquid Glass][a-adoptingglass], [GlassEffectContainer][a-glasscontainer]; native fallback below. |

## API availability and native fallbacks

The project supports macOS 15.6. These are feature gates, not permission to raise
the minimum target. Exact overloads and SF Symbols can have newer requirements
than their parent type; inspect the linked declaration and installed SDK.

| API family | Usable baseline / action |
| --- | --- |
| `Window`, `NavigationSplitView`, `NavigationStack`, `LabeledContent`, `Grid` | macOS 13+; available at the current floor. Keep existing scene lifetime. |
| `Settings`, native toolbar items | macOS 11+; available. `ControlGroup` is 12+. |
| `FormStyle.grouped` | macOS 13+; use it directly at the floor. |
| `.inspector`, inspector width, `InspectorCommands` | macOS 14+; available at the floor, including native inspector command. |
| `.searchable(text:placement:prompt:)` linked overload | macOS 13+; sidebar placement exists from 12. Rendering can differ with SDK/OS. |
| `ContentUnavailableView`, symbol effects | macOS 14+ for the base APIs; inspect the exact effect/overload. |
| `.quickLookPreview` | macOS 11+; file/lease lifetime still determines whether adoption is safe. |
| [`NSColor.secondarySystemFill`][a-secondaryfill] | macOS 14+; available for our received-bubble mapping. |
| [`.glass`][a-glassbutton], [`.glassProminent`][a-glassprominent], [`.glassEffect`][a-glasseffect], [`GlassEffectContainer`][a-glasscontainer], [`ToolbarSpacer`][a-toolbarspacer] | macOS 26+. Guard with `if #available(macOS 26.0, *)`. Build using an SDK that declares the chosen API. |
| Glass button fallback | Use `.bordered` for secondary / `.borderedProminent` for primary on 15.6. Preserve role, label, focus, disabled state, and monochrome foreground pairing. Never fake Liquid Glass with layered blurs. |
| Toolbar grouping fallback | Use ordinary `ToolbarItem`/`ToolbarItemGroup`/`ControlGroup` placement before 26; don't inject custom material rectangles to mimic new toolbar islands. |
| Bottom scroll edge (composer, invitations) | macOS 26+: the native scroll-edge effect. macOS 15.6: reserve the footer's measured height and use a standard system background. The last message stays reachable on both. *Decisions: M-17 (approved).* |

## Replaced decisions

Earlier decision numbers that later ones replaced; kept so old references resolve.

| Decision | Now | Where |
| --- | --- | --- |
| M-7 New Group sheet | M-32 | N10 |
| M-15 Density and spacing | M-79 (spacing scale) | F05 |
| M-28 Composer controls | M-37, M-63 | T08 |

## Source map and implementation decisions

Paths are entry points, not an instruction to modify every owner or a claim that
the present code already follows this guide. Follow the actual model/action into
its owner before making a UI change.

| Area | Existing Mac entry point |
| --- | --- |
| Semantic colors/type | [Palette](../whitenoise-mac/Views/Palette); `WNColor`, `WNNSColor`, legacy `WNTextStyle`, identity `WNAccentColorSet`. |
| Main shell/sidebar | [MessengerShellView](../whitenoise-mac/Views/MessengerShellView.swift), [SidebarViews](../whitenoise-mac/Views/SidebarViews.swift). |
| Transcript/composer | [TranscriptTableView](../whitenoise-mac/Views/TranscriptTableView.swift), [ComposerViews](../whitenoise-mac/Views/ComposerViews.swift). |
| Settings and category ownership | [SettingsPanelView](../whitenoise-mac/Views/Settings/SettingsPanelView.swift), [MessengerModels](../whitenoise-mac/Models/MessengerModels.swift) (`SettingsPage`), [Features](../whitenoise-mac/Features). |
| Group/contact info and media | [GroupDetails](../whitenoise-mac/Views/GroupDetails), [ContactDetails](../whitenoise-mac/Views/ContactDetails). |
| Onboarding | [Onboarding](../whitenoise-mac/Views/Onboarding). |
| Attachment handoff | [AttachmentHandoff](../whitenoise-mac/Core/AttachmentHandoff.swift); preserve the MDK-owned lease and file lifetime. |
| Session lifetime | [AccountScope](../whitenoise-mac/Session/AccountScope.swift); do not recreate it for new UI containers. |

For a requested change, identify its pattern IDs, existing action/model, native
container/control, state handling, and any availability fallback. Put a material
Mac exception or custom-control reason in the change/PR description, not a new
per-task report. Reuse a wrapper only if it preserves the native behavior above;
an existing custom wrapper is not an exemption from the design target.

Custom UI is justified for message bubbles, avatars, reaction pills, structured
message content, and compact expiry/playback where no native component supplies
the product semantics. It is not a reason to replace native buttons, forms,
menus, focus, scroll containers, sheets, or window chrome. Keep custom state
local to the feature; don't grow `WorkspaceState` or change account/network/MDK
behavior to satisfy a visual design.

For the existing component for each role, see
[components](../.agents/skills/wn-mac-design/components.md). For a review, use
[wn-mac-design-review](../.agents/skills/wn-mac-design-review/SKILL.md).

[ios-design]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/docs/ios-design.md
[ios-settings]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/whitenoise-ios/Settings/SettingsView.swift
[ios-group]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/whitenoise-ios/Group/GroupDetailsView.swift
[ios-profile]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/whitenoise-ios/Profile/ProfileContentView.swift
[ios-button]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/whitenoise-ios/Components/WNButton.swift
[ios-bubbles]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/whitenoise-ios/Conversation/ChatSurfacePresentation.swift
[ios-identity]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/whitenoise-ios/Components/WNIdentityPalette.swift
[ios-gray]: https://github.com/marmot-protocol/whitenoise-ios/blob/b4bd66bc/whitenoise-ios/Components/WNGrayButton.swift

[h-mac]: https://developer.apple.com/design/human-interface-guidelines/designing-for-macos
[h-layout]: https://developer.apple.com/design/human-interface-guidelines/layout
[h-color]: https://developer.apple.com/design/human-interface-guidelines/color
[h-dark]: https://developer.apple.com/design/human-interface-guidelines/dark-mode
[h-type]: https://developer.apple.com/design/human-interface-guidelines/typography
[h-materials]: https://developer.apple.com/design/human-interface-guidelines/materials
[h-symbols]: https://developer.apple.com/design/human-interface-guidelines/sf-symbols
[h-accessibility]: https://developer.apple.com/design/human-interface-guidelines/accessibility
[h-writing]: https://developer.apple.com/design/human-interface-guidelines/writing
[h-labels]: https://developer.apple.com/design/human-interface-guidelines/labels
[h-windows]: https://developer.apple.com/design/human-interface-guidelines/windows
[h-fullscreen]: https://developer.apple.com/design/human-interface-guidelines/going-full-screen
[h-split]: https://developer.apple.com/design/human-interface-guidelines/split-views
[h-sidebars]: https://developer.apple.com/design/human-interface-guidelines/sidebars
[h-lists]: https://developer.apple.com/design/human-interface-guidelines/lists-and-tables
[h-toolbars]: https://developer.apple.com/design/human-interface-guidelines/toolbars
[h-panels]: https://developer.apple.com/design/human-interface-guidelines/panels
[h-navigation]: https://developer.apple.com/design/human-interface-guidelines/navigation-and-search
[h-searching]: https://developer.apple.com/design/human-interface-guidelines/searching
[h-searchfields]: https://developer.apple.com/design/human-interface-guidelines/search-fields
[h-settings]: https://developer.apple.com/design/human-interface-guidelines/settings
[h-boxes]: https://developer.apple.com/design/human-interface-guidelines/boxes
[h-disclosure]: https://developer.apple.com/design/human-interface-guidelines/disclosure-controls
[h-segments]: https://developer.apple.com/design/human-interface-guidelines/segmented-controls
[h-collections]: https://developer.apple.com/design/human-interface-guidelines/collections
[h-scroll]: https://developer.apple.com/design/human-interface-guidelines/scroll-views
[h-buttons]: https://developer.apple.com/design/human-interface-guidelines/buttons
[h-alerts]: https://developer.apple.com/design/human-interface-guidelines/alerts
[h-keyboards]: https://developer.apple.com/design/human-interface-guidelines/keyboards
[h-toggles]: https://developer.apple.com/design/human-interface-guidelines/toggles
[h-popup]: https://developer.apple.com/design/human-interface-guidelines/pop-up-buttons
[h-textfields]: https://developer.apple.com/design/human-interface-guidelines/text-fields
[h-entry]: https://developer.apple.com/design/human-interface-guidelines/entering-data
[h-textviews]: https://developer.apple.com/design/human-interface-guidelines/text-views
[h-steppers]: https://developer.apple.com/design/human-interface-guidelines/steppers
[h-sliders]: https://developer.apple.com/design/human-interface-guidelines/sliders
[h-datepickers]: https://developer.apple.com/design/human-interface-guidelines/pickers
[h-menubar]: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
[h-context]: https://developer.apple.com/design/human-interface-guidelines/context-menus
[h-menus]: https://developer.apple.com/design/human-interface-guidelines/menus
[h-focus]: https://developer.apple.com/design/human-interface-guidelines/focus-and-selection
[h-pointer]: https://developer.apple.com/design/human-interface-guidelines/pointing-devices
[h-help]: https://developer.apple.com/design/human-interface-guidelines/offering-help
[h-drag]: https://developer.apple.com/design/human-interface-guidelines/drag-and-drop
[h-undo]: https://developer.apple.com/design/human-interface-guidelines/undo-and-redo
[h-sheets]: https://developer.apple.com/design/human-interface-guidelines/sheets
[h-modality]: https://developer.apple.com/design/human-interface-guidelines/modality
[h-popovers]: https://developer.apple.com/design/human-interface-guidelines/popovers
[h-files]: https://developer.apple.com/design/human-interface-guidelines/file-management
[h-accounts]: https://developer.apple.com/design/human-interface-guidelines/managing-accounts
[h-privacy]: https://developer.apple.com/design/human-interface-guidelines/privacy
[h-feedback]: https://developer.apple.com/design/human-interface-guidelines/feedback
[h-progress]: https://developer.apple.com/design/human-interface-guidelines/progress-indicators
[h-motion]: https://developer.apple.com/design/human-interface-guidelines/motion
[h-onboarding]: https://developer.apple.com/design/human-interface-guidelines/onboarding
[a-quicklookui]: https://developer.apple.com/documentation/quicklookui
[h-audio]: https://developer.apple.com/design/human-interface-guidelines/playing-audio
[h-video]: https://developer.apple.com/design/human-interface-guidelines/playing-video
[h-sharing]: https://developer.apple.com/design/human-interface-guidelines/collaboration-and-sharing
[h-notifications]: https://developer.apple.com/design/human-interface-guidelines/managing-notifications
[h-components]: https://developer.apple.com/design/human-interface-guidelines/components
[h-patterns]: https://developer.apple.com/design/human-interface-guidelines/patterns
[h-loading]: https://developer.apple.com/design/human-interface-guidelines/loading
[a-colors]: https://developer.apple.com/documentation/appkit/ui-element-colors
[a-material]: https://developer.apple.com/documentation/swiftui/material
[a-font]: https://developer.apple.com/documentation/swiftui/font
[a-label]: https://developer.apple.com/documentation/swiftui/label
[a-window]: https://developer.apple.com/documentation/swiftui/window
[a-nswindow]: https://developer.apple.com/documentation/appkit/nswindow
[a-split]: https://developer.apple.com/documentation/swiftui/navigationsplitview
[a-sidebarcommands]: https://developer.apple.com/documentation/swiftui/sidebarcommands
[a-list]: https://developer.apple.com/documentation/swiftui/list
[a-table]: https://developer.apple.com/documentation/appkit/nstableview
[a-navigationtitle]: https://developer.apple.com/documentation/swiftui/view/navigationtitle(_:)
[a-navigationsubtitle]: https://developer.apple.com/documentation/swiftui/view/navigationsubtitle(_:)
[a-toolbaritem]: https://developer.apple.com/documentation/swiftui/toolbaritem
[a-toolbargroup]: https://developer.apple.com/documentation/swiftui/toolbaritemgroup
[a-controlgroup]: https://developer.apple.com/documentation/swiftui/controlgroup
[a-inspector]: https://developer.apple.com/documentation/swiftui/view/inspector(ispresented:content:)
[a-inspectorwidth]: https://developer.apple.com/documentation/swiftui/view/inspectorcolumnwidth(min:ideal:max:)
[a-inspectorcommands]: https://developer.apple.com/documentation/swiftui/inspectorcommands
[a-stack]: https://developer.apple.com/documentation/swiftui/navigationstack
[a-navigationlink]: https://developer.apple.com/documentation/swiftui/navigationlink
[a-searchable]: https://developer.apple.com/documentation/swiftui/view/searchable(text:placement:prompt:)
[a-searchsidebar]: https://developer.apple.com/documentation/swiftui/searchfieldplacement/sidebar
[a-textfinder]: https://developer.apple.com/documentation/appkit/nstextfinder
[a-searchfield]: https://developer.apple.com/documentation/appkit/nssearchfield
[a-form]: https://developer.apple.com/documentation/swiftui/form
[a-section]: https://developer.apple.com/documentation/swiftui/section
[a-groupedform]: https://developer.apple.com/documentation/swiftui/formstyle/grouped
[a-labeledcontent]: https://developer.apple.com/documentation/swiftui/labeledcontent
[a-grid]: https://developer.apple.com/documentation/swiftui/grid
[a-groupbox]: https://developer.apple.com/documentation/swiftui/groupbox
[a-nsbox]: https://developer.apple.com/documentation/appkit/nsbox
[a-disclosure]: https://developer.apple.com/documentation/swiftui/disclosuregroup
[a-picker]: https://developer.apple.com/documentation/swiftui/picker
[a-group]: https://developer.apple.com/documentation/swiftui/group
[a-divider]: https://developer.apple.com/documentation/swiftui/divider
[a-lazygrid]: https://developer.apple.com/documentation/swiftui/lazyvgrid
[a-swifttable]: https://developer.apple.com/documentation/swiftui/table
[a-scrollview]: https://developer.apple.com/documentation/swiftui/scrollview
[a-nsscrollview]: https://developer.apple.com/documentation/appkit/nsscrollview
[a-button]: https://developer.apple.com/documentation/swiftui/button
[a-prominent]: https://developer.apple.com/documentation/swiftui/primitivebuttonstyle/borderedprominent
[a-glassprominent]: https://developer.apple.com/documentation/swiftui/primitivebuttonstyle/glassprominent
[a-bordered]: https://developer.apple.com/documentation/swiftui/primitivebuttonstyle/bordered
[a-nsbutton]: https://developer.apple.com/documentation/appkit/nsbutton
[a-help]: https://developer.apple.com/documentation/swiftui/view/help(_:)
[a-buttonrole]: https://developer.apple.com/documentation/swiftui/buttonrole
[a-keyboardshortcut]: https://developer.apple.com/documentation/swiftui/view/keyboardshortcut(_:)
[a-toggle]: https://developer.apple.com/documentation/swiftui/toggle
[a-togglestyle]: https://developer.apple.com/documentation/swiftui/togglestyle
[a-menupicker]: https://developer.apple.com/documentation/swiftui/menupickerstyle
[a-segmentedpicker]: https://developer.apple.com/documentation/swiftui/segmentedpickerstyle
[a-radiopicker]: https://developer.apple.com/documentation/swiftui/radiogrouppickerstyle
[a-textfield]: https://developer.apple.com/documentation/swiftui/textfield
[a-securefield]: https://developer.apple.com/documentation/swiftui/securefield
[a-texteditor]: https://developer.apple.com/documentation/swiftui/texteditor
[a-textview]: https://developer.apple.com/documentation/appkit/nstextview
[a-stepper]: https://developer.apple.com/documentation/swiftui/stepper
[a-slider]: https://developer.apple.com/documentation/swiftui/slider
[a-datepicker]: https://developer.apple.com/documentation/swiftui/datepicker
[a-text]: https://developer.apple.com/documentation/swiftui/text
[a-link]: https://developer.apple.com/documentation/swiftui/link
[a-textselection]: https://developer.apple.com/documentation/swiftui/view/textselection(_:)
[a-commands]: https://developer.apple.com/documentation/swiftui/commands
[a-commandgroup]: https://developer.apple.com/documentation/swiftui/commandgroup
[a-commandmenu]: https://developer.apple.com/documentation/swiftui/commandmenu
[a-contextmenu]: https://developer.apple.com/documentation/swiftui/view/contextmenu(menuitems:)
[a-nsmenu]: https://developer.apple.com/documentation/appkit/nsmenu
[a-menu]: https://developer.apple.com/documentation/swiftui/menu
[a-menuitem]: https://developer.apple.com/documentation/appkit/nsmenuitem
[a-focusedvalue]: https://developer.apple.com/documentation/swiftui/focusedvalue
[a-responder]: https://developer.apple.com/documentation/appkit/nsresponder
[a-focusstate]: https://developer.apple.com/documentation/swiftui/focusstate
[a-onhover]: https://developer.apple.com/documentation/swiftui/view/onhover(perform:)
[a-cursor]: https://developer.apple.com/documentation/appkit/nscursor
[a-transferable]: https://developer.apple.com/documentation/coretransferable/transferable
[a-dragdestination]: https://developer.apple.com/documentation/appkit/nsdraggingdestination
[a-undo]: https://developer.apple.com/documentation/foundation/undomanager
[a-sheet]: https://developer.apple.com/documentation/swiftui/view/sheet(ispresented:ondismiss:content:)
[a-popover]: https://developer.apple.com/documentation/swiftui/view/popover(ispresented:attachmentanchor:arrowedge:content:)
[a-nspopover]: https://developer.apple.com/documentation/appkit/nspopover
[a-alert]: https://developer.apple.com/documentation/swiftui/view/alert(_:ispresented:actions:message:)
[a-nsalert]: https://developer.apple.com/documentation/appkit/nsalert
[a-confirmationdialog]: https://developer.apple.com/documentation/swiftui/view/confirmationdialog(_:ispresented:titlevisibility:actions:message:)
[a-nspanel]: https://developer.apple.com/documentation/appkit/nspanel
[a-fileimporter]: https://developer.apple.com/documentation/swiftui/view/fileimporter(ispresented:allowedcontenttypes:allowsmultipleselection:oncompletion:)
[a-fileexporter]: https://developer.apple.com/documentation/swiftui/view/fileexporter(ispresented:document:contenttype:defaultfilename:oncompletion:)
[a-openpanel]: https://developer.apple.com/documentation/appkit/nsopenpanel
[a-savepanel]: https://developer.apple.com/documentation/appkit/nssavepanel
[a-dismiss]: https://developer.apple.com/documentation/swiftui/dismissaction
[a-settings]: https://developer.apple.com/documentation/swiftui/settings
[a-tabview]: https://developer.apple.com/documentation/swiftui/tabview
[a-photospicker]: https://developer.apple.com/documentation/photosui/photospicker
[a-workspace]: https://developer.apple.com/documentation/appkit/nsworkspace
[a-uttype]: https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct
[a-quicklook]: https://developer.apple.com/documentation/swiftui/view/quicklookpreview(_:)
[a-previewpanel]: https://developer.apple.com/documentation/quicklookui/qlpreviewpanel
[a-videoplayer]: https://developer.apple.com/documentation/avkit/videoplayer
[a-playerview]: https://developer.apple.com/documentation/avkit/avplayerview
[a-sharelink]: https://developer.apple.com/documentation/swiftui/sharelink
[a-sharepicker]: https://developer.apple.com/documentation/appkit/nssharingservicepicker
[a-notificationcenter]: https://developer.apple.com/documentation/usernotifications/unusernotificationcenter
[a-capturedevice]: https://developer.apple.com/documentation/avfoundation/avcapturedevice
[a-unavailable]: https://developer.apple.com/documentation/swiftui/contentunavailableview
[a-progress]: https://developer.apple.com/documentation/swiftui/progressview
[a-smooth]: https://developer.apple.com/documentation/swiftui/animation/smooth
[a-animationvalue]: https://developer.apple.com/documentation/swiftui/view/animation(_:value:)
[a-withanimation]: https://developer.apple.com/documentation/swiftui/withanimation(_:_:)
[a-contenttransition]: https://developer.apple.com/documentation/swiftui/view/contenttransition(_:)
[a-symboleffect]: https://developer.apple.com/documentation/swiftui/view/symboleffect(_:options:value:)
[a-reducemotion]: https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion
[a-transaction]: https://developer.apple.com/documentation/swiftui/transaction
[a-adoptingglass]: https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass
[a-glasscontainer]: https://developer.apple.com/documentation/swiftui/glasseffectcontainer
[a-animations]: https://developer.apple.com/documentation/swiftui/animations
[a-secondaryfill]: https://developer.apple.com/documentation/appkit/nscolor/secondarysystemfill
[a-glassbutton]: https://developer.apple.com/documentation/swiftui/primitivebuttonstyle/glass
[a-glasseffect]: https://developer.apple.com/documentation/swiftui/view/glasseffect(_:in:)
[a-toolbarspacer]: https://developer.apple.com/documentation/swiftui/toolbarspacer
