//
//  ConversationVoicePlaybackTests.swift
//  whitenoise-macTests
//
//  Consecutive voice-note playback (#1348): chronological autoplay policy, single playback owner,
//  natural-completion chaining, manual stop, intervening content, speed preservation, unavailable
//  or policy-gated next source, active-message deletion, and stale callback fencing.
//

import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
private final class FakeAudioPlayerController: AudioPlaybackControlling {
    let payload: Data
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 5
    var rate: Float = 1.0
    var onDidFinishPlaying: ((Bool) -> Void)?
    private(set) var playCallCount = 0
    private(set) var stopCallCount = 0
    var shouldStart = true

    init(payload: Data) {
        self.payload = payload
    }

    @discardableResult
    func play() -> Bool {
        playCallCount += 1
        return shouldStart
    }

    func stop() {
        stopCallCount += 1
        currentTime = 0
    }

    func finish(successfully: Bool = true) {
        currentTime = 0
        onDidFinishPlaying?(successfully)
    }
}

@MainActor
struct ConversationVoicePlaybackTests {
    private static func audioAttachment(
        id: String,
        rejected: Bool = false
    ) -> MessageMediaAttachment {
        if rejected {
            return MessageMediaAttachment.rejected(id: id, kind: .unsupportedFormat)
        }
        return MessageMediaAttachment(
            id: id,
            reference: MediaAttachmentReferenceFfi(
                locators: [],
                ciphertextSha256: "cipher-\(id)",
                plaintextSha256: "plain-\(id)",
                nonceHex: "nonce-\(id)",
                fileName: "\(id).m4a",
                mediaType: "audio/mp4",
                version: .v2,
                sourceEpoch: 1,
                dim: nil,
                thumbhash: nil
            ),
            attachmentIndex: 0
        )
    }

    private static func imageAttachment(id: String) -> MessageMediaAttachment {
        MessageMediaAttachment(
            id: id,
            reference: MediaAttachmentReferenceFfi(
                locators: [],
                ciphertextSha256: "cipher-\(id)",
                plaintextSha256: "plain-\(id)",
                nonceHex: "nonce-\(id)",
                fileName: "\(id).png",
                mediaType: "image/png",
                version: .v2,
                sourceEpoch: 1,
                dim: nil,
                thumbhash: nil
            ),
            attachmentIndex: 0
        )
    }

    private static func message(
        id: String,
        body: String = "",
        attachments: [MessageMediaAttachment] = [],
        isDeleted: Bool = false,
        presentation: MessagePresentation = .chat,
        agent: MessageAgentContext? = nil
    ) -> MessageItem {
        var item = MessageItem(
            id: id,
            groupIdHex: "group-1",
            senderAccountIdHex: "alice",
            senderName: "Alice",
            body: body,
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isDeleted: isDeleted,
            isOutgoing: false,
            mediaAttachments: attachments,
            presentation: presentation
        )
        item.agent = agent
        return item
    }

