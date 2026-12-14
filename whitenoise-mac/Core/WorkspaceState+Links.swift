//
//  WorkspaceState+Links.swift
//  whitenoise-mac
//
//  Link-opening policy for untrusted message Markdown.
//

import AppKit
import Foundation
import MarmotKit
import Observation
import SwiftUI

/// Confirmation payload carried from MDK's `MarkdownLinkVerdictFfi.external` when
/// `confirmationReasons` is non-empty (or synthesized fail-closed if a flagged verdict was
/// evicted).
nonisolated struct PendingExternalLinkConfirmation: Equatable, Sendable {
    let url: URL
    let displayHost: MarkdownLinkDisplayHostFfi?
    let confirmationReasons: [MarkdownLinkConfirmationReasonFfi]

    var formattedHost: String {
        guard let displayHost else { return url.host ?? "" }
        if displayHost.unicode != displayHost.ascii, !displayHost.unicode.isEmpty, !displayHost.ascii.isEmpty {
            return "\(displayHost.unicode) (\(displayHost.ascii))"
        }
        return displayHost.unicode.isEmpty ? displayHost.ascii : displayHost.unicode
    }

    var message: String {
        var lines: [String] = []
        if !formattedHost.isEmpty {
            lines.append(String(format: L10n.string("Destination: %@"), formattedHost))
        }
        lines.append(ExternalLinkAddress.displayString(for: url))
        let reasons = confirmationReasons.map(Self.reasonDescription)
        if !reasons.isEmpty {
            lines.append("")
            lines.append(contentsOf: reasons.map { "• \($0)" })
        } else {
            lines.append("")
            lines.append("• \(L10n.string("Check this address carefully before opening it."))")
        }
        return lines.joined(separator: "\n")
    }

    static func reasonDescription(_ reason: MarkdownLinkConfirmationReasonFfi) -> String {
        switch reason {
        case .labelNotUrl:
            L10n.string("The link text doesn’t match the destination address.")
        case .labelHiddenCharacters:
            L10n.string("The link text contains hidden or bidirectional control characters.")
        case .internationalizedHost:
            L10n.string("The domain uses internationalized characters that can look like another site.")
        case .ipAddressHost:
            L10n.string("The link points directly to an IP address.")
        case .nonPublicHost:
            L10n.string("The link points to a local or non-public network address.")
        case .userinfo:
            L10n.string("The link includes a username or password before the domain.")
        case .nonDefaultPort:
            L10n.string("The link uses a non-standard port.")
        @unknown default:
            L10n.string("Check this address carefully before opening it.")
        }
    }
}

/// Shell-owned observable controller for presenting external-link confirmation alerts without
/// adding stored properties to `WorkspaceState`.
@MainActor
@Observable
final class ExternalLinkConfirmationController {
    var pending: PendingExternalLinkConfirmation?

    /// Where Copy Link writes; the general pasteboard outside tests.
    @ObservationIgnored private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func confirmAndOpen() {
        guard let confirmation = pending else { return }
        pending = nil
        let scheme = confirmation.url.scheme?.lowercased()
        let allowed =
            (scheme == "mailto" && MarkdownLinkVerdictRegistry.shared.isVerifiedMailto(confirmation.url))
            || MarkdownLinkPolicy.isAllowedExternalURL(confirmation.url)
        guard allowed else { return }
        NSWorkspace.shared.open(confirmation.url)
    }

    /// Copies the destination the alert names, without opening it, and closes the alert.
    func copyLink() {
        guard let confirmation = pending else { return }
        pending = nil
        pasteboard.clearContents()
        pasteboard.setString(confirmation.url.absoluteString, forType: .string)
    }

    func cancel() {
        pending = nil
    }
}

/// Bounded thread-safe registry of MDK `MarkdownLinkVerdictFfi.external` verdicts.
///
/// Fails closed on eviction: if `flagged` ever evicts an entry, any subsequent external URL not
/// explicitly recorded as clean requires confirmation rather than silently opening.
nonisolated final class MarkdownLinkVerdictRegistry: @unchecked Sendable {
    static let shared = MarkdownLinkVerdictRegistry()

    enum LookupResult: Equatable, Sendable {
        case flagged(PendingExternalLinkConfirmation)
        case clean
        case unknownAfterEviction
        case unknown
    }

    private let lock = NSLock()
    private var flagged: [String: PendingExternalLinkConfirmation] = [:]
    private var flaggedOrder: [String] = []
    private var hasEvictedFlagged = false
    private var clean: Set<String> = []
    private var cleanOrder: [String] = []
    private let maxFlaggedEntries = 512
    private let maxCleanEntries = 1024

    func recordFlagged(
        url: URL,
        displayHost: MarkdownLinkDisplayHostFfi?,
        confirmationReasons: [MarkdownLinkConfirmationReasonFfi]
    ) {
        guard !confirmationReasons.isEmpty else { return }
        let key = url.absoluteString
        let entry = PendingExternalLinkConfirmation(
            url: url,
            displayHost: displayHost,
            confirmationReasons: confirmationReasons
        )
        lock.withLock {
            clean.remove(key)
            if flagged[key] == nil {
                flaggedOrder.append(key)
            }
            flagged[key] = entry
            while flaggedOrder.count > maxFlaggedEntries {
                let evicted = flaggedOrder.removeFirst()
                flagged.removeValue(forKey: evicted)
                hasEvictedFlagged = true
            }
        }
    }

    func recordClean(url: URL) {
        let key = url.absoluteString
        lock.withLock {
            // If this URL was already seen with confirmation reasons elsewhere, keep it flagged.
            guard flagged[key] == nil else { return }
            if clean.insert(key).inserted {
                cleanOrder.append(key)
                while cleanOrder.count > maxCleanEntries {
                    let evicted = cleanOrder.removeFirst()
                    clean.remove(evicted)
                }
            }
        }
    }

    func lookup(for url: URL) -> LookupResult {
        let key = url.absoluteString
        return lock.withLock {
            if let entry = flagged[key] {
                return .flagged(entry)
            }
            if clean.contains(key) {
                return .clean
            }
            return hasEvictedFlagged ? .unknownAfterEviction : .unknown
        }
    }

    func isVerifiedMailto(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "mailto" else { return false }
        switch lookup(for: url) {
        case .flagged, .clean: return true
        case .unknown, .unknownAfterEviction: return false
        }
    }
}

