//
//  WorkspaceState+Links.swift
//  whitenoise-mac
//
//  Link-opening policy for untrusted message Markdown.
//

import AppKit
import Foundation
import MarmotKit
import SwiftUI

/// Confirmation payload carried from MDK's `MarkdownLinkVerdictFfi.external` when
/// `confirmationReasons` is non-empty.
nonisolated struct PendingExternalLinkConfirmation: Equatable, Sendable {
    let url: URL
    let displayHost: MarkdownLinkDisplayHostFfi?
    let confirmationReasons: [MarkdownLinkConfirmationReasonFfi]

    var formattedHost: String {
        guard let displayHost else { return "" }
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
        lines.append(url.absoluteString)
        let reasons = confirmationReasons.map(Self.reasonDescription)
        if !reasons.isEmpty {
            lines.append("")
            lines.append(contentsOf: reasons.map { "• \($0)" })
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

/// Bounded thread-safe registry mapping canonical external URLs to MDK's `MarkdownLinkVerdictFfi`
/// confirmation metadata so SwiftUI's `OpenURLAction` can present the verdict confirmation without
/// reclassifying destinations in the host.
nonisolated final class MarkdownLinkVerdictRegistry: @unchecked Sendable {
    static let shared = MarkdownLinkVerdictRegistry()

    private let lock = NSLock()
    private var entries: [String: PendingExternalLinkConfirmation] = [:]
    private var order: [String] = []
    private let maxEntries = 512

    func record(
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
            if entries[key] == nil {
                order.append(key)
            }
            entries[key] = entry
            while order.count > maxEntries {
                let evicted = order.removeFirst()
                entries.removeValue(forKey: evicted)
            }
        }
    }

    func confirmation(for url: URL) -> PendingExternalLinkConfirmation? {
        lock.withLock { entries[url.absoluteString] }
    }
}

@MainActor
extension WorkspaceState {
    /// Gate every tappable link rendered from peer-controlled Markdown before SwiftUI can fall
    /// through to LaunchServices. Acts on MDK's `MarkdownLinkVerdictFfi`: in-app routes open
    /// directly, external links with `confirmationReasons` ask before opening, and clean external
    /// `http`/`https`/`mailto` links open via the system action.
    func handleMessageLinkOpen(_ url: URL) -> OpenURLAction.Result {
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
        let isExternalScheme = scheme == "http" || scheme == "https" || scheme == "mailto"
        if let confirmation = MarkdownLinkVerdictRegistry.shared.confirmation(for: url), isExternalScheme {
            pendingExternalLinkConfirmation = confirmation
            return .handled
        }

        guard MarkdownLinkPolicy.isAllowedExternalURL(url) else { return .discarded }
        return .systemAction
    }

    func confirmAndOpenPendingExternalLink() {
        guard let confirmation = pendingExternalLinkConfirmation else { return }
        pendingExternalLinkConfirmation = nil
        NSWorkspace.shared.open(confirmation.url)
    }

    func cancelPendingExternalLinkConfirmation() {
        pendingExternalLinkConfirmation = nil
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