    private static func loadedDownload(id: String, bytes: Data = Data("audio".utf8)) -> MessageMediaDownload {
        MessageMediaDownload(
            data: bytes,
            fileName: "\(id).m4a",
            mediaType: "audio/mp4",
            sizeBytes: UInt64(bytes.count),
            payloadId: "payload-\(id)"
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    // MARK: - Policy

    @Test func policyAdvancesAcrossAdjacentVoiceNotesAndSystemRowsAndStopsAtOtherContent() {
        let voice1 = Self.message(id: "m1", attachments: [Self.audioAttachment(id: "a1")])
        let system = Self.message(id: "sys", body: "Alice changed timer", presentation: .groupSystem)
        let voice2 = Self.message(id: "m2", attachments: [Self.audioAttachment(id: "a2")])
        let text = Self.message(id: "m3", body: "Text breaks the chain")
        let voice3 = Self.message(id: "m4", attachments: [Self.audioAttachment(id: "a3")])
        let rejectedVoice = Self.message(id: "m5", attachments: [Self.audioAttachment(id: "a4", rejected: true)])
        let voice4 = Self.message(id: "m6", attachments: [Self.audioAttachment(id: "a5")])
        let mixed = Self.message(
            id: "m7",
            attachments: [Self.audioAttachment(id: "a6"), Self.imageAttachment(id: "img1")]
        )
        let multiVoice = Self.message(
            id: "m8",
            attachments: [Self.audioAttachment(id: "a7"), Self.audioAttachment(id: "a8")]
        )

        let entries = VoiceNoteAutoplayPolicy.entries(from: [
            voice1, system, voice2, text, voice3, rejectedVoice, voice4, mixed, multiVoice,
        ])

        // Voice 1 skips the group system notice and advances to Voice 2.
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m1", attachmentId: "a1"),
                in: entries
            ) == VoicePlaybackItemID(messageId: "m2", attachmentId: "a2")
        )
        // Ordinary text stops the chain.
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m2", attachmentId: "a2"),
                in: entries
            ) == nil
        )
        // Rejected audio stops the chain.
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m4", attachmentId: "a3"),
                in: entries
            ) == nil
        )
        // Mixed media stops the chain.
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m6", attachmentId: "a5"),
                in: entries
            ) == nil
        )
        // Multiple audio attachments inside one voice-note message advance in order.
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m8", attachmentId: "a7"),
                in: entries
            ) == VoicePlaybackItemID(messageId: "m8", attachmentId: "a8")
        )

        // Messages already deleted in the model snapshot break the chain even before projection updates.
        let snapshotDeletedEntries = VoiceNoteAutoplayPolicy.entries(
            from: [voice1, voice2],
            deletedMessageIDs: ["m2"]
        )
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m1", attachmentId: "a1"),
                in: snapshotDeletedEntries
            ) == nil
        )
    }

    // MARK: - Coordinator behavior

    @Test func naturalCompletionAdvancesOnceAndPreservesPlaybackSpeed() async throws {
        let item1 = VoicePlaybackItemID(messageId: "m1", attachmentId: "a1")
        let item2 = VoicePlaybackItemID(messageId: "m2", attachmentId: "a2")
        let entries: [VoiceNoteTimelineEntry] = [
            .voiceNotes(messageId: "m1", attachmentIDs: ["a1"]),
            .voiceNotes(messageId: "m2", attachmentIDs: ["a2"]),
        ]
        var createdPlayers: [FakeAudioPlayerController] = []
        var loadedIDs: [VoicePlaybackItemID] = []

        let coordinator = ConversationVoicePlaybackCoordinator(
            entriesProvider: { entries },
            payloadLoader: { id in
                loadedIDs.append(id)
                return VoicePlaybackPayload(payloadID: "p-\(id.attachmentId)", data: Data(id.attachmentId.utf8))
            },
            preparePlayer: { data in
                await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )

        coordinator.cycleSpeed()
        #expect(coordinator.speed == .oneAndAHalf)

        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) && createdPlayers.count == 1 })
        #expect(createdPlayers[0].rate == AudioPlaybackSpeed.oneAndAHalf.rate)

        // Natural completion advances exactly once to item2 and preserves 1.5x speed.
        createdPlayers[0].finish(successfully: true)
        try #require(await waitUntil { coordinator.isPlaying(item2) && createdPlayers.count == 2 })
        #expect(loadedIDs == [item2])
        #expect(createdPlayers[1].rate == AudioPlaybackSpeed.oneAndAHalf.rate)

        // End of sequence stops cleanly after item2 completes.
        createdPlayers[1].finish(successfully: true)
        #expect(!coordinator.isPlaying)
        #expect(coordinator.activeItemID == nil)
        #expect(createdPlayers.count == 2)
    }

    @Test func manualStopAndUnsuccessfulFinishDoNotAdvance() async throws {
        let item1 = VoicePlaybackItemID(messageId: "m1", attachmentId: "a1")
        let entries: [VoiceNoteTimelineEntry] = [
            .voiceNotes(messageId: "m1", attachmentIDs: ["a1"]),
            .voiceNotes(messageId: "m2", attachmentIDs: ["a2"]),
        ]
        var createdPlayers: [FakeAudioPlayerController] = []
        var loadCount = 0

        let coordinator = ConversationVoicePlaybackCoordinator(
            entriesProvider: { entries },
            payloadLoader: { _ in
                loadCount += 1
                return VoicePlaybackPayload(payloadID: "p2", data: Data("a2".utf8))
            },
            preparePlayer: { data in
                await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )

        // Manual stop must not advance.
        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) })
        coordinator.stop()
        #expect(!coordinator.isPlaying)
        #expect(coordinator.activeItemID == nil)
        #expect(createdPlayers[0].stopCallCount == 1)
        #expect(loadCount == 0)

        // Interrupted / unsuccessful finish must not advance either.
        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) && createdPlayers.count == 2 })
        createdPlayers[1].finish(successfully: false)
        #expect(!coordinator.isPlaying)
        #expect(coordinator.activeItemID == nil)
        #expect(loadCount == 0)
    }

    @Test func replacingPlayerOrStoppingDuringPreparationFencesLateCallbacks() async throws {
        let item1 = VoicePlaybackItemID(messageId: "m1", attachmentId: "a1")
        let item2 = VoicePlaybackItemID(messageId: "m2", attachmentId: "a2")
        let item3 = VoicePlaybackItemID(messageId: "m3", attachmentId: "a3")
        let entries: [VoiceNoteTimelineEntry] = [
            .voiceNotes(messageId: "m1", attachmentIDs: ["a1"]),
            .voiceNotes(messageId: "m2", attachmentIDs: ["a2"]),
            .voiceNotes(messageId: "m3", attachmentIDs: ["a3"]),
        ]
        var createdPlayers: [FakeAudioPlayerController] = []
        let prepareGate = AsyncFfiGate()

        let coordinator = ConversationVoicePlaybackCoordinator(
            entriesProvider: { entries },
            payloadLoader: { id in
                VoicePlaybackPayload(payloadID: "p-\(id.attachmentId)", data: Data(id.attachmentId.utf8))
            },
            preparePlayer: { data in
                await prepareGate.passIfArmed()
                return await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )

        // Play item1, then switch directly to item2; a late finish from player 0 must be ignored.
        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) && createdPlayers.count == 1 })
        let player1 = createdPlayers[0]
        let savedFinish = player1.onDidFinishPlaying

        coordinator.play(itemID: item2, payload: VoicePlaybackPayload(payloadID: "p-a2", data: Data("a2".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item2) && createdPlayers.count == 2 })
        #expect(player1.stopCallCount == 1)

        // Fire the stale callback captured from player1; item2 must keep playing untouched.
        savedFinish?(true)
        #expect(coordinator.isPlaying(item2))
        #expect(createdPlayers.count == 2)

        // Hold preparation of item3 on a gate and stop (simulating chat leave / account switch).
        prepareGate.isEnabled = true
        createdPlayers[1].finish(successfully: true)
        await prepareGate.waitUntilReached()
        #expect(coordinator.isPreparing(item3))

        coordinator.stop()
        prepareGate.release()
        try? await Task.sleep(for: .milliseconds(30))

        #expect(!coordinator.isPlaying)
        #expect(!coordinator.isPreparing)
        #expect(coordinator.activeItemID == nil)
        // Late prepared player must be stopped immediately and never started.
        if createdPlayers.count == 3 {
            #expect(createdPlayers[2].playCallCount == 0)
            #expect(createdPlayers[2].stopCallCount == 1)
        }
    }

    @Test func unavailableNextSourceAndDeletedActiveMessageStopSequenceCleanly() async throws {
        let item1 = VoicePlaybackItemID(messageId: "m1", attachmentId: "a1")
        let entries: [VoiceNoteTimelineEntry] = [
            .voiceNotes(messageId: "m1", attachmentIDs: ["a1"]),
            .voiceNotes(messageId: "m2", attachmentIDs: ["a2"]),
        ]
        var createdPlayers: [FakeAudioPlayerController] = []

        let coordinator = ConversationVoicePlaybackCoordinator(
            entriesProvider: { entries },
            payloadLoader: { _ in nil },
            preparePlayer: { data in
                await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )

        // Unavailable / policy-blocked next source stops cleanly without playing anything else.
        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) })
        createdPlayers[0].finish(successfully: true)
        try #require(await waitUntil { !coordinator.isPreparing && !coordinator.isPlaying })
        #expect(coordinator.activeItemID == nil)
        #expect(createdPlayers.count == 1)

        // Deleting the active message from the snapshot immediately stops playback.
        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) && createdPlayers.count == 2 })
        coordinator.reconcile(presentMessageIDs: ["m2"])
        #expect(!coordinator.isPlaying)
        #expect(coordinator.activeItemID == nil)
        #expect(createdPlayers[1].stopCallCount == 1)
    }

    @Test func downloadStateStoreWaitUntilSettledResumesOnCompletionAndCancellation() async throws {
        let store = MediaDownloadStateStore()
        store.update(.loading)

        var completionFinished = false
        let completionWaiter = Task { @MainActor in
            await store.waitUntilSettled()
            completionFinished = true
        }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!completionFinished)

        store.update(.failed("unavailable"))
        try #require(await waitUntil { completionFinished })
        await completionWaiter.value

        store.update(.loading)
        var cancellationFinished = false
        let cancellationWaiter = Task { @MainActor in
            await store.waitUntilSettled()
            cancellationFinished = true
        }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!cancellationFinished)

        cancellationWaiter.cancel()
        try #require(await waitUntil { cancellationFinished })
        await cancellationWaiter.value
    }

    @Test func downloadingAutoplayRowExposesStopControlThatCancelsPendingPlayback() async throws {
        let account = AccountSummaryFfi(
            label: "desktop",
            accountIdHex: String(repeating: "1", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let audio1 = Self.audioAttachment(id: "a1")
        let audio2 = Self.audioAttachment(id: "a2")
        let message2 = Self.message(id: "m2", attachments: [audio2])
        let stateStore2 = workspace.mediaDownloadStateStore(for: message2, attachment: audio2)
        stateStore2.update(.loading)

        let item1 = VoicePlaybackItemID(messageId: "m1", attachmentId: "a1")
        let item2 = VoicePlaybackItemID(messageId: "m2", attachmentId: "a2")
        let entries: [VoiceNoteTimelineEntry] = [
            .voiceNotes(messageId: "m1", attachmentIDs: [audio1.id]),
            .voiceNotes(messageId: "m2", attachmentIDs: [audio2.id]),
        ]
        var createdPlayers: [FakeAudioPlayerController] = []

        let coordinator = ConversationVoicePlaybackCoordinator(
            entriesProvider: { entries },
            payloadLoader: { _ in
                await stateStore2.waitUntilSettled()
                guard !Task.isCancelled else { return nil }
                return VoicePlaybackPayload(payloadID: "p-a2", data: Data("a2".utf8))
            },
            preparePlayer: { data in
                await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )

        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) && createdPlayers.count == 1 })

        let view = MessageMediaAttachmentView(
            downloadState: stateStore2,
            message: message2,
            attachment: audio2,
            isOutgoing: false,
            voicePlayback: coordinator
        )
        .frame(width: 280, height: 64, alignment: .topLeading)
        .environment(workspace)

        let host = HostedViewWindow(view, size: CGSize(width: 280, height: 64))
        defer { host.close() }
        _ = try #require(await host.steadyDrawing())

        // Finish note 1 so coordinator advances to downloading note 2 and enters `.isPreparing(item2)`.
        createdPlayers[0].finish(successfully: true)
        try #require(await waitUntil { coordinator.isPreparing(item2) })
        _ = try #require(await host.steadyDrawing())

        // Clicking the leading 30x30 Stop control on the downloading row must cancel pending autoplay.
        host.click(at: CGPoint(x: 19, y: 17))
        try #require(await waitUntil { !coordinator.isPreparing && coordinator.activeItemID == nil })

        // Even once the slow download finishes later, the cancelled autoplay must never start playing.
        stateStore2.update(.failed("cancelled"))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!coordinator.isPlaying)
        #expect(createdPlayers.count == 1)
    }

    @Test func policyPreservesAutoplayForOrdinaryNIP22VoiceRepliesAndExcludesAgentContent() {
        let threadRef = AgentThreadRef(root: "root-1", parent: "parent-1")
        // Verify MessageAgentContext.make(record:) produces a non-nil thread-only context for kind-1111
        // NIP-22 replies and that VoiceNoteAutoplayPolicy still treats them as eligible voice notes.
        let nip22Record = TimelineMessageRecordFfi(
            messageIdHex: "m-nip22-1",
            sourceMessageIdHex: "m-nip22-1",
            direction: "inbound",
            groupIdHex: "group-1",
            sender: "alice",
            plaintext: "",
            contentTokens: MarkdownDocumentFfi(blocks: [], truncated: false),
            kind: 1111,
            tags: [],
            timelineAt: 1_800_000_000,
            receivedAt: 1_800_000_000,
            replyToMessageIdHex: "parent-1",
            replyPreview: nil,
            mediaJson: nil,
            media: [],
            thread: TimelineThreadRefFfi(rootMessageIdHex: "root-1", parentMessageIdHex: "parent-1"),
            groupSystem: nil,
            reactions: TimelineReactionSummaryFfi(byEmoji: [], userReactions: []),
            deleted: false,
            deletedByMessageIdHex: nil,
            invalidationStatus: nil
        )
        let threadOnlyContext = MessageAgentContext.make(record: nip22Record)
        #expect(threadOnlyContext != nil)
        #expect(threadOnlyContext?.thread == threadRef)

        let nip22Voice1 = Self.message(
            id: "m-nip22-1",
            attachments: [Self.audioAttachment(id: "a1")],
            agent: threadOnlyContext
        )
        let nip22Voice2 = Self.message(
            id: "m-nip22-2",
            attachments: [Self.audioAttachment(id: "a2")],
            agent: MessageAgentContext(thread: threadRef)
        )
        let agentWordsVoice = Self.message(
            id: "m-agent-words",
            attachments: [Self.audioAttachment(id: "a3")],
            agent: MessageAgentContext(wordsTurn: "turn-1", thread: threadRef)
        )
        let agentCommentaryVoice = Self.message(
            id: "m-agent-commentary",
            attachments: [Self.audioAttachment(id: "a4")],
            agent: MessageAgentContext(isCommentary: true)
        )
        let unreadableAgentVoice = Self.message(
            id: "m-agent-unreadable",
            attachments: [Self.audioAttachment(id: "a5")],
            agent: MessageAgentContext(isUnreadableItem: true)
        )

        let entries = VoiceNoteAutoplayPolicy.entries(from: [
            nip22Voice1, nip22Voice2, agentWordsVoice, agentCommentaryVoice, unreadableAgentVoice,
        ])
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m-nip22-1", attachmentId: "a1"),
                in: entries
            ) == VoicePlaybackItemID(messageId: "m-nip22-2", attachmentId: "a2")
        )
        #expect(
            VoiceNoteAutoplayPolicy.nextItem(
                after: VoicePlaybackItemID(messageId: "m-nip22-2", attachmentId: "a2"),
                in: entries
            ) == nil
        )
        #expect(VoiceNoteAutoplayPolicy.entry(for: agentWordsVoice) == .otherContent(messageId: "m-agent-words"))
        #expect(
            VoiceNoteAutoplayPolicy.entry(for: agentCommentaryVoice) == .otherContent(messageId: "m-agent-commentary")
        )
        #expect(
            VoiceNoteAutoplayPolicy.entry(for: unreadableAgentVoice) == .otherContent(messageId: "m-agent-unreadable")
        )
    }

    @Test func viewportCancellationOfInFlightDownloadRecoversWhenAutomaticDownloadIsAllowed() async throws {
        let item1 = VoicePlaybackItemID(messageId: "m1", attachmentId: "a1")
        let item2 = VoicePlaybackItemID(messageId: "m2", attachmentId: "a2")
        let entries: [VoiceNoteTimelineEntry] = [
            .voiceNotes(messageId: "m1", attachmentIDs: ["a1"]),
            .voiceNotes(messageId: "m2", attachmentIDs: ["a2"]),
        ]
        let stateStore = MediaDownloadStateStore()
        // Simulate a visible row already downloading note 2 before autoplay reaches it.
        stateStore.update(.loading)

        var retryDownloadsStarted = 0
        var createdPlayers: [FakeAudioPlayerController] = []
        let retryGate = AsyncFfiGate()

        let coordinator = ConversationVoicePlaybackCoordinator(
            entriesProvider: { entries },
            payloadLoader: { _ in
                await VoiceNoteAutoplayPayloadLoader.resolve(
                    stateStore: stateStore,
                    allowsAutomaticDownload: true,
                    isStillValid: { true },
                    startDownload: {
                        retryDownloadsStarted += 1
                        stateStore.update(.loading)
                        await retryGate.passIfArmed()
                        guard !Task.isCancelled else {
                            stateStore.update(.idle)
                            return
                        }
                        stateStore.update(.loaded(Self.loadedDownload(id: "a2", bytes: Data("a2".utf8))))
                    }
                )
            },
            preparePlayer: { data in
                await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )

        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) && createdPlayers.count == 1 })

        // Finish note 1 so autoplay joins note 2's in-flight viewport download.
        createdPlayers[0].finish(successfully: true)
        try #require(await waitUntil { coordinator.isPreparing(item2) })
        #expect(retryDownloadsStarted == 0)

        // Scrolling note 2 offscreen cancels the row's automatic download and resets the store to `.idle`.
        stateStore.update(.idle)
        try #require(await waitUntil { coordinator.isPlaying(item2) && createdPlayers.count == 2 })
        #expect(retryDownloadsStarted == 1)

        // When automatic download is disallowed (e.g. blocked sender / manual-only policy), a
        // cancelled in-flight load must not trigger a new automatic download.
        let manualStore = MediaDownloadStateStore()
        manualStore.update(.loading)
        var manualDownloadsStarted = 0
        let manualTask = Task { @MainActor in
            await VoiceNoteAutoplayPayloadLoader.resolve(
                stateStore: manualStore,
                allowsAutomaticDownload: false,
                isStillValid: { true },
                startDownload: { manualDownloadsStarted += 1 }
            )
        }
        try? await Task.sleep(for: .milliseconds(15))
        manualStore.update(.idle)
        let manualResult = await manualTask.value
        #expect(manualResult == nil)
        #expect(manualDownloadsStarted == 0)

        // Switching conversations / deleting the message after viewport cancellation stops without retrying.
        let invalidatedStore = MediaDownloadStateStore()
        invalidatedStore.update(.loading)
        var stillValid = true
        var invalidatedDownloadsStarted = 0
        let invalidatedTask = Task { @MainActor in
            await VoiceNoteAutoplayPayloadLoader.resolve(
                stateStore: invalidatedStore,
                allowsAutomaticDownload: true,
                isStillValid: { stillValid },
                startDownload: { invalidatedDownloadsStarted += 1 }
            )
        }
        try? await Task.sleep(for: .milliseconds(15))
        stillValid = false
        invalidatedStore.update(.idle)
        let invalidatedResult = await invalidatedTask.value
        #expect(invalidatedResult == nil)
        #expect(invalidatedDownloadsStarted == 0)

        // Cancelling autoplay while its recovered download is in flight must stop playback cleanly.
        let cancellableStore = MediaDownloadStateStore()
        cancellableStore.update(.loading)
        retryGate.isEnabled = true
        let cancellableCoordinator = ConversationVoicePlaybackCoordinator(
            entriesProvider: { entries },
            payloadLoader: { _ in
                await VoiceNoteAutoplayPayloadLoader.resolve(
                    stateStore: cancellableStore,
                    allowsAutomaticDownload: true,
                    isStillValid: { true },
                    startDownload: {
                        cancellableStore.update(.loading)
                        await retryGate.passIfArmed()
                        guard !Task.isCancelled else {
                            cancellableStore.update(.idle)
                            return
                        }
                        cancellableStore.update(.loaded(Self.loadedDownload(id: "a2", bytes: Data("a2".utf8))))
                    }
                )
            },
            preparePlayer: { data in
                await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )
        cancellableCoordinator.play(
            itemID: item1,
            payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8))
        )
        try #require(await waitUntil { cancellableCoordinator.isPlaying(item1) && createdPlayers.count == 3 })
        createdPlayers[2].finish(successfully: true)
        try #require(await waitUntil { cancellableCoordinator.isPreparing(item2) })
        cancellableStore.update(.idle)
        await retryGate.waitUntilReached()
        cancellableCoordinator.stop()
        retryGate.release()
        try #require(await waitUntil { !cancellableCoordinator.isPreparing && cancellableStore.state == .idle })
        #expect(!cancellableCoordinator.isPlaying)
        #expect(createdPlayers.count == 3)
    }

    @Test func coordinatorSharesPlaybackFocusWithReadAloud() async throws {
        let focus = MessagePlaybackFocus()
        var readAloudYieldCount = 0
        let readAloudToken = focus.claim { readAloudYieldCount += 1 }
        #expect(focus.holds(readAloudToken))

        let item1 = VoicePlaybackItemID(messageId: "m1", attachmentId: "a1")
        var createdPlayers: [FakeAudioPlayerController] = []
        let coordinator = ConversationVoicePlaybackCoordinator(
            playbackFocus: focus,
            entriesProvider: { [.voiceNotes(messageId: "m1", attachmentIDs: ["a1"])] },
            preparePlayer: { data in
                await MainActor.run {
                    let player = FakeAudioPlayerController(payload: data)
                    createdPlayers.append(player)
                    return player
                }
            }
        )

        // Starting voice playback takes focus and pauses Read Aloud.
        coordinator.play(itemID: item1, payload: VoicePlaybackPayload(payloadID: "p-a1", data: Data("a1".utf8)))
        try #require(await waitUntil { coordinator.isPlaying(item1) && createdPlayers.count == 1 })
        #expect(readAloudYieldCount == 1)
        #expect(!focus.holds(readAloudToken))

        // Another audio source (e.g. Read Aloud resuming) claiming focus stops active voice playback.
        let replacementToken = focus.claim {}
        #expect(focus.holds(replacementToken))
        #expect(!coordinator.isPlaying)
        #expect(coordinator.activeItemID == nil)
        #expect(createdPlayers[0].stopCallCount == 1)
    }
}
