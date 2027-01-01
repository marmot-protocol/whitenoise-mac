import AppKit
import Foundation
import MarmotKit

/// Validation and classification of a typed or pasted NIP-46 `bunker://` URI.
nonisolated enum BunkerLinkDraft: Equatable, Sendable {
    /// Nothing typed yet.
    case empty
    /// Looks like an `nsec1…` private key rather than a bunker link.
    case privateKeyInstead
    /// Non-empty, but not a valid `bunker://<64-hex-pubkey>?relay=…` URI.
    case invalid
    /// Validated, normalized single-line bunker URI ready to hand to `nip46New`.
    case valid(String)

    static let acceptedScheme = "bunker"

    /// Whether raw text starts with `bunker://` (ignoring leading whitespace and case),
    /// used by the Private Key field to route a pasted bunker link into the remote-signer flow.
    static func looksLikeBunkerLink(_ text: String) -> Bool {
        let normalized = Self.singleLine(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.lowercased().hasPrefix("bunker://")
    }

    init(_ raw: String) {
        let cleaned = Self.singleLine(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            self = .empty
            return
        }
        if cleaned.lowercased().hasPrefix("nsec1") {
            self = .privateKeyInstead
            return
        }
        guard Self.isValidBunkerURI(cleaned) else {
            self = .invalid
            return
        }
        self = .valid(cleaned)
    }

    var isSubmittable: Bool {
        if case .valid = self { return true }
        return false
    }

    var validURI: String? {
        if case .valid(let uri) = self { return uri }
        return nil
    }

    static func singleLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined()
    }

    /// Mirrors MDK's `parse_uri` checks for `bunker://` URIs so obvious typos, `nsec` keys,
    /// missing relays, and malformed percent-encodings fail fast inline before touching MDK.
    private static func isValidBunkerURI(_ raw: String) -> Bool {
        guard raw.utf8.count <= 40 * 1024,
            !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return false }

        // Reject malformed percent escapes.
        let bytes = Array(raw.utf8)
        for index in bytes.indices where bytes[index] == UInt8(ascii: "%") {
            guard index + 2 < bytes.count,
                isASCIIHexDigit(bytes[index + 1]),
                isASCIIHexDigit(bytes[index + 2])
            else { return false }
        }

        guard let components = URLComponents(string: raw),
            components.scheme?.lowercased() == acceptedScheme,
            components.user == nil,
            components.password == nil,
            components.port == nil,
            components.path.isEmpty,
            components.fragment == nil,
            let host = components.host,
            host.utf8.count == 64,
            host.utf8.allSatisfy(isASCIIHexDigit),
            let queryItems = components.queryItems
        else { return false }

        var relays: [String] = []
        var seenNonRelayKeys = Set<String>()
        for item in queryItems {
            guard let value = item.value,
                !value.contains("\u{fffd}"),
                !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return false }
            if item.name != "relay" {
                guard seenNonRelayKeys.insert(item.name).inserted else { return false }
            }
            switch item.name {
            case "relay":
                guard value.utf8.count <= 2048,
                    RelayURLValidator.classify(value).isAcceptable
                else { return false }
                relays.append(value)
            case "secret":
                guard !value.isEmpty, value.utf8.count <= 1024 else { return false }
            default:
                return false
            }
        }
        return !relays.isEmpty && relays.count <= 16
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
    }
}

/// Human-readable capability grouping for `Nip46PermissionsFfi.grants`.
nonisolated struct RemoteSignerPermissionGroup: Identifiable, Equatable, Sendable {
    nonisolated enum Kind: String, CaseIterable, Equatable, Sendable {
        case messagesAndGroups
        case profileAndLists
        case relaysUploadsNotifications
        case backupAndDeletion
        case other

        var titleKey: String {
            switch self {
            case .messagesAndGroups: "Messages and groups"
            case .profileAndLists: "Profile and lists"
            case .relaysUploadsNotifications: "Relays, uploads and notifications"
            case .backupAndDeletion: "Backup and deletion"
            case .other: "Other permissions"
            }
        }

        var detailKey: String {
            switch self {
            case .messagesAndGroups:
                "Sign identity proofs, secure messaging keys, and encrypted group invitations."
            case .profileAndLists:
                "Sign updates to your public profile, follow list, and mute list."
            case .relaysUploadsNotifications:
                "Authenticate with relays, update relay lists, authorize uploads, and manage notifications."
            case .backupAndDeletion:
                "Sign deletion requests and encrypted backup pointers."
            case .other:
                "Additional permissions requested by this version of White Noise."
            }
        }
    }

    let kind: Kind
    let grants: [String]
    var id: String { kind.rawValue }

    /// Groups MDK's exact grant identifiers into user-readable categories while preserving order.
    static func groups(for permissions: Nip46PermissionsFfi) -> [RemoteSignerPermissionGroup] {
        var buckets: [Kind: [String]] = [:]
        for grant in permissions.grants {
            let kind = classify(grant)
            buckets[kind, default: []].append(grant)
        }
        return Kind.allCases.compactMap { kind in
            guard let grants = buckets[kind], !grants.isEmpty else { return nil }
            return RemoteSignerPermissionGroup(kind: kind, grants: grants)
        }
    }

    private static func classify(_ grant: String) -> Kind {
        switch grant {
        case "sign_event:450", "sign_event:490", "sign_event:30443", "sign_event:13",
            "nip44_encrypt", "nip44_decrypt":
            return .messagesAndGroups
        case "sign_event:0", "sign_event:3", "sign_event:10000":
            return .profileAndLists
        case "sign_event:10002", "sign_event:10050", "sign_event:22242", "sign_event:24242",
            "sign_event:451":
            return .relaysUploadsNotifications
        case "sign_event:5", "sign_event:30078":
            return .backupAndDeletion
        default:
            return .other
        }
    }
}

