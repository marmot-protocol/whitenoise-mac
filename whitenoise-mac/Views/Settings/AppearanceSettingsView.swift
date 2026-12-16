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
        }
    }
}

#Preview("Appearance settings") {
    AppearanceSettingsView()
        .environment(WorkspaceState.preview())
        .frame(width: 560, height: 420)
}
