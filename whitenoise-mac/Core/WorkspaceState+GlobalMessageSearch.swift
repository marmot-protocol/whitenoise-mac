//
//  WorkspaceState+GlobalMessageSearch.swift
//  whitenoise-mac
//
//  Sidebar message search state and result navigation; the search itself runs on MDK (`GlobalMessageSearchEngine`).
//

import Foundation
import MarmotKit

struct GlobalMessageSearchResult: Identifiable, Equatable, Sendable {
    let messageId: String
    let groupId: String
    let chatTitle: String
    let senderName: String
    var isOutgoing = false
    let timelineAt: UInt64
    let snippet: GlobalMessageSearchSnippet
    /// Who wrote the match, so the sidebar can say "You:" by account rather than by display name.
    var senderId: String = ""
    /// Disappearing-message deadline (Unix seconds) when set, so stale rows cannot reopen once expired.
    var retentionExpiresAt: UInt64? = nil

    var id: String { "\(groupId):\(messageId)" }
}

struct GlobalMessageSearchSnippet: Equatable, Sendable {
    let leading: String
    let match: String
    let trailing: String
    /// The snippet starts partway into the message, so `leading` opens with an added "…". A message
    /// that itself starts with "…" is not cut and leaves this false.
    var omitsLeadingText = false
}

struct GlobalMessageNavigationTarget: Equatable, Sendable {
    let requestId: UUID
    let groupId: String
    let messageId: String
    let searchQuery: String?

    init(requestId: UUID, groupId: String, messageId: String, searchQuery: String? = nil) {
        self.requestId = requestId
        self.groupId = groupId
        self.messageId = messageId
        self.searchQuery = searchQuery
    }
}

nonisolated struct GlobalMessageSearchScope: Equatable, Sendable {
    let groupId: String
    let title: String
    var hiddenMessageIDs: Set<String>? = nil
}

nonisolated enum GlobalMessageSearchText {
    private static let searchableScalars = CharacterSet.alphanumerics.union(.nonBaseCharacters)
    private static let snippetLeadLength = 32
    private static let snippetMatchLength = 96
    private static let snippetTailLength = 160

    static func tokens(in query: String) -> [String] {
        let normalized = normalize(query)
        var tokens: [String] = []
        var current = String.UnicodeScalarView()

        func flush() {
            guard !current.isEmpty else { return }
            tokens.append(String(current))
            current = String.UnicodeScalarView()
        }

        for scalar in normalized.unicodeScalars {
            if searchableScalars.contains(scalar) {
                current.append(scalar)
            } else {
                flush()
            }
        }
        flush()
        return tokens
    }

    static func matches(_ text: String, tokens: [String]) -> Bool {
        matches(searchableText: searchableText(text), tokens: tokens)
    }

    /// `text` folded the way `tokens(in:)` folds a query. Normalizing once and matching many
    /// queries against the result is what keeps an in-chat search's keystrokes cheap.
    static func searchableText(_ text: String) -> String {
        normalize(text)
    }

    /// `matches(_:tokens:)` for text already passed through `searchableText(_:)`.
    static func matches(searchableText normalized: String, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return false }
        var searchStart = normalized.startIndex
        for token in tokens {
            guard let range = normalized.range(of: token, range: searchStart..<normalized.endIndex) else {
                return false
            }
            searchStart = range.upperBound
        }
        return true
    }

    /// The snippet around the first token, found loosely (case, diacritics and width ignored), for
    /// the token searches that match that way.
    static func snippet(from text: String, tokens: [String]) -> GlobalMessageSearchSnippet {
        let flat = flattened(text)
        guard let first = tokens.first,
            let matchRange = flat.range(
                of: first,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
            )
        else {
            return unmatchedSnippet(flat)
        }
        return snippet(in: flat, around: matchRange)
    }

    /// The snippet around a match MDK found as one literal string (case folded, nothing else). The
    /// needle is flattened like the text, so a tab or bidi control inside it still finds the match,
    /// and it is found ignoring case only, so an accented or full-width look-alike earlier in the
    /// message is never the one highlighted.
    static func snippet(from text: String, literal needle: String) -> GlobalMessageSearchSnippet {
        let flat = flattened(text)
        let flatNeedle = flattened(needle)
        guard !flatNeedle.isEmpty, let matchRange = flat.range(of: flatNeedle, options: .caseInsensitive) else {
            return unmatchedSnippet(flat)
        }
        return snippet(in: flat, around: matchRange)
    }

    /// One line of text: bidi controls stripped and line breaks and tabs collapsed to a space.
    private static func flattened(_ text: String) -> String {
        PeerDisplayText.strippingBidiControls(text)
            .replacingOccurrences(of: "[\\r\\n\\t]+", with: " ", options: .regularExpression)
    }

    private static func unmatchedSnippet(_ flat: String) -> GlobalMessageSearchSnippet {
        GlobalMessageSearchSnippet(leading: boundedPrefix(flat, length: snippetTailLength), match: "", trailing: "")
    }

    private static func snippet(in flat: String, around matchRange: Range<String.Index>) -> GlobalMessageSearchSnippet {
        let leadStart =
            flat.index(
                matchRange.lowerBound,
                offsetBy: -snippetLeadLength,
                limitedBy: flat.startIndex
            ) ?? flat.startIndex
        let tailEnd =
            flat.index(
                matchRange.upperBound,
                offsetBy: snippetTailLength,
                limitedBy: flat.endIndex
            ) ?? flat.endIndex
        let visibleMatchEnd =
            flat.index(
                matchRange.lowerBound,
                offsetBy: snippetMatchLength,
                limitedBy: matchRange.upperBound
            ) ?? matchRange.upperBound
        let leadingEllipsis = leadStart == flat.startIndex ? "" : "…"
        let trailingEllipsis = tailEnd == flat.endIndex ? "" : "…"
        let elidedMatch = visibleMatchEnd == matchRange.upperBound ? "" : "…"
        return GlobalMessageSearchSnippet(
            leading: leadingEllipsis + String(flat[leadStart..<matchRange.lowerBound]),
            match: String(flat[matchRange.lowerBound..<visibleMatchEnd]),
            trailing: elidedMatch + String(flat[matchRange.upperBound..<tailEnd]) + trailingEllipsis,
            omitsLeadingText: leadStart != flat.startIndex
        )
    }

    private static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func boundedPrefix(_ text: String, length: Int) -> String {
        guard let end = text.index(text.startIndex, offsetBy: length, limitedBy: text.endIndex) else {
            return text
        }
        return String(text[..<end]) + "…"
    }
}