/// Validated `https://` NIP-46 `auth_url` challenge from a remote signer.
/// Non-HTTPS URLs, URLs without a host, and URLs with embedded credentials are refused.
nonisolated struct RemoteSignerAuthChallenge: Equatable, Sendable {
    let requestId: String
    let url: URL
    let displayHost: String

    init?(status: Nip46StatusFfi) {
        guard status.state == .approval,
            let requestId = status.requestId, !requestId.isEmpty,
            let rawURL = status.authUrl
        else { return nil }
        self.init(requestId: requestId, rawURL: rawURL)
    }

    init?(requestId: String, rawURL: String) {
        guard !requestId.isEmpty,
            let components = URLComponents(string: rawURL),
            components.scheme?.lowercased() == "https",
            components.user == nil,
            components.password == nil,
            let host = components.host, !host.isEmpty,
            let url = components.url
        else { return nil }
        self.requestId = requestId
        self.url = url
        self.displayHost = host
    }
}

/// Narrow abstraction over `NSPasteboard` so spent bunker links can be cleared without
/// touching unrelated clipboard contents and without test-only hooks in production code.
@MainActor
protocol RemoteSignerPasteboard: AnyObject {
    var changeCount: Int { get }
    func readString() -> String?
    func clearContents()
}

@MainActor
final class SystemRemoteSignerPasteboard: RemoteSignerPasteboard {
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    var changeCount: Int { pasteboard.changeCount }

    func readString() -> String? {
        pasteboard.string(forType: .string)
    }

    func clearContents() {
        pasteboard.clearContents()
    }
}

/// Tracks a bunker link observed from the clipboard so it can be scrubbed once spent,
/// leaving any newer or unrelated clipboard item untouched.
@MainActor
final class RemoteSignerClipboardScrubber {
    private let pasteboard: any RemoteSignerPasteboard
    private var trackedChangeCount: Int?
    private var trackedNormalizedLink: String?

    init(pasteboard: (any RemoteSignerPasteboard)? = nil) {
        self.pasteboard = pasteboard ?? SystemRemoteSignerPasteboard()
    }

    /// Reads the current clipboard text as a single line and remembers it if it is a bunker link.
    func pasteBunkerLink() -> String? {
        let count = pasteboard.changeCount
        guard let raw = pasteboard.readString() else { return nil }
        let singleLine = BunkerLinkDraft.singleLine(raw).trimmingCharacters(in: .whitespaces)
        if BunkerLinkDraft.looksLikeBunkerLink(singleLine) {
            trackedChangeCount = count
            trackedNormalizedLink = singleLine
        }
        return singleLine
    }

