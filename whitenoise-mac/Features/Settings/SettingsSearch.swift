//
//  SettingsSearch.swift
//  whitenoise-mac
//
//  Settings search (#1326): a fixed index of the Settings pages and the controls on them, each
//  named by the catalog key of the label the page already shows plus a catalog key holding a few
//  synonyms in the reader's language. The index holds nothing else — no profile name, relay, device
//  or other value read from the account — so searching never reads or reveals account data.
//

import Foundation

/// A control on a settings page that a search result can reveal. The page marks the control with
/// `.settingsSearchTarget(_:)`; the raw value is only an identity, never shown.
nonisolated enum SettingsSearchTarget: String, Hashable, Sendable, CaseIterable {
    case profileName
    case profileAbout
    case nostrAddress
    case publicKey
    case backUpPrivateKey
    case remoteSigner
    case addDevice
    case linkThisMac
    case localNotifications
    case notificationPreview
    case appearanceMode
    case language
    case appLock
    case remoteGIFs
    case stickers
    case linkPreviews
    case usageSharing
    case groupDiagnosticLogs
    case eraseAppData
    case blockedUsers
    case downloadFolder
    case alwaysAskWhereToSave
    case downloadStorageLimit
    case keepDiskSpaceFree
    case automaticDownloadSizeLimit
    case manageStorage
    case clearMediaCache
    case addRelay
    case launchAtLogin
    case restoreLastSelectedChat
    case quickReactions
    case messageTranslation
    case dictation
    case donationMethod
    case cardDonation
    case developerMode
    case streamingDebug
    case keyPackages
    case quarantinedGroups
}

/// What decides whether an entry can be offered right now: the same conditions the sidebar and the
/// pages apply, so search never leads to a page the coordinator refuses or a control the page hides.
nonisolated struct SettingsSearchContext: Equatable, Sendable {
    /// Device linking is available on the active runtime (the sidebar lists Devices).
    var devicesAvailable: Bool
    /// Developer mode is on (Key Packages and Quarantined Groups open).
    var developerModeEnabled: Bool
    /// The active profile's private key is stored on this Mac (Back Up Private Key is offered).
    var localSigning: Bool
    /// Dictation exists on this macOS release (Preferences shows its switch).
    var dictationSupported: Bool
    /// The active profile signs through a remote signer (Profile Keys shows its section).
    var externalSigning: Bool = false
}

nonisolated struct SettingsSearchEntry: Hashable, Sendable, Identifiable {
    enum Requirement: Hashable, Sendable {
        case none
        case devicesAvailable
        case developerMode
        case localSigning
        case dictationSupported
        case externalSigning
    }

    /// The page the entry opens.
    let page: SettingsPage
    /// The control the entry reveals on that page; nil for the page itself.
    let target: SettingsSearchTarget?
    /// The catalog key of the label the page shows for this control (or the page's own title).
    let titleKey: String
    /// A catalog key whose value, in each language, is a short comma-separated list of other words
    /// a reader might type. Never displayed.
    let synonymsKey: String?
    var requirement: Requirement = .none

    var id: String { target?.rawValue ?? "page.\(page.sidebarAccessibilityIdentifier)" }

    func isAvailable(in context: SettingsSearchContext) -> Bool {
        switch requirement {
        case .none: true
        case .devicesAvailable: context.devicesAvailable
        case .developerMode: context.developerModeEnabled
        case .localSigning: context.localSigning
        case .dictationSupported: context.dictationSupported
        case .externalSigning: context.externalSigning
        }
    }
}

/// One match, already localized for the list that shows it.
nonisolated struct SettingsSearchResult: Hashable, Sendable, Identifiable {
    let entry: SettingsSearchEntry
    /// The control's label (or the page title), without a trailing ellipsis: choosing a result
    /// reveals the control rather than running it.
    let title: String
    /// The page the control is on, shown under the title so two "Preview"s are told apart.
    let pageTitle: String

    var id: String { entry.id }
}

