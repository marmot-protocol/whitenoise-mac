//
//  AccountAttachmentLibraryTests.swift
//  whitenoise-macTests
//
//  Regression and behavioral coverage for account-wide retained attachments (#1328).
//

import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

private nonisolated final class FakeAccountAttachmentVersion: AccountAttachmentVersion, @unchecked Sendable {
    let token: Int
    private let onChangeSince: @Sendable (AccountAttachmentVersion) -> AttachmentHistoryChangeFfi

    init(
        token: Int,
        onChangeSince: @escaping @Sendable (AccountAttachmentVersion) -> AttachmentHistoryChangeFfi = { _ in .unchanged
        }
    ) {
        self.token = token
        self.onChangeSince = onChangeSince
        super.init(noPointer: .init())
    }

    required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
        fatalError("Unexpected unsafe pointer initialization in FakeAccountAttachmentVersion")
    }

    override func changeSince(previous: AccountAttachmentVersion) -> AttachmentHistoryChangeFfi {
        onChangeSince(previous)
    }
}

@Suite(.serialized)
@MainActor
struct AccountAttachmentLibraryTests {
    @Test func filteredRestartStopsAtCursorMismatchAndWaitsForRetry() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        let emoji = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g-emoji",
            entry: emojiEntry(messageId: "emoji", timelineAt: 300)
        )
        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [emoji],
                    version: version,
                    nextCursor: AccountAttachmentCursor(noPointer: .init()),
                    nextExpiry: nil
                )
            ),
            .cursorMismatch,
            .page(page: AccountAttachmentPageFfi(entries: [], version: version, nextCursor: nil, nextExpiry: nil)),
        ]
        runtime.accountAttachmentHistoryVersionQueue = [version]
        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)

        // Page 1 (emoji-only) + page 2 (.cursorMismatch) must stop with .invalidPage instead of recursing forever.
        await model.refreshHistory()
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 2)
        #expect(model.error == .invalidPage)

        // Background version polling while errored with version == nil must not auto-retry the failed load.
        await model.refreshIfVersionChanged(refreshOnAdditions: true)
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 2)
        #expect(model.error == .invalidPage)

        // Explicit user retry still runs and clears the error.
        await model.refreshHistory()
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 3)
        #expect(model.error == nil)
    }

    @Test func versionPollingDoesNotCancelInFlightInitialLoad() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        let photo = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(
                messageId: "msg-1",
                fileName: "photo.png",
                category: .image,
                timelineAt: 200
            )
        )
        runtime.accountAttachmentHistoryPageQueue = [
            .page(page: AccountAttachmentPageFfi(entries: [photo], version: version, nextCursor: nil, nextExpiry: nil))
        ]
        runtime.accountAttachmentHistoryVersionQueue = [version]
        let pageGate = AsyncFfiGate()
        pageGate.isEnabled = true
        defer { pageGate.release() }
        runtime.accountAttachmentHistoryPageHook = {
            await pageGate.passIfArmed()
        }

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        let initialLoad = Task { await model.refreshHistory() }
        await pageGate.waitUntilReached()

        // Refocus / background version polling while initial load is in flight (version == nil) must not cancel it.
        await model.refreshIfVersionChanged(refreshOnAdditions: true)
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 1)

        pageGate.release()
        await initialLoad.value
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 1)
        #expect(model.items.count == 1)
        #expect(model.error == nil)
    }

    @Test func paginationSkipsFilteredEmptyPagesAndContinuesFromNextCursor() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let cursor1 = AccountAttachmentCursor(noPointer: .init())
        let cursor2 = AccountAttachmentCursor(noPointer: .init())
        let version1 = FakeAccountAttachmentVersion(token: 1)

        let skippedEmojiEntry = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g-emoji",
            entry: emojiEntry(messageId: "msg-emoji", timelineAt: 300)
        )
        let photoEntry = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(
                messageId: "msg-1",
                fileName: "photo.png",
                category: .image,
                timelineAt: 200
            )
        )
        let pdfEntry = AccountAttachmentEntryFfi(
            metadataLimited: true,
            groupIdHex: "g2",
            entry: sharedEntry(
                messageId: "msg-2",
                fileName: "report.pdf",
                category: .file,
                timelineAt: 100
            )
        )

        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [skippedEmojiEntry],
                    version: version1,
                    nextCursor: cursor1,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [photoEntry],
                    version: version1,
                    nextCursor: cursor2,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [pdfEntry],
                    version: version1,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        await model.refreshHistory(limit: 20)

        #expect(runtime.accountAttachmentHistoryPageCalls.count == 2)
        #expect(runtime.accountAttachmentHistoryPageCalls[0].cursor == nil)
        #expect(runtime.accountAttachmentHistoryPageCalls[1].cursor === cursor1)
        #expect(model.entries.map(\.entry.messageIdHex) == ["msg-1"])
        #expect(model.items.map(\.groupIdHex) == ["g1"])
        #expect(model.hasMore)
        #expect(!model.isLoading)
        #expect(model.error == nil)

        await model.loadMore(limit: 20)

        #expect(runtime.accountAttachmentHistoryPageCalls.count == 3)
        #expect(runtime.accountAttachmentHistoryPageCalls[2].cursor === cursor2)
        #expect(model.entries.map(\.entry.messageIdHex) == ["msg-1", "msg-2"])
        #expect(model.items.map(\.metadataLimited) == [false, true])
        #expect(!model.hasMore)
    }

    @Test func skippedFilteredPagesAreBoundedPerRequest() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        runtime.accountAttachmentHistoryPageQueue = (0..<12).map { _ in
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [],
                    version: version,
                    nextCursor: AccountAttachmentCursor(noPointer: .init()),
                    nextExpiry: nil
                )
            )
        }

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        await model.refreshHistory(limit: 10)

        #expect(runtime.accountAttachmentHistoryPageCalls.count == 9)
        #expect(model.entries.isEmpty)
        #expect(model.hasMore)
    }

    @Test func versionChangesDetectAdditionsAndRestartRequiredAndRecoverFromCursorMismatch() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let v1 = FakeAccountAttachmentVersion(token: 1)
        let vUnchanged = FakeAccountAttachmentVersion(token: 1) { _ in .unchanged }
        let vAdditions = FakeAccountAttachmentVersion(token: 2) { _ in .additions }
        let vRestart = FakeAccountAttachmentVersion(token: 3) { _ in .restartRequired }
        let vFinal = FakeAccountAttachmentVersion(token: 4)

        let first = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 10)
        )
        let refreshed = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m2", fileName: "two.png", category: .image, timelineAt: 20)
        )
        let afterMismatch = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g2",
            entry: sharedEntry(messageId: "m3", fileName: "three.png", category: .image, timelineAt: 30)
        )

        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [first],
                    version: v1,
                    nextCursor: AccountAttachmentCursor(noPointer: .init()),
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [refreshed],
                    version: vFinal,
                    nextCursor: AccountAttachmentCursor(noPointer: .init()),
                    nextExpiry: nil
                )
            ),
            .cursorMismatch,
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [afterMismatch],
                    version: vFinal,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]
        runtime.accountAttachmentHistoryVersionQueue = [vUnchanged, vAdditions, vRestart]

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        await model.refreshHistory()
        #expect(!model.hasNewerAdditions)
        #expect(model.entries.map(\.entry.messageIdHex) == ["m1"])

        await model.refreshIfVersionChanged()
        #expect(!model.hasNewerAdditions)
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 1)

        await model.refreshIfVersionChanged(refreshOnAdditions: false)
        #expect(model.hasNewerAdditions)
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 1)

        await model.refreshIfVersionChanged()
        #expect(!model.hasNewerAdditions)
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 2)
        #expect(model.entries.map(\.entry.messageIdHex) == ["m2"])

        // Simulated retention expiry / cursor invalidation while paging older history restarts cleanly.
        await model.loadMore()
        #expect(runtime.accountAttachmentHistoryPageCalls.count == 4)
        #expect(model.entries.map(\.entry.messageIdHex) == ["m3"])
        #expect(!model.hasMore)
    }

    @Test func updatingQuerySupersedesInFlightLoadAndAppliesNewFilter() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let firstLoadStarted = AsyncStream.makeStream(of: Void.self)
        let releaseFirstLoad = AsyncStream.makeStream(of: Void.self)
        let version = FakeAccountAttachmentVersion(token: 1)

        let unfilteredEntry = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g-old",
            entry: sharedEntry(messageId: "stale-msg", fileName: "stale.png", category: .image, timelineAt: 10)
        )
        let filteredEntry = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g-target",
            entry: sharedEntry(messageId: "fresh-msg", fileName: "fresh.png", category: .image, timelineAt: 20)
        )

        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [filteredEntry],
                    version: version,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [unfilteredEntry],
                    version: version,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]

        let hookCalls = LockedCounter()
        runtime.accountAttachmentHistoryPageHook = {
            if hookCalls.increment() == 1 {
                firstLoadStarted.continuation.yield(())
                for await _ in releaseFirstLoad.stream {
                    break
                }
            }
        }

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        let initialTask = Task { await model.refreshHistory() }
        await firstLoadStarted.stream.first(where: { _ in true })

        let targetQuery = AccountAttachmentQueryFfi(
            groups: ["g-target"],
            senders: [],
            minTimelineAt: nil,
            maxTimelineAt: nil
        )
        await model.updateQuery(targetQuery)
        releaseFirstLoad.continuation.finish()
        await initialTask.value

        #expect(model.query == targetQuery)
        #expect(model.entries.map(\.entry.messageIdHex) == ["fresh-msg"])
    }

    @Test func routesLocalAssetsTransfersDownloadsHandoffAndRemovalByItemGroup() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)

        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 20)
        )
        let entry2 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g2",
            entry: sharedEntry(messageId: "m2", fileName: "two.pdf", category: .file, timelineAt: 10)
        )

        let target2 = AttachmentLocalTargetFfi(
            messageIdHex: "m2",
            sourceMessageIdHex: "m2",
            attachmentIndex: 0
        )

        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry1, entry2],
                    version: version,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry1],
                    version: version,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]
        runtime.accountAttachmentHistoryVersionResult = FakeAccountAttachmentVersion(token: 2) { _ in
            .restartRequired
        }
        runtime.attachmentLocalAssetsByGroupIdHex = [
            "g1": [
                AttachmentLocalAssetFfi(
                    reference: "local-g1",
                    byteCount: 128,
                    verification: nil
                )
            ],
            "g2": [
                AttachmentLocalAssetFfi(
                    reference: nil,
                    byteCount: 0,
                    verification: nil
                )
            ],
        ]
        runtime.attachmentTransferSnapshotsByGroupIdHex = [
            "g1": [
                AttachmentTransferSnapshotFfi(
                    items: [
                        AttachmentTransferStatusFfi(
                            reference: "xfer-g1",
                            state: .ready,
                            policyBlockReason: nil,
                            attempt: 1,
                            received: 128,
                            total: 128,
                            retryAt: nil
                        )
                    ]
                )
            ],
            "g2": [
                AttachmentTransferSnapshotFfi(
                    items: [
                        AttachmentTransferStatusFfi(
                            reference: "xfer-g2",
                            state: .notRequested,
                            policyBlockReason: nil,
                            attempt: 0,
                            received: 0,
                            total: 256,
                            retryAt: nil
                        )
                    ]
                )
            ],
        ]
        runtime.attachmentControlResult = true

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        await model.refreshHistory()

        let owner = model.beginTransferObservation()
        let settledSubscriptions = await waitUntil {
            Set(runtime.attachmentTransferSubscriptionCalls.map(\.groupIdHex)) == ["g1", "g2"]
                && model.transferStatus(for: model.items[0])?.reference == "xfer-g1"
                && model.transferStatus(for: model.items[1])?.reference == "xfer-g2"
        }
        try #require(settledSubscriptions)

        let items = model.items
        #expect(model.localAsset(for: items[0])?.reference == "local-g1")
        #expect(model.localAsset(for: items[1])?.reference == nil)
        #expect(model.transferStatus(for: items[0])?.reference == "xfer-g1")
        #expect(model.transferStatus(for: items[1])?.reference == "xfer-g2")

        _ = try await model.downloadExplicitly(for: items[1])
        #expect(runtime.explicitAttachmentRequestTargets.last == target2)

        do {
            _ = try await model.openHandoff(for: items[1])
        } catch AttachmentHandoffFailure.notHeldLocally {
            // Expected when the fake runtime returns no handoff lease bytes.
        }
        #expect(runtime.openedAttachmentHandoffTargets.last == target2)

        let removed = try await model.control(for: items[1], reference: "xfer-g2", .remove)
        #expect(removed)
        #expect(runtime.controlledAttachments.last?.reference == "xfer-g2")
        #expect(runtime.controlledAttachments.last?.control == AttachmentControlFfi.remove)
        #expect(model.entries.map(\.entry.messageIdHex) == ["m1"])

        model.endTransferObservation(owner)
        #expect(runtime.attachmentTransferCancellationCount >= 2)
    }

    @Test func accountScopeStopCancelsLibraryAndStopsActiveObservations() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let session = SessionState()
        await session.activate(account: AccountItem.samples[0], runtime: runtime, connectivityAvailable: true)
        let scope = try #require(session.accountScope)
        let library = scope.attachmentLibrary
        let entry = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 10)
        )
        runtime.accountAttachmentHistoryPageResult = .page(
            page: AccountAttachmentPageFfi(
                entries: [entry],
                version: FakeAccountAttachmentVersion(token: 1),
                nextCursor: nil,
                nextExpiry: nil
            )
        )

        await library.refreshHistory()
        _ = library.beginTransferObservation()
        let settledSub = await waitUntil {
            runtime.attachmentTransferSubscriptionCalls.map(\.groupIdHex) == ["g1"]
        }
        try #require(settledSub)

        await session.deactivate()

        #expect(runtime.attachmentTransferCancellationCount == 1)
        await library.refreshIfVersionChanged()
        #expect(runtime.accountAttachmentHistoryVersionCallCount == 0)
    }

    @Test func successfulRetentionSweepInvalidatesAttachmentLibraryImmediately() async throws {
        let runtime = FakeMarmotRuntime(accounts: [discoverySearcherAccount])
        let v1 = FakeAccountAttachmentVersion(token: 1)
        let vPruned = FakeAccountAttachmentVersion(token: 2) { _ in .restartRequired }
        let entry = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "expiring.png", category: .image, timelineAt: 10)
        )
        runtime.accountAttachmentHistoryPageQueue = [
            .page(page: AccountAttachmentPageFfi(entries: [entry], version: v1, nextCursor: nil, nextExpiry: nil)),
            .page(page: AccountAttachmentPageFfi(entries: [], version: vPruned, nextCursor: nil, nextExpiry: nil)),
        ]
        runtime.accountAttachmentHistoryVersionResult = vPruned

        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let session = SessionState()
        await session.activate(account: workspace.activeAccount, runtime: runtime, connectivityAvailable: true)
        let library = try #require(session.accountScope).attachmentLibrary
        await library.refreshHistory()
        try #require(library.entries.count == 1)

        // Simulate the Media & Files window being open so invalidation refreshes immediately.
        let owner = library.beginTransferObservation()
        defer { library.endTransferObservation(owner) }

        session.startRetentionSweeps(in: workspace)

        #expect(await waitUntil { library.entries.isEmpty })
        await session.deactivate()
    }

    @Test func loadMorePreservesPendingAdditionsUntilRestartRefresh() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let v1 = FakeAccountAttachmentVersion(token: 1)
        let vAdditions = FakeAccountAttachmentVersion(token: 2) { _ in .additions }
        let cursor1 = AccountAttachmentCursor(noPointer: .init())

        let first = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 20)
        )
        let older = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m0", fileName: "older.png", category: .image, timelineAt: 10)
        )
        let newer = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m2", fileName: "two.png", category: .image, timelineAt: 30)
        )

        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [first],
                    version: v1,
                    nextCursor: cursor1,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [older],
                    version: v1,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [newer, first],
                    version: vAdditions,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]
        runtime.accountAttachmentHistoryVersionResult = vAdditions

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        await model.refreshHistory()
        await model.refreshIfVersionChanged(refreshOnAdditions: false)
        #expect(model.hasNewerAdditions)

        await model.loadMore()
        #expect(model.entries.map(\.entry.messageIdHex) == ["m1", "m0"])
        #expect(model.hasNewerAdditions)

        await model.refreshHistory()
        #expect(model.entries.map(\.entry.messageIdHex) == ["m2", "m1"])
        #expect(!model.hasNewerAdditions)
    }

    @Test func transferSnapshotRefreshesLocalAssetsOnlyForEmittingGroup() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 30)
        )
        let entry2 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g2",
            entry: sharedEntry(messageId: "m2", fileName: "two.png", category: .image, timelineAt: 20)
        )
        runtime.accountAttachmentHistoryPageResult = .page(
            page: AccountAttachmentPageFfi(
                entries: [entry1, entry2],
                version: version,
                nextCursor: nil,
                nextExpiry: nil
            )
        )
        // Only g2 emits a transfer snapshot while g1 emits none; g1 should not be re-read on g2's snapshot.
        runtime.attachmentTransferSnapshotsByGroupIdHex = [
            "g1": [],
            "g2": [
                AttachmentTransferSnapshotFfi(
                    items: [
                        AttachmentTransferStatusFfi(
                            reference: "xfer-g2",
                            state: .ready,
                            policyBlockReason: nil,
                            attempt: 1,
                            received: 64,
                            total: 64,
                            retryAt: nil
                        )
                    ]
                )
            ],
        ]

        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        await model.refreshHistory()
        let settled = await waitUntil {
            model.transferStatus(for: model.items[1])?.reference == "xfer-g2"
        }
        try #require(settled)

        let g1Calls = runtime.attachmentLocalAssetGroupCalls.filter { $0 == "g1" }.count
        let g2Calls = runtime.attachmentLocalAssetGroupCalls.filter { $0 == "g2" }.count
        #expect(g1Calls == 1)
        #expect(g2Calls == 2)
    }

    @Test func openAttachmentSourceNavigatesAndSynchronizesCoordinatorOnSwitchAndSignOut() async throws {
        let secondAccount = AccountSummaryFfi(
            label: "Second Account",
            accountIdHex: String(repeating: "6", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let group1 = messageGroup()
        let group2 = directGroup()
        let runtime = FakeMarmotRuntime(accounts: [discoverySearcherAccount, secondAccount])
        runtime.installGroups([group1, group2])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let coordinator = MediaLibraryWindowCoordinator(workspace: workspace)
        var mainWindowShown = 0
        coordinator.installPresentationActions(showLibrary: {}, showMain: { mainWindowShown += 1 })
        coordinator.open()
        #expect(coordinator.accountID == discoverySearcherAccount.label)

        let activeChat = try #require(workspace.activeChats.first { $0.id == group1.groupIdHex })
        let toArchive = try #require(workspace.activeChats.first { $0.id == group2.groupIdHex })

        let activeTarget = try #require(
            coordinator.openAttachmentSource(
                groupIdHex: activeChat.id,
                messageIdHex: "m-active"
            )
        )
        #expect(activeTarget.groupId == activeChat.id)
        #expect(activeTarget.messageId == "m-active")
        #expect(workspace.selectedChat?.id == activeChat.id)
        #expect(workspace.pendingMessageNavigation == activeTarget)

        await workspace.setChatArchived(toArchive, archived: true)
        try #require(workspace.archivedChats.contains { $0.id == toArchive.id })

        let archivedTarget = try #require(
            coordinator.openAttachmentSource(
                groupIdHex: toArchive.id,
                messageIdHex: "m-archived"
            )
        )
        #expect(archivedTarget.groupId == toArchive.id)
        #expect(archivedTarget.messageId == "m-archived")
        #expect(workspace.selectedChat?.id == toArchive.id)
        #expect(workspace.pendingMessageNavigation == archivedTarget)

        let missingTarget = coordinator.openAttachmentSource(
            groupIdHex: "g-gone",
            messageIdHex: "m-gone"
        )
        #expect(missingTarget == nil)
        #expect(workspace.selectedChat?.id == toArchive.id)
        // The main window says so, and comes forward to be read.
        #expect(workspace.backgroundStatus == L10n.string("The selected message is no longer available."))
        #expect(mainWindowShown == 3)

        let nextAccount = try #require(
            workspace.signedInAccounts.first { $0.accountIdHex == secondAccount.accountIdHex }
        )
        workspace.selectAccount(nextAccount)
        coordinator.synchronize()
        #expect(coordinator.accountID == nextAccount.id)

        workspace.showAccountOnboarding()
        coordinator.synchronize()
        #expect(!coordinator.isPresented)
        #expect(coordinator.accountID == nil)
    }

    @Test func viewSyncsRetainedFilterAndMovesKeyboardSelectionAcrossThumbnails() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 1_700_000_100)
        )
        let entry2 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m2", fileName: "two.png", category: .image, timelineAt: 1_700_000_050)
        )
        runtime.accountAttachmentHistoryPageResult = .page(
            page: AccountAttachmentPageFfi(
                entries: [entry1, entry2],
                version: version,
                nextCursor: nil,
                nextExpiry: nil
            )
        )

        let retainedQuery = AccountAttachmentQueryFfi(
            groups: ["g1"],
            senders: [],
            minTimelineAt: nil,
            maxTimelineAt: nil
        )
        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            query: retainedQuery
        )
        await model.refreshHistory()

        var presented: [SharedMediaViewerPresentation] = []
        let view = AccountMediaLibraryView(
            model: model,
            chatTitles: ["g1": "Alpha", "g2": "Beta"],
            onOpenMedia: { presented.append($0) }
        )

        let host = HostedViewWindow(view, size: CGSize(width: 540, height: 420))
        defer { host.close() }

        let filterDrawing = try #require(
            await host.settleDrawing { rep in
                DrawnText.contains("Alpha", in: rep) && !DrawnText.contains(L10n.string("All Chats"), in: rep)
            }
        )
        #expect(DrawnText.contains("Alpha", in: filterDrawing))

        let content = try #require(host.window.contentView)
        if let focusView = firstFocusableSubview(in: content) {
            _ = host.window.makeFirstResponder(focusView)
        }
        let rightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        sendKeyDown(in: host.window, keyCode: 124, characters: rightArrow)
        sendKeyDown(in: host.window, keyCode: 36, characters: "\r")

        let settledSecond = await host.settle { presented.count == 1 }
        try #require(settledSecond)
        #expect(presented.first?.items[presented.first?.initialIndex ?? 0].messageIdHex == "m2")
    }

    @Test func sharedMediaViewerLayerForwardsShowInChatAction() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = AccountAttachmentLibraryViewModel(accountRef: "desktop", runtime: runtime)
        let entry = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 100)
        )
        runtime.accountAttachmentHistoryPageResult = .page(
            page: AccountAttachmentPageFfi(
                entries: [entry],
                version: FakeAccountAttachmentVersion(token: 1),
                nextCursor: nil,
                nextExpiry: nil
            )
        )
        await model.refreshHistory()
        let item = try #require(model.items.first)
        let presentation = try #require(
            SharedMediaViewerPresentation(items: model.items, initial: item, origin: .library))

        let viewerHost = SharedMediaViewerHost()
        var shownItem: RetainedAttachmentItem?
        viewerHost.present(
            presentation,
            model: model,
            senders: [:],
            onShowInChat: { shownItem = $0 }
        )

        let host = HostedViewWindow(SharedMediaViewerLayer(host: viewerHost), size: CGSize(width: 640, height: 480))
        defer { host.close() }

        _ = try #require(await host.steadyDrawing())
        sendKeyDown(in: host.window, keyCode: 36, characters: "\r", modifierFlags: [.command])
        let settledShowInChat = await host.settle { shownItem?.id == item.id }
        #expect(settledShowInChat)
    }

    @Test func viewSupportsAdditionsBannerReturnToOpenAndShowInChatWithAccessibility() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let v1 = FakeAccountAttachmentVersion(token: 1)
        let v2 = FakeAccountAttachmentVersion(token: 2) { _ in .additions }
        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 1_700_000_000)
        )
        let entry2 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g2",
            entry: sharedEntry(messageId: "m2", fileName: "two.png", category: .image, timelineAt: 1_700_000_100)
        )
        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(entries: [entry1], version: v1, nextCursor: nil, nextExpiry: nil)
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry2, entry1],
                    version: v2,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]
        runtime.accountAttachmentHistoryVersionResult = v2

        var openedSources: [(String, String)] = []
        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            onOpenSourceMessage: { groupIdHex, messageIdHex in
                openedSources.append((groupIdHex, messageIdHex))
            }
        )

        var presented: [SharedMediaViewerPresentation] = []
        let view = AccountMediaLibraryView(
            model: model,
            chatTitles: ["g1": "Alpha", "g2": "Beta"],
            onOpenMedia: { presented.append($0) }
        )

        let host = HostedViewWindow(view, size: CGSize(width: 540, height: 420))
        defer { host.close() }

        let settledInitial = await host.settle { model.entries.count == 1 && !model.isLoading }
        try #require(settledInitial)

        // Verify rendered category picker, chat filter, and empty Files toggle via real UI clicks.
        let initialDrawing = try #require(
            await host.settleDrawing { rep in
                DrawnText.contains(L10n.string("Media"), in: rep)
                    && DrawnText.contains(L10n.string("Files"), in: rep)
                    && DrawnText.contains(L10n.string("All Chats"), in: rep)
            }
        )
        if let filesPoint = DrawnText.center(of: L10n.string("Files"), in: initialDrawing) {
            host.click(at: filesPoint)
            let filesDrawing = try #require(
                await host.settleDrawing { rep in
                    DrawnText.contains(L10n.string("No files"), in: rep)
                }
            )
            #expect(DrawnText.contains(L10n.string("No files"), in: filesDrawing))
            if let mediaPoint = DrawnText.center(of: L10n.string("Media"), in: filesDrawing) {
                host.click(at: mediaPoint)
                let mediaReturned = await host.settleDrawing { rep in
                    !DrawnText.contains(L10n.string("No files"), in: rep)
                }
                #expect(mediaReturned != nil)
            }
        }
        let content = try #require(host.window.contentView)

        // Verify Return triggers viewer opening on the current visual item.
        if let focusView = firstFocusableSubview(in: content) {
            _ = host.window.makeFirstResponder(focusView)
        }
        sendKeyDown(in: host.window, keyCode: 36, characters: "\r")
        let settledOpen = await host.settle { presented.count == 1 }
        try #require(settledOpen)
        #expect(presented.first?.origin == .library)
        #expect(presented.first?.items.first?.messageIdHex == "m1")

        // Verify Show in Chat routes the originating group/message id cleanly.
        if let firstItem = model.items.first {
            await model.showInChat(firstItem)
        }
        #expect(openedSources.count == 1)
        #expect(openedSources.first?.0 == "g1")
        #expect(openedSources.first?.1 == "m1")

        // Verify additions banner renders and triggers a clean reload when refreshed.
        await model.refreshIfVersionChanged(refreshOnAdditions: false)
        let bannerDrawing = await host.settleDrawing { rep in
            DrawnText.contains(L10n.string("New media available"), in: rep)
                && DrawnText.contains(L10n.string("Refresh"), in: rep)
        }
        let settledDrawing = try #require(bannerDrawing)
        #expect(DrawnText.contains(L10n.string("New media available"), in: settledDrawing))
        #expect(DrawnText.contains(L10n.string("Refresh"), in: settledDrawing))

        if let refreshPoint = DrawnText.center(of: L10n.string("Refresh"), in: settledDrawing) {
            host.click(at: refreshPoint)
            let reloaded = await host.settle { model.entries.count == 2 && !model.hasNewerAdditions }
            #expect(reloaded)
        } else {
            Issue.record("Expected Refresh button center in rendered additions banner")
        }
    }

    @Test func supersededRefreshLocalAssetsDoesNotOverwriteReplacementFilterAssets() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let entryA = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-a",
            entry: sharedEntry(messageId: "m-a", fileName: "a.png", category: .image, timelineAt: 1_700_000_000)
        )
        let entryB = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-b",
            entry: sharedEntry(messageId: "m-b", fileName: "b.png", category: .image, timelineAt: 1_700_000_100)
        )
        let targetA = AttachmentLocalTargetFfi(messageIdHex: "m-a", sourceMessageIdHex: "m-a", attachmentIndex: 0)
        let targetB = AttachmentLocalTargetFfi(messageIdHex: "m-b", sourceMessageIdHex: "m-b", attachmentIndex: 0)
        let assetA = AttachmentLocalAssetFfi(
            reference: "ref-a",
            byteCount: 100,
            verification: nil
        )
        let assetB = AttachmentLocalAssetFfi(
            reference: "ref-b",
            byteCount: 200,
            verification: nil
        )
        runtime.attachmentLocalAssetsByGroupIdHex = [
            "group-a": [assetA],
            "group-b": [assetB],
        ]
        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entryA],
                    version: FakeAccountAttachmentVersion(token: 1),
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entryB],
                    version: FakeAccountAttachmentVersion(token: 1),
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]

        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            query: AccountAttachmentQueryFfi(groups: ["group-a"], senders: [], minTimelineAt: nil, maxTimelineAt: nil),
            historyPollInterval: nil
        )
        await model.refreshHistory()

        let assetAGate = AsyncFfiGate()
        assetAGate.isEnabled = true
        let callCounter = LockedCounter()
        runtime.attachmentLocalAssetsHook = {
            if callCounter.increment() == 1 {
                await assetAGate.passIfArmed()
            }
        }

        let staleRefresh = Task { await model.refreshLocalAssets() }
        await assetAGate.waitUntilReached()

        await model.updateQuery(
            AccountAttachmentQueryFfi(groups: ["group-b"], senders: [], minTimelineAt: nil, maxTimelineAt: nil)
        )
        assetAGate.release()
        await staleRefresh.value

        let keyA = RetainedAttachmentTargetKey(groupIdHex: "group-a", target: targetA)
        let keyB = RetainedAttachmentTargetKey(groupIdHex: "group-b", target: targetB)
        #expect(model.localAssetsByKey[keyA] == nil)
        #expect(model.localAssetsByKey[keyB] == assetB)
    }

    @Test func backToBackLoadMoreCallsReserveLoadingSynchronouslyAndReadNextPageOnce() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        let cursor = AccountAttachmentCursor(noPointer: .init())
        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 1_700_000_200)
        )
        let entry2 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-1",
            entry: sharedEntry(messageId: "m2", fileName: "two.png", category: .image, timelineAt: 1_700_000_100)
        )
        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry1],
                    version: version,
                    nextCursor: cursor,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry2],
                    version: version,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry2],
                    version: version,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]

        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            historyPollInterval: nil
        )
        await model.refreshHistory()
        try #require(model.entries.count == 1)
        try #require(model.hasMore)

        let pageGate = AsyncFfiGate()
        pageGate.isEnabled = true
        runtime.accountAttachmentHistoryPageHook = {
            await pageGate.passIfArmed()
        }

        // Queue two Load More actions before the child task starts; the first must reserve
        // `isLoading` synchronously so the second does not read the same cursor again.
        let first = Task { await model.loadMore() }
        let second = Task { await model.loadMore() }
        await pageGate.waitUntilReached()
        pageGate.release()
        await first.value
        await second.value

        #expect(runtime.accountAttachmentHistoryPageCalls.count == 2)
        #expect(model.entries.map(\.entry.messageIdHex) == ["m1", "m2"])
        #expect(!model.isLoading)
    }

    @Test func fullAssetRefreshPreservesNewerPerGroupTransferCompletionUpdate() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        let entryA = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-a",
            entry: sharedEntry(messageId: "m-a", fileName: "a.pdf", category: .file, timelineAt: 1_700_000_200)
        )
        let entryB = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-b",
            entry: sharedEntry(messageId: "m-b", fileName: "b.pdf", category: .file, timelineAt: 1_700_000_100)
        )
        let targetA = AttachmentLocalTargetFfi(messageIdHex: "m-a", sourceMessageIdHex: "m-a", attachmentIndex: 0)
        let targetB = AttachmentLocalTargetFfi(messageIdHex: "m-b", sourceMessageIdHex: "m-b", attachmentIndex: 0)
        let absentAsset = AttachmentLocalAssetFfi(reference: nil, byteCount: 0, verification: nil)
        let readyAssetA = AttachmentLocalAssetFfi(reference: "ref-a-ready", byteCount: 512, verification: nil)
        let readyAssetB = AttachmentLocalAssetFfi(reference: "ref-b-ready", byteCount: 1024, verification: nil)

        runtime.accountAttachmentHistoryPageResult = .page(
            page: AccountAttachmentPageFfi(
                entries: [entryA, entryB],
                version: version,
                nextCursor: nil,
                nextExpiry: nil
            )
        )
        runtime.attachmentLocalAssetsByGroupIdHex = [
            "group-a": [absentAsset],
            "group-b": [absentAsset],
        ]
        runtime.attachmentReadyGate.isEnabled = true
        runtime.attachmentTransferSnapshotsByGroupIdHex = [
            "group-a": [
                AttachmentTransferSnapshotFfi(
                    items: [
                        AttachmentTransferStatusFfi(
                            reference: "xfer-a",
                            state: .ready,
                            policyBlockReason: nil,
                            attempt: 1,
                            received: 512,
                            total: 512,
                            retryAt: nil
                        )
                    ]
                )
            ],
            "group-b": [],
        ]

        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            historyPollInterval: nil
        )
        defer { model.stop() }
        await model.refreshHistory()
        await runtime.attachmentReadyGate.waitUntilReached()

        // Full refresh reads group-a (still absent), then blocks while awaiting group-b.
        let groupBGate = AsyncFfiGate()
        groupBGate.isEnabled = true
        let callCounter = LockedCounter()
        runtime.attachmentLocalAssetsHook = {
            if callCounter.increment() == 2 {
                await groupBGate.passIfArmed()
            }
        }

        let fullRefresh = Task { await model.refreshLocalAssets() }
        await groupBGate.waitUntilReached()

        // While group-b is suspended, group-a's transfer completes and reloads its ready asset.
        runtime.attachmentLocalAssetsByGroupIdHex = [
            "group-a": [readyAssetA],
            "group-b": [readyAssetB],
        ]
        runtime.attachmentReadyGate.release()

        let keyA = RetainedAttachmentTargetKey(groupIdHex: "group-a", target: targetA)
        let keyB = RetainedAttachmentTargetKey(groupIdHex: "group-b", target: targetB)
        let groupAReady = await waitUntil { model.localAssetsByKey[keyA] == readyAssetA }
        try #require(groupAReady)

        // Letting the earlier full refresh finish must not overwrite group-a's newer ready asset.
        groupBGate.release()
        await fullRefresh.value

        #expect(model.localAssetsByKey[keyA] == readyAssetA)
        #expect(model.localAssetsByKey[keyB] == readyAssetB)
    }

    @Test func loadMoreDetectsNewerAdditionsWithoutAdvancingBaselineVersion() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let v1 = FakeAccountAttachmentVersion(token: 1)
        let v2 = FakeAccountAttachmentVersion(token: 2) { previous in
            (previous as? FakeAccountAttachmentVersion)?.token == 1 ? .additions : .unchanged
        }
        let cursor = AccountAttachmentCursor(noPointer: .init())
        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 1_700_000_200)
        )
        let entry2 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-1",
            entry: sharedEntry(messageId: "m2", fileName: "two.png", category: .image, timelineAt: 1_700_000_100)
        )
        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry1],
                    version: v1,
                    nextCursor: cursor,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry2],
                    version: v2,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]
        runtime.accountAttachmentHistoryVersionResult = v2

        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            historyPollInterval: nil
        )
        await model.refreshHistory()
        try #require(!model.hasNewerAdditions)

        // Loading an older page that reports a newer account version must surface the additions
        // banner immediately and keep the first-page baseline so subsequent polls still detect it.
        await model.loadMore()
        #expect(model.entries.map(\.entry.messageIdHex) == ["m1", "m2"])
        #expect(model.hasNewerAdditions)

        await model.refreshIfVersionChanged(refreshOnAdditions: false)
        #expect(model.hasNewerAdditions)
    }

    @Test func perTargetAssetRevisionPreservesUnobservedTargetsWhenTransferReloadsSubset() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let version = FakeAccountAttachmentVersion(token: 1)
        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-a",
            entry: sharedEntry(messageId: "m1", fileName: "first.pdf", category: .file, timelineAt: 1_700_000_300)
        )
        let entry2 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-a",
            entry: sharedEntry(messageId: "m2", fileName: "second.pdf", category: .file, timelineAt: 1_700_000_200)
        )
        let entryB = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "group-b",
            entry: sharedEntry(messageId: "mb", fileName: "other.pdf", category: .file, timelineAt: 1_700_000_100)
        )
        let target1 = AttachmentLocalTargetFfi(messageIdHex: "m1", sourceMessageIdHex: "m1", attachmentIndex: 0)
        let target2 = AttachmentLocalTargetFfi(messageIdHex: "m2", sourceMessageIdHex: "m2", attachmentIndex: 0)
        let cursor = AccountAttachmentCursor(noPointer: .init())
        let absent = AttachmentLocalAssetFfi(reference: nil, byteCount: 0, verification: nil)
        let ready1 = AttachmentLocalAssetFfi(reference: "ref-m1-ready", byteCount: 100, verification: nil)
        let ready2 = AttachmentLocalAssetFfi(reference: "ref-m2-ready", byteCount: 200, verification: nil)

        runtime.accountAttachmentHistoryPageQueue = [
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry1],
                    version: version,
                    nextCursor: cursor,
                    nextExpiry: nil
                )
            ),
            .page(
                page: AccountAttachmentPageFfi(
                    entries: [entry2, entryB],
                    version: version,
                    nextCursor: nil,
                    nextExpiry: nil
                )
            ),
        ]
        runtime.attachmentLocalAssetsByGroupIdHex = [
            "group-a": [absent],
            "group-b": [absent],
        ]
        runtime.attachmentReadyGate.isEnabled = true
        runtime.attachmentTransferSnapshotsByGroupIdHex = [
            "group-a": [
                AttachmentTransferSnapshotFfi(
                    items: [
                        AttachmentTransferStatusFfi(
                            reference: "xfer-m1",
                            state: .ready,
                            policyBlockReason: nil,
                            attempt: 1,
                            received: 100,
                            total: 100,
                            retryAt: nil
                        )
                    ]
                )
            ],
            "group-b": [],
        ]

        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            historyPollInterval: nil
        )
        defer { model.stop() }
        await model.refreshHistory()
        await runtime.attachmentReadyGate.waitUntilReached()

        // Page 2 adds target2 in group-a and group-b; gate group-b during page 2's full asset read
        // while group-a's existing subscription (covering only target1) commits ready1.
        runtime.attachmentLocalAssetsByGroupIdHex = [
            "group-a": [absent, ready2],
            "group-b": [absent],
        ]
        let groupBGate = AsyncFfiGate()
        groupBGate.isEnabled = true
        let callCounter = LockedCounter()
        runtime.attachmentLocalAssetsHook = {
            if callCounter.increment() == 2 {
                await groupBGate.passIfArmed()
            }
        }

        let loadMoreTask = Task { await model.loadMore() }
        await groupBGate.waitUntilReached()

        runtime.attachmentLocalAssetsByGroupIdHex = [
            "group-a": [ready1],
            "group-b": [absent],
        ]
        runtime.attachmentReadyGate.release()

        let key1 = RetainedAttachmentTargetKey(groupIdHex: "group-a", target: target1)
        let key2 = RetainedAttachmentTargetKey(groupIdHex: "group-a", target: target2)
        let ready1Applied = await waitUntil { model.localAssetsByKey[key1] == ready1 }
        try #require(ready1Applied)

        groupBGate.release()
        await loadMoreTask.value

        // target1 keeps the newer per-chat update, AND target2 from the full refresh is preserved!
        #expect(model.localAssetsByKey[key1] == ready1)
        #expect(model.localAssetsByKey[key2] == ready2)
    }

    @Test func observeHistoryUpdatesRefreshesEmptyLibraryAndFlagsNewAdditionsWhileOpen() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let v1 = FakeAccountAttachmentVersion(token: 1)
        let v2 = FakeAccountAttachmentVersion(token: 2) { _ in .additions }
        let v3 = FakeAccountAttachmentVersion(token: 3) { _ in .additions }
        let entry1 = AccountAttachmentEntryFfi(
            metadataLimited: false,
            groupIdHex: "g1",
            entry: sharedEntry(messageId: "m1", fileName: "one.png", category: .image, timelineAt: 1_700_000_000)
        )
        runtime.accountAttachmentHistoryPageQueue = [
            .page(page: AccountAttachmentPageFfi(entries: [], version: v1, nextCursor: nil, nextExpiry: nil)),
            .page(page: AccountAttachmentPageFfi(entries: [entry1], version: v2, nextCursor: nil, nextExpiry: nil)),
        ]
        runtime.accountAttachmentHistoryVersionResult = v1

        let model = AccountAttachmentLibraryViewModel(
            accountRef: "desktop",
            runtime: runtime,
            historyPollInterval: .milliseconds(15)
        )

        let observer = Task { await model.observeHistoryUpdates() }
        defer { observer.cancel() }

        let loadedEmpty = await waitUntil { !model.isLoading && runtime.accountAttachmentHistoryPageCalls.count >= 1 }
        try #require(loadedEmpty)
        #expect(model.entries.isEmpty)

        // New attachment arrives while the empty library is still open: it auto-populates.
        runtime.accountAttachmentHistoryVersionResult = v2
        let populated = await waitUntil { model.entries.count == 1 }
        #expect(populated)
        #expect(!model.hasNewerAdditions)

        // Another attachment arrives while populated: surfaces the Refresh banner without jumping scroll.
        runtime.accountAttachmentHistoryVersionResult = v3
        let flaggedAdditions = await waitUntil { model.hasNewerAdditions }
        #expect(flaggedAdditions)
    }

    @Test func mediaLibraryWindowCoordinatorCancelsChatDictationOnOpenAndFocus() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        var engineCancelCount = 0
        let engine = DictationEngine { _, _, _ in
            DictationSession(
                finish: { DictationResult(text: "", isComplete: true) },
                cancel: { engineCancelCount += 1 }
            )
        }
        let controller = ComposerDictationController(engine: engine)
        var draftRestorations = 0
        controller.begin(
            localeIdentifiers: ["en-US"],
            restoreDraft: { draftRestorations += 1 },
            onFinish: { _ in }
        )
        try #require(await waitUntil { controller.state == .listening })

        let libraryWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        libraryWindow.isReleasedWhenClosed = false
        let otherWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        otherWindow.isReleasedWhenClosed = false
        defer {
            libraryWindow.close()
            otherWindow.close()
        }

        let coordinator = MediaLibraryWindowCoordinator(workspace: workspace)
        var openCancelCount = 0
        coordinator.installDictationCanceller {
            openCancelCount += 1
            controller.cancel(restoringDraft: true)
        }
        coordinator.register(libraryWindow)

        // Focusing an unrelated window leaves dictation active.
        coordinator.cancelChatDictation(controller, whenFocused: otherWindow)
        #expect(controller.state == .listening)
        #expect(draftRestorations == 0)

        // Focusing Media & Files cancels dictation and restores the draft.
        coordinator.cancelChatDictation(controller, whenFocused: libraryWindow)
        #expect(controller.state == .idle)
        #expect(engineCancelCount == 1)
        #expect(draftRestorations == 1)

        // Opening via coordinator also invokes the installed canceller.
        coordinator.open(show: {})
        #expect(openCancelCount == 1)
    }

    @Test func windowViewUsesPreferredLocaleAndInjectsAccountMediaPolicy() async throws {
        let account = desktopAccount()
        let blockedPeer = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.blockedUsers = [BlockedUserFfi(publicKey: blockedPeer, isPrivate: false, createdAtMs: 1)]
        let version = FakeAccountAttachmentVersion(token: 1)
        runtime.accountAttachmentHistoryVersionResult = version
        runtime.accountAttachmentHistoryPageResult = .page(
            page: AccountAttachmentPageFfi(
                entries: [],
                version: version,
                nextCursor: nil,
                nextExpiry: nil
            )
        )
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let session = SessionState()
        await session.activate(account: workspace.activeAccount, runtime: runtime, connectivityAvailable: true)

        let scope = try #require(session.accountScope)
        try #require(await waitUntil { scope.blockedUsers.isBlocked(accountID: blockedPeer) })
        #expect(scope.blockedUsers.mediaPolicy.mayBeBlocked(blockedPeer))

        let coordinator = MediaLibraryWindowCoordinator(workspace: workspace)
        let german = Locale(identifier: "de")
        let view = AccountMediaLibraryWindowView(
            workspace: workspace,
            session: session,
            coordinator: coordinator
        )
        .environment(\.locale, german)

        let host = HostedViewWindow(view, size: CGSize(width: 560, height: 420))
        let expectedGerman = L10n.string("No photos or videos", locale: german)
        let drewGerman = await host.settleDrawing { rep in
            DrawnText.contains(expectedGerman, in: rep)
        }
        host.close()
        await session.deactivate()
        #expect(drewGerman != nil)
    }

    @Test func showInChatDismissesExistingMainWindowMediaViewerForSameChat() async throws {
        let group = messageGroup()
        let runtime = FakeMarmotRuntime(accounts: [discoverySearcherAccount])
        runtime.installGroups([group])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let chat = try #require(workspace.activeChats.first { $0.id == group.groupIdHex })
        workspace.selectChat(chat)
        try #require(workspace.selectedChat?.id == group.groupIdHex)

        let attachmentModel = AccountAttachmentLibraryViewModel(
            accountRef: discoverySearcherAccount.label,
            runtime: runtime,
            historyPollInterval: nil
        )
        let item = RetainedAttachmentItem(
            accountEntry: AccountAttachmentEntryFfi(
                metadataLimited: false,
                groupIdHex: group.groupIdHex,
                entry: sharedEntry(messageId: "m-1", fileName: "hero.png", category: .image, timelineAt: 1_700_000_100)
            )
        )
        let presentation = try #require(
            SharedMediaViewerPresentation(items: [item], initial: item, origin: .library)
        )
        let mainViewerHost = SharedMediaViewerHost()
        mainViewerHost.present(presentation, model: attachmentModel, senders: [:])
        try #require(mainViewerHost.content != nil)

        var events: [String] = []
        let coordinator = MediaLibraryWindowCoordinator(workspace: workspace)
        coordinator.installPresentationActions(
            showLibrary: {},
            showMain: { events.append("showMain") }
        )
        coordinator.installMainViewerDismisser {
            events.append("dismissViewer")
            mainViewerHost.dismiss()
        }

        // Jumping to an unavailable group must not dismiss an open viewer: the main window comes
        // forward and says so above it.
        let missing = coordinator.openAttachmentSource(groupIdHex: "missing-group", messageIdHex: "m-1")
        #expect(missing == nil)
        #expect(mainViewerHost.content != nil)
        #expect(events == ["showMain"])
        events = []

        // Jumping to the already-selected chat must dismiss the main window's viewer before showing it.
        let target = try #require(coordinator.openAttachmentSource(groupIdHex: group.groupIdHex, messageIdHex: "m-1"))
        #expect(mainViewerHost.content == nil)
        #expect(events == ["dismissViewer", "showMain"])
        #expect(workspace.pendingMessageNavigation == target)
        #expect(target.groupId == group.groupIdHex)
        #expect(target.messageId == "m-1")
    }

    private func sharedEntry(
        messageId: String,
        fileName: String,
        category: AttachmentCategoryFfi,
        timelineAt: UInt64
    ) -> AttachmentEntryFfi {
        AttachmentEntryFfi(
            messageIdHex: messageId,
            sourceMessageIdHex: messageId,
            sender: "alice",
            timelineAt: timelineAt,
            receivedAt: timelineAt,
            sourceEpoch: 1,
            category: category,
            role: .shared,
            attachment: .accepted(
                attachmentIndex: 0,
                reference: MediaAttachmentReferenceFfi(
                    locators: [],
                    ciphertextSha256: "ciphertext-\(messageId)",
                    plaintextSha256: "plaintext-\(messageId)",
                    nonceHex: "nonce-\(messageId)",
                    fileName: fileName,
                    mediaType: category == .image ? "image/png" : "application/pdf",
                    version: .v2,
                    sourceEpoch: 1,
                    dim: nil,
                    thumbhash: nil
                )
            )
        )
    }

    private func emojiEntry(messageId: String, timelineAt: UInt64) -> AttachmentEntryFfi {
        AttachmentEntryFfi(
            messageIdHex: messageId,
            sourceMessageIdHex: messageId,
            sender: "alice",
            timelineAt: timelineAt,
            receivedAt: timelineAt,
            sourceEpoch: 1,
            category: .image,
            role: .inlineEmoji,
            attachment: .accepted(
                attachmentIndex: 0,
                reference: MediaAttachmentReferenceFfi(
                    locators: [],
                    ciphertextSha256: "ciphertext-\(messageId)",
                    plaintextSha256: "plaintext-\(messageId)",
                    nonceHex: "nonce-\(messageId)",
                    fileName: "emoji.png",
                    mediaType: "image/png",
                    version: .v2,
                    sourceEpoch: 1,
                    dim: nil,
                    thumbhash: nil
                )
            )
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func firstFocusableSubview(in view: NSView) -> NSView? {
        if view.acceptsFirstResponder && !view.isHidden {
            return view
        }
        for subview in view.subviews {
            if let match = firstFocusableSubview(in: subview) {
                return match
            }
        }
        return nil
    }

    private func sendKeyDown(
        in window: NSWindow,
        keyCode: UInt16,
        characters: String,
        modifierFlags: NSEvent.ModifierFlags = []
    ) {
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifierFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        else { return }
        window.sendEvent(event)
    }
}

private nonisolated final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