    /// Records a submitted link if the current clipboard holds the same link (e.g. pasted via ⌘V).
    func trackSubmittedLinkIfMatchingClipboard(_ normalizedLink: String) {
        if trackedNormalizedLink == normalizedLink { return }
        let count = pasteboard.changeCount
        guard let raw = pasteboard.readString() else { return }
        let current = BunkerLinkDraft.singleLine(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if current == normalizedLink {
            trackedChangeCount = count
            trackedNormalizedLink = normalizedLink
        }
    }

    /// Clears the clipboard only if it has not changed since the tracked bunker link was read.
    func scrubIfUnchanged() {
        defer { reset() }
        guard let trackedChangeCount, let trackedNormalizedLink else { return }
        guard pasteboard.changeCount == trackedChangeCount else { return }
        if let raw = pasteboard.readString() {
            let current = BunkerLinkDraft.singleLine(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard current == trackedNormalizedLink else { return }
        }
        pasteboard.clearContents()
    }

    func reset() {
        trackedChangeCount = nil
        trackedNormalizedLink = nil
    }
}

/// Context-specific copy for NIP-46 pairing errors so declined, timed-out, offline,
/// invalid/expired, and mismatched attempts each give clear next steps.
nonisolated enum RemoteSignerErrorCopy {
    nonisolated enum Context: Sendable {
        case general, linkEntry, signIn, reconnect

        /// Only a failed pairing attempt returns to an empty field. Link checks keep the input.
        var needsLinkReentry: Bool { self == .signIn || self == .reconnect }
    }

    static func message(for error: Error, locale: Locale = .current) -> String {
        message(for: error, context: .general, locale: locale)
    }

    static func message(for error: Error, context: Context, locale: Locale = AppLanguage.currentLocale) -> String {
        if let nip46Error = error as? Nip46ErrorFfi {
            return nip46Message(nip46Error, context: context, locale: locale)
        }
        if let marmotError = error as? MarmotKitError {
            switch marmotError {
            case .Nip46(let reason):
                return nip46Message(reason, context: context, locale: locale)
            case .AccountUnlinked:
                return L10n.string(
                    "This Mac was unlinked from your profile. Delete the local profile to start over.",
                    locale: locale
                )
            default:
                break
            }
        }
        let fallback = context.needsLinkReentry ? pairingFallback(locale: locale) : nil
        return UserFacingError.message(for: error, fallback: fallback)
    }

    private static func pairingFallback(locale: Locale) -> String {
        L10n.string("White Noise couldn’t finish connecting. Enter a bunker link to try again.", locale: locale)
    }

    private static func nip46Message(_ reason: Nip46ErrorFfi, context: Context, locale: Locale) -> String {
        switch reason {
        case .Invalid:
            L10n.string(
                context == .linkEntry
                    ? "This bunker link is invalid or expired. Try again or paste a new link from your signer app."
                    : "This bunker link is invalid or has expired. Create a new link in your signer and try again.",
                locale: locale
            )
        case .Rejected:
            L10n.string(
                context.needsLinkReentry
                    ? "Your signer declined the request. To try again, enter a bunker link from your signer app."
                    : "Your signer declined the connection request.",
                locale: locale
            )
        case .Timeout:
            L10n.string(
                context.needsLinkReentry
                    ? "Your signer didn’t answer in time. Check that it’s open and online, then enter a bunker link."
                    : "Your signer didn’t answer in time. Open your signer, check its connection, and try again.",
                locale: locale
            )
        case .Unavailable, .RelayPublish, .Disconnected, .Busy:
            L10n.string(
                context.needsLinkReentry
                    ? "Couldn’t reach your signer. Check that it’s online, then enter a bunker link."
                    : "Couldn’t reach your signer. Check that it’s online and try again.",
                locale: locale
            )
        case .Mismatch:
            L10n.string(
                context.needsLinkReentry
                    ? "Your signer returned a different profile. Check the active profile in your signer app, then enter the correct bunker link."
                    : "Your signer returned a different account than expected. Check the active account in your signer.",
                locale: locale
            )
        case .LoggedOut:
            L10n.string(
                "Your signer ended this session. Create a new bunker link in your signer to connect again.",
                locale: locale
            )
        case .PermissionApprovalRequired:
            L10n.string("Review and approve the requested permissions to connect.", locale: locale)
        case .AccountBound:
            switch context {
            case .general, .linkEntry:
                L10n.string(
                    "This account is already connected to a remote signer. Replace or disconnect it first.",
                    locale: locale
                )
            case .signIn:
                L10n.string(
                    "This profile is already connected to a remote signer. If you meant a different profile, enter its bunker link.",
                    locale: locale
                )
            case .reconnect:
                L10n.string("This profile is already connected to a remote signer.", locale: locale)
            }
        case .ClientKeyInUse:
            L10n.string(
                context.needsLinkReentry
                    ? "This connection key is already in use. Create a new bunker link in your signer app."
                    : "This remote-signer key is already in use by another connection. Create a new bunker link and try again.",
                locale: locale
            )
        case .Cancelled:
            L10n.string("Connection cancelled.", locale: locale)
        case .ProxyConfig, .Unsupported, .Storage, .RequestNotFound:
            context.needsLinkReentry
                ? pairingFallback(locale: locale)
                : L10n.string("Something went wrong with your signer. Please try again.", locale: locale)
        }
    }
}
