import Foundation
import MarmotKit

/// What the main window's detail pane shows. Settings has a window of its own.
enum WorkspaceSelection: Equatable {
    case chat(String)
}

nonisolated enum SettingsPage: Equatable, Hashable, Identifiable, Sendable {
    var id: Self { self }
    case overview
    case preferences
    case profile
    case identityKeys
    /// The account's linked devices, link requests and unrecognized sign-ins. Listed in the drawer
    /// only when the runtime reports `deviceGroupsEnabled`.
    case devices
    case relays
    /// Off, Tor or another SOCKS5 proxy for the whole Mac.
    case proxy
    case keyPackages
    case appearance
    case privacySecurity
    case blockedUsers
    case notifications
    case storage
    /// Retained attachments, largest first, and bulk removal. A destination of Storage rather than
    /// a drawer row of its own, reached from the Storage page.
    case manageStorage
    case agents
    case support
    case donate
    case developerMode
    case quarantinedGroups
    /// Sign out and wipe the active profile off this Mac, reached from the drawer's destructive
    /// card beside Sign Out rather than from either page group — the `whitenoise-ios` hub's shape.
    case deleteProfile

    /// The drawer's cards, ported from `wn-ios-prototype`'s hub: a group of destinations per
    /// question the reader is asking. One flat column of ten rows gave no signal that Relays and
    /// Appearance are answers to different questions.
    ///
    /// The split follows the order that was already here rather than reordering to match the
    /// prototype row for row — the order encodes its own decision (see `sidebarPages`), and it
    /// falls into these two groups without being disturbed:
    ///
    /// - who you are and how you reach the network,
    /// - and everything that is about the app rather than about your account.
    ///
    /// Donate belongs to that second card for the same reason `wn-ios-prototype`'s hub keeps it
    /// on the support card beside Developer Tools: it is a page about the project, not a setting
    /// that changes anything for the account signed in. It follows Preferences rather than
    /// leading, because nobody opens settings to donate.
    ///
    /// `.keyPackages` is deliberately absent from both: it is a destination *of* Developer mode
    /// rather than a peer of Profile and Relays, which is where `wn-ios-prototype` puts it — an
    /// isolated row inside Developer Tools, revealed only once the master toggle is on. See
    /// `drawerPage`.
    static let sidebarGroups: [[SettingsPage]] = [
        [
            .profile,
            .identityKeys,
            .devices,
            .notifications,
            .appearance,
            .privacySecurity,
            .storage,
            .relays,
            .proxy,
            .agents,
        ],
        [
            .preferences,
            .support,
            .donate,
            .developerMode,
        ],
    ]

    /// Every drawer destination in order, derived from the cards so the two cannot disagree.
    ///
    /// Preferences sits next to Appearance rather than at the top: both are day-to-day
    /// choices about how the app treats you, and neither is what someone opens settings for.
    /// Leading with the startup toggles made a rarely-touched page read as the main one.
    static let sidebarPages: [SettingsPage] = sidebarGroups.flatMap { $0 }

    /// The drawer row this page is represented by.
    ///
    /// Every page is its own row except Key Packages, which has none: it is reached from the
    /// Developer mode page, so Developer mode is the row that stays lit while it is open.
    /// Without this the drawer shows no selection at all on that page, which reads as though
    /// settings had been left behind.
    var drawerPage: SettingsPage {
        switch self {
        case .keyPackages, .quarantinedGroups:
            .developerMode
        case .blockedUsers:
            .privacySecurity
        case .manageStorage:
            .storage
        default:
            self
        }
    }

    /// Where a reader on this page lands when the active identity changes under them.
    ///
    /// Every page is re-answered for the new identity except Delete Profile: it is about one
    /// particular profile, and leaving it open after a switch — or after the deletion itself
    /// handed the app another identity — would put the next profile's deletion one confirmation
    /// away from someone who never asked for it. iOS pops the page for the same reason.
    var pageAfterActiveAccountChange: SettingsPage {
        switch self {
        case .deleteProfile:
            .overview
        default:
            self
        }
    }

    /// Localized against an explicit locale rather than the stored language preference, so
    /// the settings sidebar can localize with the `\.locale` environment value and be
    /// re-rendered on a language switch instead of showing the previous language until the
    /// row is rebuilt (see `L10n.string(_:locale:)`).
    func title(in locale: Locale) -> String {
        L10n.string(titleKey, locale: locale)
    }

    /// The catalog key of `title(in:)`; Settings search indexes pages by it.
    var titleKey: String {
        switch self {
        case .overview:
            "Settings"
        case .preferences:
            "Preferences"
        case .profile:
            "Profile"
        case .identityKeys:
            "Profile Keys"
        case .devices:
            "Devices"
        case .relays:
            "Relays"
        case .proxy:
            "Proxy"
        case .keyPackages:
            "Key Packages"
        case .appearance:
            "Appearance"
        case .privacySecurity:
            "Privacy & Security"
        case .blockedUsers:
            "Blocked Users"
        case .notifications:
            "Notifications"
        case .storage:
            "Data Usage"
        case .manageStorage:
            "Manage Storage"
        case .agents:
            "AI Agents"
        case .support:
            "Support"
        case .donate:
            "Donate"
        case .developerMode:
            "Developer Tools"
        case .quarantinedGroups:
            "Quarantined Groups"
        case .deleteProfile:
            "Delete Profile"
        }
    }

    var systemImage: String {
        switch self {
        case .overview:
            "gearshape"
        case .preferences:
            "slider.horizontal.3"
        case .profile:
            // `person`, not `person.crop.circle`: that one draws a solid figure inside its ring and
            // reads as filled beside the drawer's outline glyphs.
            "person"
        case .identityKeys:
            "key"
        case .devices:
            // A Mac and a phone: the page is about every device on the account, not this Mac.
            // macOS 13+, under the deployment floor, so no fallback.
            "macbook.and.iphone"
        case .relays:
            "antenna.radiowaves.left.and.right"
        case .proxy:
            "network.badge.shield.half.filled"
        case .keyPackages:
            "shippingbox"
        case .appearance:
            "circle.lefthalf.filled"
        case .privacySecurity:
            "hand.raised"
        case .blockedUsers:
            "person.crop.circle.badge.xmark"
        case .notifications:
            "bell"
        case .storage:
            "externaldrive"
        case .manageStorage:
            "internaldrive"
        case .agents:
            "sparkles"
        case .support:
            "questionmark.bubble"
        case .donate:
            // Outline, not `heart.fill`: the prototype's Donate destination uses the outline
            // symbol, and every other glyph in this drawer is an outline too.
            "heart"
        case .developerMode:
            "wrench.and.screwdriver"
        case .quarantinedGroups:
            "exclamationmark.shield"
        case .deleteProfile:
            "trash"
        }
    }

    var sidebarAccessibilityIdentifier: String {
        switch self {
        case .overview:
            "settings.sidebar.overview"
        case .preferences:
            "settings.sidebar.preferences"
        case .profile:
            "settings.sidebar.profile"
        case .identityKeys:
            "settings.sidebar.profile-keys"
        case .devices:
            "settings.sidebar.devices"
        case .relays:
            "settings.sidebar.relays"
        case .proxy:
            "settings.sidebar.proxy"
        case .keyPackages:
            "settings.sidebar.key-packages"
        case .appearance:
            "settings.sidebar.appearance"
        case .privacySecurity:
            "settings.sidebar.privacy-security"
        case .blockedUsers:
            "settings.sidebar.blocked-users"
        case .notifications:
            "settings.sidebar.notifications"
        case .storage:
            "settings.sidebar.data-usage"
        case .manageStorage:
            "settings.sidebar.manage-storage"
        case .agents:
            "settings.sidebar.agents"
        case .support:
            "settings.sidebar.support"
        case .donate:
            "settings.sidebar.donate"
        case .developerMode:
            "settings.sidebar.developer-tools"
        case .quarantinedGroups:
            "settings.sidebar.quarantined-groups"
        case .deleteProfile:
            "settings.sidebar.delete-profile"
        }
    }
}

enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        label(in: AppLanguage.currentLocale)
    }

    func label(in locale: Locale) -> String {
        switch self {
        case .system:
            L10n.string("System", locale: locale)
        case .light:
            L10n.string("Light", locale: locale)
        case .dark:
            L10n.string("Dark", locale: locale)
        }
    }
}

enum LocalNotificationAuthorizationStatus: String, Equatable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case ephemeral

    var canPostNotifications: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral:
            true
        case .notDetermined, .denied:
            false
        }
    }
}

struct NotificationSettingsSnapshot: Equatable {
    var localNotificationsEnabled: Bool
    /// Whether the account asks the White Noise push service for a generic
    /// wake-up. It carries no message content — see `NotificationPreviewMode`
    /// for what a delivered notification is allowed to say.
    var nativePushEnabled: Bool

    static let defaults = NotificationSettingsSnapshot(
        localNotificationsEnabled: false,
        nativePushEnabled: false
    )
}

/// Controls how much of an incoming message is revealed in a macOS local
/// notification. macOS renders notification content as banners, persists it in
/// Notification Center, and shows it on the lock screen, so for an E2EE
/// messenger the notification body is content that leaves the app's control.
/// This lets a user trade convenience for privacy, mirroring the conservative,
/// individually-toggleable defaults used elsewhere in Privacy & Security.
enum NotificationPreviewMode: String, CaseIterable, Identifiable {
    /// Show the sender/group name and the decrypted message text (legacy behavior).
    case full
    /// Show who the message is from (and the group name), but never the message text.
    case senderOnly
    /// Reveal nothing: generic "New message" with no sender, group, or content.
    case hidden

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full:
            L10n.string("Show message preview")
        case .senderOnly:
            L10n.string("Sender only")
        case .hidden:
            L10n.string("Hide all")
        }
    }

    var detail: String {
        switch self {
        case .full:
            L10n.string("Notifications show who sent the message and its contents.")
        case .senderOnly:
            L10n.string("Notifications show who sent the message but not its contents.")
        case .hidden:
            L10n.string("Notifications only say a new message arrived.")
        }
    }

    /// The notification this mode would actually post, written out. The choice's
    /// name says what is withheld; this says what is shown, which is the thing a
    /// reader is really deciding about.
    var example: String {
        switch self {
        case .full:
            L10n.string("Alice · Can you send the latest version?")
        case .senderOnly:
            L10n.string("Alice · New message")
        case .hidden:
            L10n.string("White Noise · New message")
        }
    }
}

