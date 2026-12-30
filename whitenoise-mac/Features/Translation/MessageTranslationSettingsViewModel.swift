import Foundation
import OSLog
import Observation
import Translation

private nonisolated let translationSettingsLogger = Logger(
    subsystem: "com.whitenoise.translation",
    category: "MessageTranslationSettings"
)

/// A language Apple Translation offers, for the Translate To picker.
nonisolated struct MessageTranslationLanguageOption: Identifiable, Equatable, Sendable {
    let language: Locale.Language
    /// Whether the language is already downloaded on this Mac. Nil until checked.
    var isInstalled: Bool?

    var id: String { language.minimalIdentifier }
}

/// What the Mac can tell about Apple Translation, read from the framework. Injected so tests run
/// without it.
struct MessageTranslationLanguageCatalog {
    var supportedLanguages: @MainActor () async -> [Locale.Language]
    /// Whether `language` and `reference` are both installed as translation languages. Apple
    /// answers for a pair only, so the two must be different languages.
    var isInstalled: @MainActor (_ language: Locale.Language, _ reference: Locale.Language) async -> Bool
    /// The languages the person reads, likely among the downloaded ones.
    var preferredLanguages: @MainActor () -> [Locale.Language] = {
        Locale.preferredLanguages.map(Locale.Language.init(identifier:))
    }

    static let live = MessageTranslationLanguageCatalog(
        supportedLanguages: { await LanguageAvailability().supportedLanguages },
        isInstalled: { language, reference in
            await LanguageAvailability().status(from: reference, to: language) == .installed
        }
    )

    /// Two languages, both on the Mac, answered without the framework.
    static let fixed = MessageTranslationLanguageCatalog(
        supportedLanguages: { ["en", "es"].map(Locale.Language.init(identifier:)) },
        isInstalled: { _, _ in true }
    )

    /// `live`, except under a test run, where every account scope a test starts would otherwise ask
    /// the real Translation framework (slow, and different on every Mac): there it is `fixed`, as
    /// `AppPreferencesStore.makeDefaultForCurrentProcess()` keeps tests off the real defaults.
    static var forCurrentProcess: MessageTranslationLanguageCatalog {
        AppLaunchConfiguration.isRunningUnderTest ? .fixed : .live
    }
}

/// Whether one chat's received messages are translated automatically: as the account's setting says,
/// or always on or off whatever it says.
nonisolated enum AutomaticTranslationMode: Hashable, Sendable {
    case accountDefault
    case on
    case off
}

/// The account's translation choices: which language messages are translated into, whether they are
/// translated without being asked, and whether Apple Translation exists here at all. Lives on
/// `AccountScope`, so switching accounts swaps it.
@MainActor
@Observable
final class MessageTranslationSettingsViewModel {
    /// The language messages are translated into.
    private(set) var targetLanguage: Locale.Language
    /// The language the account explicitly chose, or nil while it follows the app language.
    private(set) var chosenLanguage: Locale.Language?
    /// Whether Apple Translation offers any language on this Mac. Some regions ship without it;
    /// Translate is then left out of the menus rather than offered as a dead end. Assumed until
    /// checked, and checked once.
    private(set) var isAvailable = true
    /// The picker's languages, sorted by their names in the app language. Empty until loaded.
    private(set) var languages: [MessageTranslationLanguageOption] = []
    /// The last choice could not be saved, so it did not take effect. Cleared by the next choice
    /// that saves.
    private(set) var saveFailed = false
    /// Whether received messages are translated without being asked, in chats that follow the
    /// account. Off until turned on.
    private(set) var isAutomatic = false
    /// The last automatic choice, the account's or a chat's, could not be saved and did not take
    /// effect. Cleared by the next one that saves.
    private(set) var automaticSaveFailed = false
    private var automaticByChat: [String: Bool] = [:]
    /// The language the person last translated a draft into, in any chat of this account, so the
    /// composer offers it again. Kept for the account's session only: what someone writes in is
    /// chosen per conversation, not set once in Preferences.
    private(set) var composerTargetLanguage: Locale.Language?

    /// Called after the target changes, so every open conversation can drop translations made for
    /// the old one.
    @ObservationIgnored var targetDidChange: (@MainActor (Locale.Language) -> Void)?
    /// Called after an automatic choice changes, so every open conversation starts or stops.
    @ObservationIgnored var automaticDidChange: (@MainActor () -> Void)?

    @ObservationIgnored private let accountId: String
    @ObservationIgnored private let store: any MessageTranslationSettingsStoring
    @ObservationIgnored private let catalog: MessageTranslationLanguageCatalog
    @ObservationIgnored private let defaultLanguage: @MainActor () -> Locale.Language
    @ObservationIgnored private var availabilityTask: Task<Void, Never>?

