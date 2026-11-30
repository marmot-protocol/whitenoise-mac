# White Noise Mac components

Check this list before building a control, and reuse the component instead of a custom look-alike.
Paths are relative to `whitenoise-mac/`. The rules for each role live in
[the patterns guide](../../../docs/macos-ui-patterns.md); IDs such as C01 or F04 point there.
Before reusing a component, confirm it exists on your branch: this list follows `develop`.

## One component per role

A screen never mixes two answers for the same role.

| Role | Component |
| --- | --- |
| Primary action | `.wnPrimaryButtonStyle()`, one per context (C01) |
| Secondary action | `.wnSecondaryButtonStyle()` (C02) |
| Confirmed destructive action | `.wnDestructiveButtonStyle()` with `role: .destructive` (C04) |
| Button pair shape | `.wnButtonShape(_:)` on the container |
| Copy | `CopyToClipboardButton`; public identifiers: `WNCopyCard` |
| Text input | `WNInput` (C10) |
| Search | sidebar and sheets: `MessagesSearchField`; pickers: `PickerSearchField` (N08, C13) |
| On/off | `WNToggle`: `.switch` for independent rows, `.checkbox` for option lists (C06) |
| Pick one value | `Picker(.menu)`, `.radioGroup` or `.segmented`, as C07–C09 say |
| Settings page / group | `SettingsScaffold` / `SettingsSection` (G01) |
| Settings value / link / note | `SettingsValueRow` / `SettingsNavigationRow` / `SettingsFooterText` |
| Chat info row / destructive row | `DetailsDisclosureRow` / `DetailsDestructiveRow` (S05, S07) |
| Inline notice | `WNCallout`; above the composer: `ComposerNotice` (E07) |
| Empty, no results | `ContentUnavailableView` in the sidebar and detail (N08, E01); `WNEmptyStateView` in other small panes |
| Avatar | `AvatarView`, sizes from `MessagesLayout` |
| Shared sizes | `MessagesLayout`; never parallel constants |

## Buttons

| Component | Use it for | Notes | Path |
| --- | --- | --- | --- |
| `.wnPrimaryButtonStyle()` | The one dominant action: Save, Continue, Create. Native `.borderedProminent`, monochrome. | One per context; no glass in grouped content. | `Views/WNButtonMetrics.swift` |
| `WNPrimaryButton(size:)` | A primary button with `.small`/`.medium`/`.large` size. | Label font still comes from legacy `WNTextStyle`. | `Views/WNPrimaryButton.swift` |
| `.wnSecondaryButtonStyle()` | Cancel, Edit, Copy, Choose File and similar content actions. Native neutral `.bordered`. | The Mac twin of iOS `WNGrayButton`. | `Views/WNButtonMetrics.swift` |
| `.wnDestructiveButtonStyle()` | Confirmed irreversible actions. | Pair with `Button(role: .destructive)`; never the Return default. | `Views/WNButtonMetrics.swift` |
| `.wnButtonShape(_:)` / `WNButtonMetrics` | `.rounded`, `.capsule` or `.circle`, set once on a pane or row so paired buttons and fields match. | Set it on the container. macOS 15.6 falls back to native geometry. | `Views/WNButtonMetrics.swift` |
| `OnboardingActionButton` / `.onboardingActionTier(_:)` | Full-width primary or secondary actions on onboarding panes. | Onboarding only. | `Views/Onboarding/OnboardingActionButton.swift` |
| `GlassCircleCloseButton` | The close ✕ or back ‹ in column chrome (Shared Media, pushed panes). | Not in sheets (P01 uses footer buttons) or onboarding (S08), not for content actions. | `Views/MessengerDesign.swift` |
| `.nativeGlassButtonStyle()` / `.nativeGlassCircleButtonStyle()` | Floating controls: glass on macOS 26, `.bordered` on 15.6. | Never inside cards or forms (F03). | `Views/MessengerDesign.swift` |
| `MessagesCircleControlBackground` | The disc behind header icon controls. | Not inside the composer field: its controls are plain symbols (T08). | `Views/MessengerDesign.swift` |
| `CopyToClipboardButton` / `CopyConfirmation` | Any copy action; the glyph flips to a checkmark briefly (E05). | `concealed` defaults to true for messenger content. | `Views/CopyToClipboardButton.swift` |

## Inputs

