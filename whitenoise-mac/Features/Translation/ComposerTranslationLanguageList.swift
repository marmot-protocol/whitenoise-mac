import Foundation

/// What the composer's language chooser lists for a search: the languages already on this Mac
/// first, then the ones Apple Translation has to download before it can use them.
struct ComposerTranslationLanguageList: Equatable {
    enum Group: Hashable {
        /// Whether these are on this Mac is not known, yet or at all, so nothing is claimed.
        case unknown
        case installed
        case needsDownload
    }

    struct Section: Identifiable, Equatable {
        let group: Group
        let options: [MessageTranslationLanguageOption]

        var id: Group { group }
    }

    /// The groups with a match, in the order shown. Within one, the languages keep their order.
    let sections: [Section]
    /// Whether the check of the languages is over, so the rows are in their final places.
    let isGrouped: Bool
    /// The row Return takes while searching: the first match. Nil when nothing is searched for.
    let bestMatchID: String?

    /// `languages` in the order to show them, filtered to the names `query` is found in. They are
    /// grouped only once the check of them all is over (`isChecked`): grouping as each answer
    /// arrives would move rows under the pointer. One the check could not settle comes first, as it
    /// has no heading and would read as part of the group above it.
    init(languages: [MessageTranslationLanguageOption], isChecked: Bool, query: String, locale: Locale) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = languages.filter { Self.matches($0.language, query: query, locale: locale) }
        isGrouped = isChecked
        let groups: [Section]
        if !isGrouped {
            groups = [Section(group: .unknown, options: matches)]
        } else {
            groups = [
                Section(group: .unknown, options: matches.filter { $0.isInstalled == nil }),
                Section(group: .installed, options: matches.filter { $0.isInstalled == true }),
                Section(group: .needsDownload, options: matches.filter { $0.isInstalled == false }),
            ]
        }
        sections = groups.filter { !$0.options.isEmpty }
        bestMatchID = query.isEmpty ? nil : sections.first?.options.first?.id
    }

    /// Every row from top to bottom, across the groups.
    var options: [MessageTranslationLanguageOption] { sections.flatMap(\.options) }

    /// A language is found by its name in the app's language or in its own ("German", "Deutsch"),
    /// whatever the case or accents.
    private static func matches(_ language: Locale.Language, query: String, locale: Locale) -> Bool {
        guard !query.isEmpty else { return true }
        let ownLocale = Locale(identifier: language.minimalIdentifier)
        return [locale, ownLocale].contains {
            MessageTranslationSettingsViewModel.displayName(for: language, locale: $0)
                .localizedStandardContains(query)
        }
    }
}