@MainActor
extension WorkspaceState {
    /// Gate every tappable link rendered from peer-controlled Markdown before SwiftUI can fall
    /// through to LaunchServices. Acts on MDK's `MarkdownLinkVerdictFfi` while preserving
    /// `MarkdownLinkPolicy.isAllowedExternalURL` for web links: in-app routes open directly,
    /// external links with `confirmationReasons` (or unknown after eviction) ask before opening,
    /// clean MDK-verified `mailto:` links open, and unverified `mailto:` or disallowed schemes are
    /// discarded.
    func handleMessageLinkOpen(_ url: URL) -> OpenURLAction.Result {
        handleMessageLinkOpen(url, confirmationController: nil)
    }

    func handleMessageLinkOpen(
        _ url: URL,
        confirmationController: ExternalLinkConfirmationController?
    ) -> OpenURLAction.Result {
        if MarkdownLinkPolicy.isInternalNostrURL(url) {
            // A note, event or article has no in-app view: it opens on njump.me, on the user's
            // click alone, through the same system dispatch a web link in the message uses.
            if let reference = MarkdownLinkPolicy.nostrReference(from: url),
                let viewerURL = MarkdownLinkPolicy.eventViewerURL(for: reference)
            {
                return .systemAction(viewerURL)
            }
            Task { await handleNostrMessageLink(url) }
            return .handled
        }

        if let reference = MarmotProfileLink.profileReference(from: url) {
            Task { await openProfileReference(reference) }
            return .handled
        }

        let scheme = url.scheme?.lowercased()
        let isMailto = scheme == "mailto"
        let lookup = MarkdownLinkVerdictRegistry.shared.lookup(for: url)

        if isMailto {
            switch lookup {
            case .flagged(let confirmation):
                guard let confirmationController else { return .discarded }
                confirmationController.pending = confirmation
                return .handled
            case .clean:
                return .systemAction
            case .unknown, .unknownAfterEviction:
                return .discarded
            }
        }

        guard MarkdownLinkPolicy.isAllowedExternalURL(url) else { return .discarded }
        switch lookup {
        case .flagged(let confirmation):
            guard let confirmationController else { return .discarded }
            confirmationController.pending = confirmation
            return .handled
        case .unknownAfterEviction:
            guard let confirmationController else { return .discarded }
            confirmationController.pending = PendingExternalLinkConfirmation(
                url: url,
                displayHost: nil,
                confirmationReasons: []
            )
            return .handled
        case .clean, .unknown:
            return .systemAction
        }
    }

    private func handleNostrMessageLink(_ url: URL) async {
        guard let reference = MarkdownLinkPolicy.nostrReference(from: url) else { return }

        if MarkdownLinkPolicy.isResolvableProfileReference(reference) {
            await openProfileReference(reference)
        } else {
            backgroundStatus = L10n.string("This Nostr link type is not supported yet.")
        }
    }

    /// Shared destination for every profile reference the app consumes in-app (nostr autolinks,
    /// marmot profile autolinks, and OS-level marmot:// deep links): open or augment the New Chat
    /// composer against the referenced profile via the FFI `normalizeMemberRef` path.
    func openProfileReference(_ reference: String) async {
        let query = "nostr:\(reference)"
        if isNewChatComposerVisible {
            leaveActiveConversation()
            lastError = nil
            if hasInProgressNewChatComposition {
                await appendProfileReferenceToCurrentNewChat(query: query)
            } else {
                invalidateNewChatLookup()
                newChatRecipient = nil
                newChatQuery = query
                if case .invalid(let message) = await resolveNewChatQuery() {
                    lastError = message
                }
            }
        } else {
            showNewChat()
            newChatQuery = query
            if case .invalid(let message) = await resolveNewChatQuery() {
                lastError = message
            }
        }
    }

    private func appendProfileReferenceToCurrentNewChat(query: String) async {
        do {
            if let recipient = try await resolveNewChatRecipient(for: query) {
                _ = appendNewChatRecipient(recipient)
            }
        } catch {
            lastError = L10n.string("Enter a valid npub, profile link, or hex public key.")
        }
    }
}
