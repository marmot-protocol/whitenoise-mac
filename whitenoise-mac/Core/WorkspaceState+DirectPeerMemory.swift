//
//  WorkspaceState+DirectPeerMemory.swift
//  whitenoise-mac
//
//  Local, account-scoped memory of who a conversation was a one-to-one chat with, so a DM keeps
//  naming its peer after that peer leaves and the roster has nobody left to name it with.
//

import Foundation
import MarmotKit
import OSLog

private let directPeerMemoryLogger = Logger(subsystem: "com.whitenoise.storage", category: "DirectPeers")

/// How far the search for the person a chat was with has come. One that found them leaves nothing behind.
enum DepartedPeerSearch {
    case running(Task<Void, Never>)
    /// MDK could not be read. Every chat list asks for a search, so the next one has to wait.
    case failed(retryAfter: Date)
    /// Nobody else has written in it, as in a note to self, or several people have, as in a group.
    case foundNobody
}

@MainActor
extension WorkspaceState {
    func loadRememberedDirectPeers() {
        guard let directPeerMemoryStore else { return }
        do {
            rememberedDirectPeersByAccount = try directPeerMemoryStore.loadAll()
        } catch {
            directPeerMemoryLogger.error(
                "Failed to load protected direct-peer state: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func rememberedDirectPeer(groupIdHex: String, accountId: String) -> RememberedDirectPeer? {
        rememberedDirectPeersByAccount[accountId]?[groupIdHex]
    }

    /// Who each chat of `rows` that has lost its peer was with, as far as they are recorded.
    func departedPeers(of rows: [PresentedChatRowFfi], accountId: String) -> [String: RememberedDirectPeer] {
        rows.reduce(into: [:]) { peers, presented in
            guard presented.hasLostItsPeer else { return }
            let groupIdHex = presented.row.groupIdHex
            peers[groupIdHex] = rememberedDirectPeer(groupIdHex: groupIdHex, accountId: accountId)
        }
    }

    /// Record who the direct chats of a new list are with, while MDK still presents them.
    func rememberDirectPeers(presentedBy rows: [PresentedChatRowFfi], accountId: String) {
        var presentedPeers: [String: RememberedDirectPeer] = [:]
        for presented in rows {
            let groupIdHex = presented.row.groupIdHex
            let recorded = rememberedDirectPeer(groupIdHex: groupIdHex, accountId: accountId)
            if let peer = RememberedDirectPeer(presented: presented, recorded: recorded) {
                presentedPeers[groupIdHex] = peer
            } else if recorded != nil, presented.row.conversationKind == .group, !presented.hasLostItsPeer {
                // A chat of two that was given a name, or that more people have joined, is a group now. Its peer
                // must not name it again once the name or those people are gone.
                forgetDirectPeer(groupIdHex: groupIdHex, accountId: accountId)
            }
        }
        rememberDirectPeers(presentedPeers, accountId: accountId)
    }

    /// Take over what the profiles of `ids` say now about the people behind chats that have lost their peer. MDK
    /// keeps the names of everyone else up to date.
    func updateDepartedPeers(ids: Set<String>, account: AccountItem) {
        guard let newestChatList, newestChatList.account.id == account.id else { return }
        let updated = departedPeers(of: newestChatList.snapshot.rows, accountId: account.id).compactMapValues { peer in
            ids.contains(peer.accountIdHex)
                ? peerProfileFFICache[peer.accountIdHex].map { peer.updated(from: $0.resolved) } : nil
        }
        rememberDirectPeers(updated, accountId: account.id)
    }

    /// Record several conversations' peers at once, keyed by group id, with a single write.
    ///
    /// The record is one encrypted file per account, so recording a whole chat-list snapshot one
    /// peer at a time would rewrite it once per direct chat. Unchanged peers are skipped, and when
    /// nothing changed neither the file nor the observed dictionary is touched.
    func rememberDirectPeers(_ peersByGroupId: [String: RememberedDirectPeer], accountId: String) {
        var peers = rememberedDirectPeersByAccount[accountId] ?? [:]
        var changed = false
        for (groupIdHex, peer) in peersByGroupId
        where !groupIdHex.isEmpty && !peer.accountIdHex.isEmpty && peers[groupIdHex] != peer {
            peers[groupIdHex] = peer
            changed = true
        }
        guard changed else { return }
        rememberedDirectPeersByAccount[accountId] = peers
        persistRememberedDirectPeers(forAccountId: accountId)
    }

    private func forgetDirectPeer(groupIdHex: String, accountId: String) {
        guard rememberedDirectPeersByAccount[accountId]?[groupIdHex] != nil else { return }
        rememberedDirectPeersByAccount[accountId]?[groupIdHex] = nil
        if rememberedDirectPeersByAccount[accountId]?.isEmpty == true {
            rememberedDirectPeersByAccount[accountId] = nil
        }
        persistRememberedDirectPeers(forAccountId: accountId)
    }

    // MARK: - Finding out who a chat was with

    /// Look for the person behind each chat of `rows` that lost its peer before they were ever recorded: on an earlier
    /// version of the app, or on another device. Every chat list asks for it.
    func findDepartedPeers(of rows: [PresentedChatRowFfi], account: AccountItem, client: any MarmotRuntime) {
        let now = nowProvider()
        for presented in rows {
            let groupIdHex = presented.row.groupIdHex
            guard presented.hasLostItsPeer else {
                // The person is back, or it is a group now.
                resetDepartedPeerSearch(groupIdHex: groupIdHex)
                continue
            }
            guard rememberedDirectPeer(groupIdHex: groupIdHex, accountId: account.id) == nil else { continue }
            switch departedPeerSearches[groupIdHex] {
            case .running, .foundNobody:
                continue
            case .failed(let retryAfter) where now < retryAfter:
                continue
            case .failed, nil:
                departedPeerSearches[groupIdHex] = .running(
                    Task { [weak self] in
                        await self?.findDepartedPeer(groupIdHex: groupIdHex, account: account, client: client)
                    })
            }
        }
    }

    private func findDepartedPeer(groupIdHex: String, account: AccountItem, client: any MarmotRuntime) async {
        var found: RememberedDirectPeer?
        var outcome: DepartedPeerSearch?
        do {
            found = try await departedPeer(groupIdHex: groupIdHex, account: account, client: client)
            outcome = found == nil ? .foundNobody : nil
        } catch {
            outcome = .failed(retryAfter: nowProvider().addingTimeInterval(Self.departedPeerSearchRetryDelay))
        }
        // Leaving the account, or a list in which the chat is gone or has lost nobody, has cancelled the search.
        guard !Task.isCancelled, activeAccountId == account.id else { return }
        departedPeerSearches[groupIdHex] = outcome
        guard let found else { return }
        rememberDirectPeers([groupIdHex: found], accountId: account.id)
        redrawChats(account: account)
        requestPeerProfileRefresh(found.accountIdHex)
    }

    /// The one other member MDK still has for a chat this account left, else the one other person who wrote in it. Nil
    /// when there is no such person; throws when MDK could not be read.
    private func departedPeer(
        groupIdHex: String, account: AccountItem, client: any MarmotRuntime
    ) async throws -> RememberedDirectPeer? {
        let members = try await client.groupDetails(accountRef: account.accountRef, groupIdHex: groupIdHex).members
        let others = members.filter { !$0.isSelf }
        let peerId: String? =
            if others.count == 1 {
                others[0].memberIdHex
            } else {
                try await onlyOtherSender(
                    groupIdHex: groupIdHex, selfIdHex: account.accountIdHex, accountRef: account.accountRef,
                    client: client)
            }
        guard let peerId else { return nil }
        let profile = await resolvedPeerFFI(accountIdHex: peerId, activeAccount: account, client: client)
        return RememberedDirectPeer(accountIdHex: peerId, displayName: nil, pictureURL: nil).updated(from: profile)
    }

    /// The one sender in `groupIdHex`'s newest messages other than `selfIdHex`, or nil when they hold nobody else, or
    /// several others. Throws when they could not be read.
    private func onlyOtherSender(
        groupIdHex: String,
        selfIdHex: String,
        accountRef: String,
        client: any MarmotRuntime
    ) async throws -> String? {
        let limit = Self.departedPeerSearchMessageLimit
        return try await FFIExecutor.run { () -> String? in
            let page = try client.timelineMessages(
                accountRef: accountRef,
                query: TimelineMessageQueryFfi(
                    groupIdHex: groupIdHex,
                    search: nil,
                    sender: nil,
                    since: nil,
                    until: nil,
                    cursorGroupId: nil,
                    before: nil,
                    beforeMessageId: nil,
                    after: nil,
                    afterMessageId: nil,
                    limit: limit
                )
            )
            let others = Set(page.messages.map(\.sender)).subtracting([selfIdHex])
            return others.count == 1 ? others.first?.nilIfBlank : nil
        }
    }

    /// End the search for this chat's person, and let the next chat list start a new one.
    func resetDepartedPeerSearch(groupIdHex: String) {
        if case .running(let search) = departedPeerSearches.removeValue(forKey: groupIdHex) { search.cancel() }
    }

    func resetDepartedPeerSearches() {
        for groupIdHex in departedPeerSearches.keys { resetDepartedPeerSearch(groupIdHex: groupIdHex) }
    }

    // MARK: - Cleanup

    /// Forget every peer an account recorded. Called on account removal, where the owner is gone;
    /// ordinary sign-out deliberately retains them, like pinned chats and hidden messages.
    func purgeRememberedDirectPeers(accountId: String) {
        // The active account goes a moment later, and a search that ends before that would record somebody again.
        if accountId == activeAccountId { resetDepartedPeerSearches() }
        rememberedDirectPeersByAccount[accountId] = nil
        do {
            try directPeerMemoryStore?.remove(forAccountId: accountId)
        } catch {
            directPeerMemoryLogger.error(
                "Failed to purge direct-peer state for an account: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    /// Forget every remembered peer on the device — part of the "Delete All Local Data" reset.
    func clearAllRememberedDirectPeers() {
        rememberedDirectPeersByAccount = [:]
        do {
            try directPeerMemoryStore?.removeAll()
        } catch {
            directPeerMemoryLogger.error(
                "Failed to clear direct-peer state: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func persistRememberedDirectPeers(forAccountId accountId: String) {
        guard let directPeerMemoryStore else { return }
        do {
            let peers = rememberedDirectPeersByAccount[accountId] ?? [:]
            if peers.isEmpty {
                try directPeerMemoryStore.remove(forAccountId: accountId)
            } else {
                try directPeerMemoryStore.write(peers, forAccountId: accountId)
            }
        } catch {
            directPeerMemoryLogger.error(
                "Failed to persist direct-peer state: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}
