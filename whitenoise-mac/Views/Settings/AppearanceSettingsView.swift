//
//  AppearanceSettingsView.swift
//  whitenoise-mac
//
//  The Appearance page: how closely White Noise follows the macOS appearance and language.
//

import SwiftUI

struct AppearanceSettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale

    var body: some View {
        @Bindable var workspace = workspace

        // No purpose header: those are for Relays, Profile Keys and Developer Tools only (M-33).
        SettingsScaffold(title: L10n.string("Appearance", locale: locale)) {
            // No footer: System, Light and Dark say what they do.
            SettingsSection {
                Picker(L10n.string("Appearance", locale: locale), selection: $workspace.appearancePreference) {
                    ForEach(AppearancePreference.allCases) { preference in
                        Text(preference.label(in: locale)).tag(preference)
                    }
                }
                .pickerStyle(.segmented)
                .buttonBorderShape(.capsule)  // C15: a capsule, not the native rounded track.
                .wnStateControlTint()
                .accessibilityIdentifier("settings.appearance.mode")
                .settingsSearchTarget(.appearanceMode)
            }

            SettingsSection(
                footer: L10n.string(
                    "System follows your Mac language. Other choices update White Noise immediately.",
                    locale: locale
                )
            ) {
                Picker(L10n.string("Language", locale: locale), selection: $workspace.languagePreference) {
                    ForEach(AppLanguage.pickerChoices) { language in
                        Text(language.displayName(in: locale)).tag(language)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.appearance.language")
                .settingsSearchTarget(.language)
            }

            SettingsSection(
                footer: L10n.string(
                    "Double-click a message to react with this emoji.",
                    locale: locale
                )
            ) {
                DoubleClickReactionRow(
                    emoji: workspace.preferences.doubleClickReaction.emoji,
                    defaults: workspace.preferences.defaults,
                    locale: locale
                ) { emoji in
                    workspace.preferences.doubleClickReaction.setEmoji(emoji)
                }
            }
        }
    }
}

/// Clicking the row opens the standard emoji picker to choose the emoji toggled by double-clicking
/// a confirmed message bubble.
struct DoubleClickReactionRow: View {
    let emoji: String
    let defaults: UserDefaults
    let locale: Locale
    let onSelect: (String) -> Bool

    @State private var isPickerPresented = false

    var body: some View {
        Button {
            isPickerPresented = true
        } label: {
            HStack(spacing: 8) {
                Text(L10n.string("Double-Click Reaction", locale: locale))
                    .foregroundStyle(WNColor.backgroundContentPrimary)

                Spacer(minLength: 0)

                Text(emoji)
                    .font(.title3)
                    .popover(isPresented: $isPickerPresented, arrowEdge: .bottom) {
                        ChatEmojiPicker(defaults: defaults) { selection in
                            guard onSelect(selection) else { return }
                            isPickerPresented = false
                        }
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.string("Double-Click Reaction", locale: locale))
        .accessibilityValue(Text(emoji))
        .accessibilityIdentifier("settings.appearance.doubleClickReaction")
    }
}

#Preview("Double-click reaction row") {
    Form {
        Section {
            DoubleClickReactionRow(
                emoji: "👍",
                defaults: EphemeralUserDefaults(),
                locale: Locale(identifier: "en"),
                onSelect: { _ in true }
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 560)
}

#Preview("Appearance settings – Light") {
    AppearanceSettingsView()
        .environment(WorkspaceState.preview())
        .preferredColorScheme(.light)
        .frame(width: 560, height: 480)
}

#Preview("Appearance settings – Dark") {
    AppearanceSettingsView()
        .environment(WorkspaceState.preview())
        .preferredColorScheme(.dark)
        .frame(width: 560, height: 480)
}