nonisolated enum SettingsSearchIndex {
    /// Every page in the sidebar and the controls worth finding on them, in sidebar order, which is
    /// also the order of equally good matches.
    static let entries: [SettingsSearchEntry] = [
        // Profile
        page(.profile, synonyms: "account, avatar, photo, picture, display name"),
        control(.profileName, on: .profile, title: "Name", synonyms: "display name, username, nickname"),
        control(.profileAbout, on: .profile, title: "About", synonyms: "bio, description, status"),
        control(.nostrAddress, on: .profile, title: "Nostr address", synonyms: "NIP-05, verification, identifier"),

        // Profile Keys
        page(.identityKeys, synonyms: "npub, nsec, keys, private key, public key, identity"),
        control(.publicKey, on: .identityKeys, title: "Public Key", synonyms: "npub, share, QR code"),
        control(
            .backUpPrivateKey, on: .identityKeys, title: "Back Up Private Key…",
            synonyms: "nsec, export, recovery, secret key, backup", requirement: .localSigning),
        control(
            .remoteSigner, on: .identityKeys, title: "Remote Signer",
            synonyms: "bunker, NIP-46, nsecBunker, signer, signing app, reconnect", requirement: .externalSigning),

        // Devices
        page(.devices, synonyms: "linked devices, link, pair, phone, sync", requirement: .devicesAvailable),
        control(
            .addDevice, on: .devices, title: "Add Device…", synonyms: "link, pair, new device, phone",
            requirement: .devicesAvailable),
        control(
            .linkThisMac, on: .devices, title: "Link This Mac…", synonyms: "link, pair, sign in",
            requirement: .devicesAvailable),

        // Notifications
        page(.notifications),
        control(
            .localNotifications, on: .notifications, title: "Local notifications",
            synonyms: "alerts, banners, notification sound, sounds"),
        control(
            .notificationPreview, on: .notifications, title: "Preview",
            synonyms: "message preview, show content, sender, hide content"),

        // Appearance: the page's one picker shares its name, so the page entry reveals it.
        SettingsSearchEntry(
            page: .appearance, target: .appearanceMode, titleKey: "Appearance",
            synonymsKey: "dark mode, light mode, theme, color scheme"),
        control(.language, on: .appearance, title: "Language", synonyms: "app language, locale, region"),

        // Privacy & Security
        page(.privacySecurity),
        control(
            .appLock, on: .privacySecurity, title: "Require authentication to unlock",
            synonyms: "app lock, Touch ID, password, lock, biometric, security"),
        control(
            .remoteGIFs, on: .privacySecurity, title: "Automatically load remote GIFs",
            synonyms: "GIPHY, animations, GIF"),
        control(.stickers, on: .privacySecurity, title: "Automatically load stickers", synonyms: "sticker packs"),
        control(.linkPreviews, on: .privacySecurity, title: "Show link previews", synonyms: "links, URL, embeds"),
        control(
            .usageSharing, on: .privacySecurity, title: "Share usage and telemetry",
            synonyms: "analytics, telemetry, tracking, usage data"),
        control(
            .groupDiagnosticLogs, on: .privacySecurity, title: "Share group diagnostic logs",
            synonyms: "logs, bug report, debugging"),
        control(
            .eraseAppData, on: .privacySecurity, title: "Erase App Data…",
            synonyms: "reset, wipe, delete everything, factory reset"),
        control(
            .blockedUsers, on: .privacySecurity, title: "Blocked Users",
            synonyms: "block, blocked contacts, unblock, block list"),

        // Data Usage
        page(.storage, synonyms: "storage, disk space, downloads, data"),
        control(
            .downloadFolder, on: .storage, title: "Save downloads to",
            synonyms: "download folder, location, Downloads"),
        control(.alwaysAskWhereToSave, on: .storage, title: "Always ask where to save"),
        control(
            .downloadStorageLimit, on: .storage, title: "Download storage limit",
            synonyms: "disk space, quota, storage"),
        control(.keepDiskSpaceFree, on: .storage, title: "Keep disk space free", synonyms: "free space, disk space"),
        control(
            .automaticDownloadSizeLimit, on: .storage, title: "Automatic download size limit",
            synonyms: "auto-download, media, attachments"),
        control(
            .manageStorage, on: .storage, title: "Manage Storage",
            synonyms: "attachments, free up space, delete media, files"),
        control(
            .clearMediaCache, on: .storage, title: "Clear Cache…",
            synonyms: "media cache, cache, cached attachments"),

        // Relays
        page(.relays, synonyms: "servers, network, Nostr, wss"),
        control(.addRelay, on: .relays, title: "Add Relay…"),

        // Proxy
        page(.proxy, synonyms: "Tor, SOCKS5, onion, network, IP address, anonymity"),

        // AI Agents
        page(.agents, synonyms: "AI, assistant, bot, connector, LLM"),

        // Preferences
        page(.preferences, synonyms: "general, startup, options"),
        control(
            .launchAtLogin, on: .preferences, title: "Launch White Noise at Login",
            synonyms: "startup, open at login, login items, autostart"),
        control(
            .restoreLastSelectedChat, on: .preferences, title: "Restore last selected chat",
            synonyms: "reopen, last conversation, startup"),
        control(.quickReactions, on: .preferences, title: "Quick Reactions", synonyms: "emoji, reactions, favorites"),
        control(
            .messageTranslation, on: .preferences, title: "Translation",
            synonyms: "translate, translate to, translate automatically, Show Original, target language"),
        control(
            .dictation, on: .preferences, title: "Dictate Messages",
            synonyms: "speech, voice, microphone, speech to text", requirement: .dictationSupported),

        // Support
        page(.support, synonyms: "help, contact, feedback, bug report, chat"),

        // Donate
        page(.donate, synonyms: "donation, bitcoin, lightning, monero, contribute"),
        control(.donationMethod, on: .donate, title: "Donation method"),
        control(.cardDonation, on: .donate, title: "Donate with a credit card", synonyms: "credit card, card, pay"),

        // Developer Tools
        page(.developerMode, synonyms: "debug, advanced, diagnostics, troubleshooting"),
        control(.developerMode, on: .developerMode, title: "Developer mode"),
        control(.streamingDebug, on: .developerMode, title: "Streaming debug"),
        control(.keyPackages, on: .developerMode, title: "Key Packages", requirement: .developerMode),
        control(.quarantinedGroups, on: .developerMode, title: "Quarantined Groups", requirement: .developerMode),

        // Delete Profile, from the sidebar's destructive group.
        page(.deleteProfile, synonyms: "remove account, delete account, close account"),
    ]

    /// The entries available in `context` that match `query` in `locale`, best first.
    ///
    /// Each word of the query has to appear in the entry's title, its page's title or one of its
    /// synonyms, ignoring case, accents and width. A title that starts with the query ranks first,
    /// then a title that contains it, then a synonym that does, then the rest; ties keep sidebar
    /// order. An empty query matches nothing.
    static func results(
        for query: String,
        context: SettingsSearchContext,
        locale: Locale
    ) -> [SettingsSearchResult] {
        let needle = normalized(query, locale: locale)
        let words = needle.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }

        var ranked: [(rank: Int, order: Int, result: SettingsSearchResult)] = []
        for (order, entry) in entries.enumerated() where entry.isAvailable(in: context) {
            let title = displayTitle(L10n.string(entry.titleKey, locale: locale))
            let pageTitle = entry.page.title(in: locale)
            let synonyms = entry.synonymsKey.map { synonymList(L10n.string($0, locale: locale)) } ?? []

            let foldedTitle = normalized(title, locale: locale)
            let foldedSynonyms = synonyms.map { normalized($0, locale: locale) }
            let haystack = ([foldedTitle, normalized(pageTitle, locale: locale)] + foldedSynonyms)
                .joined(separator: "\n")
            guard words.allSatisfy(haystack.contains) else { continue }

            let rank: Int
            if foldedTitle.hasPrefix(needle) {
                rank = 0
            } else if foldedTitle.contains(needle) {
                rank = 1
            } else if foldedSynonyms.contains(where: { $0.contains(needle) }) {
                rank = 2
            } else if words.allSatisfy(foldedTitle.contains) {
                rank = 3
            } else {
                rank = 4
            }
            let shownPageTitle = entry.target == nil ? L10n.string("Settings", locale: locale) : pageTitle
            ranked.append(
                (rank, order, SettingsSearchResult(entry: entry, title: title, pageTitle: shownPageTitle)))
        }
        return ranked.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.map(\.result)
    }

    /// A synonyms value split into its terms. Translators separate them with the comma their
    /// language uses, so the Western, the full-width and the ideographic comma all count.
    static func synonymList(_ value: String) -> [String] {
        value.split(whereSeparator: { ",，、;；".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func displayTitle(_ title: String) -> String {
        var title = title.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("…") || title.hasSuffix("...") {
            title = String(title.dropLast(title.hasSuffix("…") ? 1 : 3)).trimmingCharacters(in: .whitespaces)
        }
        return title
    }

    private static func normalized(_ text: String, locale: Locale) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func page(
        _ page: SettingsPage,
        synonyms: String? = nil,
        requirement: SettingsSearchEntry.Requirement = .none
    ) -> SettingsSearchEntry {
        SettingsSearchEntry(
            page: page, target: nil, titleKey: page.titleKey, synonymsKey: synonyms, requirement: requirement)
    }

    private static func control(
        _ target: SettingsSearchTarget,
        on page: SettingsPage,
        title: String,
        synonyms: String? = nil,
        requirement: SettingsSearchEntry.Requirement = .none
    ) -> SettingsSearchEntry {
        SettingsSearchEntry(
            page: page, target: target, titleKey: title, synonymsKey: synonyms, requirement: requirement)
    }
}
