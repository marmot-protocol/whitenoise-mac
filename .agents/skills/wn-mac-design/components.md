# White Noise Mac components

Check this list before building a control, and reuse the component instead of a custom look-alike. A
screen never mixes two answers for the same role. The rules for each role live in
[the patterns guide](../../../docs/macos-ui-patterns.md); IDs such as C01 or F04 point there.

This is a short list of roles that more than one screen shares, not an inventory. For a piece that
belongs to one place (the transcript, the composer, a setup step), look in that screen's folder. When
a change adds, replaces, renames or removes the component for a role, update its row in the same PR.
Paths are relative to `whitenoise-mac/`.

## Buttons

| For | Use | Path |
| --- | --- | --- |
| The one main action: Save, Continue, Create | `.wnPrimaryButtonStyle()`, one per context (C01) | `Views/WNButtonMetrics.swift` |
| Any other content action: Cancel, Edit, Choose File | `.wnSecondaryButtonStyle()` (C02) | `Views/WNButtonMetrics.swift` |
| A confirmed irreversible action | `.wnDestructiveButtonStyle()` with `role: .destructive`, never the Return default (C04) | `Views/WNButtonMetrics.swift` |
| A sheet's footer buttons | `.wnSheetFooterButtons()` on the row | `Views/WNButtonMetrics.swift` |
| A text button in a Settings row | `.wnSettingsRowButton()` | `Views/WNButtonMetrics.swift` |
| A shape other than the default capsule | `.wnButtonShape(_:)` on the container, never on one button of a pair (C15) | `Views/WNButtonMetrics.swift` |
| Full-width onboarding actions | `OnboardingActionButton` | `Views/Onboarding/OnboardingActionButton.swift` |
| Close ✕ or Back ‹ in a sheet, card or pushed pane | `GlassCircleCloseButton` (M-136, S08); not for content actions | `Views/MessengerDesign.swift` |
| Copy | `CopyToClipboardButton`, which confirms in place (E05) | `Views/CopyToClipboardButton.swift` |

## Fields and choices

| For | Use | Path |
| --- | --- | --- |
| A regular text or secure field | `.wnRoundedField()` (C15, M-142) | `Views/WNRoundedField.swift` |
| Onboarding's large fields | `WNInput` (C10, C15) | `Views/WNInput.swift` |
| A public key or link with its actions | A rounded field with regular text and a copy icon (C15, S02), except the key pill under the name in Chat Info and profiles (S05, S06) | |
| Search in the sidebar | `SidebarSearchField` (N08) | `Features/ChatList/SidebarSearchField.swift` |
| Search in a pane, a sheet or the transcript's Find | `MessagesSearchField` | `Views/MessengerDesign.swift` |
| Search in the emoji, GIF and sticker pickers | `PickerSearchField` with `.pickerEscapeHandler` (C13) | `Views/PickerSearchField.swift` |
| A typed confirmation, as in Delete Profile | `.wnPillField(.drawn)` (S07, M-145) | `Views/WNPillField.swift` |
| On/off | `WNToggle`: `.switch` for independent rows, `.checkbox` for option lists (C06) | `Views/WNToggle.swift` |
| Pick one value | Native `Picker`: `.menu`, `.radioGroup` or `.segmented` (C07–C09) | |

## Settings and Chat Info

| For | Use | Path |
| --- | --- | --- |
| A Settings page | `SettingsScaffold`, with a case in `SettingsPanelView` | `Views/Settings/SettingsScaffolds.swift`, `Views/Settings/SettingsPanelView.swift` |
| A group of rows | `SettingsSection`: title above, note below (G01) | `Views/Settings/SettingsGroupedForm.swift` |
| A read-only name and value | `SettingsValueRow` (G02), without `monospaced` (M-133) | `Views/Settings/SettingsGroupedForm.swift` |
| A row that opens another Settings page | `SettingsNavigationRow` | `Views/Settings/SettingsGroupedForm.swift` |
| A row that opens a web page or Mail | `SettingsLinkRow` | `Views/Settings/SettingsLinkRow.swift` |
| A switch's label | `SettingsToggleLabel` | `Views/Settings/SettingsToggleLabel.swift` |
| A button's label while it works | `SettingsBusyLabel` | `Views/Settings/PrivacySecuritySettingsView.swift` |
| A note under a group | `SettingsFooterText` | `Views/Settings/SettingsGroupedForm.swift` |
| The result of an action | `SettingsStatusNote` | `Views/Settings/SettingsGroupedForm.swift` |
| An error | `SettingsErrorView`; `SettingsRetryRow` when a group couldn't be read | `Views/Settings/SettingsScaffolds.swift`, `Views/Settings/SettingsGroupedForm.swift` |
| A control people can find in Settings search | `.settingsSearchTarget(_:)` | `Features/Settings/SettingsSearchTargetModifier.swift` |
| A Chat Info row that opens something | `DetailsDisclosureRow` (S05) | `Views/GroupDetails/DetailsDisclosureRow.swift` |
| A red row at the end of Chat Info | `DetailsDestructiveRow`, with its confirmation (S07) | `Views/GroupDetails/DetailsDestructiveRow.swift` |

