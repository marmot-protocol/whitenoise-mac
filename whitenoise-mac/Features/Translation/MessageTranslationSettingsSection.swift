import SwiftUI

/// Settings → Preferences → Translation: the language this account's messages are translated into,
/// and whether they are translated without being asked.
/// The list is Apple Translation's; a language not yet on this Mac downloads the first time a
/// message is translated into or from it.
struct MessageTranslationSettingsSection: View {
    /// The picker tag of "Same as App Language"; no language identifier has this form.
    static let followsAppLanguageTag = "follow-app-language"

    @Environment(\.locale) private var locale
    let model: MessageTranslationSettingsViewModel

    var body: some View {
        SettingsSection(
            title: L10n.string("Translation"),
            footer: model.isAvailable
                ? L10n.string(
                    "Choose Translate in a received message's menu. Apple Translation translates on this Mac, and downloads a language the first time it's needed."
                )
                : L10n.string("Translation isn't available on this Mac.")
        ) {
            if model.isAvailable {
                Picker(
                    L10n.string("Translate To"),
                    selection: Binding(
                        get: { Self.selectedTag(in: model) },
                        set: { Self.select($0, in: model) }
                    )
                ) {
                    // The way back to following the app language after an explicit choice.
                    Text(L10n.string("Same as App Language", locale: locale))
                        .tag(Self.followsAppLanguageTag)
                    Divider()
                    if model.chosenLanguage != nil, model.selectedOptionID == nil {
                        // Until the list loads, or for a chosen target the list does not offer,
                        // the current choice still has a row to show.
                        Text(MessageTranslationSettingsViewModel.displayName(for: model.targetLanguage, locale: locale))
                            .tag(model.targetLanguage.minimalIdentifier)
                    }
                    ForEach(model.languages) { option in
                        Text(MessageTranslationSettingsViewModel.displayName(for: option.language, locale: locale))
                            .tag(option.id)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("settings.preferences.translationTarget")

                MessageTranslationLanguageStatusRow(
                    isInstalled: model.languages.first { $0.id == model.selectedOptionID }?.isInstalled)

                if model.saveFailed {
                    Text(L10n.string("Couldn't save the language. Try again.", locale: locale))
                        .foregroundStyle(.secondary)
                }

                WNToggle(
                    isOn: Binding(get: { model.isAutomatic }, set: { model.setAutomatic($0) })
                ) {
                    SettingsToggleLabel(
                        title: L10n.string("Translate Automatically"),
                        subtitle: L10n.string(
                            "Translates received messages in the chats you open, using only languages already on this Mac. You can change this for each chat in Chat Info."
                        )
                    )
                }
                .accessibilityIdentifier("settings.preferences.translateAutomatically")

                if model.automaticSaveFailed {
                    Text(L10n.string("Couldn't save the setting. Try again.", locale: locale))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task {
            await model.loadLanguages(locale: locale)
        }
    }

    /// The picker row for the account's choice: "Same as App Language" while it has none.
    static func selectedTag(in model: MessageTranslationSettingsViewModel) -> String {
        guard model.chosenLanguage != nil else { return followsAppLanguageTag }
        return model.selectedOptionID ?? model.targetLanguage.minimalIdentifier
    }

    static func select(_ tag: String, in model: MessageTranslationSettingsViewModel) {
        if tag == followsAppLanguageTag {
            model.setTargetLanguage(nil)
            return
        }
        guard let option = model.languages.first(where: { $0.id == tag }) else { return }
        model.setTargetLanguage(option.language)
    }
}

/// Whether the chosen language is on this Mac yet.
private struct MessageTranslationLanguageStatusRow: View {
    let isInstalled: Bool?

    var body: some View {
        if let isInstalled {
            LabeledContent(L10n.string("Language")) {
                Text(isInstalled ? L10n.string("On This Mac") : L10n.string("Downloads on first use"))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

final class PreviewTranslationSettingsStore: MessageTranslationSettingsStoring {
    func load(forAccountId accountId: String) throws -> MessageTranslationSettingsRecord? { nil }
    func write(_ settings: MessageTranslationSettingsRecord, forAccountId accountId: String) throws {}
    func remove(forAccountId accountId: String) throws {}
}

#Preview("Translation settings") {
    SettingsScaffold(title: "Preferences") {
        MessageTranslationSettingsSection(
            model: MessageTranslationSettingsViewModel(
                accountId: "preview",
                store: PreviewTranslationSettingsStore(),
                catalog: MessageTranslationLanguageCatalog(
                    supportedLanguages: { ["en", "es", "de", "ja"].map(Locale.Language.init(identifier:)) },
                    isInstalled: { language, _ in language.languageCode?.identifier != "ja" }
                ),
                defaultLanguage: { Locale.Language(identifier: "en") }
            )
        )
    }
    .frame(width: 560, height: 320)
}
