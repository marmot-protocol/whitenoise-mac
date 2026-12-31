import SwiftUI

/// Chat Info → Translate Automatically: whether this chat follows the account's setting or has its
/// own.
struct AutomaticTranslationChatSection: View {
    @Environment(\.locale) private var locale
    let model: MessageTranslationSettingsViewModel
    let groupIdHex: String

    var body: some View {
        Section {
            Picker(
                L10n.string("Translate Automatically", locale: locale),
                selection: Binding(
                    get: { model.automaticMode(forChat: groupIdHex) },
                    set: { model.setAutomaticMode($0, forChat: groupIdHex) }
                )
            ) {
                Text(
                    model.isAutomatic
                        ? L10n.string("Default (On)", locale: locale) : L10n.string("Default (Off)", locale: locale)
                )
                .tag(AutomaticTranslationMode.accountDefault)
                Divider()
                Text(L10n.string("On", locale: locale))
                    .tag(AutomaticTranslationMode.on)
                Text(L10n.string("Off", locale: locale))
                    .tag(AutomaticTranslationMode.off)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("group.details.translateAutomatically")

            if model.automaticSaveFailed {
                Text(L10n.string("Couldn't save the setting. Try again.", locale: locale))
                    .foregroundStyle(.secondary)
            }
        } footer: {
            SettingsFooterText(
                L10n.string(
                    "Uses only languages already on this Mac. To download one, choose Translate in a message's menu.",
                    locale: locale))
        }
    }
}

#Preview("Automatic translation in Chat Info") {
    Form {
        AutomaticTranslationChatSection(
            model: MessageTranslationSettingsViewModel(
                accountId: "preview",
                store: PreviewTranslationSettingsStore(),
                defaultLanguage: { Locale.Language(identifier: "en") }
            ),
            groupIdHex: "group"
        )
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 200)
}