## Sheets, alerts and onboarding

| For | Use | Path |
| --- | --- | --- |
| Long content between a sheet's header and buttons | `FittedSheetScrollView` | `Views/FittedSheetScrollView.swift` |
| A sheet with text fields | `.opensWithoutFieldFocus()` (M-31) | `Views/SheetInitialFocus.swift` |
| An alert where Return must not pick an answer | `.noDefaultConfirmation(…)` | `Views/NoDefaultConfirmation.swift` |
| An onboarding or account setup pane | `OnboardingScaffold` inside `OnboardingCard` (S08, M-230) | `Views/Onboarding/OnboardingScaffold.swift`, `Views/Onboarding/OnboardingCard.swift` |
| The message under an onboarding field | `OnboardingMessageLine` | `Views/Onboarding/OnboardingMessageLine.swift` |
| Where a setup step stands | `AccountSetupCallout` | `Views/Onboarding/AccountSetupStepScreen.swift` |

## Notices, empty states and badges

| For | Use | Path |
| --- | --- | --- |
| An inline notice | `WNCallout` in the sidebar or `WNInlineCallout` when the host supplies the background and insets (E07) | `Views/WNCallout.swift` |
| A notice above the composer | `ComposerNotice` | `Views/ComposerNotice.swift` |
| Nothing here, or no results | `ContentUnavailableView` in the sidebar and detail (N08, E01); `WNEmptyStateView` in other small panes | `Views/WNEmptyStateView.swift` |
| History still loading | `AccountCatchingUpRow` | `Views/RecoveryStatusViews.swift` |
| A count or short state beside a title | `WNBadge` | `Views/WNBadge.swift` |

## People and pictures

| For | Use | Path |
| --- | --- | --- |
| An avatar | `ProfileImageAvatarView`, or `AvatarView` for initials alone. Sizes come from `MessagesLayout`; don't recolor the initials, their colors match the other apps | `Views/ProfileImageAvatarView.swift`, `Views/MessengerDesign.swift` |
| Choosing a profile photo or removing a draft photo | `ProfileImageSourceMenu` for Settings and Sign Up. Setup Profile uses the same `ProfileImageSourcePullDown` for Change Photo with only file and removal actions (S04, M-228). | `Views/Settings/ProfileImageSourceMenu.swift` |
| Finding a picture on the web | `WebImageSearchSheet` | `Features/WebImageSearch/WebImageSearchSheet.swift` |
| Cropping an avatar | `.avatarCropSheet(…)` | `Features/AvatarCrop/AvatarCropSheet.swift` |
| The "your profile is public" note | `ProfilePrivacyNote` (S04, S08) | `Views/ProfilePrivacyNote.swift` |

## Color, type and size

| For | Use | Path |
| --- | --- | --- |
| Color | `WNColor`, or `WNNSColor` in AppKit. Pair a fill with its content color; never branch on `colorScheme` (F02) | `Views/Palette/WNColor.swift`, `Views/Palette/WNNSColor.swift` |
| Anything drawn on a message bubble | `MessageBubblePolarity` | `Views/MessengerDesign.swift` |
| Text | Apple's semantic `Font` styles (F04); `MessageTypography` in the transcript | `Views/MessengerDesign.swift` |
| Floating controls over content | `.wnFloatingGlass(in:)` (F03); never on content | `Views/MessengerDesign.swift` |
| Shared sizes | `MessagesLayout`; never parallel constants | `Views/MessengerDesign.swift` |
| Icons beside menu titles | `.menuLabelIcons()` | `Views/MessengerDesign.swift` |

## Don't use in new work

| Old | Use instead |
| --- | --- |
| `WNPrimaryButton` | `.wnPrimaryButtonStyle()` |
| `WNCopyCard`, except the key pill in Chat Info and profiles (S05, S06) | A rounded field with a copy icon (C15) |
| `WNTextStyle`, `.wnFont(_:)` | Semantic `Font` styles (F04) |
| `WNColor.background*`, `WNColorRamp` | The other `WNColor` roles (F02) |
