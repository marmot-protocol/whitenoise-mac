import CryptoKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// Disappearing messages go when their time is up: for every signed-in profile, however busy it is,
/// and with this app's copies of their attachments. MDK decides what has expired and when.
@MainActor
struct RetentionSweepTests: WorkspaceTestSupport {
    private static let otherProfile = AccountSummaryFfi(
        label: "Other Account", accountIdHex: String(repeating: "7", count: 64), localSigning: true,
        externalSigning: false, signedOut: false, running: false, unlinked: false)

    /// Each event used to push the waiting sweep back by the whole minimum gap, so a profile that
    /// kept receiving anything never reached it.
    @Test func aDueSweepRunsWhileTheProfileStaysBusy() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: 1)
        let sweeps = SweepCount()
        let scheduler = scheduler(runtime, minimumGap: .milliseconds(200)) { sweeps.record(failed: false) }
        scheduler.start()
        defer { scheduler.stop() }

        let sweptAgain = await waitFor(attempts: 300) {
            Self.emitActivity(on: runtime)
            return sweeps.count >= 2
        }

        #expect(sweptAgain)
    }

    @Test func aProfileIsSweptAgainOnlyOnceSomethingIsDue() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let sweeps = SweepCount()
        let scheduler = scheduler(runtime, minimumGap: .zero) { sweeps.record(failed: false) }
        scheduler.start()
        defer { scheduler.stop() }
        #expect(await waitFor { runtime.nextRetentionSweepDueCallCount == 1 })

        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(
            dueAtMs: UInt64(Date.now.timeIntervalSince1970 * 1_000) + 120_000)
        Self.emitActivity(on: runtime)
        #expect(await waitFor { runtime.nextRetentionSweepDueCallCount == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(sweeps.count == 1)

        // A message with less time left moves the sweep up.
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: 1)
        Self.emitActivity(on: runtime)
        #expect(await waitFor { sweeps.count >= 2 })
    }

    @Test func aFailedSweepIsNotRetriedBeforeItsBackoffHoweverBusyTheProfile() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: 1)
        let sweeps = SweepCount()
        let scheduler = scheduler(runtime, minimumGap: .zero) { sweeps.record(failed: true) }
        scheduler.start()
        defer { scheduler.stop() }
        #expect(await waitFor { runtime.nextRetentionSweepDueCallCount == 1 })

        for _ in 0..<5 { Self.emitActivity(on: runtime) }
        #expect(await waitFor { runtime.nextRetentionSweepDueCallCount == 6 })
        try await Task.sleep(for: .milliseconds(50))

        #expect(sweeps.count == 1)
    }

    /// MDK may not be able to say when to look next either, for the same reason that the sweep failed.
    @Test func aFailedSweepIsRetriedAfterItsBackoffAlsoWithoutADueTime() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextRetentionSweepDueError = FakeMarmotRuntimeError.unused
        let sweeps = SweepCount()
        let scheduler = RetentionSweepScheduler(
            accounts: [AccountItem.samples[0]], runtime: runtime, failureBackoff: .milliseconds(50)
        ) { _ in sweeps.record(failed: true) }
        scheduler.start()
        defer { scheduler.stop() }

        #expect(await waitFor { sweeps.count >= 2 })
    }

    /// The time left counts from when MDK was asked, not from when it answered.
    @Test func aSlowAnswerDoesNotPutTheSweepOff() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextRetentionSweepDueGate.isEnabled = true
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(
            dueAtMs: UInt64(Date.now.timeIntervalSince1970 * 1_000) + 1_000)
        let sweeps = SweepCount()
        let scheduler = scheduler(runtime, minimumGap: .zero) { sweeps.record(failed: false) }
        scheduler.start()
        defer { scheduler.stop() }
        #expect(await waitFor { runtime.nextRetentionSweepDueGate.didReach })

        try await Task.sleep(for: .seconds(1))
        runtime.nextRetentionSweepDueGate.release()

        #expect(await waitFor(attempts: 50) { sweeps.count >= 2 })
    }

    /// Only its end tells whether it failed, so nothing that happens meanwhile may arrange the next one.
    @Test func activityDuringAFailingSweepDoesNotBringItsRetryForward() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: 1)
        let sweeps = SweepCount()
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        let scheduler = scheduler(runtime, minimumGap: .zero) {
            let failed = sweeps.record(failed: true)
            await gate.passIfArmed()
            return failed
        }
        scheduler.start()
        defer { scheduler.stop() }
        #expect(await waitFor { gate.didReach })

        Self.emitActivity(on: runtime)
        #expect(await waitFor { runtime.nextRetentionSweepDueCallCount == 1 })
        gate.release()
        #expect(await waitFor { runtime.nextRetentionSweepDueCallCount == 2 })
        try await Task.sleep(for: .milliseconds(50))

        #expect(sweeps.count == 1)
    }

    /// MDK skips events when many arrive at once, and the skipped one may be all a quiet profile gets.
    @Test(arguments: [nil, UInt64.max])
    func aProfileIsSweptAgainWithoutAnyEvent(dueAtMs: UInt64?) async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: dueAtMs)
        let sweeps = SweepCount()
        let scheduler = RetentionSweepScheduler(
            accounts: [AccountItem.samples[0]], runtime: runtime, minimumGap: .zero, longestGap: .milliseconds(50)
        ) { _ in sweeps.record(failed: false) }
        scheduler.start()
        defer { scheduler.stop() }

        #expect(await waitFor { sweeps.count >= 2 })
    }

    @Test func aSweeperEndsWithTheSessionThatOwnsIt() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let listening = AtomicCounter()
        let ended = AtomicCounter()
        runtime.nextEventHandler = { _ in
            listening.increment()
            defer { ended.increment() }
            try await Task.sleep(for: .seconds(60))
            return nil
        }
        var sweeper: RetentionSweepScheduler? = scheduler(runtime, minimumGap: .zero) { false }
        sweeper?.start()
        #expect(await waitFor { listening.value == 1 })

        sweeper = nil

        #expect(await waitFor { ended.value == 1 })
    }

    @Test func everySignedInProfileIsSweptWhicheverOneIsOpen() async throws {
        let (workspace, runtime, cache) = await launched()
        let other = try #require(workspace.signedInAccounts.first { $0.id != workspace.activeAccountId })
        let expired = await cachePhoto(0xab, of: other, in: cache)
        let kept = await cachePhoto(0xcd, of: other, in: cache)
        runtime.retentionSweepReports[other.accountRef] = pruned([expired])

        let session = SessionState()
        session.startRetentionSweeps(in: workspace)

        #expect(await waitFor { Set(runtime.sweptRetentionAccountRefs) == Set(workspace.accounts.map(\.accountRef)) })
        #expect(await eventually { await cache.cachedDownload(for: expired) == nil })
        #expect(await cache.cachedDownload(for: kept) != nil)
        withExtendedLifetime(session) {}
    }

    /// Adding a profile takes over the window for as long as the user likes.
    @Test func profilesAreSweptWhileAnotherIsBeingAdded() async {
        let (workspace, runtime, _) = await launched()
        workspace.showAccountOnboarding()

        let session = SessionState()
        session.startRetentionSweeps(in: workspace)

        #expect(await waitFor { Set(runtime.sweptRetentionAccountRefs) == Set(workspace.accounts.map(\.accountRef)) })
        withExtendedLifetime(session) {}
    }

    /// The open chat used to sweep on its own and drop MDK's report, the only one that names the
    /// photos to delete.
    @Test func anExpiredPhotoLeavesTheCacheWhenItsChatIsOpen() async throws {
        let (workspace, runtime, cache) = await launched()
        let account = try #require(workspace.activeAccount)
        let expired = await cachePhoto(0xab, of: account, in: cache)
        runtime.retentionSweepReports[account.accountRef] = pruned([expired])
        var record = timelineMessage(
            id: "expired", groupIdHex: "group", sender: "peer", plaintext: "", recordedAt: 1)
        record.retentionSeconds = 60
        record.retentionExpiresAt = 1
        var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: 1, title: "Expiring")
        snapshot.messages = [ProjectionMigrationTests.conversationMessage(record)]
        runtime.conversationWindowInitialSnapshots["group"] = snapshot
        let conversation = ConversationViewModel(account: account, groupIdHex: "group", runtime: runtime)
        conversation.start(mode: .latest)
        #expect(await waitFor { conversation.snapshot != nil })
        try await Task.sleep(for: .milliseconds(50))

        _ = await workspace.sweepExpiredRetention(of: account)

        #expect(await cache.cachedDownload(for: expired) == nil)
        conversation.stop()
    }

    /// The cache cannot tell its files apart without its key, and MDK names an expired photo only once.
    @Test func anExpiredPhotoLeavesACacheThatCannotReadItsKey() async throws {
        let account = AccountItem.samples[0]
        let directory = MessageMediaDiskCache.isolatedDirectoryURL()
        let cache = MessageMediaDiskCache.makeIsolated()
        let expired = await cachePhoto(0xab, of: account, in: cache)
        #expect(await cache.cachedDownload(for: expired) != nil)

        let withoutKey = MessageMediaDiskCache(
            directoryResolver: { directory }, keyProvider: { throw FakeMarmotRuntimeError.unused }, keyDeleter: {})
        await withoutKey.purgeEntries(accountId: account.id, ciphertextSha256s: [expired.ciphertextSha256])

        #expect(await cache.cachedDownload(for: expired) == nil)
    }

    /// A download that was still running would write the photo back after the purge.
    @Test func aDownloadStillRunningDoesNotPutAnExpiredPhotoBack() async throws {
        let (workspace, runtime, cache) = await launched()
        let account = try #require(workspace.activeAccount)
        let (photo, load) = try await startDownload(in: workspace, on: runtime)

        runtime.retentionSweepReports[account.accountRef] = pruned([photo])
        _ = await workspace.sweepExpiredRetention(of: account)
        runtime.releaseMediaDownloadGate()
        await load.value
        #expect(
            await waitFor {
                workspace.mediaDiskStoreTasks.isEmpty && !workspace.mediaAttachmentDownloads.contains(photo)
            })

        #expect(await cache.cachedDownload(for: photo) == nil)
    }

    /// Two profiles in one group get the same encrypted photo, so its hash alone does not say whose it is.
    @Test func anotherProfilesDownloadOfTheSamePhotoGoesOn() async throws {
        let (workspace, runtime, cache) = await launched()
        let other = try #require(workspace.signedInAccounts.first { $0.id != workspace.activeAccountId })
        let (photo, load) = try await startDownload(in: workspace, on: runtime)

        runtime.retentionSweepReports[other.accountRef] = pruned([photo])
        _ = await workspace.sweepExpiredRetention(of: other)
        runtime.releaseMediaDownloadGate()
        await load.value

        #expect(await eventually { await cache.cachedDownload(for: photo) != nil })
    }

    /// Clearing every photo because one expired made the whole open chat load its pictures again.
    @Test func onlyTheExpiredPhotoIsCleared() async throws {
        let (workspace, runtime, cache) = await launched()
        let account = try #require(workspace.activeAccount)
        let expired = await cachePhoto(0xab, of: account, in: cache)
        let kept = await cachePhoto(0xcd, of: account, in: cache)
        let onScreen = workspace.mediaDownloadStateStore(forKey: "on screen")
        onScreen.update(.loaded(try #require(await cache.cachedDownload(for: kept))))
        runtime.retentionSweepReports[account.accountRef] = pruned([expired])

        _ = await workspace.sweepExpiredRetention(of: account)

        #expect(await cache.cachedDownload(for: expired) == nil)
        #expect(await cache.cachedDownload(for: kept) != nil)
        #expect(!onScreen.shouldStartAutomaticDownload)
    }

    private func scheduler(
        _ runtime: FakeMarmotRuntime, minimumGap: Duration, sweep: @escaping @MainActor () async -> Bool
    ) -> RetentionSweepScheduler {
        RetentionSweepScheduler(
            accounts: [AccountItem.samples[0]], runtime: runtime, minimumGap: minimumGap
        ) { _ in await sweep() }
    }

    private static func emitActivity(on runtime: FakeMarmotRuntime) {
        let account = AccountItem.samples[0]
        runtime.eventHub.emit(
            .groupStateUpdated(
                accountIdHex: account.accountIdHex, accountLabel: account.accountRef, groupIdHex: "group"))
    }

    /// A workspace signed in to two profiles, launched on the first.
    private func launched() async -> (WorkspaceState, FakeMarmotRuntime, MessageMediaDiskCache) {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.otherProfile])
        runtime.installGroups([messageGroup()])
        let cache = MessageMediaDiskCache.makeIsolated()
        let workspace = WorkspaceState(mediaDiskCache: cache, clientFactory: { runtime })
        await workspace.bootstrap()
        return (workspace, runtime, cache)
    }

    private func cachePhoto(
        _ byte: UInt8, of account: AccountItem, in cache: MessageMediaDiskCache
    ) async -> MessageMediaDiskCacheKey {
        let plaintext = Data("photo \(byte)".utf8)
        let key = MessageMediaDiskCacheKey(
            accountId: account.id, groupIdHex: "group",
            reference: mediaDiskCacheReference(plaintext: plaintext, ciphertextByte: byte))
        await cache.store(
            MessageMediaDownload(
                data: plaintext, fileName: "photo.bin", mediaType: "application/octet-stream",
                sizeBytes: UInt64(plaintext.count), payloadId: key.payloadID),
            for: key)
        return key
    }

    /// Starts the open profile's download of a photo and holds it at the media download gate.
    private func startDownload(
        in workspace: WorkspaceState, on runtime: FakeMarmotRuntime
    ) async throws -> (photo: MessageMediaDiskCacheKey, load: Task<Void, Never>) {
        let account = try #require(workspace.activeAccount)
        let plaintext = Data("photo".utf8)
        let reference = mediaDiskCacheReference(plaintext: plaintext, ciphertextByte: 0xab)
        runtime.installMediaRecord(
            MediaRecordFfi(
                messageIdHex: "expiring", attachmentIndex: 0, direction: "inbound", groupIdHex: "group",
                sender: "peer", reference: reference, caption: nil, recordedAt: 1, receivedAt: 1),
            download: MediaDownloadResultFfi(
                plaintext: plaintext, fileName: "photo.bin", mediaType: "application/octet-stream",
                sizeBytes: UInt64(plaintext.count)))
        let attachment = MessageMediaAttachment(id: "expiring#0", reference: reference)
        let message = MessageItem(
            id: "expiring", groupIdHex: "group", senderName: "Peer", body: "", sentAt: .now, isOutgoing: false,
            mediaAttachments: [attachment])
        workspace.selection = .chat("group")
        workspace.replaceMessages([message], groupIdHex: "group")
        runtime.mediaDownloadGateEnabled = true
        let load = Task { await workspace.loadMediaAttachment(attachment, for: message) }
        #expect(await waitFor { runtime.didReachMediaDownloadGate })
        return (MessageMediaDiskCacheKey(accountId: account.id, groupIdHex: "group", reference: reference), load)
    }

    private func pruned(_ photos: [MessageMediaDiskCacheKey]) -> RetentionSweepReportFfi {
        RetentionSweepReportFfi(groups: [
            RetentionSweepGroupOutcomeFfi(
                groupIdHex: "group", status: .pruned, prunedMessages: UInt64(photos.count), secretsDeleted: 0,
                mediaCiphertextSha256: photos.map(\.ciphertextSha256), failureKind: nil)
        ])
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
}

@MainActor
private final class SweepCount {
    private(set) var count = 0

    func record(failed: Bool) -> Bool {
        count += 1
        return failed
    }
}