| Component | Use it for | Notes | Path |
| --- | --- | --- | --- |
| `WNInput` | A labeled text field or area: label above, filled box, validation message below, trailing accessory. | The filled field for cards (C10). Not for search. | `Views/WNInput.swift` |
| `OnboardingKeyField` | The private-key field with reveal and paste-or-clear. | Key entry only. | `Views/Onboarding/OnboardingKeyField.swift` |
| `WNToggle` | Boolean settings: `.switch` or `.checkbox`. | Use it instead of a raw `Toggle`. | `Views/WNToggle.swift` |
| `WNSelectRow` | Legacy iOS-style checkmark rows. | Don't adopt in new work: use `Picker(.menu)`, `.radioGroup` or segmented (C07–C09). | `Views/WNSelect.swift` |
| `MessagesSearchField` | The search capsule in the sidebar and in sheets (Add Members, New Chat). | | `Views/MessengerDesign.swift` |
| `PickerSearchField` / `.pickerEscapeHandler` | Search in the emoji, GIF, emoji-set and sticker pickers. | Escape belongs to the enclosing picker (C13). | `Views/PickerSearchField.swift` |

## Containers

| Component | Use it for | Notes | Path |
| --- | --- | --- | --- |
| `SettingsScaffold` | A settings page: header, grouped `Form`, error section, optional back route. | The default for any settings page. | `Views/Settings/SettingsScaffolds.swift` |
| `SettingsStackScaffold` | A settings page with custom layout in a scrolling column. | Only when Form rows can't express the page. | `Views/Settings/SettingsScaffolds.swift` |
| `SettingsSection` | One question per group, title above, footer note outside the card. | Instead of `Section` plus a bare `Text`. | `Views/Settings/SettingsGroupedForm.swift` |
| `SettingsPanelView` | The settings router, one case per `SettingsPage`. | Add new pages here. | `Views/Settings/SettingsPanelView.swift` |
| `WNCallout` / `WNCalloutIntent` | An inline notice with title and detail. | Neutral unless the state is an error. Not for transient feedback. | `Views/WNCallout.swift` |
| `WNCopyCard` (`.card` / `.pill`) | A public identifier (npub) that copies on click. | Built on `CopyToClipboardButton`. | `Views/WNCopyCard.swift` |
| `ProfilePrivacyNote` | The "profile is public" note above the Name field. | Sign Up, setup and Settings › Profile. | `Views/ProfilePrivacyNote.swift` |
| `GlassCapsuleBackground` | The flat pill behind reaction chips. | Not behind day headers or system messages (T12). | `Views/MessengerDesign.swift` |
| `.wnFloatingGlass(in:)` | Floating chrome: glass on macOS 26, material on 15.6. | Not for content surfaces. | `Views/MessengerDesign.swift` |
| `Messages*Background` / `LiquidGlassBackground` / `GlassFill` | Window, transcript, header and composer surfaces. | Shell chrome only. | `Views/MessengerDesign.swift` |
| `.glassCard()` / `GlassRoundedBackground` | Legacy material card. | Don't adopt; prefer a Form section or `GroupBox` (F03). | `Views/MessengerDesign.swift` |

## Rows

| Component | Use it for | Notes | Path |
| --- | --- | --- | --- |
| `SettingsValueRow` | A read-only name and value, with `monospaced`, `truncatesMiddle` and `isSelectable` (G02). | Editable values use real inputs. | `Views/Settings/SettingsGroupedForm.swift` |
| `SettingsNavigationRow` | A row that opens a nested settings page. | | `Views/Settings/SettingsGroupedForm.swift` |
| `SettingsFooterText` / `SettingsVersionFooter` | The note under a group; the closing version line. | | `Views/Settings/SettingsGroupedForm.swift` |
| `DetailsDisclosureRow` | A chat info row with name, current value and chevron; `action: nil` is read-only. | Navigation or chooser rows, not expanders (G04). | `Views/GroupDetails/DetailsDisclosureRow.swift` |
| `DetailsDestructiveRow` | A terminal red row (Leave, Delete Local). Supports `isInProgress`. | Keep the confirmation flow. | `Views/GroupDetails/DetailsDestructiveRow.swift` |
| `AvatarView` / `AvatarChromeModifier` | Initials or photo avatar; colors from `AvatarPalette`. | Don't recolor: the hashing matches the other clients. | `Views/MessengerDesign.swift` |
| `ChatAvatarPinBadge` | The pin mark on a pinned chat's avatar. | | `Views/MessengerDesign.swift` |
| `ChatListSelectionMark` / `ChatListSelectionIndicator` | The chat-row check in selection mode. | Keep the batch-selection model (N03, K10). | `Views/ChatListSelectionIndicator.swift` |
| `UnreadMessagesDivider` | The "New messages" rule in the transcript. | Placed by the transcript. | `Views/UnreadMessagesDivider.swift` |
| `GlassSeparator` | The hairline between custom regions. | Let List and Form draw their own (G06). | `Views/MessengerDesign.swift` |