struct DiagnosticsInfoItem: Identifiable, Equatable {
    let title: String
    let value: String

    var id: String { title }
}

struct ProfileDraft: Equatable {
    var name: String
    var displayName: String
    var about: String
    var picture: String {
        didSet {
            guard picture != oldValue else { return }
            sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: picture)
        }
    }
    private(set) var sanitizedPictureURL: URL?
    var banner: String
    var nip05: String
    var lud16: String

    init(
        name: String = "",
        displayName: String = "",
        about: String = "",
        picture: String = "",
        banner: String = "",
        nip05: String = "",
        lud16: String = ""
    ) {
        self.name = name
        self.displayName = displayName
        self.about = about
        self.picture = picture
        self.sanitizedPictureURL = RemoteImageURLPolicy.sanitizedURL(from: picture)
        self.banner = banner
        self.nip05 = nip05
        self.lud16 = lud16
    }
}

/// What is known of the profile published for the account Settings shows.
enum ProfileReading: Equatable {
    case unread
    /// It could not be read, for this reason. Not `unread`, so the page can offer to try again.
    case failed(String)
    case published(ProfileDraft)
}

nonisolated struct RelaySettingsSnapshot: Equatable, Sendable {
    var nip65: [String]
    var inbox: [String]
    var defaultRelays: [String]
    var bootstrapRelays: [String]
    var publishedNip65: [String]
    var publishedInbox: [String]
    var missing: [String]
    var isComplete: Bool

    static let defaults = RelaySettingsSnapshot(
        nip65: RelayRole.profile.defaultRelays,
        inbox: RelayRole.inbox.defaultRelays,
        // The account's publish set mirrors its NIP-65 list, so a profile published before the
        // lists load (sign-up's first kind 0) reaches the same relays identity creation used.
        defaultRelays: RelayRole.profile.defaultRelays,
        bootstrapRelays: MarmotClient.seedRelays,
        publishedNip65: RelayRole.profile.defaultRelays,
        publishedInbox: RelayRole.inbox.defaultRelays,
        missing: [],
        isComplete: true
    )

    /// The relays declared for a role — the published list, or the defaults the core
    /// substitutes for a list it has never seen. See `publishedRelays(for:)` in
    /// `RelayConfiguration.swift` for the set that has actually reached the network.
    func relays(for role: RelayRole) -> [String] {
        switch role {
        case .profile: nip65
        case .inbox: inbox
        }
    }

    mutating func setRelays(_ relays: [String], for role: RelayRole) {
        switch role {
        case .profile:
            nip65 = relays
        case .inbox:
            inbox = relays
        }
    }

    var networkBootstrapRelays: [String] {
        firstNonEmpty([bootstrapRelays, defaultRelays, nip65, inbox])
    }

    private func firstNonEmpty(_ candidates: [[String]]) -> [String] {
        candidates
            .map(Self.normalizedRelayURLs)
            .first { !$0.isEmpty }
            ?? MarmotClient.seedRelays
    }

    private static func normalizedRelayURLs(_ relays: [String]) -> [String] {
        var seen = Set<String>()
        return
            relays
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0).inserted }
    }
}
