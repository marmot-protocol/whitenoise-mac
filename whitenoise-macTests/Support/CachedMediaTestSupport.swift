//
//  CachedMediaTestSupport.swift
//  whitenoise-macTests
//
//  For the suites about what has to leave the app's encrypted media cache: photos in it, and a
//  download held halfway that would put one back.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

protocol CachedMediaTestSupport: WorkspaceTestSupport {}

@MainActor
extension CachedMediaTestSupport {
    /// A workspace signed in to two profiles, launched on the first.
    func launched() async -> (WorkspaceState, FakeMarmotRuntime, MessageMediaDiskCache) {
        let otherProfile = AccountSummaryFfi(
            label: "Other Account", accountIdHex: String(repeating: "7", count: 64), localSigning: true,
            externalSigning: false, signedOut: false, running: false, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), otherProfile])
        runtime.installGroups([messageGroup()])
        let cache = MessageMediaDiskCache.makeIsolated()
        let workspace = WorkspaceState(mediaDiskCache: cache, clientFactory: { runtime })
        await workspace.bootstrap()
        return (workspace, runtime, cache)
    }

    func cachePhoto(
        _ byte: UInt8, of account: AccountItem, groupIdHex: String = "group", in cache: MessageMediaDiskCache
    ) async -> MessageMediaDiskCacheKey {
        let plaintext = Data("photo \(byte)".utf8)
        let key = MessageMediaDiskCacheKey(
            accountId: account.id, groupIdHex: groupIdHex,
            reference: mediaDiskCacheReference(plaintext: plaintext, ciphertextByte: byte))
        await cache.store(
            MessageMediaDownload(
                data: plaintext, fileName: "photo.bin", mediaType: "application/octet-stream",
                sizeBytes: UInt64(plaintext.count), payloadId: key.payloadID),
            for: key)
        return key
    }

    /// Starts the open profile's download of a photo and holds it at the media download gate.
    func startDownload(
        in workspace: WorkspaceState, on runtime: FakeMarmotRuntime
    ) async throws -> (photo: MessageMediaDiskCacheKey, load: Task<Void, Never>) {
        let account = try #require(workspace.activeAccount)
        let plaintext = Data("photo".utf8)
        let reference = mediaDiskCacheReference(plaintext: plaintext, ciphertextByte: 0xab)
        runtime.installMediaDownload(
            MediaDownloadResultFfi(
                plaintext: plaintext, fileName: "photo.bin", mediaType: "application/octet-stream",
                sizeBytes: UInt64(plaintext.count)), for: reference)
        let attachment = MessageMediaAttachment(id: "photo#0", reference: reference)
        let message = MessageItem(
            id: "photo", groupIdHex: "group", senderName: "Peer", body: "", sentAt: .now, isOutgoing: false,
            mediaAttachments: [attachment])
        workspace.selection = .chat("group")
        workspace.replaceMessages([message], groupIdHex: "group")
        runtime.mediaDownloadGateEnabled = true
        let load = Task { await workspace.loadMediaAttachment(attachment, for: message) }
        #expect(await waitFor { runtime.didReachMediaDownloadGate })
        return (MessageMediaDiskCacheKey(accountId: account.id, groupIdHex: "group", reference: reference), load)
    }

    func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}