## Feedback

| Component | Use it for | Notes | Path |
| --- | --- | --- | --- |
| `WNEmptyStateView` | Empty states in small panes that aren't the sidebar or detail. | Sidebar no-results and the detail use `ContentUnavailableView` (N08, E01). | `Views/WNEmptyStateView.swift` |
| `SettingsStatusNote` | The one-line result of a settings action. | Blocking errors use the scaffold's error section. | `Views/Settings/SettingsGroupedForm.swift` |
| `ComposerNotice` | A persistent notice above the composer, with optional action and dismiss. | Composer only. | `Views/ComposerNotice.swift` |
| `CatchingUpLabel` / `AccountCatchingUpRow` | A spinner and line while history is still loading. | Don't fake progress. | `Views/RecoveryStatusViews.swift` |

## Color and type

| Component | Use it for | Notes | Path |
| --- | --- | --- | --- |
| `WNColor` | SwiftUI semantic tokens: `fill*`, `fillContent*`, `border*`, `intention*`, `textPrimary`, `statusError`, `switchOnTint`. | Pair each background with its content token. Never branch on `colorScheme`. | `Views/Palette/WNColor.swift` |
| `WNNSColor` / `NSColor.wnDynamic` | AppKit twins for the transcript and text views. | Same names as `WNColor`. | `Views/Palette/WNNSColor.swift`, `Views/Palette/NSColor+WNDynamic.swift` |
| `WNAccentColorSet` | Identity hues for avatars and mentions. | Not app theming (F01). | `Views/Palette/WNAccentColorSet.swift` |
| `MessagesPalette` / `MessageBubblePolarity` / `MessageEmbeddedCardPalette` / `AttachmentRowPalette` | Bubble fills and everything drawn on them. | Take bubble content colors only from these. | `Views/MessengerDesign.swift` |
| `MessageTypography` | Fonts for message body, sender, footer, quote and day divider. | Transcript only. | `Views/MessengerDesign.swift` |
| `SearchMatchHighlightStyle` | The find highlight in the transcript's Find. | Not for sidebar results: they use bold primary text (N08). | `Views/SearchMatchHighlightStyle.swift` |
| `WNTextStyle` / `.wnFont(_:)` / `WNNSFont` | Legacy fixed type ladder. | Don't use in new code; use semantic `Font` styles (F04). | `Views/Palette/WNTextStyle.swift`, `Views/Palette/View+WNFont.swift`, `Views/Palette/WNNSFont.swift` |
| `WNColor.background*`, `WNColorRamp`, `MessagesType` | Legacy palette pieces. | Don't adopt in new code. | `Views/Palette/`, `Views/MessengerDesign.swift` |

## Other

| Component | Use it for | Path |
| --- | --- | --- |
| `MessagesLayout` | Shared metrics: titlebar clearance, avatar sizes, circle controls. | `Views/MessengerDesign.swift` |
| `MessageBubbleShape` | The bubble outline. | `Views/MessengerDesign.swift` |
| `ZoomableMediaImage` | Image viewer with zoom and pan. | `Views/ZoomableImageView.swift` |
| `.sidebarTitlebarClearance()` | Keeps sidebar content clear of the traffic lights. | `Views/WindowTitlebarClearance.swift` |
| `.menuLabelIcons()` | Shows title and icon for `Label`s in menus. | `Views/MessengerDesign.swift` |

## Not on `develop` yet

The guide names these; they arrive with the Mac redesign branches. Don't rebuild them separately.

| Component | Role | Guide |
| --- | --- | --- |
| `WNBadge` | Unread counts (prominent) and status words (neutral), the iOS badge look | T01 |
| `.capsuleFocusHalo(_:)` | The soft focus halo on capsule fields | C10 |
| `ChatAvatarSelectionBadge` | The check on a picked row's avatar (batch selection, New Group) | K10, N10 |
| `SplitColumnThicknessPin` | Pins a split-view column's width in AppKit | N02 |
