import CryptoKit
import Foundation
import MarmotKit
import Testing
import os

@testable import whitenoise_mac

@MainActor
struct ProjectionMigrationTests: WorkspaceTestSupport {
    @Test func automaticAttachmentPermissionStaysDeniedUntilAccountIsReady() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.attachmentPolicy.automatic = true
        runtime.setupReadiness = .initializing
        let model = AttachmentPolicyController(accountRef: "account", runtime: runtime)

        await model.refresh(connectivityAvailable: true)

        #expect(model.effectivePermission.images == false)
        #expect(runtime.attachmentPermissionUpdates.last?.files == false)

        runtime.setupReadiness = .networkReady
        await model.refresh(connectivityAvailable: true)

        #expect(model.effectivePermission.images)
        #expect(model.effectivePermission.videos)
        #expect(model.effectivePermission.audio)
        #expect(model.effectivePermission.files)
    }

    @Test func explicitAttachmentReadIsBoundedAndExact() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let expected = Data(repeating: 0x5a, count: 2_500_000)
        runtime.attachmentBytesByReference["asset"] = expected
        let model = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)

        let actual = try await model.readRetainedAsset(reference: "asset", byteCount: UInt64(expected.count))

        #expect(actual == expected)
    }

    @Test func explicitAttachmentDownloadBypassesAutomaticPolicyFence() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.attachmentPolicy.automatic = false
        runtime.setupReadiness = .initializing
        runtime.explicitAttachmentRequestResult = "queued-reference"
        runtime.attachmentTransferSnapshots = [Self.transferSnapshot(.notRequested)]
        let target = AttachmentLocalTargetFfi(
            messageIdHex: "message",
            sourceMessageIdHex: "source",
            attachmentIndex: 2
        )
        let model = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)

        let reference = try await model.downloadExplicitly(target)

        #expect(reference == "queued-reference")
        #expect(runtime.explicitAttachmentRequestTargets == [target])
        #expect(runtime.explicitAttachmentDownloadTargets.isEmpty)
        #expect(runtime.attachmentPermissionUpdates.isEmpty)
    }

    /// Shared Media observes only the first 64 loaded targets, and none before the first
    /// snapshot, so a missing observed row must not read as live work. The tap asks the core for
    /// the target's state: a failed attachment past the observed prefix is still rearmed.
    @Test func explicitAttachmentTapOnAnUnobservedTargetReadsItsStateFirst() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.attachmentTransferSnapshots = [Self.transferSnapshot(.failed)]
        let target = AttachmentLocalTargetFfi(
            messageIdHex: "message",
            sourceMessageIdHex: "source",
            attachmentIndex: 70
        )
        let model = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        #expect(model.transfersByTarget[target] == nil)

        _ = try await model.downloadExplicitly(target)

        #expect(runtime.explicitAttachmentDownloadTargets == [target])
        #expect(runtime.explicitAttachmentRequestTargets.isEmpty)
    }

    /// When the core reports no row for the target, the tap rearms rather than risk a no-op.
    @Test func explicitAttachmentTapWithNoKnownStateRearms() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let target = AttachmentLocalTargetFfi(
            messageIdHex: "message",
            sourceMessageIdHex: "source",
            attachmentIndex: 0
        )
        let model = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)

        _ = try await model.downloadExplicitly(target)

        #expect(runtime.explicitAttachmentDownloadTargets == [target])
        #expect(runtime.explicitAttachmentRequestTargets.isEmpty)
    }

    private static func transferSnapshot(_ state: AttachmentTransferStateFfi) -> AttachmentTransferSnapshotFfi {
        AttachmentTransferSnapshotFfi(items: [
            AttachmentTransferStatusFfi(
                reference: "transfer", state: state, policyBlockReason: nil, attempt: 2, received: 0, total: nil,
                retryAt: nil)
        ])
    }

    /// MDK 0.12.0: a tap on live work promotes it with `requestExplicitAttachment`, which keeps its
    /// retry budget and backoff. Only work the explicit request will not restart is rearmed with
    /// download-again, so a tap on a failed attachment still downloads it.
    @Test(arguments: [
        (AttachmentTransferStateFfi.retryScheduled, false),
        (.downloading, false),
        (.paused, false),
        (.failed, true),
        (.cancelled, true),
        (.retryExhausted, true),
    ])
    func explicitAttachmentTapRearmsOnlyWorkTheRequestWillNotRestart(
        state: AttachmentTransferStateFfi, rearms: Bool
    ) async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = MediaAttachmentReferenceFfi(
            locators: [],
            ciphertextSha256: "ciphertext",
            plaintextSha256: "plaintext",
            nonceHex: "nonce",
            fileName: "photo.jpg",
            mediaType: "image/jpeg",
            version: .v2,
            sourceEpoch: 4,
            dim: nil,
            thumbhash: nil
        )
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [
                    AttachmentEntryFfi(
                        messageIdHex: "message",
                        sourceMessageIdHex: "source",
                        sender: "alice",
                        timelineAt: 10,
                        receivedAt: 10,
                        sourceEpoch: 4,
                        category: .image,
                        role: .shared,
                        attachment: .accepted(attachmentIndex: 0, reference: reference)
                    )
                ],
                version: AttachmentHistoryVersion(noPointer: .init()),
                nextCursor: nil,
                hasMore: false
            )
        )
        runtime.attachmentLocalAssetResults = [AttachmentLocalAssetFfi(reference: nil, byteCount: 0)]
        runtime.attachmentTransferSnapshots = [Self.transferSnapshot(state)]
        let model = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await model.refreshHistory()
        let target = try #require(model.items.first?.target)
        let didReceiveTransfer = await waitFor { model.transfersByTarget[target]?.state == state }
        try #require(didReceiveTransfer)

        _ = try await model.downloadExplicitly(target)

        #expect(runtime.explicitAttachmentDownloadTargets == (rearms ? [target] : []))
        #expect(runtime.explicitAttachmentRequestTargets == (rearms ? [] : [target]))
    }

    @Test func retainedAttachmentBytesRemainDiscoverableAcrossModelRestart() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let bytes = Data("retained across restart".utf8)
        let reference = MediaAttachmentReferenceFfi(
            locators: [],
            ciphertextSha256: "ciphertext",
            plaintextSha256: "plaintext",
            nonceHex: "nonce",
            fileName: "document.txt",
            mediaType: "text/plain",
            version: .v2,
            sourceEpoch: 3,
            dim: nil,
            thumbhash: nil
        )
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [
                    AttachmentEntryFfi(
                        messageIdHex: "message",
                        sourceMessageIdHex: "source",
                        sender: "alice",
                        timelineAt: 10,
                        receivedAt: 10,
                        sourceEpoch: 3,
                        category: .file,
                        role: .shared,
                        attachment: .accepted(attachmentIndex: 0, reference: reference)
                    )
                ],
                version: AttachmentHistoryVersion(noPointer: .init()),
                nextCursor: nil,
                hasMore: false
            )
        )
        runtime.attachmentLocalAssetResults = [
            AttachmentLocalAssetFfi(reference: "retained-reference", byteCount: UInt64(bytes.count))
        ]
        runtime.attachmentBytesByReference["retained-reference"] = bytes

        let first = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await first.refreshHistory()
        let firstTarget = try #require(first.items.first?.target)
        let firstAsset = try #require(first.localAssetsByTarget[firstTarget])
        #expect(
            try await first.readRetainedAsset(
                reference: #require(firstAsset.reference),
                byteCount: firstAsset.byteCount
            ) == bytes
        )
        first.stopTransferObservation()

        let relaunched = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await relaunched.refreshHistory()
        let relaunchedTarget = try #require(relaunched.items.first?.target)
        let relaunchedAsset = try #require(relaunched.localAssetsByTarget[relaunchedTarget])
        #expect(
            try await relaunched.readRetainedAsset(
                reference: #require(relaunchedAsset.reference),
                byteCount: relaunchedAsset.byteCount
            ) == bytes
        )
    }

    @Test func retainedReadDiscardsPartialBytesWhenAssetBecomesUnavailable() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)

        await #expect(throws: AttachmentFeatureError.assetBecameUnavailable) {
            _ = try await model.readRetainedAsset(reference: "missing", byteCount: 10)
        }
    }

    @Test func retainedConversationAvatarBytesReachPreparedSenderProfiles() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let bytes = Data([0x89, 0x50, 0x4e, 0x47])
        let asset = AvatarAssetFfi(
            target: "peer",
            reference: "avatar-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(bytes.count)
        )
        runtime.avatarBytes = [
            AvatarBytesFfi(
                reference: "avatar-ref",
                availability: .ready,
                contentRevision: 1,
                byteCount: UInt64(bytes.count),
                deferred: false,
                bytes: bytes,
                mediaType: "image/png",
                width: 1,
                height: 1
            )
        ]
        let store = AvatarAssetStore(accountRef: "account", runtime: runtime)

        await store.load(assets: [asset])

        var snapshot = Self.conversationSnapshot(sequence: 1, title: "Conversation")
        snapshot.identities = [
            ConversationIdentityFfi(
                accountIdHex: "peer",
                displayName: "Peer",
                avatar: .placeholder(stableSeed: "peer", source: .peerProfile),
                hasCachedProfile: true,
                avatarAsset: asset
            )
        ]
        let profiles = snapshot.senderProfiles(
            activeAccount: AccountItem.samples[0],
            nicknames: .none,
            avatarBytesByReference: store.bytesByReference
        )

        #expect(profiles["peer"]?.imagePayload?.data == bytes)
    }

    @Test func preparedConversationIdentitiesResolveMentionNpubsWithNicknameOverlay() {
        let peerID = "peer-id"
        let peerNpub = "npub1peer"
        var snapshot = Self.conversationSnapshot(sequence: 1, title: "Conversation")
        snapshot.identities = [
            ConversationIdentityFfi(
                accountIdHex: peerID,
                displayName: "Published Alice",
                avatar: .placeholder(stableSeed: peerID, source: .peerProfile),
                hasCachedProfile: true,
                avatarAsset: nil
            )
        ]
        snapshot.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "mention",
                    direction: "inbound",
                    groupIdHex: "group",
                    sender: "sender",
                    plaintext: "Hello @\(peerNpub)",
                    recordedAt: 1
                ),
                mentions: [peerID]
            )
        ]
        let nicknames = ContactNicknames(
            ownerAccountIdHex: AccountItem.samples[0].accountIdHex,
            byContactIdHex: [peerID: "Mum"]
        )

        let names = snapshot.mentionNames(
            activeAccount: AccountItem.samples[0],
            nicknames: nicknames,
            npubForAccountIdHex: { $0 == peerID ? peerNpub : nil }
        )

        #expect(names == [peerNpub: "Mum"])
    }

    /// MarmotKit 0.11.0 blanks `timeline.reactions` in a conversation window and ships reactions
    /// only in `references.reactions`. Mapping the timeline alone dropped every reaction.
    @Test func preparedConversationReactionsDriveMessageReactions() {
        let viewer = AccountItem.samples[0].accountIdHex
        var snapshot = Self.conversationSnapshot(sequence: 1, title: "Conversation")
        snapshot.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "reacted",
                    direction: "inbound",
                    groupIdHex: "group",
                    sender: "sender",
                    plaintext: "Ship it",
                    recordedAt: 1
                ),
                reactions: ConversationReactionsFfi(
                    totalCount: 6,
                    totalKinds: 2,
                    items: [
                        // The viewer reacted but fell outside the bounded reactor preview.
                        ConversationReactionFfi(
                            emoji: "👍", count: 5, reactors: ["alice", "bob"], viewerReacted: true,
                            reactionMessageIdHex: nil),
                        ConversationReactionFfi(
                            emoji: "🎉", count: 1, reactors: ["carol"], viewerReacted: false,
                            reactionMessageIdHex: nil),
                    ],
                    omittedKinds: 0
                )
            ),
            Self.conversationMessage(
                timelineMessage(
                    id: "crowded",
                    direction: "inbound",
                    groupIdHex: "group",
                    sender: "sender",
                    plaintext: "Ten kinds",
                    recordedAt: 3
                ),
                reactions: ConversationReactionsFfi(
                    totalCount: 10,
                    totalKinds: 10,
                    items: (0..<8).map { index in
                        ConversationReactionFfi(
                            emoji: "e\(index)", count: 1, reactors: ["r\(index)"], viewerReacted: false,
                            reactionMessageIdHex: nil)
                    },
                    omittedKinds: 2
                )
            ),
            Self.conversationMessage(
                timelineMessage(
                    id: "quiet",
                    direction: "inbound",
                    groupIdHex: "group",
                    sender: "sender",
                    plaintext: "No reactions",
                    recordedAt: 2
                )
            ),
        ]
        let page = TimelinePageFfi(
            messages: snapshot.messages.map(\.timeline),
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: viewer,
            preparedReactions: snapshot.preparedReactions(activeAccountIdHex: viewer)
        )

        #expect(
            messages.first { $0.id == "reacted" }?.reactions == [
                MessageReaction(emoji: "👍", count: 5, isOwn: true, senders: [viewer, "alice", "bob"]),
                MessageReaction(emoji: "🎉", count: 1, isOwn: false, senders: ["carol"]),
            ])
        #expect(messages.first { $0.id == "reacted" }?.reactionTotalCount == 6)
        #expect(messages.first { $0.id == "quiet" }?.reactions == [])
        // Kinds past the window's cap keep their exact aggregates for the overflow pill and "All".
        let crowded = messages.first { $0.id == "crowded" }
        #expect(crowded?.reactions.count == 8)
        #expect(crowded?.omittedReactionKinds == 2)
        #expect(crowded?.reactionTotalCount == 10)
    }

    @Test func mediaOutcomesPreserveAcceptedAndRejectedAttachmentOrder() {
        let reference = MediaAttachmentReferenceFfi(
            locators: [],
            ciphertextSha256: "ciphertext",
            plaintextSha256: "plaintext",
            nonceHex: "nonce",
            fileName: "photo.jpg",
            mediaType: "image/jpeg",
            version: .v2,
            sourceEpoch: 4,
            dim: nil,
            thumbhash: nil
        )

        let attachments = MessageMediaAttachment.attachments(
            [
                .accepted(attachmentIndex: 0, reference: reference),
                .rejected(
                    attachmentIndex: 1,
                    rejection: MediaAttachmentRejectionFfi(
                        kind: .unsupportedFormat,
                        detail: "unsupported attachment"
                    )
                ),
                .accepted(attachmentIndex: 2, reference: reference),
            ],
            messageIdHex: "message"
        )

        #expect(attachments.map(\.rejectionKind) == [nil, .unsupportedFormat, nil])
        #expect(attachments.map(\.id)[1] == "message#1#rejected")
    }

    @Test func retainedAttachmentHistoryCorrelatesAssetsAndTransfersByOriginalSlot() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reference = MediaAttachmentReferenceFfi(
            locators: [],
            ciphertextSha256: "ciphertext",
            plaintextSha256: "plaintext",
            nonceHex: "nonce",
            fileName: "photo.jpg",
            mediaType: "image/jpeg",
            version: .v2,
            sourceEpoch: 4,
            dim: nil,
            thumbhash: nil
        )
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [
                    AttachmentEntryFfi(
                        messageIdHex: "message",
                        sourceMessageIdHex: "source",
                        sender: "alice",
                        timelineAt: 10,
                        receivedAt: 10,
                        sourceEpoch: 4,
                        category: .image,
                        role: .shared,
                        attachment: .accepted(attachmentIndex: 0, reference: reference)
                    ),
                    AttachmentEntryFfi(
                        messageIdHex: "message",
                        sourceMessageIdHex: "source",
                        sender: "alice",
                        timelineAt: 10,
                        receivedAt: 10,
                        sourceEpoch: 4,
                        category: .rejected,
                        role: .shared,
                        attachment: .rejected(
                            attachmentIndex: 1,
                            rejection: MediaAttachmentRejectionFfi(
                                kind: .unsupportedFormat,
                                detail: "future format"
                            )
                        )
                    ),
                    AttachmentEntryFfi(
                        messageIdHex: "message",
                        sourceMessageIdHex: "source",
                        sender: "alice",
                        timelineAt: 10,
                        receivedAt: 10,
                        sourceEpoch: 4,
                        category: .file,
                        role: .shared,
                        attachment: .accepted(attachmentIndex: 2, reference: reference)
                    ),
                ],
                version: AttachmentHistoryVersion(noPointer: .init()),
                nextCursor: nil,
                hasMore: false
            )
        )
        runtime.attachmentLocalAssetResults = [
            AttachmentLocalAssetFfi(reference: "asset-zero", byteCount: 10),
            AttachmentLocalAssetFfi(reference: "asset-two", byteCount: 20),
        ]
        runtime.attachmentTransferSnapshots = [
            AttachmentTransferSnapshotFfi(items: [
                AttachmentTransferStatusFfi(
                    reference: "asset-zero",
                    state: .ready,
                    policyBlockReason: nil,
                    attempt: 1,
                    received: 10,
                    total: 10,
                    retryAt: nil
                ),
                AttachmentTransferStatusFfi(
                    reference: "asset-two",
                    state: .downloading,
                    policyBlockReason: nil,
                    attempt: 1,
                    received: 5,
                    total: 20,
                    retryAt: nil
                ),
            ])
        ]
        let model = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)

        await model.refreshHistory()

        #expect(model.items.map(\.attachmentIndex) == [0, 1, 2])
        #expect(model.items[1].rejection?.kind == .unsupportedFormat)
        let firstTarget = try #require(model.items[0].target)
        let thirdTarget = try #require(model.items[2].target)
        #expect(model.localAssetsByTarget[firstTarget]?.reference == "asset-zero")
        #expect(model.localAssetsByTarget[thirdTarget]?.reference == "asset-two")
        let didReceiveTransfer = await waitFor {
            model.transfersByTarget[thirdTarget]?.state == .downloading
        }
        #expect(didReceiveTransfer)
    }

    @Test func groupRecoveryRejectsAStaleInvitationBeforeMutatingCoreState() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let current = GroupRejoinInvitationFfi(
            welcomeIdHex: "welcome",
            welcomerAccountIdHex: "alice",
            epoch: 7,
            localStateToken: "current-token"
        )
        runtime.groupRecoveryStatuses["group"] = GroupRecoveryStatusFfi(
            groupIdHex: "group",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [current]
        )
        let model = GroupSafetyViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await model.load(canModerate: false)
        #expect(runtime.contentReportRequests.isEmpty)
        let stale = GroupRejoinInvitationFfi(
            welcomeIdHex: "welcome",
            welcomerAccountIdHex: "alice",
            epoch: 7,
            localStateToken: "stale-token"
        )

        await #expect(throws: GroupSafetyError.staleInvitation) {
            try await model.confirm(stale)
        }
        #expect(runtime.groupRecoveryStatuses["group"]?.rejoinInvitations == [current])

        try await model.confirm(current)
        #expect(model.recovery?.rejoinInvitations.isEmpty == true)
    }

    @Test func decliningRemovesOnlyThatInvitationAndRefusesAStaleOne() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let declined = GroupRejoinInvitationFfi(
            welcomeIdHex: "welcome-a", welcomerAccountIdHex: "alice", epoch: 7, localStateToken: "token-a")
        let kept = GroupRejoinInvitationFfi(
            welcomeIdHex: "welcome-b", welcomerAccountIdHex: "bob", epoch: 7, localStateToken: "token-b")
        runtime.groupRecoveryStatuses["group"] = GroupRecoveryStatusFfi(
            groupIdHex: "group",
            automaticRecoveryFailed: false,
            pendingReinvites: 0,
            failedReinvites: 0,
            rejoinInvitations: [declined, kept]
        )
        let model = GroupSafetyViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await model.load(canModerate: false)

        var stale = kept
        stale.localStateToken = "stale-token"
        await #expect(throws: GroupSafetyError.staleInvitation) {
            try await model.decline(stale)
        }
        #expect(runtime.groupRecoveryStatuses["group"]?.rejoinInvitations == [declined, kept])

        try await model.decline(declined)
        #expect(model.recovery?.rejoinInvitations == [kept])
        #expect(runtime.groupRecoveryStatuses["group"]?.rejoinInvitations == [kept])
    }

    /// Reports can arrive between two page reads, so the next page may repeat one already shown.
    @Test func loadingMoreReportsFollowsTheCursorAndShowsEachReportOnce() async throws {
        func report(_ id: String) -> ContentReportFfi {
            ContentReportFfi(
                reportIdHex: id,
                messageIdHex: "message-\(id)",
                messageAuthor: "author",
                reporter: "reporter",
                reason: .spam,
                explanation: "",
                reportedAt: 10,
                dismissed: false
            )
        }
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.contentReportPage = ContentReportPageFfi(reports: [report("first")], nextCursor: "page-2")
        let model = GroupSafetyViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await model.load(canModerate: true)

        runtime.contentReportPage = ContentReportPageFfi(
            reports: [report("first"), report("second")], nextCursor: nil)
        await model.loadMoreReports()

        #expect(runtime.contentReportRequests.map(\.after) == [nil, "page-2"])
        #expect(model.reports.map(\.reportIdHex) == ["first", "second"])
        #expect(model.nextReportCursor == nil)

        // The last page leaves nothing to ask for.
        await model.loadMoreReports()
        #expect(runtime.contentReportRequests.count == 2)
    }

    @Test func reportingIsCapabilityGatedAndUsesTheFeatureService() async throws {
        let incoming = MessageItem(
            id: "message",
            groupIdHex: "group",
            senderName: "Alice",
            body: "content",
            sentAt: .now,
            isOutgoing: false
        )
        let reported = MessageItem(
            id: "reported-message",
            groupIdHex: "group",
            senderName: "Alice",
            body: "content",
            sentAt: .now,
            hasReports: true,
            isOutgoing: false
        )
        let outgoing = MessageItem(
            id: "own-message",
            groupIdHex: "group",
            senderName: "Me",
            body: "content",
            sentAt: .now,
            isOutgoing: true
        )

        #expect(incoming.canReport)
        #expect(!reported.canReport)
        #expect(reported.metadataLabel.contains(L10n.string("Report submitted")))
        #expect(!outgoing.canReport)

        let runtime = FakeMarmotRuntime(accounts: [])
        let model = GroupSafetyViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        try await model.report(messageID: incoming.id, reason: .spam, explanation: "duplicate posts")

        #expect(runtime.reportRequests.count == 1)
        #expect(runtime.reportRequests[0].messageId == incoming.id)
        #expect(runtime.reportRequests[0].reason == .spam)
        #expect(runtime.reportRequests[0].explanation == "duplicate posts")
    }

    @Test func moderationDismissalAndLocalForgetUseTheSafetyService() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroup(messageGroup())
        runtime.contentReportPage = ContentReportPageFfi(
            reports: [
                ContentReportFfi(
                    reportIdHex: "report",
                    messageIdHex: "message",
                    messageAuthor: "author",
                    reporter: "reporter",
                    reason: .spam,
                    explanation: "duplicate posts",
                    reportedAt: 10,
                    dismissed: false
                )
            ],
            nextCursor: nil
        )
        let model = GroupSafetyViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)

        await model.load(canModerate: true)
        #expect(runtime.contentReportRequests.map(\.groupIdHex) == ["group"])
        #expect(model.reports.map(\.reportIdHex) == ["report"])

        try await model.dismiss(reportIDs: ["report"], explanation: "reviewed")
        #expect(runtime.dismissedReportIDs == [["report"]])
        #expect(model.reports.isEmpty)

        #expect(try await model.forgetLocally())
        #expect(runtime.forgottenGroupIDs == ["group"])
    }

    @Test func onboardingActionsInstallTheDurableReturnedRevision() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = OnboardingSnapshotFfi(
            accountIdHex: "account-id",
            recoveryEpoch: "epoch",
            revision: 7,
            ready: false,
            steps: [],
            proposal: nil,
            singleDeviceNotice: nil,
            cancellationPending: false
        )
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)

        await model.run()

        #expect(model.snapshot?.revision == 8)
        #expect(model.recoveryRequired)
    }

    @Test func onboardingDiscoveryRelayProposalUsesTheCheckpointedOperation() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = OnboardingSnapshotFfi(
            accountIdHex: "account-id",
            recoveryEpoch: nil,
            revision: 2,
            ready: false,
            steps: [],
            proposal: nil,
            singleDeviceNotice: nil,
            cancellationPending: false
        )
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)

        await model.setDiscoveryRelays(["wss://relay.example.com"])

        #expect(runtime.onboardingDiscoveryRelayUpdates == [["wss://relay.example.com"]])
        #expect(model.snapshot?.revision == 3)
    }

    @Test func settingsDiagnosticsFlushUsesTheUnifiedExporter() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let settings = SettingsViewModel(account: AccountItem.samples[0], runtime: runtime)
        let model = settings.diagnostics

        await model.flush()

        #expect(runtime.productAnalyticsFlushCount == 1)
        #expect(model.status == runtime.usageStatus)
    }

    @Test func relaySettingsOwnsItsAccountSnapshotAndPublishesBothRoles() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installRelayLists(
            AccountRelayListsFfi(
                complete: true,
                missing: [],
                defaultRelays: ["wss://default.example"],
                bootstrapRelays: ["wss://bootstrap.example"],
                nip65: RelayListFfi(kind: 10_002, relays: ["wss://profile.example"]),
                inbox: RelayListFfi(kind: 10_050, relays: ["wss://inbox.example"])
            ))
        var didPublish = false
        let model = RelaySettingsViewModel(accountRef: "account", runtime: runtime) {
            didPublish = true
        }

        await model.load()
        #expect(runtime.accountRelayListsCallCount == 1)
        #expect(runtime.syncCallThreadRecord("accountRelayLists") == [false])
        #expect(model.endpoints.count == 2)

        await model.addRelay("wss://both.example/", roles: [.profile, .inbox])

        #expect(model.settings?.nip65.contains("wss://both.example") == true)
        #expect(model.settings?.inbox.contains("wss://both.example") == true)
        #expect(runtime.lastSetNip65BootstrapRelays == ["wss://bootstrap.example"])
        #expect(runtime.lastSetInboxBootstrapRelays == ["wss://bootstrap.example"])
        #expect(didPublish)
        #expect(model.error == nil)
    }

    @Test func relaySettingsRejectsInvalidAndLastRelayMutationsLocally() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RelaySettingsViewModel(accountRef: "account", runtime: runtime)
        await model.load()
        let before = model.settings

        await model.addRelay("ws://relay.example", roles: [.profile])
        #expect(model.error == .invalidURL)
        #expect(model.settings == before)

        await model.setRole(.profile, isEnabled: false, forRelay: MarmotClient.seedRelays[0])
        #expect(model.settings?.nip65.count == MarmotClient.seedRelays.count - 1)
        await model.setRole(.profile, isEnabled: false, forRelay: MarmotClient.seedRelays[1])
        #expect(model.error == .lastRelay(.profile))
        #expect(model.settings?.nip65 == [MarmotClient.seedRelays[1]])
    }

    @Test func deactivatedRelaySettingsRejectsALatePublishCompletion() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.setAccountRelaysGateEnabled = true
        var didPublish = false
        let model = RelaySettingsViewModel(accountRef: "account-a", runtime: runtime) {
            didPublish = true
        }
        await model.load()

        let publication = Task {
            await model.addRelay("wss://new.example", roles: [.profile])
        }
        while !runtime.didReachSetAccountRelaysGate {
            await Task.yield()
        }
        model.deactivate()
        runtime.releaseSetAccountRelaysGate()
        _ = await publication.value

        #expect(!didPublish)
    }

    @Test func keyPackageSettingsLoadUsesOnlyTheLocalInventory() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let settings = SettingsViewModel(account: AccountItem.samples[0], runtime: runtime)
        let model = settings.keyPackageSettings

        await settings.diagnostics.load()
        #expect(runtime.localAccountKeyPackagesCallCount == 0)
        await model.loadLocalInventory()

        #expect(model.inventory.count == 2)
        #expect(model.relayEvents.isEmpty)
        #expect(runtime.localAccountKeyPackagesCallCount == 1)
        #expect(runtime.refreshAccountKeyPackagesCallCount == 0)
        #expect(runtime.accountKeyPackageRelayEventsCallCount == 0)
        #expect(runtime.accountRelayListsCallCount == 0)
    }

    @Test func explicitKeyPackageRefreshUsesAccountBootstrapRelaysAndLoadsHistory() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installRelayLists(
            AccountRelayListsFfi(
                complete: true,
                missing: [],
                defaultRelays: ["wss://default.example"],
                bootstrapRelays: [" wss://bootstrap.example ", "wss://bootstrap.example"],
                nip65: RelayListFfi(kind: 10_002, relays: ["wss://profile.example"]),
                inbox: RelayListFfi(kind: 10_050, relays: ["wss://inbox.example"])
            ))
        let settings = SettingsViewModel(account: AccountItem.samples[0], runtime: runtime)
        let model = settings.keyPackageSettings
        await model.loadLocalInventory()

        await model.refresh()

        #expect(model.inventory.count == 2)
        #expect(model.relayEvents.count == 2)
        #expect(runtime.refreshAccountKeyPackagesCallCount == 1)
        #expect(runtime.accountKeyPackageRelayEventsCallCount == 1)
        #expect(runtime.accountRelayListsCallCount == 1)
        #expect(runtime.lastKeyPackageRefreshBootstrapRelays == ["wss://bootstrap.example"])
        #expect(runtime.lastKeyPackageRelayEventsBootstrapRelays == ["wss://bootstrap.example"])
        #expect(!model.isRefreshing)
        #expect(model.error == nil)
    }

    @Test func storageLimitsPreserveAutomaticPolicyAndRefreshHostPermission() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.attachmentPolicy = AttachmentDownloadPolicyFfi(
            automatic: true,
            retainedBytes: 2 * 1_024 * 1_024 * 1_024,
            diskReserve: 256 * 1_024 * 1_024,
            transferLimit: 64 * 1_024 * 1_024
        )
        let controller = AttachmentPolicyController(
            accountRef: AccountItem.samples[0].accountRef,
            runtime: runtime
        )
        await controller.refresh(connectivityAvailable: true)
        let settings = SettingsViewModel(
            account: AccountItem.samples[0],
            runtime: runtime,
            attachmentPolicyController: controller
        )
        let model = settings.storage
        await model.load()

        await model.saveLimits(
            retainedBytes: 4 * 1_024 * 1_024 * 1_024,
            diskReserve: 512 * 1_024 * 1_024,
            transferLimit: 128 * 1_024 * 1_024
        )

        #expect(runtime.attachmentPolicy.automatic)
        #expect(runtime.attachmentPolicy.retainedBytes == 4 * 1_024 * 1_024 * 1_024)
        #expect(runtime.attachmentPolicy.diskReserve == 512 * 1_024 * 1_024)
        #expect(runtime.attachmentPolicy.transferLimit == 128 * 1_024 * 1_024)
        #expect(
            controller.effectivePermission
                == AttachmentAutomaticPermissionFfi(
                    images: true,
                    videos: true,
                    audio: true,
                    files: true
                ))
        #expect(!model.isSaving)
        #expect(model.error == nil)
    }

    @Test func settingsQuarantineActionsRefreshLocalFeatureState() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.quarantinedGroupRecords = [
            AppQuarantinedGroupFfi(groupIdHex: "quarantined", reason: .openMlsGroupMissing)
        ]
        let settings = SettingsViewModel(account: AccountItem.samples[0], runtime: runtime)
        let model = settings.quarantinedGroups

        await model.load()
        #expect(model.groups.map(\.groupIdHex) == ["quarantined"])

        await model.retry("quarantined")

        #expect(model.groups.isEmpty)
        #expect(model.error == nil)
    }

    /// MarmotKit 0.16.0: only the next account open can restore a failed rewind, and
    /// `retryHydrateQuarantinedGroup` always answers `false` for it, so no Retry is offered.
    /// MarmotKit 0.23.0: an unsupported ciphersuite also cannot be retried in-process, and
    /// needs distinct recovery guidance instead of the restart-only message.
    @Test func nonRetryableQuarantineReasonsHaveDistinctGuidance() {
        #expect(!QuarantinedGroupReason.canRetry(.rewindRestoreFailed))
        #expect(!QuarantinedGroupReason.canRetry(.unsupportedCiphersuite))
        #expect(QuarantinedGroupReason.canRetry(.openMlsGroupMissing))
        #expect(QuarantinedGroupReason.canRetry(.groupRecordLoadFailed))
        #expect(
            QuarantinedGroupReason.title(.rewindRestoreFailed)
                != QuarantinedGroupReason.title(.groupRecordLoadFailed))
        #expect(
            QuarantinedGroupReason.title(.unsupportedCiphersuite)
                != QuarantinedGroupReason.title(.rewindRestoreFailed))
        #expect(QuarantinedGroupReason.recoveryGuidance(.openMlsGroupMissing) == nil)
        #expect(QuarantinedGroupReason.recoveryGuidance(.rewindRestoreFailed) != nil)
        #expect(QuarantinedGroupReason.recoveryGuidance(.unsupportedCiphersuite) != nil)
        #expect(
            QuarantinedGroupReason.recoveryGuidance(.unsupportedCiphersuite)
                != QuarantinedGroupReason.recoveryGuidance(.rewindRestoreFailed))
    }

    @Test func blockedUsersSettingsUsesTheScopeOwnedLiveModel() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.blockedUsers = [BlockedUserFfi(publicKey: "blocked", isPrivate: true, createdAtMs: 1)]
        let model = BlockedUsersViewModel(accountRef: "account", runtime: runtime)

        model.start()
        #expect(await waitFor { !model.users.isEmpty })
        #expect(model.users.map(\.publicKey) == ["blocked"])

        await model.setBlocked(false, accountID: "blocked")

        #expect(model.users.isEmpty)
        #expect(model.mutatingUserIDs.isEmpty)
        #expect(model.error == nil)
        model.stop()
    }

    /// MarmotKit ends a stream for good when it replaces the worker behind it. The reopened stream
    /// starts at the revision already installed when the list has not changed, and Block and Unblock
    /// stay disabled until that snapshot counts as loaded.
    @Test func blockListReopensAfterItsStreamEnds() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let snapshot = BlockListSnapshotFfi(
            revision: 4,
            users: [BlockedUserFfi(publicKey: "blocked", isPrivate: true, createdAtMs: 1)]
        )
        runtime.subscribeBlockedUsersHandler = { call in
            FakeBlockListSubscription(initial: snapshot, updates: [], endsAfterUpdates: call == 1)
        }
        let model = BlockedUsersViewModel(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }

        await Self.waitUntil { runtime.subscribeBlockedUsersCallCount == 2 && model.isLoaded }

        #expect(runtime.subscribeBlockedUsersCallCount == 2)
        #expect(model.canMutate(accountID: "someone-else"))
        #expect(model.isBlocked(accountID: "blocked"))
    }

    /// Everyone's media and message text is held until the list has been read, so one failed first
    /// read must not hold them until the next launch.
    @Test func blockListRetriesAFailedFirstRead() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.subscribeBlockedUsersHandler = { call in
            guard call > 1 else { throw MarmotKitError.AccountWorkerResponseTimedOut }
            return FakeBlockListSubscription(
                initial: BlockListSnapshotFfi(revision: 1, users: []), updates: [])
        }
        let model = BlockedUsersViewModel(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }

        await Self.waitUntil { model.isKnown }

        #expect(model.knownBlockedAccountIDs == [])
        #expect(model.error == nil)
    }

    @Test func blockedDirectPeerContentIsReplacedInPreparedChatRows() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.blockedUsers = [BlockedUserFfi(publicKey: "PEER", isPrivate: true, createdAtMs: 1)]
        let blockedUsers = BlockedUsersViewModel(accountRef: "account", runtime: runtime)
        let row = chatListRow(
            groupIdHex: "direct",
            title: "Peer",
            preview: "content that must be hidden",
            sender: "peer",
            timelineAt: 1
        )
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [Self.presentedChatRow(row, peerID: "peer")],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let model = ChatListViewModel(
            account: AccountItem.samples[0],
            runtime: runtime,
            blockedUsersModel: blockedUsers
        )

        blockedUsers.start()
        model.start()
        #expect(await waitFor { blockedUsers.isLoaded && !model.presentedRows.isEmpty })

        let chat = try #require(model.chats(view: .chats, nicknames: .none).first)
        #expect(chat.preview == "content that must be hidden")
        #expect(chat.isBlockedDirectPeer)
        #expect(chat.previewNotice(locale: Locale(identifier: "en")) == "You blocked this user")
        blockedUsers.stop()
        model.stop()
    }

    @Test func uncertainBlockPublicationOnlyAllowsTheSameMutationToRetry() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = BlockedUsersViewModel(accountRef: "account", runtime: runtime)
        model.start()
        #expect(await waitFor { model.isLoaded })
        runtime.blockUserError = MarmotKitError.BlockPublicationUncertain

        await model.setBlocked(true, accountID: "PEER")

        #expect(model.uncertainIntent == BlockedUserMutationIntent(accountID: "peer", blocked: true))
        #expect(model.canMutate(accountID: "peer"))
        #expect(!model.canMutate(accountID: "someone-else"))

        await model.setBlocked(false, accountID: "peer")
        #expect(model.uncertainIntent?.blocked == true)

        runtime.blockUserError = nil
        await model.setBlocked(true, accountID: "peer")
        #expect(model.uncertainIntent == nil)
        #expect(model.isBlocked(accountID: "PEER"))
        model.stop()
    }

    @Test func accountAttentionIsTheOnlyRailBadgeAuthority() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.accountAttentionFallbackRows = [
            AccountUnreadFfi(
                accountIdHex: "legacy",
                unreadCount: 99,
                unreadConversations: 1,
                hasUnread: true
            )
        ]
        runtime.accountAttentionInitialSnapshot = AccountAttentionSnapshotFfi(
            subscriptionGeneration: "attention",
            sequence: 1,
            accounts: [
                AccountAttentionEntryFfi(
                    accountIdHex: "ready",
                    state: .ready(
                        total: AccountAttentionTotalFfi(
                            unreadCount: 4,
                            unreadMentionCount: 2,
                            unreadConversations: 1,
                            attentionOnlyConversations: 3
                        )
                    )
                ),
                AccountAttentionEntryFfi(
                    accountIdHex: "unavailable",
                    state: .unavailable(reason: .preparing)
                ),
            ]
        )
        let model = AccountAttentionViewModel(runtime: runtime)

        model.start()
        #expect(await waitFor { model.valuesByAccountId.count == 2 })

        #expect(model.unreadCount(accountIdHex: "ready") == 7)
        #expect(model.unreadCount(accountIdHex: "unavailable") == nil)
        model.stop()
    }

    @Test func accountScopeOwnsOneAttachmentAndSafetyModelPerConversation() {
        let scope = AccountScope(account: AccountItem.samples[0], runtime: FakeMarmotRuntime(accounts: []))

        #expect(scope.attachmentModel(groupIdHex: "group") === scope.attachmentModel(groupIdHex: "group"))
        #expect(scope.safetyModel(groupIdHex: "group") === scope.safetyModel(groupIdHex: "group"))
    }

    @Test func accountScopeKeepsOnlyTheSelectedConversationWindowAlive() {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["first"] = Self.conversationSnapshot(sequence: 1, title: "First")
        runtime.conversationWindowInitialSnapshots["second"] = Self.conversationSnapshot(sequence: 1, title: "Second")
        let scope = AccountScope(account: AccountItem.samples[0], runtime: runtime)

        let first = scope.selectConversation(groupIdHex: "first")
        let second = scope.selectConversation(groupIdHex: "second")

        #expect(first !== second)
        #expect(scope.selectedConversationModel === second)
        #expect(scope.conversationModel(groupIdHex: "second") === second)
        first.stop()
        second.stop()
    }

    /// Selecting a chat opens it in `.automatic`, so MarmotKit can anchor it on the first unread
    /// row; the transcript positions that open under the "New messages" divider.
    @Test func selectedConversationOpensAutomatically() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(sequence: 1, title: "Group")
        let scope = AccountScope(account: AccountItem.samples[0], runtime: runtime)

        let conversation = scope.selectConversation(groupIdHex: "group")
        let didInstall = await waitFor { conversation.snapshot != nil }

        #expect(didInstall)
        #expect(runtime.openedConversationWindowModes["group"] == [.automatic])
        conversation.stop()
    }

    /// The divider comes from the open's first snapshot and stays put: later replacements carry
    /// an advanced read state, and moving the divider with it would slide it under the reader.
    @Test func unreadDividerIsCapturedFromTheFirstUnreadOpenAndThenFrozen() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Group",
            unreadCount: 3,
            firstUnreadMessageIdHex: "first-unread"
        )
        runtime.conversationWindowUpdates["group"] = [Self.conversationSnapshot(sequence: 2, title: "Group")]
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        var observed: [UInt64] = []
        await model.setSnapshotObserver { observed.append($0.revision.sequence) }

        model.start()
        let didReceiveUpdate = await waitFor { model.snapshot?.revision.sequence == 2 }

        #expect(didReceiveUpdate)
        #expect(model.unreadDivider == ConversationUnreadDivider(messageIdHex: "first-unread", unreadCount: 3))
        #expect(model.hasPresentedWindow)
        #expect(observed == [1, 2])
        model.stop()
    }

    /// A background replacement can supersede the revision a page quotes while the visible-anchor
    /// command is in flight. A stale reply is retried once from the current snapshot rather than
    /// left on `error`, which no view reads, with the reader stuck at the edge.
    @Test func pageRetriesOnceFromTheCurrentRevisionAfterAStaleReply() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Group",
            hasMoreAfter: true
        )
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        await model.setSnapshotObserver { _ in }
        model.start()
        let didInstall = await waitFor { model.hasPresentedWindow }
        #expect(didInstall)
        let window = try #require(runtime.openedConversationWindows["group"])
        window.stalePagesRemaining = 1

        await model.page(.newer, visibleAnchorMessageIdHex: "on-screen")

        #expect(window.commands == ["anchor:on-screen", "page:newer", "anchor:on-screen", "page:newer"])
        #expect(model.error == nil)
        model.stop()
    }

    /// A return to the latest that loses a race with a background replacement is retried once,
    /// as a page is; otherwise the window stays detached and later arrivals never show.
    @Test func returnToLatestRetriesOnceAfterAStaleReply() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Group",
            unreadCount: 2,
            firstUnreadMessageIdHex: "first-unread"
        )
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        await model.setSnapshotObserver { _ in }
        model.start()
        let didInstall = await waitFor { model.hasPresentedWindow }
        #expect(didInstall)
        let window = try #require(runtime.openedConversationWindows["group"])
        window.staleReturnsRemaining = 1
        window.latestSnapshot = Self.conversationSnapshot(sequence: 2, title: "Group", anchorKind: .latest)

        await model.returnToLatest()

        #expect(window.commands == ["latest", "latest"])
        #expect(model.isFollowingTail)
        #expect(model.error == nil)
        #expect(!model.isPaging)
        model.stop()
    }

    /// A jump that loses a race with an arrival is retried once instead of failing the reveal,
    /// which would drop a search match that still exists.
    @Test func jumpRetriesOnceAfterAStaleReply() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(sequence: 1, title: "Group")
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        await model.setSnapshotObserver { _ in }
        model.start()
        let didInstall = await waitFor { model.hasPresentedWindow }
        #expect(didInstall)
        let window = try #require(runtime.openedConversationWindows["group"])
        window.staleJumpsRemaining = 1

        let outcome = await model.jump(to: "older-message")

        #expect(outcome == .landed)
        #expect(window.jumpCount == 2)
        #expect(model.error == nil)
        model.stop()
    }

    /// Search drops a match only when the jump says the message is gone. A window that stayed
    /// stale or storage that was busy fails the jump without saying anything about the message.
    @Test(arguments: [
        (MarmotKitError.ConversationWindowMessageNotRetained, ConversationJumpOutcome.notFound),
        (MarmotKitError.ConversationWindowInvalidTarget, .notFound),
        (MarmotKitError.StorageBusy(details: "busy"), .failed),
        (MarmotKitError.ConversationWindowClosed, .failed),
        (MarmotKitError.ConversationWindowStale, .failed),
    ])
    func jumpTellsAMissingMessageFromAFailedJump(
        error: MarmotKitError,
        expected: ConversationJumpOutcome
    ) async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(sequence: 1, title: "Group")
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        await model.setSnapshotObserver { _ in }
        model.start()
        let didInstall = await waitFor { model.hasPresentedWindow }
        #expect(didInstall)
        let window = try #require(runtime.openedConversationWindows["group"])
        window.jumpError = error

        let outcome = await model.jump(to: "older-message")

        #expect(outcome == expected)
        // The failure still reaches the reader either way.
        #expect(model.error != nil)
        model.stop()
    }

    /// A jump quotes the window's revision just as a page does, so while one is in flight the
    /// model reports paging and refuses to start a page that would race it.
    @Test func aJumpInFlightBlocksPaging() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Group",
            hasMoreAfter: true
        )
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        await model.setSnapshotObserver { _ in }
        model.start()
        let didInstall = await waitFor { model.hasPresentedWindow }
        #expect(didInstall)
        let window = try #require(runtime.openedConversationWindows["group"])
        window.jumpGate.isEnabled = true

        let jump = Task { _ = await model.jump(to: "older-message") }
        await window.jumpGate.waitUntilReached()

        #expect(model.isPaging)
        await model.page(.newer)
        #expect(window.commands.isEmpty)

        window.jumpGate.release()
        await jump.value
        #expect(!model.isPaging)
        model.stop()
    }

    /// A page whose revision went stale because the reader returned to the latest meanwhile must
    /// not retry: paging the re-attached window would detach it from the tail again.
    @Test func aStalePageDoesNotRetryOverAReturnToLatest() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Group",
            unreadCount: 2,
            firstUnreadMessageIdHex: "first-unread",
            hasMoreAfter: true
        )
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        await model.setSnapshotObserver { _ in }
        model.start()
        let didInstall = await waitFor { model.hasPresentedWindow }
        #expect(didInstall)
        let window = try #require(runtime.openedConversationWindows["group"])
        window.latestSnapshot = Self.conversationSnapshot(sequence: 2, title: "Group", anchorKind: .latest)
        window.stalePagesRemaining = 1
        window.beforeStalePage = { await model.returnToLatest() }

        await model.page(.newer)

        #expect(window.commands == ["page:newer", "latest"])
        #expect(model.isFollowingTail)
        #expect(model.error == nil)
        model.stop()
    }

    /// An unread open retains its anchor; only a latest-anchored window follows the tail.
    @Test func onlyALatestAnchoredWindowFollowsTheTail() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["unread"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Unread",
            unreadCount: 2,
            firstUnreadMessageIdHex: "first-unread"
        )
        runtime.conversationWindowInitialSnapshots["latest"] = Self.conversationSnapshot(sequence: 1, title: "Latest")
        let unread = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "unread", runtime: runtime)
        let latest = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "latest", runtime: runtime)

        unread.start()
        latest.start()
        let didInstall = await waitFor { unread.snapshot != nil && latest.snapshot != nil }

        #expect(didInstall)
        #expect(!unread.isFollowingTail)
        #expect(latest.isFollowingTail)
        unread.stop()
        latest.stop()
    }

    @Test func conversationOpenedAtTheLatestRowHasNoUnreadDivider() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Group",
            unreadCount: 3,
            firstUnreadMessageIdHex: "first-unread",
            anchorKind: .latest
        )
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)

        model.start()
        let didInstall = await waitFor { model.snapshot != nil }

        #expect(didInstall)
        #expect(model.unreadDivider == nil)
        model.stop()
    }

    /// MarmotKit keeps a capped window around the reported visible row and stops advancing a page
    /// without one, so a page reports the reader's visible message first when the transcript
    /// supplies it.
    @Test func pageReportsTheVisibleAnchorBeforePaging() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1,
            title: "Group",
            hasMoreAfter: true
        )
        let model = ConversationViewModel(account: AccountItem.samples[0], groupIdHex: "group", runtime: runtime)
        await model.setSnapshotObserver { _ in }
        model.start()
        let didInstall = await waitFor { model.hasPresentedWindow }
        #expect(didInstall)
        let window = try #require(runtime.openedConversationWindows["group"])

        await model.page(.newer, visibleAnchorMessageIdHex: "on-screen")
        await model.page(.newer)

        #expect(window.commands == ["anchor:on-screen", "page:newer", "page:newer"])
        model.stop()
    }

    @Test func cancelledAccountScopeRejectsLateConversationAndAttachmentSnapshots() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let initial = Self.conversationSnapshot(sequence: 1, title: "Initial")
        let late = Self.conversationSnapshot(sequence: 2, title: "Late")
        runtime.conversationWindowInitialSnapshots["group"] = initial
        runtime.conversationWindowUpdates["group"] = [late]
        runtime.conversationWindowUpdateDelayNanoseconds = 80_000_000
        runtime.attachmentTransferSnapshots = [
            AttachmentTransferSnapshotFfi(items: [
                AttachmentTransferStatusFfi(
                    reference: "late-asset",
                    state: .downloading,
                    policyBlockReason: nil,
                    attempt: 1,
                    received: 5,
                    total: 10,
                    retryAt: nil
                )
            ])
        ]
        runtime.attachmentTransferDelayNanoseconds = 80_000_000
        let scope = AccountScope(account: AccountItem.samples[0], runtime: runtime)
        let conversation = scope.selectConversation(groupIdHex: "group")
        let attachments = scope.attachmentModel(groupIdHex: "group")
        let target = AttachmentLocalTargetFfi(
            messageIdHex: "message",
            sourceMessageIdHex: "source",
            attachmentIndex: 0
        )
        attachments.observeTransfers(for: [target])

        let didInstallInitial = await waitFor {
            conversation.snapshot?.revision.sequence == 1
        }
        #expect(didInstallInitial)
        await scope.cancelAll()
        try await Task.sleep(for: .milliseconds(120))

        #expect(conversation.snapshot?.revision.sequence == 1)
        #expect(attachments.transfersByTarget.isEmpty)
    }

    @Test func cancelledAccountScopeRejectsALateCompleteChatListSnapshot() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.chatListSubscriptionDelayNanoseconds = 80_000_000
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let scope = AccountScope(account: AccountItem.samples[0], runtime: runtime)
        scope.start(connectivityAvailable: true)
        let model = scope.chatListModel
        let didOpenWindow = await waitFor { runtime.chatListWindowSubscriptionCount == 1 }
        #expect(didOpenWindow)

        await scope.cancelAll()
        let lateRow = chatListRow(
            groupIdHex: "late",
            title: "Late",
            preview: "must not install",
            sender: "peer",
            timelineAt: 1
        )
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [Self.presentedChatRow(lateRow)],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 2
            )
        )
        try await Task.sleep(for: .milliseconds(120))

        #expect(model.presentedRows.isEmpty)
    }

    @Test func productEventsAndHostTimingsRequireCurrentUnifiedConsent() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.usageSettings.decision = .granted
        runtime.usageStatus.consent = .granted
        let recorder = ProductAnalyticsRecorder()
        let diagnostics = DiagnosticsSettingsViewModel(
            runtime: runtime,
            productAnalytics: recorder
        )

        await diagnostics.load()
        let consentTicket = recorder.ticket()
        let timing = recorder.beginTiming()
        await recorder.record(.screen(.conversation), ticket: consentTicket)?.value
        await recorder.recordTiming(.timelineWindow, since: timing)?.value

        #expect(runtime.recordedProductEvents.map(\.name) == ["app_screen_viewed"])
        #expect(runtime.recordedProductEvents.first?.properties.first?.value == "conversation")
        #expect(runtime.recordedHostTimings.map(\.0) == ["app_timeline_window"])

        await diagnostics.setEnabled(false)
        #expect(recorder.record(.screen(.settings), ticket: consentTicket) == nil)
        #expect(recorder.recordTiming(.timelineWindow, since: timing) == nil)
        #expect(runtime.recordedProductEvents.count == 1)
        #expect(runtime.recordedHostTimings.count == 1)
    }

    @Test func aDiagnosticsReadThatOutlivesItsAccountStartsNoUsageReports() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.usageSettings.decision = .granted
        runtime.usageStatus.consent = .granted
        let recorder = ProductAnalyticsRecorder()
        let diagnostics = DiagnosticsSettingsViewModel(runtime: runtime, productAnalytics: recorder)

        diagnostics.deactivate()
        await diagnostics.load()

        #expect(recorder.ticket() == nil)
    }

    @Test func diagnosticsFeatureOwnsAuditConsentInventoryUploadAndDeletion() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.storedAuditLogFiles = [
            AuditLogFileFfi(
                accountRef: "account",
                path: "/tmp/diagnostics-a.jsonl",
                fileName: "diagnostics-a.jsonl",
                sizeBytes: 12,
                modifiedAtMs: 1
            ),
            AuditLogFileFfi(
                accountRef: "account",
                path: "/tmp/diagnostics-b.jsonl",
                fileName: "diagnostics-b.jsonl",
                sizeBytes: 34,
                modifiedAtMs: 2
            ),
            AuditLogFileFfi(
                accountRef: "account",
                path: "/tmp/diagnostics-undated.jsonl",
                fileName: "diagnostics-undated.jsonl",
                sizeBytes: 56,
                modifiedAtMs: nil
            ),
        ]
        runtime.nextAuditLogTrackerUpdate = AuditLogTrackerUpdateResultV5Ffi(
            enabled: true,
            v5: AuditOtlpTrackerResultV5Ffi(
                acceptedBatches: 0,
                pendingAccounts: 0,
                blockedAccounts: 0,
                idleAccounts: 0,
                skippedReason: "offline"
            )
        )
        let model = DiagnosticsSettingsViewModel(runtime: runtime)

        await model.load()
        #expect(model.auditSettings?.enabled == false)
        #expect(model.auditLogFiles.map(\.sizeBytes) == [34, 12, 56])

        await model.setAuditEnabled(true)
        #expect(model.auditSettings?.enabled == true)
        #expect(runtime.storedAuditLogSettings.enabled)

        await model.uploadAuditLogs()
        #expect(runtime.didPostAuditLogTrackerUpdate)
        #expect(model.auditUploadStatus?.contains("offline") == true)

        await model.deleteAllAuditLogs()
        #expect(model.auditLogFiles.isEmpty)
        #expect(runtime.deletedAuditLogFilePaths.count == 3)
        #expect(model.error == nil)
    }

    @Test func cancelledAccountScopeCannotInstallLateDiagnosticInventory() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.storedAuditLogFiles = [
            AuditLogFileFfi(
                accountRef: "old-account",
                path: "/tmp/old-account.jsonl",
                fileName: "old-account.jsonl",
                sizeBytes: 12,
                modifiedAtMs: 1
            )
        ]
        runtime.auditLogFilesGateEnabled = true
        let scope = AccountScope(account: AccountItem.samples[0], runtime: runtime)
        let diagnostics = scope.settingsModel.diagnostics

        scope.start(connectivityAvailable: true)
        #expect(await waitFor { runtime.didReachAuditLogFilesGate })

        await scope.cancelAll()
        runtime.releaseAuditLogFilesGate()
        for _ in 0..<100 {
            await Task.yield()
        }

        #expect(diagnostics.auditLogFiles.isEmpty)
    }

    @Test func preparedChatViewsKeepDepartedGroupsOutOfActiveAndUnreadLists() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let active = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "active",
                title: "Active",
                preview: "hello",
                sender: "peer",
                timelineAt: 3,
                unreadCount: 1,
                hasUnread: true
            ))
        let left = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "left",
                title: "Left",
                preview: "history",
                sender: "peer",
                timelineAt: 2,
                selfMembership: .left,
                unreadCount: 1,
                hasUnread: true
            ))
        let archivedRemoved = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "removed",
                title: "Removed",
                preview: "history",
                sender: "peer",
                timelineAt: 1,
                selfMembership: .removed,
                archived: true
            ))
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [active, left, archivedRemoved],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)

        model.start()
        #expect(await waitFor { model.presentedRows.count == 3 })

        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["active"])
        #expect(model.chats(view: .unread, nicknames: .none).map(\.id) == ["active"])
        #expect(model.chats(view: .left, nicknames: .none).map(\.id) == ["left", "removed"])
        // MDK files a chat that is archived and left under Left only; the Archived tab follows it.
        #expect(model.chats(view: .archived, nicknames: .none).isEmpty)
        #expect(model.archivedGroupIds == ["removed"])
        model.stop()
    }

    /// A disband ends the group for every member at once, so an ended (or ending) group the
    /// account is still a member of files under Left beside the departed ones, as on iOS.
    @Test func preparedChatViewsFileDisbandedGroupsUnderLeft() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let active = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "active",
                title: "Active",
                preview: "hello",
                sender: "peer",
                timelineAt: 4,
                unreadCount: 1,
                hasUnread: true
            ))
        let disbanded = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "disbanded",
                title: "Disbanded",
                preview: "history",
                sender: "peer",
                timelineAt: 3,
                unreadCount: 1,
                hasUnread: true,
                lifecycleState: .disbanded
            ))
        let disbanding = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "disbanding",
                title: "Disbanding",
                preview: "history",
                sender: "peer",
                timelineAt: 2,
                disbanding: true
            ))
        let archivedDisbanded = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "archived-disbanded",
                title: "Archived disbanded",
                preview: "history",
                sender: "peer",
                timelineAt: 1,
                archived: true,
                lifecycleState: .disbanded
            ))
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [active, disbanded, disbanding, archivedDisbanded],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)

        model.start()
        #expect(await waitFor { model.presentedRows.count == 4 })

        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["active"])
        #expect(model.chats(view: .unread, nicknames: .none).map(\.id) == ["active"])
        #expect(
            model.chats(view: .left, nicknames: .none).map(\.id)
                == ["disbanded", "disbanding", "archived-disbanded"])
        #expect(model.chats(view: .archived, nicknames: .none).isEmpty)
        model.stop()
    }

    /// The Unread tab draws what MDK's Unread view holds, as iOS's does: a chat marked unread by
    /// hand counts, a pending invite does not. Select All reads MDK's view, so any other row would
    /// be selectable and then dropped.
    @Test func preparedUnreadViewCountsManualUnreadAndLeavesOutInvites() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let unread = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "unread",
                title: "Unread",
                preview: "hello",
                sender: "peer",
                timelineAt: 4,
                unreadCount: 1,
                hasUnread: true
            ))
        var markedRow = chatListRow(
            groupIdHex: "marked",
            title: "Marked",
            preview: "hello",
            sender: "peer",
            timelineAt: 3
        )
        markedRow.manuallyMarkedUnread = true
        let marked = Self.presentedChatRow(markedRow)
        let invite = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "invite",
                title: "Invite",
                preview: "hello",
                sender: "peer",
                timelineAt: 2,
                unreadCount: 1,
                hasUnread: true,
                pendingConfirmation: true
            ))
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [unread, marked, invite],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)

        model.start()
        #expect(await waitFor { model.presentedRows.count == 3 })

        #expect(model.chats(view: .unread, nicknames: .none).map(\.id) == ["unread", "marked"])
        // The invite Unread leaves out has a tab of its own.
        #expect(model.pendingInvites(nicknames: .none).map(\.id) == ["invite"])
        model.stop()
    }

    /// MDK sends the inbox's own rows and the whole list for every message. An inbox that shows its own
    /// rows must not be redrawn by the second.
    @Test func wholeListUpdateLeavesTheInboxAlone() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        var shown = Self.presentedChatRow(
            chatListRow(groupIdHex: "shown", title: "Shown", preview: "hi", sender: "peer", timelineAt: 2))
        // With a picture, so the inbox reads the pictures the second update goes through as well.
        shown.avatarAsset = AvatarAssetFfi(
            target: "shown", reference: "shown-ref", availability: .ready, acquisition: nil,
            contentRevision: 1, byteCount: 1)
        runtime.avatarBytes = [
            AvatarBytesFfi(
                reference: "shown-ref", availability: .ready, contentRevision: 1, byteCount: 1,
                deferred: false, bytes: Data([1]), mediaType: "image/png", width: 1, height: 1)
        ]
        let below = Self.presentedChatRow(
            chatListRow(groupIdHex: "below", title: "Below", preview: "hi", sender: "peer", timelineAt: 1))
        func wholeList(_ rows: [PresentedChatRowFfi], revision: UInt64) -> PresentedChatListSnapshotFfi {
            PresentedChatListSnapshotFfi(
                rows: rows,
                presentationVersion: PresentationVersionFfi(
                    accountStoreEpoch: Data(repeating: 1, count: 16), revision: revision))
        }
        runtime.presentedChatListSnapshot = wholeList([shown], revision: 1)
        runtime.presentedChatListUpdates = [
            PresentedChatListUpdateFfi(
                subscriptionGeneration: "fake-presented", sequence: 1,
                snapshot: wholeList([shown, below], revision: 2))
        ]
        runtime.chatListWindowInitialSnapshot = ChatListWindowSnapshotFfi(
            subscriptionGeneration: "window", sequence: 1, view: .chats, rows: [shown],
            hasMoreBefore: false, hasMoreAfter: true, anchor: .top)
        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)
        let firstList = AsyncFfiGate()
        firstList.isEnabled = true
        await model.setSnapshotObserver { _ in await firstList.passIfArmed() }
        var picturesRead = 0
        model.picturesRead = { picturesRead += 1 }
        // The window reads the first list's picture while the observer is busy with that list.
        runtime.readAvatarAssetsGate.isEnabled = true
        defer { runtime.readAvatarAssetsGate.release() }
        model.start()
        defer { model.stop() }
        #expect(await waitFor { firstList.didReach && runtime.readAvatarAssetsGate.didReach })
        runtime.readAvatarAssetsGate.release()
        #expect(await waitFor { model.windowSnapshot != nil })
        #expect(model.chats(view: .chats, nicknames: .none).map(\.groupImagePayload?.data) == [Data([1])])

        let redrawn = ObservationInvalidationFlag()
        withObservationTracking {
            _ = model.chats(view: .chats, nicknames: .none)
        } onChange: {
            redrawn.markInvalidated()
        }
        firstList.release()

        #expect(await waitFor { model.presentedRows.count == 2 })
        #expect(!redrawn.value)
        #expect(picturesRead == 1)
    }

    @Test func boundedChatWindowOwnsVisibleInboxAndPagesBySequence() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let complete = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "complete-only",
                title: "Complete",
                preview: "searchable",
                sender: "peer",
                timelineAt: 1
            )
        )
        let first = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-first",
                title: "First",
                preview: "first",
                sender: "peer",
                timelineAt: 3
            )
        )
        let second = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-second",
                title: "Second",
                preview: "second",
                sender: "peer",
                timelineAt: 2
            )
        )
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [complete],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        runtime.chatListWindowInitialSnapshot = ChatListWindowSnapshotFfi(
            subscriptionGeneration: "window-generation",
            sequence: 1,
            view: .chats,
            rows: [first],
            hasMoreBefore: false,
            hasMoreAfter: true,
            anchor: .top
        )
        runtime.chatListWindowPageSnapshots = [
            ChatListWindowSnapshotFfi(
                subscriptionGeneration: "window-generation",
                sequence: 2,
                view: .chats,
                rows: [second],
                hasMoreBefore: true,
                hasMoreAfter: false,
                anchor: .recovered(groupIdHex: "window-second", index: 0)
            )
        ]
        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)

        model.start()
        #expect(await waitFor { model.windowSnapshot?.sequence == 1 && !model.presentedRows.isEmpty })

        #expect(runtime.chatListWindowSubscriptionCount == 1)
        #expect(runtime.lastChatListWindowInitialRows == 50)
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["window-first"])
        #expect(
            model.chats(view: .chats, nicknames: .none, useWindow: false).map(\.id)
                == ["complete-only"]
        )

        await model.pageWindow(.forward)

        #expect(model.windowSnapshot?.sequence == 2)
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["window-second"])
        model.stop()
    }

    /// An older window snapshot suspended reading avatars must not regress `windowSnapshot` after a
    /// newer sequence (for example from `pageWindow`) has already been installed.
    @Test func staleWindowInstallCannotRegressNewerWindowSequence() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let avatarBytes = Data([0x89, 0x50, 0x4e, 0x47])
        let first = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-first",
                title: "First",
                preview: "one",
                sender: "peer",
                timelineAt: 3
            ))
        var staleWithAvatar = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-stale",
                title: "Stale",
                preview: "two",
                sender: "peer",
                timelineAt: 2
            ))
        staleWithAvatar.avatarAsset = AvatarAssetFfi(
            target: "window-stale",
            reference: "stale-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(avatarBytes.count)
        )
        let paged = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-paged",
                title: "Paged",
                preview: "three",
                sender: "peer",
                timelineAt: 1
            ))
        runtime.avatarBytes = [
            AvatarBytesFfi(
                reference: "stale-ref",
                availability: .ready,
                contentRevision: 1,
                byteCount: UInt64(avatarBytes.count),
                deferred: false,
                bytes: avatarBytes,
                mediaType: "image/png",
                width: 1,
                height: 1
            )
        ]
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [first],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        runtime.chatListWindowInitialSnapshot = ChatListWindowSnapshotFfi(
            subscriptionGeneration: "window-generation",
            sequence: 1,
            view: .chats,
            rows: [first],
            hasMoreBefore: false,
            hasMoreAfter: true,
            anchor: .top
        )
        runtime.chatListWindowUpdates = [
            ChatListWindowSnapshotFfi(
                subscriptionGeneration: "window-generation",
                sequence: 2,
                view: .chats,
                rows: [staleWithAvatar],
                hasMoreBefore: false,
                hasMoreAfter: true,
                anchor: .top
            )
        ]
        runtime.chatListWindowPageSnapshots = [
            ChatListWindowSnapshotFfi(
                subscriptionGeneration: "window-generation",
                sequence: 3,
                view: .chats,
                rows: [paged],
                hasMoreBefore: true,
                hasMoreAfter: false,
                anchor: .recovered(groupIdHex: "window-paged", index: 0)
            )
        ]
        let avatarGate = AsyncFfiGate()
        avatarGate.isEnabled = true
        defer { avatarGate.release() }
        runtime.readAvatarAssetsGate = avatarGate

        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)
        model.start()
        #expect(await waitFor { model.windowSnapshot?.sequence == 1 && avatarGate.didReach })

        // While sequence 2 is parked reading its avatar, paging installs sequence 3 immediately.
        await model.pageWindow(.forward)
        #expect(model.windowSnapshot?.sequence == 3)

        // Releasing sequence 2's avatar read must not roll the window back to sequence 2.
        // Wait until the window subscription loop advances to its next `next()` call so we
        // know the stale `installWindow` has actually resumed and finished before asserting.
        avatarGate.release()
        #expect(await waitFor { runtime.chatListWindowNextCallCount >= 2 })

        #expect(model.windowSnapshot?.sequence == 3)
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["window-paged"])
        model.stop()
    }

    /// Stopping and restarting `ChatListViewModel` must not let the cancelled first subscription's
    /// unwinding task clear the replacement `subscriptionTask` handle and allow duplicate starts.
    @Test func stopAndRestartDoesNotAllowCancelledSubscriptionDeferToClearReplacement() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let row = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "chat-1",
                title: "Chat",
                preview: "hello",
                sender: "peer",
                timelineAt: 1
            ))
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [row],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let firstGate = AsyncFfiGate()
        firstGate.isEnabled = true
        let secondGate = AsyncFfiGate()
        secondGate.isEnabled = true
        defer {
            firstGate.release()
            secondGate.release()
        }
        runtime.openPresentedChatListGate = firstGate
        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)

        model.start()
        #expect(await waitFor { firstGate.didReach })

        model.stop()
        runtime.openPresentedChatListGate = secondGate
        model.start()
        #expect(await waitFor { secondGate.didReach })

        // Let the cancelled first subscription unwind completely (releasing its subscription handle)
        // while the replacement is still parked.
        firstGate.release()
        #expect(await waitFor { runtime.presentedChatListSubscriptionDeinitCount == 1 })

        // A redundant `start()` must still see the replacement subscription running.
        model.start()
        #expect(runtime.chatListSubscriptionCount == 2)

        secondGate.release()
        #expect(await waitFor { model.presentedRows.count == 1 })
        #expect(runtime.chatListSubscriptionCount == 2)
        model.stop()
    }

    /// Stopping `ChatListViewModel` while an incoming presented snapshot is reading avatars must
    /// drop the snapshot instead of mutating `presentedRows` or handing its pictures on.
    @Test func stoppedSubscriptionInstallDoesNotPublishAfterAvatarRead() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let avatarBytes = Data([0x89, 0x50, 0x4e, 0x47])
        var row = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "chat-stop",
                title: "Chat",
                preview: "hello",
                sender: "peer",
                timelineAt: 1
            ))
        row.avatarAsset = AvatarAssetFfi(
            target: "chat-stop",
            reference: "stop-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(avatarBytes.count)
        )
        runtime.avatarBytes = [
            AvatarBytesFfi(
                reference: "stop-ref",
                availability: .ready,
                contentRevision: 1,
                byteCount: UInt64(avatarBytes.count),
                deferred: false,
                bytes: avatarBytes,
                mediaType: "image/png",
                width: 1,
                height: 1
            )
        ]
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [row],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        // Keep the window subscription empty so only `runSubscription`'s `install` reads `stop-ref`
        // and parks deterministically on `avatarGate`.
        runtime.chatListWindowInitialSnapshot = ChatListWindowSnapshotFfi(
            subscriptionGeneration: "window-stop",
            sequence: 1,
            view: .chats,
            rows: [],
            hasMoreBefore: false,
            hasMoreAfter: false,
            anchor: .top
        )
        let avatarGate = AsyncFfiGate()
        avatarGate.isEnabled = true
        defer { avatarGate.release() }
        runtime.readAvatarAssetsGate = avatarGate

        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)
        var picturesRead = 0
        model.picturesRead = { picturesRead += 1 }
        model.start()
        #expect(await waitFor { avatarGate.didReach })

        model.stop()
        avatarGate.release()
        #expect(await waitFor { runtime.presentedChatListSubscriptionDeinitCount == 1 })

        #expect(model.presentedRows.isEmpty)
        #expect(picturesRead == 0)
    }

    /// An older complete-list avatar read finishing after a newer window install must neither
    /// regress a shared reference's `contentRevision` nor drop avatar bytes needed by the window.
    @Test func staleCompleteListAvatarReadDoesNotRegressNewerWindowAvatarRevisionOrDropWindowAvatars() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let rev1Bytes = Data([0x01])
        let rev2Bytes = Data([0x02])
        let windowOnlyBytes = Data([0x03])

        var completeRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "chat-shared",
                title: "Shared",
                preview: "hello",
                sender: "peer",
                timelineAt: 2
            ))
        completeRow.avatarAsset = AvatarAssetFfi(
            target: "chat-shared",
            reference: "shared-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(rev1Bytes.count)
        )

        var newerWindowRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "chat-shared",
                title: "Shared",
                preview: "updated",
                sender: "peer",
                timelineAt: 3
            ))
        newerWindowRow.avatarAsset = AvatarAssetFfi(
            target: "chat-shared",
            reference: "shared-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 2,
            byteCount: UInt64(rev2Bytes.count)
        )

        var windowOnlyRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "chat-window-only",
                title: "Window Only",
                preview: "hi",
                sender: "peer",
                timelineAt: 1
            ))
        windowOnlyRow.avatarAsset = AvatarAssetFfi(
            target: "chat-window-only",
            reference: "window-only-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(windowOnlyBytes.count)
        )

        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [completeRow],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        runtime.chatListWindowInitialSnapshot = ChatListWindowSnapshotFfi(
            subscriptionGeneration: "window-avatar-merge",
            sequence: 1,
            view: .chats,
            rows: [newerWindowRow, windowOnlyRow],
            hasMoreBefore: false,
            hasMoreAfter: false,
            anchor: .top
        )

        let completeListAvatarGate = AsyncFfiGate()
        completeListAvatarGate.isEnabled = true
        let openWindowGate = AsyncFfiGate()
        openWindowGate.isEnabled = true
        defer {
            completeListAvatarGate.release()
            openWindowGate.release()
        }
        runtime.openChatListWindowGate = openWindowGate
        runtime.readAvatarAssetsHandler = { references in
            if references == ["shared-ref"] {
                await completeListAvatarGate.passIfArmed()
                return [
                    AvatarBytesFfi(
                        reference: "shared-ref",
                        availability: .ready,
                        contentRevision: 1,
                        byteCount: UInt64(rev1Bytes.count),
                        deferred: false,
                        bytes: rev1Bytes,
                        mediaType: "image/png",
                        width: 1,
                        height: 1
                    )
                ]
            }
            return [
                AvatarBytesFfi(
                    reference: "shared-ref",
                    availability: .ready,
                    contentRevision: 2,
                    byteCount: UInt64(rev2Bytes.count),
                    deferred: false,
                    bytes: rev2Bytes,
                    mediaType: "image/png",
                    width: 1,
                    height: 1
                ),
                AvatarBytesFfi(
                    reference: "window-only-ref",
                    availability: .ready,
                    contentRevision: 1,
                    byteCount: UInt64(windowOnlyBytes.count),
                    deferred: false,
                    bytes: windowOnlyBytes,
                    mediaType: "image/png",
                    width: 1,
                    height: 1
                ),
            ]
        }

        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)
        model.start()
        // Let the complete-list snapshot start reading rev 1 before the window opens and installs rev 2.
        #expect(await waitFor { completeListAvatarGate.didReach && openWindowGate.didReach })
        openWindowGate.release()
        #expect(await waitFor { model.windowSnapshot?.sequence == 1 })
        #expect(model.avatarBytesByReference["shared-ref"]?.contentRevision == 2)
        #expect(model.avatarBytesByReference["window-only-ref"]?.bytes == windowOnlyBytes)

        // Release the older complete-list avatar read and wait until `install(_:)` finishes.
        completeListAvatarGate.release()
        #expect(await waitFor { model.presentedRows.count == 1 })

        #expect(model.avatarBytesByReference["shared-ref"]?.contentRevision == 2)
        #expect(model.avatarBytesByReference["shared-ref"]?.bytes == rev2Bytes)
        #expect(model.avatarBytesByReference["window-only-ref"]?.bytes == windowOnlyBytes)
        model.stop()
    }

    /// An equal-sequence window snapshot that started reading stale avatar bytes before a command
    /// installed that sequence must be rejected instead of overwriting the installed window or cache.
    @Test func equalSequenceWindowSnapshotCannotOverwriteInstalledWindowOrStaleAvatar() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let staleBytes = Data([0x01])
        let freshBytes = Data([0x02])

        let first = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-first",
                title: "First",
                preview: "one",
                sender: "peer",
                timelineAt: 3
            ))
        var streamEchoRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-echo",
                title: "Echo",
                preview: "stale",
                sender: "peer",
                timelineAt: 2
            ))
        streamEchoRow.avatarAsset = AvatarAssetFfi(
            target: "window-echo",
            reference: "equal-seq-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(staleBytes.count)
        )
        var commandRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "window-command",
                title: "Command",
                preview: "fresh",
                sender: "peer",
                timelineAt: 2
            ))
        commandRow.avatarAsset = AvatarAssetFfi(
            target: "window-command",
            reference: "equal-seq-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 2,
            byteCount: UInt64(freshBytes.count)
        )

        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [first],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        runtime.chatListWindowInitialSnapshot = ChatListWindowSnapshotFfi(
            subscriptionGeneration: "window-equal-seq",
            sequence: 1,
            view: .chats,
            rows: [first],
            hasMoreBefore: false,
            hasMoreAfter: true,
            anchor: .top
        )
        runtime.chatListWindowUpdates = [
            ChatListWindowSnapshotFfi(
                subscriptionGeneration: "window-equal-seq",
                sequence: 2,
                view: .chats,
                rows: [streamEchoRow],
                hasMoreBefore: false,
                hasMoreAfter: true,
                anchor: .top
            )
        ]
        runtime.chatListWindowPageSnapshots = [
            ChatListWindowSnapshotFfi(
                subscriptionGeneration: "window-equal-seq",
                sequence: 2,
                view: .chats,
                rows: [commandRow],
                hasMoreBefore: true,
                hasMoreAfter: false,
                anchor: .recovered(groupIdHex: "window-command", index: 0)
            )
        ]

        let staleAvatarGate = AsyncFfiGate()
        staleAvatarGate.isEnabled = true
        defer { staleAvatarGate.release() }
        let readCalls = OSAllocatedUnfairLock(initialState: 0)
        runtime.readAvatarAssetsHandler = { _ in
            let currentCall = readCalls.withLock { count -> Int in
                count += 1
                return count
            }
            if currentCall == 1 {
                await staleAvatarGate.passIfArmed()
                return [
                    AvatarBytesFfi(
                        reference: "equal-seq-ref",
                        availability: .ready,
                        contentRevision: 1,
                        byteCount: UInt64(staleBytes.count),
                        deferred: false,
                        bytes: staleBytes,
                        mediaType: "image/png",
                        width: 1,
                        height: 1
                    )
                ]
            }
            return [
                AvatarBytesFfi(
                    reference: "equal-seq-ref",
                    availability: .ready,
                    contentRevision: 2,
                    byteCount: UInt64(freshBytes.count),
                    deferred: false,
                    bytes: freshBytes,
                    mediaType: "image/png",
                    width: 1,
                    height: 1
                )
            ]
        }

        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)
        model.start()
        #expect(await waitFor { model.windowSnapshot?.sequence == 1 && staleAvatarGate.didReach })

        await model.pageWindow(.forward)
        #expect(model.windowSnapshot?.sequence == 2)
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["window-command"])
        #expect(model.avatarBytesByReference["equal-seq-ref"]?.contentRevision == 2)

        staleAvatarGate.release()
        #expect(await waitFor { runtime.chatListWindowNextCallCount >= 2 })

        #expect(model.windowSnapshot?.sequence == 2)
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["window-command"])
        #expect(model.avatarBytesByReference["equal-seq-ref"]?.contentRevision == 2)
        #expect(model.avatarBytesByReference["equal-seq-ref"]?.bytes == freshBytes)
        model.stop()
    }

    /// Replacing a window subscription generation while a command on the previous subscription is
    /// suspended reading avatars must drop that command's snapshot even before the replacement
    /// subscription installs its own initial snapshot.
    @Test func replacedWindowSubscriptionDropsInFlightCommandDuringSuspendedAvatarRead() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let streamBytes = Data([0x11])
        let cmdBytes = Data([0x22])

        let first = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "gen1-initial",
                title: "Initial",
                preview: "one",
                sender: "peer",
                timelineAt: 3
            ))
        var streamRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "gen1-stream",
                title: "Stream",
                preview: "two",
                sender: "peer",
                timelineAt: 2
            ))
        streamRow.avatarAsset = AvatarAssetFfi(
            target: "gen1-stream",
            reference: "stream-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(streamBytes.count)
        )
        var cmdRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "gen1-command",
                title: "Stale Command",
                preview: "three",
                sender: "peer",
                timelineAt: 1
            ))
        cmdRow.avatarAsset = AvatarAssetFfi(
            target: "gen1-command",
            reference: "cmd-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(cmdBytes.count)
        )
        let reopenedRow = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "gen2-reopened",
                title: "Reopened",
                preview: "four",
                sender: "peer",
                timelineAt: 4
            ))

        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [first],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )
        let sub1 = FakeChatListWindowSubscription(
            initial: ChatListWindowSnapshotFfi(
                subscriptionGeneration: "gen-1",
                sequence: 1,
                view: .chats,
                rows: [first],
                hasMoreBefore: false,
                hasMoreAfter: true,
                anchor: .top
            ),
            updates: [
                ChatListWindowSnapshotFfi(
                    subscriptionGeneration: "gen-1",
                    sequence: 2,
                    view: .chats,
                    rows: [streamRow],
                    hasMoreBefore: false,
                    hasMoreAfter: true,
                    anchor: .top
                ),
                // Generation mismatch forces `runWindowSubscription` to tear down `sub1` and reopen.
                ChatListWindowSnapshotFfi(
                    subscriptionGeneration: "gen-2",
                    sequence: 1,
                    view: .chats,
                    rows: [reopenedRow],
                    hasMoreBefore: false,
                    hasMoreAfter: false,
                    anchor: .top
                ),
            ],
            pages: [
                ChatListWindowSnapshotFfi(
                    subscriptionGeneration: "gen-1",
                    sequence: 3,
                    view: .chats,
                    rows: [cmdRow],
                    hasMoreBefore: true,
                    hasMoreAfter: false,
                    anchor: .recovered(groupIdHex: "gen1-command", index: 0)
                )
            ]
        )
        let sub2 = FakeChatListWindowSubscription(
            initial: ChatListWindowSnapshotFfi(
                subscriptionGeneration: "gen-2",
                sequence: 1,
                view: .chats,
                rows: [reopenedRow],
                hasMoreBefore: false,
                hasMoreAfter: false,
                anchor: .top
            )
        )
        runtime.chatListWindowSubscriptions = [sub1, sub2]

        let streamGate = AsyncFfiGate()
        streamGate.isEnabled = true
        let cmdGate = AsyncFfiGate()
        cmdGate.isEnabled = true
        let reopenGate = AsyncFfiGate()
        defer {
            streamGate.release()
            cmdGate.release()
            reopenGate.release()
        }
        runtime.readAvatarAssetsHandler = { references in
            if references == ["stream-ref"] {
                await streamGate.passIfArmed()
                return [
                    AvatarBytesFfi(
                        reference: "stream-ref",
                        availability: .ready,
                        contentRevision: 1,
                        byteCount: UInt64(streamBytes.count),
                        deferred: false,
                        bytes: streamBytes,
                        mediaType: "image/png",
                        width: 1,
                        height: 1
                    )
                ]
            }
            if references == ["cmd-ref"] {
                await cmdGate.passIfArmed()
                return [
                    AvatarBytesFfi(
                        reference: "cmd-ref",
                        availability: .ready,
                        contentRevision: 1,
                        byteCount: UInt64(cmdBytes.count),
                        deferred: false,
                        bytes: cmdBytes,
                        mediaType: "image/png",
                        width: 1,
                        height: 1
                    )
                ]
            }
            return []
        }

        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)
        model.start()
        #expect(await waitFor { model.windowSnapshot?.sequence == 1 && streamGate.didReach })

        let pageTask = Task {
            await model.pageWindow(.forward)
        }
        #expect(await waitFor { cmdGate.didReach })

        // Hold `sub2`'s reopen so `windowSnapshot` is still on `gen-1` when `sub1` tears down.
        reopenGate.isEnabled = true
        runtime.openChatListWindowGate = reopenGate
        streamGate.release()
        #expect(await waitFor { reopenGate.didReach })

        // Release `sub1`'s in-flight page command; even though `windowSnapshot` is still `gen-1`
        // sequence 2, `sub1` is no longer active and its sequence 3 command must be dropped.
        cmdGate.release()
        await pageTask.value
        #expect(model.windowSnapshot?.subscriptionGeneration == "gen-1")
        #expect(model.windowSnapshot?.sequence == 2)
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["gen1-stream"])
        #expect(model.avatarBytesByReference["cmd-ref"] == nil)

        reopenGate.release()
        #expect(await waitFor { model.windowSnapshot?.subscriptionGeneration == "gen-2" })
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["gen2-reopened"])
        model.stop()
    }

    /// Stopping `ChatListViewModel` cancels every queued window command (not just the last one),
    /// clears `isPaging`, and allows a restarted subscription to page cleanly without leaking
    /// errors from the stopped subscription.
    @Test func stopCancelsAllQueuedWindowCommandsAndResetsPagingStateForRestart() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let first = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "chat-1",
                title: "First",
                preview: "one",
                sender: "peer",
                timelineAt: 2
            ))
        let second = Self.presentedChatRow(
            chatListRow(
                groupIdHex: "chat-2",
                title: "Second",
                preview: "two",
                sender: "peer",
                timelineAt: 1
            ))
        runtime.presentedChatListSnapshot = PresentedChatListSnapshotFfi(
            rows: [first],
            presentationVersion: PresentationVersionFfi(
                accountStoreEpoch: Data(repeating: 1, count: 16),
                revision: 1
            )
        )

        let anchorGate = AsyncFfiGate()
        anchorGate.isEnabled = true
        defer { anchorGate.release() }
        let anchorCancelled = OSAllocatedUnfairLock(initialState: false)

        let sub1 = FakeChatListWindowSubscription(
            initial: ChatListWindowSnapshotFfi(
                subscriptionGeneration: "gen-1",
                sequence: 1,
                view: .chats,
                rows: [first],
                hasMoreBefore: false,
                hasMoreAfter: true,
                anchor: .top
            ),
            pageErrors: [FakeMarmotRuntimeError.unused],
            advancesSequence: true,
            anchorGate: anchorGate,
            onAnchorCancelled: {
                anchorCancelled.withLock { $0 = true }
            }
        )
        let sub2 = FakeChatListWindowSubscription(
            initial: ChatListWindowSnapshotFfi(
                subscriptionGeneration: "gen-2",
                sequence: 1,
                view: .chats,
                rows: [first],
                hasMoreBefore: false,
                hasMoreAfter: true,
                anchor: .top
            ),
            pages: [
                ChatListWindowSnapshotFfi(
                    subscriptionGeneration: "gen-2",
                    sequence: 2,
                    view: .chats,
                    rows: [second],
                    hasMoreBefore: true,
                    hasMoreAfter: false,
                    anchor: .recovered(groupIdHex: "chat-2", index: 0)
                )
            ]
        )
        runtime.chatListWindowSubscriptions = [sub1, sub2]

        let model = ChatListViewModel(account: AccountItem.samples[0], runtime: runtime)
        model.start()
        #expect(await waitFor { model.windowSnapshot?.subscriptionGeneration == "gen-1" })

        // Enqueue an anchor command (which parks) followed by a page command queued behind it.
        model.setVisibleWindowAnchor(groupIdHex: "chat-1")
        #expect(await waitFor { anchorGate.didReach })

        let stalePageTask = Task {
            await model.pageWindow(.forward)
        }
        #expect(await waitFor { model.isPaging })

        model.stop()
        #expect(!model.isPaging)

        anchorGate.release()
        await stalePageTask.value
        #expect(anchorCancelled.withLock { $0 })
        #expect(sub1.commands == [.anchor("chat-1", sequence: 1)])

        // Restarting must admit fresh subscriptions and allow paging immediately.
        model.start()
        #expect(await waitFor { model.windowSnapshot?.subscriptionGeneration == "gen-2" })
        await model.pageWindow(.forward)
        #expect(model.windowSnapshot?.sequence == 2)
        #expect(model.chats(view: .chats, nicknames: .none).map(\.id) == ["chat-2"])
        #expect(!model.isPaging)
        model.stop()
    }

    @Test func conversationProjectionInstallsOnlyCompleteNewerReplacements() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let initial = Self.conversationSnapshot(sequence: 1, title: "Initial")
        let replacement = Self.conversationSnapshot(sequence: 2, title: "Replacement", unreadCount: 3)
        runtime.conversationWindowInitialSnapshots["group"] = initial
        runtime.conversationWindowUpdates["group"] = [replacement]
        let model = ConversationViewModel(
            account: AccountItem.samples[0],
            groupIdHex: "group",
            runtime: runtime
        )

        model.start(mode: .latest)
        #expect(await waitFor { model.snapshot?.revision.sequence == 2 })
        #expect(model.snapshot?.header.selected.title == .literal(text: "Replacement"))
        #expect(model.snapshot?.readState.unreadCount == 3)
        model.stop()
    }

    @Test func conversationProjectionObserverReceivesEveryInstalledReplacement() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let initial = Self.conversationSnapshot(sequence: 1, title: "Initial")
        let replacement = Self.conversationSnapshot(sequence: 2, title: "Replacement")
        runtime.conversationWindowInitialSnapshots["group"] = initial
        runtime.conversationWindowUpdates["group"] = [replacement]
        let model = ConversationViewModel(
            account: AccountItem.samples[0],
            groupIdHex: "group",
            runtime: runtime
        )
        var observedSequences: [UInt64] = []
        await model.setSnapshotObserver { snapshot in
            observedSequences.append(snapshot.revision.sequence)
        }

        model.start(mode: .latest)
        #expect(await waitFor { observedSequences.count == 2 })

        #expect(observedSequences == [1, 2])
        model.stop()
    }

    @Test func preparedConversationCarriesEditSummaryAndDeletionProvenance() throws {
        var record = timelineMessage(
            id: "edited",
            direction: "outbound",
            groupIdHex: "group",
            sender: AccountItem.samples[0].accountIdHex,
            plaintext: "latest text",
            recordedAt: 20,
            deleted: true
        )
        record.edit = TimelineEditSummaryFfi(
            editCount: 3,
            latestEditMessageIdHex: "edit-3",
            editedAt: 19
        )
        record.deletionSource = .admin

        let item = try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: AccountItem.samples[0].accountIdHex
            ).first
        )

        #expect(item.isEdited)
        #expect(item.editCount == 3)
        #expect(item.deletionSource == .admin)
        #expect(item.body == L10n.string("This message was deleted by an admin."))
    }

    /// Regression: the Edited label required `editCount > 1`, so a message edited once showed a
    /// plain label and never opened its history. `editCount` counts edits: one edit is 1.
    @Test func aMessageEditedOnceOffersItsEditHistory() throws {
        func item(edit: TimelineEditSummaryFfi?) throws -> MessageItem {
            var record = timelineMessage(
                id: "edited", groupIdHex: "group", sender: "alice", plaintext: "Text", recordedAt: 20)
            record.edit = edit
            return try #require(
                MessageItem.timeline(
                    from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                    activeAccountIdHex: "self"
                ).first)
        }

        let editedOnce = try item(
            edit: TimelineEditSummaryFfi(editCount: 1, latestEditMessageIdHex: "edit-1", editedAt: 21))
        #expect(editedOnce.isEdited)
        #expect(editedOnce.offersEditHistory)

        let unedited = try item(edit: nil)
        #expect(!unedited.isEdited)
        #expect(!unedited.offersEditHistory)
    }

    /// Regression: an edited record used to drop its Markdown, so a pasted Markdown message turned
    /// into plain text after an edit and its `@npub` mentions showed as raw bech32. The core parses
    /// `contentTokens` from the record's (already edited) `plaintext`, so they are safe to render.
    @Test func editedProjectedMessageKeepsMarkdownAndMentionNames() throws {
        let npub = "npub1editedmention"
        let tokens = MarkdownDocumentFfi(
            blocks: [
                .heading(level: 2, inlines: [.text(content: "Notes")]),
                .paragraph(inlines: [
                    .strong(children: [.text(content: "Ping")]),
                    .text(content: " "),
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: npub)),
                ]),
            ],
            truncated: false
        )
        var record = timelineMessage(
            id: "edited",
            groupIdHex: "group",
            sender: "peer",
            plaintext: "## Notes\n\n**Ping** nostr:\(npub)",
            recordedAt: 20,
            contentTokens: tokens
        )
        record.edit = TimelineEditSummaryFfi(editCount: 1, latestEditMessageIdHex: "edit-1", editedAt: 20)

        let item = try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: AccountItem.samples[0].accountIdHex,
                mentionNames: [npub: "Alex"]
            ).first
        )

        #expect(item.isEdited)
        let markdown = try #require(item.contentMarkdown)
        #expect(markdown.blocks.count == 2)
        #expect(markdown.inlineParagraph == nil)
        #expect(item.mentionNames == [npub: "Alex"])
        // The mention resolves to the roster name, never the raw bech32.
        guard case .paragraph(let paragraph) = markdown.blocks[1].block else {
            Issue.record("expected the mention paragraph")
            return
        }
        #expect(String(paragraph.characters).contains("Alex"))
        #expect(!String(paragraph.characters).contains(npub))
    }

    /// Each row is handed the names of everyone mentioned in the loaded messages. Only a name it shows
    /// makes it a different row: otherwise one mention of someone new would redraw and measure them all.
    @Test func aRowChangesOnlyWithANameItShows() throws {
        let alex = "npub1alex"
        let sam = "npub1sam"
        let mention = timelineMessage(
            id: "mention", groupIdHex: "group", sender: "peer", plaintext: "Ask nostr:\(alex)", recordedAt: 10,
            contentTokens: MarkdownDocumentFfi(
                blocks: [
                    .paragraph(inlines: [
                        .text(content: "Ask "), .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: alex)),
                    ])
                ],
                truncated: false))
        let plain = timelineMessage(
            id: "plain", groupIdHex: "group", sender: "peer", plaintext: "Hello", recordedAt: 20)
        func rows(_ names: MarkdownMentionNames) -> [MessageItem] {
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [mention, plain], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: nil, mentionNames: names)
        }

        let before = rows([alex: "Alex"])
        let withSomeoneNew = rows([alex: "Alex", sam: "Sam"])
        let renamed = rows([alex: "Lex"])
        #expect(before == withSomeoneNew)
        #expect(before.first != renamed.first)
        #expect(before.last == renamed.last)
    }

    /// A row on screen is drawn again only when it compares as changed, so everything it shows has to
    /// count, also what changes while the message stays the same.
    @Test func aRowChangesWithEverythingItShowsAroundTheMessage() {
        let thumbsUp = MessageReaction(emoji: "👍", count: 3, isOwn: true, senders: [])
        func row(
            total: Int = 3, omittedKinds: Int = 0, publishedName: String = "Alex",
            _ change: (inout TimelineMessageRecordFfi) -> Void = { _ in }
        ) -> MessageItem? {
            var record = timelineMessage(
                id: "message", groupIdHex: "group", sender: "peer", plaintext: "Hello", recordedAt: 10)
            change(&record)
            return MessageItem.timeline(
                from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: nil,
                senderProfiles: [
                    "peer": ChatPeerProfile(
                        accountIdHex: "peer", publishedName: publishedName, nickname: "Al", pictureURL: nil)
                ],
                preparedReactions: [
                    "message": PreparedMessageReactions(
                        reactions: [thumbsUp], totalCount: total, omittedKinds: omittedKinds)
                ]
            ).first
        }

        #expect(row() == row())
        #expect(row() != row(total: 4))
        #expect(row() != row(omittedKinds: 1))
        #expect(row() != row { $0.hasReports = true })
        #expect(row() != row { $0.retentionSeconds = 60 })
        #expect(row() != row { $0.retentionExpiresAt = 99 })
        // The contact card opens with the name the sender publishes, whatever the viewer calls them.
        #expect(row() != row(publishedName: "Lex"))
    }

    @Test func blockedConversationProjectionHidesAuthorsAndTheirQuotedContent() {
        let blocked = timelineMessage(
            id: "blocked",
            groupIdHex: "group",
            sender: "BLOCKED-PEER",
            plaintext: "hidden body",
            recordedAt: 10
        )
        var visible = timelineMessage(
            id: "visible",
            groupIdHex: "group",
            sender: "visible-peer",
            plaintext: "visible body",
            recordedAt: 11
        )
        visible.replyPreview = TimelineReplyPreviewFfi(
            messageIdHex: blocked.messageIdHex,
            sender: blocked.sender,
            plaintext: blocked.plaintext,
            contentTokens: blocked.contentTokens,
            kind: blocked.kind,
            mediaJson: nil,
            media: [],
            deleted: false,
            invalidationStatus: nil
        )
        var snapshot = Self.conversationSnapshot(sequence: 1, title: "Conversation")
        snapshot.messages = [
            Self.conversationMessage(blocked),
            Self.conversationMessage(visible, replyAuthor: blocked.sender),
        ]

        let filtered = BlockedConversationPresentation.timelineRecords(
            snapshot: snapshot,
            blockedAccountIDs: ["blocked-peer"]
        )

        #expect(filtered.map(\.messageIdHex) == ["visible"])
        #expect(filtered.first?.replyPreview == nil)
        #expect(
            BlockedConversationPresentation.timelineRecords(
                snapshot: snapshot,
                blockedAccountIDs: []
            ).count == 2
        )
    }

    @Test func preparedConversationEditHistoryUsesDurableStableCursor() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let newest = TimelineEditVersionFfi(messageIdHex: "edit-3", editedAt: 30, plaintext: "third")
        let older = TimelineEditVersionFfi(messageIdHex: "edit-2", editedAt: 20, plaintext: "second")
        runtime.messageEditHistoryPages["message"] = [
            TimelineEditHistoryPageFfi(versions: [older, newest], hasMoreBefore: true),
            TimelineEditHistoryPageFfi(
                versions: [
                    TimelineEditVersionFfi(messageIdHex: "edit-1", editedAt: 10, plaintext: "first")
                ],
                hasMoreBefore: false
            ),
        ]
        let model = ConversationViewModel(
            account: AccountItem.samples[0],
            groupIdHex: "group",
            runtime: runtime
        )

        let first = try await model.editHistory(messageIdHex: "message", before: nil, limit: 2)
        let second = try await model.editHistory(messageIdHex: "message", before: first.versions.first, limit: 2)

        #expect(first.versions.map(\.messageIdHex) == ["edit-2", "edit-3"])
        #expect(second.versions.map(\.messageIdHex) == ["edit-1"])
        #expect(runtime.messageEditHistoryRequests.count == 2)
        #expect(runtime.messageEditHistoryRequests[0].beforeEditedAt == nil)
        #expect(runtime.messageEditHistoryRequests[1].beforeEditedAt == 20)
        #expect(runtime.messageEditHistoryRequests[1].beforeMessageIdHex == "edit-2")
        #expect(runtime.messageEditHistoryRequests[1].limit == 2)
    }

    @Test func projectedRetentionDeadlineRendersItsExactExpiration() {
        let message = MessageItem(
            id: "retained",
            sourceEpoch: 7,
            retentionSeconds: 3_600,
            retentionExpiresAt: 1_700_000_000,
            senderName: "Peer",
            body: "temporary",
            sentAt: Date(timeIntervalSince1970: 1_699_999_000),
            isOutgoing: false
        )

        let label = message.retentionExpirationLabel(locale: Locale(identifier: "en_US"))

        #expect(message.hasFiniteRetentionExpiry)
        #expect(label?.contains("2023") == true)
        #expect(message.metadataLabel(at: .now, locale: Locale(identifier: "en_US")).contains("2023"))
    }

    @MainActor
    @Test func conversationViewModelSurfacesSubscriptionErrorWhenWindowFailsToOpen() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())

        let failing = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "missing",
            runtime: runtime
        )
        failing.start()
        defer { failing.stop() }

        let didFail = await waitFor(attempts: 200) { failing.error != nil && !failing.isLoading }
        #expect(didFail)
        #expect(failing.error == .unavailable(UserFacingError.message(for: FakeMarmotRuntimeError.unused)))
    }

    @MainActor
    @Test func conversationViewModelSendsTextReadsLocalSendStatusAndReplaysSnapshotToLateObserver() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(sequence: 1, title: "Group")

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        model.start()
        defer { model.stop() }
        let loaded = await waitFor(attempts: 200) { model.snapshot != nil }
        #expect(loaded)

        var replayedSequence: UInt64?
        await model.setSnapshotObserver { replayed in
            replayedSequence = replayed.revision.sequence
        }
        #expect(replayedSequence == 1)
        #expect(model.hasPresentedWindow)

        try await model.sendText("Direct send from model")
        #expect(runtime.publishedTexts.last?.text == "Direct send from model")
        let token = try #require(runtime.sentTextClientTokens.last)
        runtime.localSendStatuses[token] = .queued(messageIdHex: "queued-1")
        let status = try await model.localSendStatus(clientToken: token)
        #expect(status == .queued(messageIdHex: "queued-1"))
    }

    @MainActor
    @Test func conversationViewModelSurfacesStaleWindowErrorWhenPageExhaustsRetries() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        var initial = Self.conversationSnapshot(sequence: 1, title: "Group", hasMoreAfter: true)
        initial.hasMoreBefore = true
        initial.header.capabilities.canCancelLeave = true
        runtime.conversationWindowInitialSnapshots["group"] = initial

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        model.start()
        defer { model.stop() }
        let loaded = await waitFor(attempts: 200) { model.snapshot != nil }
        #expect(loaded)
        #expect(model.canCancelBlockedLeave)

        let window = try #require(runtime.openedConversationWindows["group"])
        window.stalePagesRemaining = 2
        await model.page(.older, count: 20)
        #expect(model.error == .staleWindow)
        #expect(window.commands.filter { $0 == "page:older" }.count == 2)
    }

    @MainActor
    @Test func conversationViewModelSurfacesStaleWindowErrorWhenReturnToLatestExhaustsRetries() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            sequence: 1, title: "Group", hasMoreAfter: true
        )

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        model.start()
        defer { model.stop() }
        let loaded = await waitFor(attempts: 200) { model.snapshot != nil }
        #expect(loaded)

        let window = try #require(runtime.openedConversationWindows["group"])
        window.staleReturnsRemaining = 2
        await model.returnToLatest()
        #expect(model.error == .staleWindow)
        #expect(window.commands.filter { $0 == "latest" }.count == 2)
    }

    @MainActor
    @Test func conversationViewModelReopeningReplacesPriorGenerationSnapshotAndDeduplicatesWithinNewGeneration()
        async throws
    {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())

        let sub1 = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(generation: "gen-1", sequence: 5, title: "First Open")
        )
        let sub2 = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(generation: "gen-2", sequence: 1, title: "Reopened")
        )
        runtime.openConversationWindowHandler = { callIndex, _, _, _ in
            callIndex == 1 ? sub1 : sub2
        }

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        var presentedTitles: [String] = []
        await model.setSnapshotObserver { snapshot in
            if case .literal(let title) = snapshot.header.selected.title {
                presentedTitles.append(title)
            }
        }

        model.start()
        defer { model.stop() }
        await Self.waitUntil(timeout: .seconds(2)) { presentedTitles == ["First Open"] }
        #expect(presentedTitles == ["First Open"])
        #expect(model.snapshot?.revision == ConversationWindowRevisionFfi(generation: "gen-1", sequence: 5))

        // Reopening with a snapshot already loaded creates a fresh MDK window generation with
        // sequence 1; `install` must replace the previous window rather than dropping it.
        model.start(mode: .latest)
        await Self.waitUntil(timeout: .seconds(2)) {
            sub1.cancelled && presentedTitles == ["First Open", "Reopened"]
        }
        #expect(sub1.cancelled)
        #expect(presentedTitles == ["First Open", "Reopened"])
        #expect(model.snapshot?.revision == ConversationWindowRevisionFfi(generation: "gen-2", sequence: 1))

        // Duplicate sequence within the reopened window still deduplicates; newer sequence installs.
        sub2.push(Self.conversationSnapshot(generation: "gen-2", sequence: 1, title: "Duplicate Reopened"))
        sub2.push(Self.conversationSnapshot(generation: "gen-2", sequence: 2, title: "Fresh Update"))
        await Self.waitUntil(timeout: .seconds(2)) {
            presentedTitles == ["First Open", "Reopened", "Fresh Update"]
        }
        #expect(presentedTitles == ["First Open", "Reopened", "Fresh Update"])
        #expect(model.snapshot?.revision == ConversationWindowRevisionFfi(generation: "gen-2", sequence: 2))
    }

    /// A conversation that opens the given windows in turn, then one that stays open.
    @MainActor
    private final class ReopeningConversation {
        let model: ConversationViewModel
        let reopened = FakeConversationWindowSubscription(
            initial: ProjectionMigrationTests.conversationSnapshot(
                generation: "reopened", sequence: 1, title: "Reopened"))
        let runtime: FakeMarmotRuntime
        /// Where each window was asked to open.
        var targets: [String] { openedAt.withLock { $0 } }
        private let openedAt = OSAllocatedUnfairLock(initialState: [String]())

        init(
            _ windows: [Result<FakeConversationWindowSubscription, MarmotKitError>],
            recorder: ProductAnalyticsRecorder? = nil
        ) {
            let account = desktopAccount()
            runtime = FakeMarmotRuntime(accounts: [account])
            runtime.installGroup(messageGroup())
            runtime.openConversationWindowHandler = { [openedAt, reopened] callIndex, _, mode, messageIdHex in
                openedAt.withLock { $0.append("\(mode) \(messageIdHex ?? "-")") }
                return callIndex > windows.count ? reopened : try windows[callIndex - 1].get()
            }
            model = ConversationViewModel(
                account: AccountItem(summary: account),
                groupIdHex: "group",
                runtime: runtime,
                productAnalytics: recorder
            )
        }

        /// Closes `window` while the reader sees `visible`, and waits for the one that replaces it.
        func reopen(
            after window: FakeConversationWindowSubscription, visible: Set<String>, isAtBottom: Bool
        ) async {
            await ProjectionMigrationTests.waitUntil { self.model.snapshot != nil }
            model.setVisibleMessageIds(visible, isAtBottom: isAtBottom)
            window.close()
            await ProjectionMigrationTests.waitUntil(timeout: .seconds(5)) {
                self.model.snapshot?.revision.generation == "reopened"
            }
        }
    }

    /// A window holding messages with the given ids, oldest first.
    private static func window(
        of ids: [String] = ["a", "b", "c", "d", "e"], hasMoreAfter: Bool = false
    ) -> FakeConversationWindowSubscription {
        var snapshot = conversationSnapshot(sequence: 1, title: "Open", hasMoreAfter: hasMoreAfter)
        snapshot.messages = ids.map { id in
            conversationMessage(
                timelineMessage(
                    id: id, direction: "inbound", groupIdHex: "group", sender: "sender", plaintext: id, recordedAt: 1))
        }
        return FakeConversationWindowSubscription(initial: snapshot)
    }

    /// MarmotKit ends a window for good when it replaces the worker behind it, and expects the host
    /// to open another. The open chat used to stop receiving messages until the reader left it.
    @MainActor
    @Test func conversationReopensAWindowMarmotKitClosed() async throws {
        let closing = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(
                sequence: 7, title: "Open", unreadCount: 2, firstUnreadMessageIdHex: "unread")
        )
        let conversation = ReopeningConversation([.success(closing)])
        let model = conversation.model
        model.start()
        defer { model.stop() }
        await Self.waitUntil { model.snapshot != nil }
        let divider = try #require(model.unreadDivider)

        closing.close()
        await Self.waitUntil { model.snapshot?.revision.generation == "reopened" }
        conversation.reopened.push(Self.conversationSnapshot(generation: "reopened", sequence: 2, title: "Arrival"))
        await Self.waitUntil { model.snapshot?.revision.sequence == 2 }

        #expect(model.snapshot?.revision == ConversationWindowRevisionFfi(generation: "reopened", sequence: 2))
        #expect(model.unreadDivider == divider)
        // Nothing was on screen yet, so it opens where the first one was to.
        #expect(conversation.targets == ["automatic -", "automatic -"])
    }

    @MainActor
    @Test func aWindowThatCannotReopenLeavesTheMessagesOnScreen() async {
        let closing = Self.window()
        let conversation = ReopeningConversation(
            [.success(closing)] + Array(repeating: .failure(.StorageFull(details: "")), count: 50))
        let model = conversation.model
        await model.setSnapshotObserver { _ in }
        model.start()
        defer { model.stop() }
        await Self.waitUntil { model.hasPresentedWindow }

        closing.close()
        await Self.waitUntil { model.error != nil }

        #expect(model.error != nil)
        #expect(model.openingFailure == nil)
        #expect(model.snapshot?.messages.map(\.timeline.messageIdHex) == ["a", "b", "c", "d", "e"])
    }

    /// Reopening brings back the messages that were loaded: at the newest ones only when the reader is at
    /// the end of the chat, which the ids on screen cannot tell, and otherwise around the middle one,
    /// because MarmotKit puts the message it opens at in the middle.
    @MainActor
    @Test(arguments: [
        ReaderPlace(name: "reading back", visible: ["b", "c", "d"], reopensAt: "message c"),
        ReaderPlace(name: "partway through a tall last message", visible: ["e"], reopensAt: "message c"),
        ReaderPlace(name: "in an agent thread that has no replies yet", visible: [], reopensAt: "message c"),
        ReaderPlace(
            name: "at the end, below which a blocked person's message is hidden", visible: ["c", "d"],
            isAtBottom: true, reopensAt: "latest -"),
        ReaderPlace(
            name: "at the end of older messages", visible: ["d", "e"], isAtBottom: true, hasMoreAfter: true,
            reopensAt: "message c"),
    ])
    func conversationReopensWhereTheReaderWas(_ reader: ReaderPlace) async {
        let closing = Self.window(hasMoreAfter: reader.hasMoreAfter)
        let conversation = ReopeningConversation([.success(closing)])
        conversation.model.start()
        defer { conversation.model.stop() }

        await conversation.reopen(after: closing, visible: reader.visible, isAtBottom: reader.isAtBottom)

        #expect(conversation.targets == ["automatic -", reader.reopensAt])
    }

    struct ReaderPlace: Sendable, CustomTestStringConvertible {
        let name: String
        let visible: Set<String>
        var isAtBottom = false
        var hasMoreAfter = false
        let reopensAt: String
        var testDescription: String { name }
    }

    /// The next window holds every message of the one that closed. An open agent thread is drawn from the
    /// rows under its task, whose own row can be far above the ones on screen; without it the thread is empty.
    /// MarmotKit gives messages 1 to 120 back when asked for 120 around number 60.
    @MainActor
    @Test func conversationReopensWithTheMessagesThatWereLoaded() async {
        let closing = Self.window(of: (1...120).map { "message-\($0)" })
        let conversation = ReopeningConversation([.success(closing)])
        conversation.model.start()
        defer { conversation.model.stop() }

        await conversation.reopen(after: closing, visible: ["message-120"], isAtBottom: false)

        #expect(conversation.runtime.openedConversationWindowRows == [50, 120])
        #expect(conversation.targets == ["automatic -", "message message-60"])
    }

    /// Once MarmotKit no longer holds the message to reopen at, reopening settles on the newest messages
    /// instead of asking for the missing one again after an unrelated failure.
    @MainActor
    @Test func conversationReopensAtTheNewestMessagesWhenTheOneToReopenAtIsGone() async {
        let closing = Self.window()
        let conversation = ReopeningConversation([
            .success(closing), .failure(.ConversationWindowMessageNotRetained),
            .failure(.AccountWorkerResponseTimedOut),
        ])
        conversation.model.start()
        defer { conversation.model.stop() }

        await conversation.reopen(after: closing, visible: ["b"], isAtBottom: false)

        #expect(conversation.targets == ["automatic -", "message c", "latest -", "latest -"])
    }

    /// A chat whose first open failed showed its loading spinner until the reader left and came back.
    @MainActor
    @Test func conversationRetriesAWindowThatFailedToOpen() async {
        let model = ReopeningConversation([.failure(.AccountWorkerResponseTimedOut)]).model
        model.start()
        defer { model.stop() }

        await Self.waitUntil { model.snapshot != nil }

        #expect(model.snapshot != nil)
        #expect(model.error == nil)
    }

    /// The opening time covers the first attempt only: a window that closed before its messages could
    /// be read is a failed open, not one that took as long as the retry.
    @MainActor
    @Test func aWindowClosedBeforeItsFirstSnapshotIsTimedAsAFailedOpen() async {
        let outcomes = OSAllocatedUnfairLock(initialState: [HostPerformanceOutcomeFfi]())
        let recorder = ProductAnalyticsRecorder()
        recorder.activate(event: { _ in }, timing: { _, _, outcome in outcomes.withLock { $0.append(outcome) } })
        let closed = FakeConversationWindowSubscription(initial: nil)
        let model = ReopeningConversation([.success(closed)], recorder: recorder).model
        model.start()
        defer { model.stop() }

        await Self.waitUntil { model.snapshot != nil && outcomes.withLock { !$0.isEmpty } }

        #expect(model.snapshot != nil)
        #expect(outcomes.withLock { $0 } == [.failure])
    }

    @MainActor
    @Test func conversationViewModelStopCancelsOrphanedOpenAndDropsSupersededCommandError() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())

        let orphanOpenGate = AsyncFfiGate()
        orphanOpenGate.isEnabled = true
        let orphanSub = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(generation: "gen-orphan", sequence: 1, title: "Orphan")
        )
        let activeSub = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(generation: "gen-active", sequence: 1, title: "Active")
        )
        activeSub.jumpGate.isEnabled = true
        let reopenedSub = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(generation: "gen-reopened", sequence: 1, title: "Reopened")
        )
        defer {
            orphanOpenGate.release()
            activeSub.jumpGate.release()
        }

        runtime.openConversationWindowHandler = { callIndex, _, _, _ in
            switch callIndex {
            case 1:
                await orphanOpenGate.passIfArmed()
                return orphanSub
            case 2:
                return activeSub
            default:
                return reopenedSub
            }
        }

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        model.start()
        defer { model.stop() }
        await orphanOpenGate.waitUntilReached()

        // Stopping while `openConversationWindow` is suspended must cancel the late-returned
        // subscription handle and never install it.
        model.stop()
        orphanOpenGate.release()
        await Self.waitUntil(timeout: .seconds(2)) { orphanSub.cancelled }
        #expect(orphanSub.cancelled)
        #expect(model.snapshot == nil)
        #expect(model.error == nil)

        // Start a healthy window, pause a jump in flight, then reopen before it fails.
        model.start()
        await Self.waitUntil(timeout: .seconds(2)) { model.snapshot?.revision.generation == "gen-active" }
        #expect(model.snapshot?.revision.generation == "gen-active")

        let jumpTask = Task { await model.jump(to: "missing-message") }
        await activeSub.jumpGate.waitUntilReached()

        model.start()
        await Self.waitUntil(timeout: .seconds(2)) {
            activeSub.cancelled && model.snapshot?.revision.generation == "gen-reopened"
        }
        #expect(activeSub.cancelled)

        activeSub.jumpError = FakeMarmotRuntimeError.unused
        activeSub.jumpGate.release()
        let jumpOutcome = await jumpTask.value

        #expect(jumpOutcome == .failed)
        #expect(model.error == nil)
        #expect(model.snapshot?.revision.generation == "gen-reopened")
        #expect(model.snapshot?.header.selected.title == .literal(text: "Reopened"))
    }

    @MainActor
    @Test func conversationViewModelSuspendedOldJumpDoesNotBlockReplacementPagingOrSuppressAutoExpand()
        async throws
    {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())

        let initialAgent = AgentPreviewFixtures.words(
            id: AgentPreviewFixtures.eventId(1), text: "initial", at: 10)
        let liveAgent = AgentPreviewFixtures.words(
            id: AgentPreviewFixtures.eventId(2), text: "live", at: 20)

        var gen1Initial = Self.conversationSnapshot(generation: "gen-1", sequence: 1, title: "Old Open")
        gen1Initial.hasMoreBefore = true
        let sub1 = FakeConversationWindowSubscription(initial: gen1Initial)
        sub1.jumpGate.isEnabled = true

        var gen2Initial = Self.conversationSnapshot(generation: "gen-2", sequence: 1, title: "Reopened")
        gen2Initial.hasMoreBefore = true
        gen2Initial.messages = [Self.conversationMessage(initialAgent)]
        let sub2 = FakeConversationWindowSubscription(initial: gen2Initial)
        defer { sub1.jumpGate.release() }

        runtime.openConversationWindowHandler = { callIndex, _, _, _ in
            callIndex == 1 ? sub1 : sub2
        }

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        model.start()
        defer { model.stop() }
        await Self.waitUntil(timeout: .seconds(2)) { model.snapshot?.revision.generation == "gen-1" }
        #expect(model.snapshot?.revision.generation == "gen-1")

        let oldJumpTask = Task { await model.jump(to: "older-message") }
        await sub1.jumpGate.waitUntilReached()

        // Reopen while sub1's jump is still suspended on FFI.
        model.start()
        await Self.waitUntil(timeout: .seconds(2)) {
            sub1.cancelled && model.snapshot?.revision.generation == "gen-2"
        }
        #expect(sub1.cancelled)
        #expect(model.snapshot?.revision.generation == "gen-2")

        // The replacement opening must neither appear paging nor have paging refused because of sub1.
        #expect(!model.isPaging)
        await model.page(.older, count: 20)
        #expect(sub2.commands == ["page:older"])

        // Live arrivals on sub2 must not be treated as history navigation because of sub1.
        var gen2Live = Self.conversationSnapshot(generation: "gen-2", sequence: 2, title: "Reopened")
        gen2Live.messages = [Self.conversationMessage(initialAgent), Self.conversationMessage(liveAgent)]
        sub2.push(gen2Live)
        await Self.waitUntil(timeout: .seconds(2)) {
            model.snapshot?.revision == ConversationWindowRevisionFfi(generation: "gen-2", sequence: 2)
        }
        #expect(model.snapshot?.revision == ConversationWindowRevisionFfi(generation: "gen-2", sequence: 2))
        #expect(model.expandedBodies.contains(liveAgent.messageIdHex))

        sub1.jumpGate.release()
        let oldJumpOutcome = await oldJumpTask.value
        #expect(oldJumpOutcome == .failed)
    }

    @MainActor
    @Test func conversationViewModelCancelledJumpInstallsAcceptedMoveAndStreamEcho() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())

        let sub = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(generation: "gen-1", sequence: 1, title: "Initial")
        )
        sub.echoesCommandsOnStream = true
        sub.jumpGate.isEnabled = true
        sub.jumpSnapshot = Self.conversationSnapshot(generation: "gen-1", sequence: 2, title: "Accepted Jump")
        defer { sub.jumpGate.release() }

        runtime.openConversationWindowHandler = { _, _, _, _ in sub }

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        var presentedTitles: [String] = []
        await model.setSnapshotObserver { snapshot in
            if case .literal(let title) = snapshot.header.selected.title {
                presentedTitles.append(title)
            }
        }
        model.start()
        defer { model.stop() }
        await Self.waitUntil(timeout: .seconds(2)) { presentedTitles == ["Initial"] }
        #expect(presentedTitles == ["Initial"])

        let jumpTask = Task { await model.jump(to: "target") }
        await sub.jumpGate.waitUntilReached()

        // Cancelling the Swift caller does not reverse an accepted MDK command; both the reply
        // and stream echo represent the moved window and deduplicate to one install.
        jumpTask.cancel()
        sub.jumpGate.release()
        let outcome = await jumpTask.value

        #expect(outcome == .landed)
        await Task.yield()
        #expect(model.snapshot?.revision.sequence == 2)
        #expect(model.snapshot?.header.selected.title == .literal(text: "Accepted Jump"))
        #expect(presentedTitles == ["Initial", "Accepted Jump"])
    }

    @MainActor
    @Test func conversationViewModelStoppingDuringSnapshotObserverReplayDoesNotMarkPresented() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.conversationWindowInitialSnapshots["group"] = Self.conversationSnapshot(
            generation: "gen-1", sequence: 1, title: "Loaded"
        )

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        model.start()
        defer { model.stop() }
        await Self.waitUntil(timeout: .seconds(2)) { model.snapshot != nil }
        #expect(model.snapshot != nil)
        #expect(!model.hasPresentedWindow)

        let replayGate = AsyncFfiGate()
        replayGate.isEnabled = true
        defer { replayGate.release() }

        let replayTask = Task {
            await model.setSnapshotObserver { _ in
                await replayGate.passIfArmed()
            }
        }
        await replayGate.waitUntilReached()

        // Real teardown (`stop`) during suspended replay must prevent `hasPresentedWindow = true`.
        model.stop()
        replayGate.release()
        await replayTask.value

        #expect(!model.hasPresentedWindow)
    }

    @MainActor
    @Test func conversationViewModelStopNotifiesIsPagingObservationWhileSupersededCommandSuspends() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())

        let sub = FakeConversationWindowSubscription(
            initial: Self.conversationSnapshot(generation: "gen-1", sequence: 1, title: "Initial")
        )
        sub.jumpGate.isEnabled = true
        defer { sub.jumpGate.release() }
        runtime.openConversationWindowHandler = { _, _, _, _ in sub }

        let model = ConversationViewModel(
            account: AccountItem(summary: account),
            groupIdHex: "group",
            runtime: runtime
        )
        model.start()
        defer { model.stop() }
        await Self.waitUntil(timeout: .seconds(2)) { model.snapshot?.revision.sequence == 1 }
        #expect(model.snapshot?.revision.sequence == 1)

        let jumpTask = Task { await model.jump(to: "target") }
        await sub.jumpGate.waitUntilReached()
        #expect(model.isPaging)

        let invalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = model.isPaging
        } onChange: {
            invalidated.withLock { $0 = true }
        }

        // Stopping while the command is suspended clears `windowCommandsInFlightBySubscription`
        // and must immediately invalidate SwiftUI/Observation trackers watching `isPaging`.
        model.stop()
        #expect(!model.isPaging)
        #expect(invalidated.withLock { $0 })

        sub.jumpGate.release()
        _ = await jumpTask.value
    }

    @MainActor
    @Test func conversationSnapshotPresenterDropsOlderOverlappingInstallWhenNewerCommitsFirst() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        var releaseFirstLoad: CheckedContinuation<Void, Never>?
        var loadCallCount = 0
        let presenter = ConversationSnapshotPresenter(
            account: activeAccount,
            groupIdHex: "group",
            runtime: runtime,
            workspace: state,
            loadAvatarAssets: { _ in
                loadCallCount += 1
                if loadCallCount == 1 {
                    await withCheckedContinuation { continuation in
                        releaseFirstLoad = continuation
                    }
                }
            },
            avatarBytesByReference: { [:] },
            blockedAccountIDs: { [] }
        )

        var olderSnapshot = Self.conversationSnapshot(sequence: 1, title: "Group", hasMoreAfter: true)
        olderSnapshot.hasMoreBefore = false
        olderSnapshot.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "stale-msg",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "Stale window",
                    recordedAt: 100
                )
            )
        ]

        var newerSnapshot = Self.conversationSnapshot(sequence: 2, title: "Group", hasMoreAfter: false)
        newerSnapshot.hasMoreBefore = true
        newerSnapshot.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "newer-msg",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "Newer window",
                    recordedAt: 200
                )
            )
        ]

        let olderTask = Task { await presenter.install(olderSnapshot) }
        let olderSuspended = await waitFor(attempts: 200) { releaseFirstLoad != nil }
        #expect(olderSuspended)

        // Newer snapshot starts and commits while the older install is still suspended.
        await presenter.install(newerSnapshot)
        #expect(state.transcript.messages.map(\.id) == ["newer-msg"])
        #expect(state.transcript.paging.hasMoreBefore == true)
        #expect(state.transcript.paging.hasMoreAfter == false)

        // Resuming the older install must not regress messages or paging state.
        releaseFirstLoad?.resume()
        await olderTask.value
        #expect(state.transcript.messages.map(\.id) == ["newer-msg"])
        #expect(state.transcript.paging.hasMoreBefore == true)
        #expect(state.transcript.paging.hasMoreAfter == false)
    }

    /// Automatic translation works from what the transcript shows, so a window that was superseded or
    /// belongs to a chat no longer open is not handed over.
    @MainActor
    @Test func conversationSnapshotPresenterHandsOverOnlyTheMessagesItShowed() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        var presented: [[String]] = []
        let presenter = ConversationSnapshotPresenter(
            account: try #require(state.activeAccount),
            groupIdHex: "group",
            runtime: runtime,
            workspace: state,
            loadAvatarAssets: { _ in },
            avatarBytesByReference: { [:] },
            blockedAccountIDs: { [] },
            didPresent: { presented.append($0.map(\.id)) }
        )
        var snapshot = Self.conversationSnapshot(sequence: 1, title: "Group", hasMoreAfter: false)
        snapshot.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "shown", groupIdHex: "group", sender: account.accountIdHex, plaintext: "Shown",
                    recordedAt: 100))
        ]

        await presenter.install(snapshot)
        #expect(presented == [["shown"]])
        presenter.invalidate()
        await presenter.install(snapshot)

        #expect(presented == [["shown"]])
    }

    @MainActor
    @Test func conversationProjectionCoordinatorInvalidatesPreviousPresenterAcrossXYXSwitch() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var chatX = messageGroup()
        chatX.groupIdHex = "group-x"
        chatX.name = "Chat X"
        var chatY = messageGroup()
        chatY.groupIdHex = "group-y"
        chatY.name = "Chat Y"
        runtime.installGroups([chatX, chatY])

        let avatarBytes = Data([0x89, 0x50, 0x4e, 0x47])
        let avatarAsset = AvatarAssetFfi(
            target: "group-x",
            reference: "avatar-x-ref",
            availability: .ready,
            acquisition: nil,
            contentRevision: 1,
            byteCount: UInt64(avatarBytes.count)
        )
        runtime.avatarBytes = [
            AvatarBytesFfi(
                reference: "avatar-x-ref",
                availability: .ready,
                contentRevision: 1,
                byteCount: UInt64(avatarBytes.count),
                deferred: false,
                bytes: avatarBytes,
                mediaType: "image/png",
                width: 1,
                height: 1
            )
        ]

        var olderX = Self.conversationSnapshot(sequence: 1, title: "Chat X", hasMoreAfter: true)
        olderX.hasMoreBefore = false
        olderX.header.avatarAsset = avatarAsset
        olderX.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "stale-coord-x",
                    groupIdHex: "group-x",
                    sender: account.accountIdHex,
                    plaintext: "Older X",
                    recordedAt: 100
                )
            )
        ]
        var snapshotY = Self.conversationSnapshot(sequence: 1, title: "Chat Y", hasMoreAfter: false)
        snapshotY.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "msg-y",
                    groupIdHex: "group-y",
                    sender: account.accountIdHex,
                    plaintext: "Chat Y",
                    recordedAt: 150
                )
            )
        ]
        var newerX = Self.conversationSnapshot(sequence: 2, title: "Chat X", hasMoreAfter: false)
        newerX.hasMoreBefore = true
        newerX.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "fresh-coord-x",
                    groupIdHex: "group-x",
                    sender: account.accountIdHex,
                    plaintext: "Newer X",
                    recordedAt: 200
                )
            )
        ]

        runtime.conversationWindowInitialSnapshots["group-x"] = olderX
        runtime.conversationWindowInitialSnapshots["group-y"] = snapshotY
        runtime.readAvatarAssetsGate.isEnabled = true
        defer { runtime.readAvatarAssetsGate.release() }

        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let activeAccount = try #require(workspace.activeAccount)
        let scope = AccountScope(account: activeAccount, runtime: runtime)
        scope.start(connectivityAvailable: true)

        let coordinator = ConversationProjectionCoordinator()
        // Pre-warm X's window snapshot so `firstSync` synchronously enters P1's `install(olderX)`
        // via `setSnapshotObserver` replay on an uncancelled task, parking P1 in `avatarAssets.load`.
        let initialModelX = scope.selectConversation(groupIdHex: "group-x")
        let initialSnapshotReady = await waitFor(attempts: 200) { initialModelX.snapshot != nil }
        #expect(initialSnapshotReady)

        workspace.selection = .chat("group-x")
        let firstSync = Task { await coordinator.synchronize(scope: scope, workspace: workspace) }

        let avatarReadSuspended = await waitFor(attempts: 200) {
            runtime.readAvatarReferenceBatches.contains(["avatar-x-ref"])
        }
        #expect(avatarReadSuspended)

        // Switch X -> Y -> X while P1 is still parked in `avatarAssets.load` for X.
        workspace.selection = .chat("group-y")
        await coordinator.synchronize(scope: scope, workspace: workspace)
        let yLoaded = await waitFor(attempts: 200) {
            workspace.transcript.messages.map(\.id) == ["msg-y"]
        }
        #expect(yLoaded)

        runtime.conversationWindowInitialSnapshots["group-x"] = newerX
        workspace.selection = .chat("group-x")
        await coordinator.synchronize(scope: scope, workspace: workspace)
        let freshXLoaded = await waitFor(attempts: 200) {
            workspace.transcript.messages.map(\.id) == ["fresh-coord-x"]
        }
        #expect(freshXLoaded)

        // Release P1's parked avatar read; the invalidated P1 must not overwrite P2's newer X window.
        runtime.readAvatarAssetsGate.release()
        await firstSync.value
        let avatarLoadCompleted = await waitFor(attempts: 200) {
            scope.avatarAssets.bytesByReference["avatar-x-ref"] != nil
        }
        #expect(avatarLoadCompleted)
        #expect(workspace.transcript.messages.map(\.id) == ["fresh-coord-x"])
        #expect(workspace.transcript.paging.hasMoreBefore == true)
        #expect(workspace.transcript.paging.hasMoreAfter == false)

        // Clearing selection releases the selected conversation and invalidates the active presenter.
        workspace.selection = nil
        await coordinator.synchronize(scope: scope, workspace: workspace)
        #expect(scope.selectedConversationModel == nil)
        await scope.cancelAll()
    }

    /// Blocking someone takes their messages out of the open chat, and unblocking brings them back,
    /// although MarmotKit sends no new window for either.
    @MainActor
    @Test func theOpenChatFollowsTheBlockList() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroup(messageGroup())
        var snapshot = Self.conversationSnapshot(sequence: 1, title: "Group")
        snapshot.messages = [
            Self.conversationMessage(
                timelineMessage(id: "alice's", groupIdHex: "group", sender: "alice", plaintext: "Hi", recordedAt: 1)),
            Self.conversationMessage(
                timelineMessage(id: "bob's", groupIdHex: "group", sender: "bob", plaintext: "Hello", recordedAt: 2)),
        ]
        runtime.conversationWindowInitialSnapshots["group"] = snapshot
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let scope = AccountScope(account: try #require(workspace.activeAccount), runtime: runtime)
        scope.start(connectivityAvailable: true)
        workspace.selection = .chat("group")
        await ConversationProjectionCoordinator().synchronize(scope: scope, workspace: workspace)
        let opened = await waitFor {
            workspace.transcript.messages.map(\.id) == ["alice's", "bob's"] && scope.blockedUsers.isLoaded
        }
        #expect(opened)

        await scope.blockedUsers.setBlocked(true, accountID: "alice")
        #expect(workspace.transcript.messages.map(\.id) == ["bob's"])

        await scope.blockedUsers.setBlocked(false, accountID: "alice")
        #expect(workspace.transcript.messages.map(\.id) == ["alice's", "bob's"])
        await scope.cancelAll()
    }

    @MainActor
    @Test func conversationSnapshotPresenterStillCommitsAfterNonPresentingAnchorRevisionBump() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        var initial = Self.conversationSnapshot(sequence: 1, title: "Group", hasMoreAfter: false)
        initial.hasMoreBefore = true
        initial.messages = [
            Self.conversationMessage(
                timelineMessage(
                    id: "incoming-msg",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "New arrival",
                    recordedAt: 200
                )
            )
        ]
        runtime.conversationWindowInitialSnapshots["group"] = initial
        let model = ConversationViewModel(account: activeAccount, groupIdHex: "group", runtime: runtime)
        model.start()
        defer { model.stop() }
        let loaded = await waitFor(attempts: 200) { model.snapshot != nil }
        #expect(loaded)

        var releaseLoad: CheckedContinuation<Void, Never>?
        let presenter = ConversationSnapshotPresenter(
            account: activeAccount,
            groupIdHex: "group",
            runtime: runtime,
            workspace: state,
            loadAvatarAssets: { _ in
                await withCheckedContinuation { continuation in
                    releaseLoad = continuation
                }
            },
            avatarBytesByReference: { [:] },
            blockedAccountIDs: { [] }
        )

        let installTask = Task { await presenter.install(initial) }
        let suspended = await waitFor(attempts: 200) { releaseLoad != nil }
        #expect(suspended)

        // Simulate `setVisibleAnchor` bumping `model.snapshot.revision` with `presents: false`
        // followed by a failing `page` (no new presenting snapshot ever arrives).
        let window = try #require(runtime.openedConversationWindows["group"])
        window.stalePagesRemaining = 2
        await model.page(.older, count: 20, visibleAnchorMessageIdHex: "incoming-msg")

        releaseLoad?.resume()
        await installTask.value
        #expect(state.transcript.messages.map(\.id) == ["incoming-msg"])
    }

    @MainActor
    @Test func aChatListThatCannotReopenStaysOnScreen() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup()])
        runtime.chatListStreamEndsAfterUpdates = true
        let model = ChatListViewModel(account: AccountItem(summary: account), runtime: runtime)
        await model.setSnapshotObserver { _ in
            // The stream ends after this list, and opening another fails from now on.
            runtime.openPresentedChatListErrors = Array(repeating: FakeMarmotRuntimeError.unused, count: 50)
        }
        model.start()
        defer { model.stop() }

        // The third try means that the second one's failure has been dealt with.
        #expect(await waitFor(attempts: 400) { runtime.chatListSubscriptionCount >= 3 })

        #expect(model.loadFailure == nil)
        #expect(!model.presentedRows.isEmpty)
    }

    @MainActor
    @Test func chatListViewModelObserverReplayAndSubscriptionRecovery() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup()])
        runtime.openPresentedChatListErrors = [FakeMarmotRuntimeError.unused]
        runtime.openPresentedChatListGate.isEnabled = true
        runtime.openChatListWindowErrors = [FakeMarmotRuntimeError.unused]
        defer { runtime.openPresentedChatListGate.release() }

        let model = ChatListViewModel(account: AccountItem(summary: account), runtime: runtime)
        model.start()
        defer { model.stop() }

        // The second open is held behind the gate, so the initial failure state cannot race away.
        let sawError = await waitFor(attempts: 200) { model.loadFailure != nil }
        #expect(sawError)
        #expect(model.loadFailure == UserFacingError.message(for: FakeMarmotRuntimeError.unused))

        runtime.openPresentedChatListGate.release()
        let recovered = await waitFor(attempts: 400) {
            model.loadFailure == nil && !model.presentedRows.isEmpty && model.windowSnapshot != nil
        }
        #expect(recovered)

        // Setting a snapshot observer after a snapshot is installed replays it immediately.
        var replayedCount: Int?
        await model.setSnapshotObserver { reading in
            replayedCount = reading.snapshot.rows.count
        }
        #expect(replayedCount == model.presentedRows.count)
    }

    static func conversationSnapshot(
        generation: String = "generation",
        sequence: UInt64,
        title: String,
        unreadCount: UInt64 = 0,
        firstUnreadMessageIdHex: String? = nil,
        anchorKind: ConversationAnchorKindFfi? = nil,
        hasMoreAfter: Bool = false
    ) -> ConversationWindowSnapshotFfi {
        let presentation = ConversationPresentationFfi(
            title: .literal(text: title),
            avatar: .placeholder(stableSeed: "group", source: .groupFallback),
            titleSource: .group,
            avatarSource: .groupFallback,
            peerId: nil,
            resolution: .cached
        )
        return ConversationWindowSnapshotFfi(
            revision: ConversationWindowRevisionFfi(generation: generation, sequence: sequence),
            header: ConversationHeaderFfi(
                selected: presentation,
                memberCount: 2,
                archived: false,
                epoch: 3,
                lifecycle: .stable,
                disbanding: false,
                unrecoverable: false,
                capabilities: ConversationCapabilitiesFfi(
                    participation: .active,
                    isSelfAdmin: false,
                    isLastAdmin: false,
                    canSend: true,
                    canInvite: false,
                    canEditGroup: false,
                    canLeave: true,
                    requiresSelfDemoteBeforeLeave: false,
                    canCancelLeave: false,
                    canEnableDisbanding: false,
                    canDisband: false
                ),
                avatarAsset: nil
            ),
            messages: [],
            identities: [],
            readState: ConversationOpenReadStateFfi(
                initialized: true,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                manuallyMarkedUnread: false,
                unreadCount: unreadCount,
                unreadMentionCount: 0,
                firstUnreadMessageIdHex: firstUnreadMessageIdHex
            ),
            draft: SelectedMessageDraftFfi(
                revision: MessageDraftRevisionFfi(noPointer: .init()),
                draft: nil
            ),
            pendingConfirmation: false,
            anchor: ConversationAnchorOutcomeFfi(
                kind: anchorKind ?? (firstUnreadMessageIdHex == nil ? .latest : .firstUnread),
                index: nil
            ),
            hasMoreBefore: false,
            hasMoreAfter: hasMoreAfter
        )
    }

    static func conversationMessage(
        _ record: TimelineMessageRecordFfi,
        replyAuthor: String? = nil,
        mentions: [String] = [],
        replyMentions: [String] = [],
        reactions: ConversationReactionsFfi = ConversationReactionsFfi(
            totalCount: 0,
            totalKinds: 0,
            items: [],
            omittedKinds: 0
        )
    ) -> ConversationMessageFfi {
        ConversationMessageFfi(
            timeline: record,
            references: ConversationMessageReferencesFfi(
                messageIdHex: record.messageIdHex,
                sender: record.sender,
                replyAuthor: replyAuthor,
                mentions: mentions,
                mentionsTruncated: false,
                mentionsViewer: false,
                replyMentions: replyMentions,
                replyMentionsTruncated: false,
                system: nil,
                reactions: reactions
            )
        )
    }

    private static func presentedChatRow(
        _ row: ChatListRowFfi,
        peerID: String? = nil
    ) -> PresentedChatRowFfi {
        PresentedChatRowFfi(
            draftVersion: nil,
            preview: .message,
            actions: ChatListRowActionsFfi(
                canMarkRead: row.hasUnread,
                canMarkUnread: !row.hasUnread,
                canPin: true,
                canUnpin: false,
                canMute: true,
                canUnmute: false,
                canArchive: !row.archived,
                canRestore: row.archived,
                canStartLeave: row.selfMembership == .member,
                canDeleteLocal: row.selfMembership != .member
            ),
            row: row,
            presentation: ConversationPresentationFfi(
                title: .literal(text: row.title),
                avatar: .placeholder(
                    stableSeed: peerID ?? row.groupIdHex,
                    source: peerID == nil ? .group : .peerProfile
                ),
                titleSource: peerID == nil ? .group : .peerProfile,
                avatarSource: peerID == nil ? .group : .peerProfile,
                peerId: peerID,
                resolution: .cached
            ),
            avatarAsset: nil
        )
    }
}

