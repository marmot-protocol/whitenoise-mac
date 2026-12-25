import Foundation
import MarmotKit

/// Localized wording for MDK's relay warnings, shared with iOS.
///
/// Both switches are exhaustive on purpose: a new kind fails the build until it has copy.
nonisolated enum RelayWarningPresentation {
    static func title(for kind: RelayWarningKindFfi, locale: Locale) -> String {
        switch kind {
        case .inboxListEmpty: L10n.string("No Inbox Relays Published", locale: locale)
        case .noAllowedInboxRelay: L10n.string("No Usable Inbox Relay", locale: locale)
        case .inboxRelaysNotAllowed: L10n.string("Some Inbox Relays Aren’t Allowed", locale: locale)
        case .singleInboxRelay: L10n.string("Only One Working Inbox Relay", locale: locale)
        case .inboxRelayFailing: L10n.string("Inbox Relay Refused Connection", locale: locale)
        case .tooManyInboxRelays: L10n.string("Too Many Inbox Relays", locale: locale)
        case .tooManyRelays: L10n.string("Too Many Relays", locale: locale)
        case .inboxRelayUnreachable: L10n.string("Inbox Relay Unreachable", locale: locale)
        case .allInboxRelaysUnreachable: L10n.string("All Inbox Relays Are Unreachable", locale: locale)
        case .nip65RelayUnreachable: L10n.string("Account Relay Unreachable", locale: locale)
        case .nip65RelaysNotAllowed: L10n.string("Some Account Relays Aren’t Allowed", locale: locale)
        case .relayEventLimitTooSmall: L10n.string("Relay Message Size Limit Is Low", locale: locale)
        case .inboxRelayRestrictsSenders: L10n.string("Inbox Relay Restricts Senders", locale: locale)
        case .relayRequiresHighPow: L10n.string("Relay Requires High Proof of Work", locale: locale)
        }
    }

    /// `affectsInbox`: whether a relay it is about is in the inbox list. Only those carry
    /// invitations, so only then does the size limit's wording mention them.
    static func message(for warning: AccountRelayWarningFfi, affectsInbox: Bool, locale: Locale) -> String {
        switch warning.kind {
        case .inboxListEmpty:
            return L10n.string(
                "Your published inbox relay list is empty, so people can’t send you new chat invitations.",
                locale: locale)
        case .noAllowedInboxRelay:
            return L10n.string(
                "None of your published inbox relays can receive invitations right now. Fix your inbox relays so people can invite you to chats.",
                locale: locale)
        case .inboxRelaysNotAllowed:
            return L10n.string(
                "Some relays in your inbox list are retired, invalid, or unsafe. Invitations sent only to them won’t reach this Mac.",
                locale: locale)
        case .singleInboxRelay:
            return L10n.string(
                "Adding a second inbox relay improves reliability if your current relay goes offline.", locale: locale)
        case .inboxRelayFailing:
            return L10n.string(
                "One or more of your inbox relays refused to serve your inbox during the last check.", locale: locale)
        case .tooManyInboxRelays, .tooManyRelays:
            return L10n.string("Your relay lists include more relays than recommended.", locale: locale)
        case .inboxRelayUnreachable:
            return L10n.string(
                "One or more inbox relays haven’t been reachable. Invitations sent only there won’t arrive.",
                locale: locale)
        case .allInboxRelaysUnreachable:
            return L10n.string(
                "None of your inbox relays could be reached. People can’t send you new chat invitations until a working inbox relay is added.",
                locale: locale)
        case .nip65RelayUnreachable:
            return L10n.string("A relay could not be reached.", locale: locale)
        case .nip65RelaysNotAllowed:
            return L10n.string(
                "Some relays in your account relay list are retired, invalid, or unsafe and won’t be used.",
                locale: locale)
        case .relayEventLimitTooSmall:
            guard let limit = warning.observedValue, let recommended = warning.recommendedValue else {
                return L10n.string("Relays need attention", locale: locale)
            }
            let sizes = byteLimits(limit, recommended, locale: locale)
            return String(
                format: affectsInbox
                    ? L10n.string(
                        "One or more relays limit events to %@ (recommended: at least %@). Large group updates or invitations may be rejected.",
                        locale: locale)
                    : L10n.string("One or more relays limit events to %@ (recommended: at least %@).", locale: locale),
                sizes.limit, sizes.recommended)
        case .inboxRelayRestrictsSenders:
            return L10n.string(
                "One or more inbox relays require authentication, payment, or restricted writes, which can block others from sending you chat invitations.",
                locale: locale)
        case .relayRequiresHighPow:
            return L10n.string(
                "One or more relays require high proof of work, which can slow down or block publishing.",
                locale: locale)
        }
    }

    /// What a proposed fix removes, adds and keeps, with each address in full: this is what the reader
    /// confirms.
    static func summary(of repair: RelayRepairProposalFfi, locale: Locale) -> String {
        [("Remove", repair.removing), ("Add", repair.adding), ("Keep", repair.retaining)]
            .filter { !$0.1.isEmpty }
            .map { title, relays in
                let lines = relays.map { relay in
                    ["• " + relay.url, relay.reason.map { reason($0, locale: locale) }].compactMap(\.self)
                }
                return ([L10n.string(title, locale: locale)] + lines.joined()).joined(separator: "\n")
            }
            .joined(separator: "\n\n")
    }

    private static func reason(_ reason: RelayRepairReasonFfi, locale: Locale) -> String {
        switch reason {
        case .retired: L10n.string("A relay is no longer supported.", locale: locale)
        case .invalid: L10n.string("A relay address is invalid.", locale: locale)
        case .unsafe: L10n.string("A relay address is not safe to connect to.", locale: locale)
        case .failing: title(for: .inboxRelayFailing, locale: locale)
        case .persistentlyUnreachable: title(for: .inboxRelayUnreachable, locale: locale)
        case .eventLimitTooSmall: title(for: .relayEventLimitTooSmall, locale: locale)
        case .restrictsSenders: title(for: .inboxRelayRestrictsSenders, locale: locale)
        case .requiresHighPow: title(for: .relayRequiresHighPow, locale: locale)
        case .excessCount: title(for: .tooManyInboxRelays, locale: locale)
        case .restoresMinimumRedundancy: L10n.string("Added to restore reliable relay coverage.", locale: locale)
        }
    }

    /// The message with the relays it is about, for Settings → Relays. Too many relays names none:
    /// it is about the whole list under it.
    static func detail(for warning: AccountRelayWarningFfi, affectsInbox: Bool, locale: Locale) -> String {
        let message = message(for: warning, affectsInbox: affectsInbox, locale: locale)
        guard !warning.relays.isEmpty, warning.kind != .tooManyRelays, warning.kind != .tooManyInboxRelays
        else { return message }
        let relays = warning.relays.map(RelayDisplayName.forRelay)
        return message + "\n" + relays.formatted(.list(type: .and).locale(locale))
    }

    /// Both sizes in kB or MB, or in bytes when they would read the same: strfry's default limit is
    /// 10 bytes under MDK's floor, and "128 kB (recommended: at least 128 kB)" explains nothing.
    private static func byteLimits(
        _ limit: UInt64, _ recommended: UInt64, locale: Locale
    ) -> (limit: String, recommended: String) {
        func text(_ bytes: UInt64, _ units: ByteCountFormatStyle.Units) -> String {
            Int64(clamping: bytes).formatted(
                ByteCountFormatStyle(style: .binary, allowedUnits: units, locale: locale))
        }
        let units: ByteCountFormatStyle.Units = text(limit, .all) == text(recommended, .all) ? .bytes : .all
        return (text(limit, units), text(recommended, units))
    }
}