@MainActor
extension WorkspaceState {
    func scheduleSidebarMessageSearch(
        scopes requestedScopes: [GlobalMessageSearchScope]? = nil, blockedSenders: Set<String> = []
    ) {
        sidebarMessageSearchTask?.cancel()
        sidebarMessageSearchTask = nil
        sidebarMessageSearchResultsByGroupId = [:]
        sidebarMessageSearchResultQuery = ""

        let query = searchText
        guard MessageSearchQuery.needle(from: query) != nil else {
            isSearchingSidebarMessages = false
            return
        }
        guard let client, let account = activeAccount else {
            isSearchingSidebarMessages = false
            return
        }

        let scopes = requestedScopes ?? sidebarMessageSearchScopes
        let hiddenIds = scopes.reduce(into: [String: Set<String>]()) { ids, scope in
            ids[scope.groupId] =
                scope.hiddenMessageIDs ?? hiddenMessageIds(accountId: account.id, groupIdHex: scope.groupId)
        }
        let visibleGroupIds = Set(scopes.map(\.groupId))
        let nicknames = activeContactNicknames
        isSearchingSidebarMessages = true
        sidebarMessageSearchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                let results = try await FFIExecutor.runCancellable { checkCancellation in
                    try GlobalMessageSearchEngine.searchLatestByChat(
                        hiddenIdsByChat: hiddenIds, blockedSenders: blockedSenders,
                        client: client,
                        accountRef: account.accountRef,
                        localAccountId: account.accountIdHex,
                        localDisplayName: account.displayName,
                        nicknames: nicknames,
                        scopes: scopes,
                        query: query,
                        checkCancellation: checkCancellation
                    )
                }
                guard !Task.isCancelled,
                    self.activeAccountId == account.id,
                    requestedScopes != nil || Set(self.sidebarMessageSearchScopes.map(\.groupId)) == visibleGroupIds,
                    self.searchText == query
                else { return }
                self.sidebarMessageSearchResultsByGroupId = Dictionary(
                    uniqueKeysWithValues: results.map { ($0.groupId, $0) }
                )
                self.sidebarMessageSearchResultQuery = query
                self.isSearchingSidebarMessages = false
                self.sidebarMessageSearchTask = nil
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isSearchingSidebarMessages = false
                self.sidebarMessageSearchTask = nil
            }
        }
    }

    func invalidateSidebarMessageSearch(clearQuery: Bool, restart: Bool = false) {
        sidebarMessageSearchTask?.cancel()
        sidebarMessageSearchTask = nil
        sidebarMessageSearchResultsByGroupId = [:]
        sidebarMessageSearchResultQuery = ""
        isSearchingSidebarMessages = false
        if clearQuery {
            searchText = ""
        } else if restart, MessageSearchQuery.needle(from: searchText) != nil {
            scheduleSidebarMessageSearch()
        }
    }

    func sidebarMessageSearchResult(for chat: ChatItem, blockedSenders: Set<String> = []) -> GlobalMessageSearchResult?
    {
        guard sidebarMessageSearchResultQuery == searchText,
            !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let accountId = activeAccountId, let result = sidebarMessageSearchResultsByGroupId[chat.id],
            !hiddenMessageIds(accountId: accountId, groupIdHex: chat.id).contains(result.messageId),
            !blockedSenders.contains(result.senderId.lowercased())
        else { return nil }
        return result
    }

    private var sidebarMessageSearchScopes: [GlobalMessageSearchScope] {
        var seen = Set<String>()
        return (activeChats + archivedChats).compactMap { chat in
            guard seen.insert(chat.id).inserted else { return nil }
            return GlobalMessageSearchScope(groupId: chat.id, title: chat.title)
        }
    }

    @discardableResult
    func openGlobalMessageSearchResult(
        _ result: GlobalMessageSearchResult,
        searchQuery: String? = nil
    ) async -> GlobalMessageNavigationTarget? {
        guard let account = activeAccount,
            let chat = activeChats.first(where: { $0.id == result.groupId })
        else {
            return nil
        }

        if selectedChat?.id != chat.id {
            selectChat(chat)
        }

        guard activeAccountId == account.id, selectedChat?.id == chat.id else { return nil }
        let trimmedQuery = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = GlobalMessageNavigationTarget(
            requestId: UUID(),
            groupId: chat.id,
            messageId: result.messageId,
            searchQuery: trimmedQuery?.isEmpty == false ? trimmedQuery : nil
        )
        pendingMessageNavigation = target
        return target
    }

    func completePendingMessageNavigation(_ target: GlobalMessageNavigationTarget) {
        guard pendingMessageNavigation == target else { return }
        pendingMessageNavigation = nil
    }
}