struct MarmotKitReleaseProvenanceTests {
    /// The module the app links is the release `MARMOT_VERSION` stamps. The pin moves every day on
    /// develop (`just sync-rc`), so the stamp, not a literal here, names the audited build;
    /// `just sanity` ties the stamp to `Package.swift` and the vendored sources.
    @Test func generatedReleaseProvenancePinsTheAuditedBuild() throws {
        let stampURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Vendored/MarmotKit/MARMOT_VERSION")
        var stamp: [String: String] = [:]
        for line in try String(contentsOf: stampURL, encoding: .utf8).split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix("-") else { continue }
            stamp[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        #expect(MarmotKitVersion.mdkTag == stamp["mdk-tag"])
        #expect(MarmotKitVersion.mdkSHA == stamp["mdk-sha"])
        #expect(MarmotKitVersion.channel == stamp["channel"])
        #expect(MarmotKitVersion.uniffiVersion == stamp["uniffi-version"])
        #expect(MarmotKitVersion.features == stamp["features"])
        #expect(
            MarmotKitVersion.features
                == "otlp-export,product-analytics-export,app-performance-telemetry"
        )
        #expect(MarmotKitVersion.swiftPMChecksum == stamp["swiftpm-checksum"])
        #expect(MarmotKitVersion.vendoredSwiftSHA256 == stamp["swift-vendored-sha256"])
        #expect(MarmotKitVersion.distribution == "static-library-and-privacy-v1")
        #expect(MarmotKitVersion.privacySHA256 == stamp["privacy-sha256"])
        let privacyData = try #require(MarmotKitVersion.privacyManifestData())
        #expect(
            SHA256.hash(data: privacyData).map { String(format: "%02x", $0) }.joined()
                == MarmotKitVersion.privacySHA256)
    }
}