    init(
        accountId: String,
        store: any MessageTranslationSettingsStoring,
        catalog: MessageTranslationLanguageCatalog? = nil,
        defaultLanguage: @escaping @MainActor () -> Locale.Language = {
            MessageTranslationSettingsViewModel.appLanguage()
        }
    ) {
        self.accountId = accountId
        self.store = store
        self.catalog = catalog ?? .forCurrentProcess
        self.defaultLanguage = defaultLanguage
        var record = MessageTranslationSettingsRecord()
        do {
            record = try store.load(forAccountId: accountId) ?? record
        } catch {
            translationSettingsLogger.error(
                "Failed to read translation settings: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
        let chosen = record.targetLanguage.map(Locale.Language.init(identifier:))
        chosenLanguage = chosen
        targetLanguage = chosen ?? defaultLanguage()
        isAutomatic = record.isAutomatic
        automaticByChat = record.automaticByChat
    }

    /// The app language, else the Mac's first preferred language.
    static func appLanguage() -> Locale.Language {
        if AppLanguage.currentLocale.language.languageCode != nil {
            return AppLanguage.currentLocale.language
        }
        return Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
    }

    /// Chooses the target language and keeps it for this account. Nil follows the app language.
    /// Takes effect only once saved: a choice that could not be saved leaves the previous one in
    /// place, open conversations untouched, and `saveFailed` set for the section to say so, rather
    /// than a choice that silently reverts at the next launch.
    func setTargetLanguage(_ language: Locale.Language?) {
        do {
            try store.update(forAccountId: accountId) { $0.targetLanguage = language?.minimalIdentifier }
        } catch {
            translationSettingsLogger.error(
                "Failed to write translation settings: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            saveFailed = true
            return
        }
        saveFailed = false
        chosenLanguage = language
        let resolved = language ?? defaultLanguage()
        guard resolved.minimalIdentifier != targetLanguage.minimalIdentifier else { return }
        targetLanguage = resolved
        targetDidChange?(resolved)
    }

    /// Whether a chat's received messages are translated without being asked.
    func isAutomatic(inChat groupIdHex: String) -> Bool {
        automaticByChat[groupIdHex] ?? isAutomatic
    }

    func automaticMode(forChat groupIdHex: String) -> AutomaticTranslationMode {
        switch automaticByChat[groupIdHex] {
        case nil: .accountDefault
        case true?: .on
        case false?: .off
        }
    }

    /// Turns automatic translation on or off for every chat with no choice of its own. Like the
    /// target language, it takes effect only once saved.
    func setAutomatic(_ isOn: Bool) {
        guard saveAutomatic({ $0.isAutomatic = isOn }) else { return }
        isAutomatic = isOn
        automaticDidChange?()
    }

    func setAutomaticMode(_ mode: AutomaticTranslationMode, forChat groupIdHex: String) {
        let choice: Bool? =
            switch mode {
            case .accountDefault: nil
            case .on: true
            case .off: false
            }
        guard saveAutomatic({ $0.automaticByChat[groupIdHex] = choice }) else { return }
        automaticByChat[groupIdHex] = choice
        automaticDidChange?()
    }

    /// MDK replaced a chat, and its stored choice has moved to the new one: the copy here follows.
    func chatWasReplaced(_ oldGroupIdHex: String, by newGroupIdHex: String) {
        var record = MessageTranslationSettingsRecord(automaticByChat: automaticByChat)
        record.moveChat(from: oldGroupIdHex, to: newGroupIdHex)
        guard record.automaticByChat != automaticByChat else { return }
        automaticByChat = record.automaticByChat
        automaticDidChange?()
    }

    private func saveAutomatic(_ change: (inout MessageTranslationSettingsRecord) -> Void) -> Bool {
        do {
            try store.update(forAccountId: accountId, change)
            automaticSaveFailed = false
        } catch {
            translationSettingsLogger.error(
                "Failed to write automatic translation settings: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            automaticSaveFailed = true
        }
        return !automaticSaveFailed
    }

    /// Remembers the language a draft was last translated into.
    func rememberComposerTarget(_ language: Locale.Language) {
        composerTargetLanguage = language
    }

    /// The app language changed. A target that follows it moves with it, and open conversations
    /// drop what they translated into the old one; an explicit choice stays.
    func appLanguageDidChange() {
        guard chosenLanguage == nil else { return }
        let resolved = defaultLanguage()
        guard resolved.minimalIdentifier != targetLanguage.minimalIdentifier else { return }
        targetLanguage = resolved
        targetDidChange?(resolved)
    }

    /// The picker option the target matches: the exact language, else the first one with the same
    /// language and script (an app language of `es` selects `es-ES`).
    var selectedOptionID: String? {
        if let exact = languages.first(where: { $0.id == targetLanguage.minimalIdentifier }) { return exact.id }
        return languages.first { MessageLanguageDetection.isSameLanguage($0.language, targetLanguage) }?.id
    }

    /// Checks once whether Apple Translation offers any language here. Owned by the scope's
    /// lifetime; a second call while the first runs or after it finished does nothing.
    func refreshAvailabilityIfNeeded() {
        guard availabilityTask == nil else { return }
        availabilityTask = Task { [weak self, catalog] in
            let supported = await catalog.supportedLanguages()
            guard !Task.isCancelled else { return }
            self?.isAvailable = !supported.isEmpty
        }
    }

    /// Reads the picker's languages and which of them are installed.
    func loadLanguages(locale: Locale = AppLanguage.currentLocale) async {
        let supported = await catalog.supportedLanguages()
        guard !Task.isCancelled else { return }
        isAvailable = !supported.isEmpty
        // What an earlier load learned about installs stays until checked again, so reopening
        // Preferences does not blank the language status row.
        let known = Dictionary(languages.map { ($0.id, $0.isInstalled) }, uniquingKeysWith: { first, _ in first })
        var options = Self.uniqued(supported).map {
            MessageTranslationLanguageOption(language: $0, isInstalled: known[$0.minimalIdentifier] ?? nil)
        }
        options.sort {
            Self.displayName(for: $0.language, locale: locale)
                .localizedStandardCompare(Self.displayName(for: $1.language, locale: locale)) == .orderedAscending
        }
        languages = options
        let references = installReferences(offered: options.map(\.language))
        var installed: [Locale.Language] = []
        var unanswered: [MessageTranslationLanguageOption] = []
        for option in options {
            let others = references.filter { !MessageLanguageDetection.isSameLanguage($0, option.language) }
            let isInstalled = await isInstalled(option.language, withAnyOf: others)
            guard !Task.isCancelled else { return }
            if isInstalled {
                installed.append(option.language)
            } else if others.count < references.count {
                unanswered.append(option)
                continue
            }
            setInstalled(isInstalled, for: option.id)
        }
        // A reference cannot be asked about itself, so the others may not settle it: English on a
        // Mac that prefers only English. A language now known to be installed does.
        for option in unanswered {
            let other = installed.first { !MessageLanguageDetection.isSameLanguage($0, option.language) }
            let isInstalled = await isInstalled(option.language, withAnyOf: other.map { [$0] } ?? [])
            guard !Task.isCancelled else { return }
            setInstalled(isInstalled, for: option.id)
        }
    }

    /// The languages to ask about the others with: the app's, English and the person's preferred
    /// ones. One is not enough, as a pair counts as installed only when both its languages are, and
    /// every pair is far too slow. Each is the language Apple Translation offers for it, because a
    /// regional one it does not list (`es-CL`) is never installed even when `es` is.
    private func installReferences(offered: [Locale.Language]) -> [Locale.Language] {
        let candidates = [defaultLanguage(), Locale.Language(identifier: "en")] + catalog.preferredLanguages()
        return Self.uniqued(candidates.compactMap { Self.offeredLanguage(for: $0, in: offered) })
    }

    /// The language Apple Translation offers for `candidate`: itself, the one without its region, or
    /// another region's.
    private static func offeredLanguage(
        for candidate: Locale.Language, in offered: [Locale.Language]
    ) -> Locale.Language? {
        let regionless = Locale.Language(
            languageCode: candidate.languageCode,
            script: Locale.Language(identifier: candidate.maximalIdentifier).script)
        return offered.first { $0.minimalIdentifier == candidate.minimalIdentifier }
            ?? offered.first { $0.minimalIdentifier == regionless.minimalIdentifier }
            ?? offered.first { MessageLanguageDetection.isSameLanguage($0, candidate) }
    }

    /// Whether `language` is on this Mac now, whatever the picker's list last read: together with
    /// `other` when given, else with any language the person is likely to have.
    func isInstalled(_ language: Locale.Language, with other: Locale.Language?) async -> Bool {
        let offered = Self.uniqued(await catalog.supportedLanguages())
        let language = Self.offeredLanguage(for: language, in: offered) ?? language
        let references =
            other.map { [Self.offeredLanguage(for: $0, in: offered) ?? $0] }
            ?? installReferences(offered: offered)
        let isOther = { !MessageLanguageDetection.isSameLanguage($0, language) }
        let others = references.filter(isOther)
        // English on a Mac that prefers only English has no reference left: any other language will do.
        return await isInstalled(language, withAnyOf: others.isEmpty ? offered.filter(isOther) : others)
    }

    /// Stops at the first reference that says yes.
    private func isInstalled(
        _ language: Locale.Language, withAnyOf references: [Locale.Language]
    ) async -> Bool {
        for reference in references {
            guard !Task.isCancelled else { return false }
            if await catalog.isInstalled(language, reference) { return true }
        }
        return false
    }

    private func setInstalled(_ isInstalled: Bool, for id: String) {
        guard let index = languages.firstIndex(where: { $0.id == id }) else { return }
        languages[index].isInstalled = isInstalled
    }

    func stop() {
        availabilityTask?.cancel()
    }

    private static func uniqued(_ languages: [Locale.Language]) -> [Locale.Language] {
        var seen: Set<String> = []
        return languages.filter { seen.insert($0.minimalIdentifier).inserted }
    }

    /// A language's name in `locale`, falling back to its identifier.
    static func displayName(for language: Locale.Language, locale: Locale = AppLanguage.currentLocale) -> String {
        locale.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
    }
}
