// coverage:ignore-file
//
//  FakeMarmotRuntime.swift
//
//  The in-memory `MarmotRuntime` the unit tests drive, plus its core state, locks and lifecycle.
//  Domain conformances and helpers live in sibling `FakeMarmotRuntime+*.swift` extensions under
//  `DebugSupport/`. It lives in the app target, compiled into DEBUG builds only, so the UI fixture
//  (`UIFixtureWorkspace`) can run the app's real session and conversation code on top of it:
//  UI tests drive the app from another process, so the fake has to be inside this one. Release
//  builds contain none of it.
//
//  Ignored by coverage: it is a test double, not app behaviour.
//

#if DEBUG
    import Foundation
    import MarmotKit

    /// A setup command `FakeMarmotRuntime.onboardingScript` can answer.
    nonisolated enum FakeOnboardingCommand: Sendable {
        case run
        case retry(OnboardingStepFfi)
        case skip(OnboardingStepFfi)
        case approve
        case cancelRepair
        case recover
        case acknowledgeSingleDevice
        case proposeProfile(UserProfileMetadataFfi)
        case proposeFollows
        case proposeRelays(OnboardingStepFfi, reads: [String], writes: [String])
        case proposeRecommendedRelays(OnboardingStepFfi)
        case search
    }

    nonisolated final class FakeMarmotRuntime: MarmotRuntime, @unchecked Sendable {
        // `_`-prefixed storage below is module-internal only so sibling `FakeMarmotRuntime+*.swift`
        // extensions can access it; it is guarded by `recordedStateLock`, and tests should use the
        // unprefixed accessors.
        var storedAccounts: [AccountSummaryFfi]
        /// The account that `login` / `createIdentityWithInitialProfile` will materialise. `var` so a
        /// test can point the next add at a different account (multi-account flows).
        var createdAccount: AccountSummaryFfi?
        var startCallCount = 0
        var didStart: Bool { startCallCount > 0 }
        /// When set, `start()` throws it instead of bringing accounts online, modelling
        /// the runtime failing to come online (e.g. shutting down). Used to exercise the
        /// add-account failure path that must not commit the active-account switch (#333).
        var startError: Error?
        /// Where the app writes the files it keeps beside the core — the hidden-message,
        /// pinned-chat, contact-nickname and direct-peer stores `WorkspaceState` builds for
        /// itself whenever a test does not inject one. Defaulted per test by
        /// `TestStorageRoot.isolated` in the tests; see that type for why it is not one shared constant.
        let storageRootPath: String
        var profile = UserProfileMetadataFfi(
            name: "desktop",
            displayName: "Desktop Account",
            about: nil,
            picture: "https://example.com/avatar.png",
            nip05: nil,
            lud16: nil
        )
        var relayLists = AccountRelayListsFfi(
            complete: true,
            missing: [],
            defaultRelays: MarmotClient.seedRelays,
            bootstrapRelays: MarmotClient.seedRelays,
            nip65: RelayListFfi(kind: 10002, relays: MarmotClient.seedRelays),
            inbox: RelayListFfi(kind: 10050, relays: MarmotClient.seedRelays)
        )
        var keyPackages = [
            AccountKeyPackageFfi(
                accountRef: "Desktop Account",
                accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
                keyPackageId: "slot-local",
                keyPackageRefHex: "ref-local",
                eventIdHex: "event-local",
                publishedAt: 1_700_000_000,
                keyPackageBytes: 512,
                sourceRelays: MarmotClient.seedRelays,
                local: true,
                relay: false
            ),
            AccountKeyPackageFfi(
                accountRef: nil,
                accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
                keyPackageId: "slot-fetched",
                keyPackageRefHex: "ref-fetched",
                eventIdHex: "event-fetched",
                publishedAt: 1_700_000_100,
                keyPackageBytes: 520,
                sourceRelays: [],
                local: false,
                relay: true
            ),
        ]
        var attachmentDownloadPolicyError: Error?
        var attachmentPolicy = AttachmentDownloadPolicyFfi(
            automatic: false,
            retainedBytes: 2 * 1_024 * 1_024 * 1_024,
            diskReserve: 256 * 1_024 * 1_024,
            transferLimit: 64 * 1_024 * 1_024
        )
        var setupReadiness: AccountSetupReadinessFfi = .networkReady
        var attachmentPermissionGeneration = "test-attachment-permission"
        var attachmentPermissionUpdates: [AttachmentAutomaticPermissionFfi] = []
        var attachmentHistoryPageError: MarmotKitError?
        var attachmentHistoryPageResult: AttachmentPageReadFfi = .restartRequired
        /// Served in order before falling back to `attachmentHistoryPageResult`, for multi-page reads.
        var attachmentHistoryPageQueue: [AttachmentPageReadFfi] = []
        var attachmentHistoryPageReadCount = 0
        var attachmentHistoryPageHook: (@Sendable () async -> Void)?
        var accountAttachmentHistoryPageResult: AccountAttachmentPageReadFfi = .restartRequired
        var accountAttachmentHistoryPageQueue: [AccountAttachmentPageReadFfi] = []
        var accountAttachmentHistoryPageError: Error?
        var accountAttachmentHistoryPageCalls:
            [(accountRef: String, query: AccountAttachmentQueryFfi, limit: UInt32, cursor: AccountAttachmentCursor?)] =
                []
        var accountAttachmentHistoryPageHook: (@Sendable () async -> Void)?
        var accountAttachmentHistoryVersionResult: AccountAttachmentVersion = UnchangedAccountAttachmentVersion()
        var accountAttachmentHistoryVersionQueue: [AccountAttachmentVersion] = []
        var accountAttachmentHistoryVersionError: Error?
        var accountAttachmentHistoryVersionCallCount = 0
        var attachmentLocalAssetResults: [AttachmentLocalAssetFfi] = []
        var attachmentLocalAssetsByGroupIdHex: [String: [AttachmentLocalAssetFfi]] = [:]
        var attachmentLocalAssetGroupCalls: [String] = []
        var attachmentLocalAssetsHook: (@Sendable () async -> Void)?
        var attachmentTransferSnapshots: [AttachmentTransferSnapshotFfi] = []
        var attachmentTransferSnapshotsByGroupIdHex: [String: [AttachmentTransferSnapshotFfi]] = [:]
        var attachmentTransferSubscriptionCalls:
            [(accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi])] = []
        let attachmentReadyGate = AsyncFfiGate()
        var attachmentTransferDelayNanoseconds: UInt64 = 0
        var attachmentTransferSubscriptionCount = 0
        var attachmentTransferCancellationCount = 0
        var automaticAttachmentResult = AutomaticAttachmentRequestFfi(
            status: AttachmentTransferStatusFfi(
                reference: nil, state: .notRequested, policyBlockReason: nil, attempt: 0, received: 0, total: nil,
                retryAt: nil
            ),
            newlyQueued: false
        )
        var downloadAttachmentAgainResult: String?
        var explicitAttachmentDownloadTargets: [AttachmentLocalTargetFfi] = []
        var explicitAttachmentRequestResult: String?
        var explicitAttachmentRequestTargets: [AttachmentLocalTargetFfi] = []
        var attachmentControlResult = true
        var attachmentBytesByReference: [String: Data] = [:]
        var attachmentAssetReadHook: (@Sendable (String) async -> Void)?
        /// Changes a chat's row before it is handed over, by group: unread, muted, left and so on.
        var chatListRowChanges: [String: (inout ChatListRowFfi) -> Void] = [:]
        /// The same for how the row is presented, such as a draft in place of the last message.
        var presentedChatRowChanges: [String: (inout PresentedChatRowFfi) -> Void] = [:]
        var avatarAssets: [AvatarAssetFfi] = []
        var avatarBytes: [AvatarBytesFfi] = []
        var requestedAvatarTargetBatches: [[String]] {
            recordedStateLock.withLock { recordedAvatarTargetBatches }
        }
        var recordedAvatarTargetBatches: [[String]] = []
        var explicitAvatarRequests: [(accountRef: String, targets: [String])] {
            recordedStateLock.withLock { recordedExplicitAvatarRequests }
        }
        var recordedExplicitAvatarRequests: [(accountRef: String, targets: [String])] = []
        var requestExplicitAvatarAssetsHandler: (@Sendable (String, [String]) async throws -> [AvatarAssetFfi])? {
            get { recordedStateLock.withLock { _requestExplicitAvatarAssetsHandler } }
            set { recordedStateLock.withLock { _requestExplicitAvatarAssetsHandler = newValue } }
        }
        private var _requestExplicitAvatarAssetsHandler:
            (@Sendable (String, [String]) async throws -> [AvatarAssetFfi])?
        var readAvatarReferenceBatches: [[String]] {
            recordedStateLock.withLock { recordedAvatarReferenceBatches }
        }
        var recordedAvatarReferenceBatches: [[String]] = []
        var readAvatarAssetsGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _readAvatarAssetsGate } }
            set { recordedStateLock.withLock { _readAvatarAssetsGate = newValue } }
        }
        private var _readAvatarAssetsGate = AsyncFfiGate()
        var readAvatarAssetsHandler: (@Sendable ([String]) async throws -> [AvatarBytesFfi])? {
            get { recordedStateLock.withLock { _readAvatarAssetsHandler } }
            set { recordedStateLock.withLock { _readAvatarAssetsHandler = newValue } }
        }
        private var _readAvatarAssetsHandler: (@Sendable ([String]) async throws -> [AvatarBytesFfi])?
        var presentedChatListSubscriptionDeinitCount: Int {
            recordedStateLock.withLock { _presentedChatListSubscriptionDeinitCount }
        }
        var _presentedChatListSubscriptionDeinitCount = 0
        var chatListWindowNextCallCount: Int {
            recordedStateLock.withLock { _chatListWindowNextCallCount }
        }
        var _chatListWindowNextCallCount = 0
        var chatListWindowSubscriptions: [FakeChatListWindowSubscription] = []
        var openChatListWindowGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _openChatListWindowGate } }
            set { recordedStateLock.withLock { _openChatListWindowGate = newValue } }
        }
        private var _openChatListWindowGate = AsyncFfiGate()
        var requestAvatarAssetsHandler: (@Sendable ([String]) async throws -> [AvatarAssetFfi])? {
            get { recordedStateLock.withLock { _requestAvatarAssetsHandler } }
            set { recordedStateLock.withLock { _requestAvatarAssetsHandler = newValue } }
        }
        private var _requestAvatarAssetsHandler: (@Sendable ([String]) async throws -> [AvatarAssetFfi])?
        var clearAvatarCacheGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _clearAvatarCacheGate } }
            set { recordedStateLock.withLock { _clearAvatarCacheGate = newValue } }
        }
        private var _clearAvatarCacheGate = AsyncFfiGate()
        var clearAvatarCacheError: Error? {
            get { recordedStateLock.withLock { _clearAvatarCacheError } }
            set { recordedStateLock.withLock { _clearAvatarCacheError = newValue } }
        }
        private var _clearAvatarCacheError: Error?
        var didClearAvatarCache: Bool {
            get { recordedStateLock.withLock { _didClearAvatarCache } }
            set { recordedStateLock.withLock { _didClearAvatarCache = newValue } }
        }
        private var _didClearAvatarCache = false
        /// Bytes `downloadProfileImage` serves, by URL. Any other URL fails like an unreachable host.
        var profileImageBytesByURL: [String: Data] = [:]
        /// Lowercased profile account ids for which `downloadProfileImage` throws `HeldForBlockedAccount`.
        var blockedProfileImageAccountIds: Set<String> = []
        var downloadedProfileImageRequests: [String] = []
        var downloadedProfileImageCalls:
            [(accountRef: String, profileAccountIdHex: String, url: String, maxBytes: UInt64)] = []
        // Manage Storage. Pages are served once each, in order; cursors are opaque handles the fake
        // cannot mint, so every served page ends its listing.
        var attachmentStorageUsageResult = AttachmentStorageUsageFfi(
            mediaBytes: 0, legacyBytes: 0, attachmentCount: 0, databaseBytes: 0, databaseFreeBytes: 0,
            migration: .notNeeded, migrationBytes: 0, cacheBytes: 0
        )
        var attachmentStorageUsageError: Error?
        var attachmentStorageUsageReadCount = 0
        var chatStorageUsage: [ChatAttachmentUsageFfi] = []
        var chatStoragePageReadCount = 0
        var retainedAttachmentSummaries: [RetainedAttachmentSummaryFfi] = []
        var largestRetainedAttachmentReads: [String?] = []
        var bulkAttachmentRemovalError: Error?
        var removedChatAttachmentGroups: [String] = []
        var removedAttachmentsOlderThan: [(receivedBefore: UInt64, groupIdHex: String?)] = []
        var controlledAttachments: [(reference: String, control: AttachmentControlFfi)] = []
        var attachmentHandoffResults: [Result<AttachmentHandoffFfi?, Error>] = []
        var openedAttachmentHandoffTargets: [AttachmentLocalTargetFfi] = []
        var releasedAttachmentHandoffLeases: [String] {
            recordedStateLock.withLock { _releasedAttachmentHandoffLeases }
        }
        var _releasedAttachmentHandoffLeases: [String] = []
        var blockedUsers: [BlockedUserFfi] = []
        var blockedUsersByAccountRef: [String: [BlockedUserFfi]] = [:]
        var getBlockedUsersError: Error?
        var blockedUserSnapshots: [BlockListSnapshotFfi] = []
        /// Answers each `subscribeBlockedUsers` call, given its number from 1, in place of the snapshots above.
        var subscribeBlockedUsersHandler: (@Sendable (Int) throws -> BlockListSubscription)?
        var subscribeBlockedUsersCallCount: Int { recordedStateLock.withLock { _subscribeBlockedUsersCallCount } }
        var _subscribeBlockedUsersCallCount = 0
        /// The group whose roster read waits on `chatInfoActionGate`.
        var heldRosterGroupId: String?
        /// Parks what Chat Info does to a group or a person.
        let chatInfoActionGate = AsyncFfiGate()
        var forgetLocalError: Error?
        var enableDevicesError: Error?
        var blockUserError: Error?
        var unblockUserError: Error?
        var quarantinedGroupRecords: [AppQuarantinedGroupFfi] = []
        /// Whether the fake reports device linking as available (`deviceGroupsEnabled`).
        var deviceGroupsEnabled = false
        /// Device linking's state and calls; see `FakeMarmotRuntime+DeviceLinking.swift`.
        let deviceLinking = FakeDeviceLinkingState()
        /// `accountDevicesActivation` per group; unlisted groups answer `notAdmin` with no blockers.
        var accountDevicesReadiness: [String: AccountDevicesReadinessFfi] = [:]
        var enabledAccountDevicesGroupIds: [String] = []
        var groupRecoveryStatuses: [String: GroupRecoveryStatusFfi] = [:]
        /// Parks `dismissHistoryNotice`.
        let dismissHistoryGate = AsyncFfiGate()
        var groupRecoveryStatusHandler: (@Sendable (String, String) async throws -> GroupRecoveryStatusFfi)?
        var groupRecoveryStatusError: Error?
        var requestSiblingChatResyncHandler: (@Sendable (String, String) async throws -> GroupRecoveryStatusFfi)?
        var requestSiblingChatResyncError: Error?
        var requestSiblingChatResyncCalls: [String] = []
        var confirmSiblingChatResyncHandler: (@Sendable (String, String) async throws -> GroupRecoveryStatusFfi)?
        var confirmSiblingChatResyncError: Error?
        var confirmSiblingChatResyncCalls: [String] = []
        var cancelSiblingChatResyncError: Error?
        var cancelSiblingChatResyncCalls: [String] = []
        var contentReportsError: Error?
        var contentReportsHandler: (@Sendable () throws -> ContentReportPageFfi)?
        /// The account's "history may be incomplete" notices. `dismissHistoryNotice` removes by id and
        /// answers `false` for an id it no longer holds, as the core does for a re-armed occurrence.
        var historyNoticeRecords: [HistoryNoticeFfi] = []
        /// Thrown by reading what recovery left behind: a chat's status or the quarantined groups.
        var recoveryReadError: MarmotKitError?
        /// Thrown by acting on it: Dismiss, Retry Recovery, and answering an invitation to rejoin.
        var recoveryActionError: MarmotKitError?
        var historyNoticesError: Error?
        var historyNoticesCallCount = 0
        var dismissedHistoryNoticeIds: [String] = []
        /// `accountRecoveryStatus`: catching-up groups and inbox. Notices come from `historyNoticeRecords`.
        var catchingUpGroupIds: [String] = []
        var inboxCatchingUp = false
        var accountRecoveryStatusError: Error?
        var accountRecoveryStatusCallCount: Int {
            get { recordedStateLock.withLock { _accountRecoveryStatusCallCount } }
            set { recordedStateLock.withLock { _accountRecoveryStatusCallCount = newValue } }
        }
        var _accountRecoveryStatusCallCount = 0
        var accountRecoveryStatusHandler: (@Sendable (Int) async throws -> AccountRecoveryStatusFfi)? {
            get { recordedStateLock.withLock { _accountRecoveryStatusHandler } }
            set { recordedStateLock.withLock { _accountRecoveryStatusHandler = newValue } }
        }
        var _accountRecoveryStatusHandler: (@Sendable (Int) async throws -> AccountRecoveryStatusFfi)?
        /// `cancelLeave`: the groups it was called for, and an optional refusal.
        var cancelLeaveGroupIds: [String] = []
        var cancelLeaveError: Error?
        /// Parks reading the sticker packs on this account's devices.
        let stickerSyncGate = AsyncFfiGate()
        /// Parks sending a sticker, finding or removing an emoji set, and leaving a chat.
        let composerActionGate = AsyncFfiGate()
        /// `reactionAttachment`, keyed by reaction message id.
        var reactionAttachments: [String: AttachmentEntryFfi] = [:]
        var reactionAttachmentRequests: [String] = []
        var reactionAttachmentGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _reactionAttachmentGate } }
            set { recordedStateLock.withLock { _reactionAttachmentGate = newValue } }
        }
        var _reactionAttachmentGate = AsyncFfiGate()
        /// `cachedPublicEventPreviews`: what MDK already holds, keyed by reference. Under the
        /// recorder lock, like the other event-preview state: the FFI queue reads it while a test
        /// may be changing it.
        var cachedPublicEvents: [String: PublicEventPreviewFfi] {
            get { recordedStateLock.withLock { _cachedPublicEvents } }
            set { recordedStateLock.withLock { _cachedPublicEvents = newValue } }
        }
        var _cachedPublicEvents: [String: PublicEventPreviewFfi] = [:]
        /// Parks the next `resolvePublicEventPreview` while armed. One-shot, like every `AsyncFfiGate`:
        /// assign a fresh one to hold a later call.
        var resolvePublicEventGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _resolvePublicEventGate } }
            set { recordedStateLock.withLock { _resolvePublicEventGate = newValue } }
        }
        var _resolvePublicEventGate = AsyncFfiGate()
        /// `resolvePublicEventPreview`: what a relay fetch finds, keyed by reference, else `missing`.
        /// Like MDK, the answer replaces what `cachedPublicEventPreviews` returns next.
        var resolvablePublicEvents: [String: PublicEventPreviewFfi] {
            get { recordedStateLock.withLock { _resolvablePublicEvents } }
            set { recordedStateLock.withLock { _resolvablePublicEvents = newValue } }
        }
        var _resolvablePublicEvents: [String: PublicEventPreviewFfi] = [:]
        var resolvePublicEventError: Error?
        var resolvedPublicEventReferences: [String] {
            recordedStateLock.withLock { _resolvedPublicEventReferences }
        }
        var _resolvedPublicEventReferences: [String] = []
        /// Every stored sticker pack; `installed` marks the account's installed ones.
        var stickerPackStore: [StickerPackFfi] = []
        var stickerPacksError: Error?
        var syncStickerPacksError: Error?
        var syncStickerPacksCallCount = 0
        /// Packs `fetchStickerPack` resolves, keyed by the pasted input.
        var fetchableStickerPacks: [String: StickerPackFfi] = [:]
        var onFetchStickerPack: (@Sendable (String) async -> Void)?
        var stickerPackActionError: Error?
        /// Coordinates whose install throws `StickerNotFound`, as an unreachable relay would.
        var failingStickerInstalls: Set<String> = []
        /// Every `installStickerPack` input, as passed.
        var installStickerPackInputs: [String] = []
        let installStickerPackGate = AsyncFfiGate()
        var stickerAssets: [String: Data] = [:]
        var fetchStickerAssetError: Error?
        var fetchStickerAssetGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _fetchStickerAssetGate } }
            set { recordedStateLock.withLock { _fetchStickerAssetGate = newValue } }
        }
        var _fetchStickerAssetGate = AsyncFfiGate()
        var fetchStickerAssetRequests: [StickerRefFfi] = []
        var sendStickerError: Error?
        var sentStickers: [(groupIdHex: String, ref: StickerRefFfi, tags: [[String]])] = []
        /// Thrown by `stickerPackShareLink`; otherwise it answers a fixed Sonar-shaped link.
        var stickerPackShareLinkError: Error?
        /// What `discardFailedSend` answers, and every call it received.
        var discardFailedSendResult = DiscardFailedSendResultFfi(
            outcome: .discarded, mediaCiphertextSha256: [], erasurePending: false)
        var discardFailedSendError: Error?
        /// Thrown by `inviteMembersDetailed` after the invite committed, posing as the post-commit
        /// details read failing.
        var inviteMembersFailureAfterCommit: Error?
        var discardedFailedSends: [(groupIdHex: String, messageIdHex: String)] = []
        /// Every stored emoji set; `installed` marks installed ones.
        var emojiSetStore: [EmojiSetFfi] = []
        var fetchableEmojiSets: [String: EmojiSetFfi] = [:]
        var emojiSetActionError: Error?
        var syncEmojiSetsCallCount = 0
        /// Held relay syncs wait here until released, so a test can observe a browser still loading.
        let syncEmojiSetsGate = AsyncFfiGate()
        /// Bytes for every emoji, keyed by shortcode, served for previews and installs.
        var emojiSetAssetBytes: [String: Data] = [:]
        var fetchEmojiSetAssetRequests: [String] {
            recordedStateLock.withLock { _fetchEmojiSetAssetRequests }
        }
        var _fetchEmojiSetAssetRequests: [String] = []
        var fetchEmojiSetAssetGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _fetchEmojiSetAssetGate } }
            set { recordedStateLock.withLock { _fetchEmojiSetAssetGate = newValue } }
        }
        var _fetchEmojiSetAssetGate = AsyncFfiGate()
        /// Held installs wait here until released, so a test can observe progress and cancel.
        let installEmojiSetGate = AsyncFfiGate()
        var installEmojiSetControls: [EmojiSetInstallControlFfi] = []
        var taggedMediaSends:
            [(groupIdHex: String, caption: String?, attachments: [MediaAttachmentReferenceFfi], tags: [[String]])] = []
        /// Thrown by the next `sendTaggedMedia` calls, one per call, in order.
        var sendTaggedMediaErrors: [Error] = []
        var mediaReactions:
            [(
                groupIdHex: String, target: String, emoji: String, attachments: [MediaAttachmentReferenceFfi],
                tags: [[String]]
            )] = []
        var reactWithMediaError: Error?
        let eventHub = FakeEventHub()
        var contentReportPage = ContentReportPageFfi(reports: [], nextCursor: nil)
        var contentReportRequests: [(groupIdHex: String, messageId: String?, after: String?)] = []
        var reportRequests:
            [(
                groupIdHex: String, messageId: String, reason: ReportReasonFfi, explanation: String
            )] = []
        var dismissedReportIDs: [[String]] = []
        var isModerationReportingAvailable = false
        var moderationReportError: Error?
        var moderationReportDisposition: SendAcceptDispositionFfi = .published
        var moderationReportRequests:
            [(
                reportedPubkey: String, reason: ReportReasonFfi, explanation: String, origin: ModerationReportOriginFfi
            )] = []
        var forgottenGroupIDs: [String] = []
        var onboardingState: OnboardingSnapshotFfi?
        var onboardingUpdates: [OnboardingSnapshotFfi] = []
        /// The subscription `subscribeOnboarding` handed out last, for a test to `deliver` to.
        var onboardingSubscription: FakeOnboardingSubscription?
        /// Answers a setup command with the snapshot it leads to, for the debug screens. Nil keeps the
        /// default, which only raises the revision.
        var onboardingScript:
            (@Sendable (FakeOnboardingCommand, OnboardingSnapshotFfi) async throws -> OnboardingSnapshotFfi)?
        /// The setup a sign-in starts when there is none yet, for the debug screens. Nil keeps the default,
        /// one that is finished already.
        var onboardingStateOnBegin: OnboardingSnapshotFfi?
        /// Thrown by reading a profile's setup.
        var onboardingReadError: MarmotKitError? {
            get { recordedStateLock.withLock { _onboardingReadError } }
            set { recordedStateLock.withLock { _onboardingReadError = newValue } }
        }
        private var _onboardingReadError: MarmotKitError?
        var begunOnboardingIdentities: [String] = []
        /// Thrown by `beginOnboarding` instead of starting one, for a test of how a refused sign-in
        /// is reported.
        var beginOnboardingError: Error?
        var onboardingDiscoveryRelayUpdates: [[String]] = []
        var _recoveryCalls: [(accountRef: String, acknowledged: Bool)] = []
        var recoveryCalls: [(accountRef: String, acknowledged: Bool)] {
            recordedStateLock.withLock { _recoveryCalls }
        }
        var cancelOnboardingCallCount = 0
        var beforeOnboardingCancel: (@Sendable () async throws -> Void)?
        var runOnboardingCallCount = 0
        var proposedOnboardingProfiles: [UserProfileMetadataFfi] = []
        /// Thrown by `runOnboarding` in place of a checkpoint: storage failing, the account closed.
        var runOnboardingError: Error?
        var acknowledgeSingleDeviceCallCount = 0
        /// Thrown by `acknowledgeOnboardingSingleDevice` in place of a checkpoint.
        var acknowledgeSingleDeviceError: Error?
        /// Armed, parks `runOnboarding` until released — a check MarmotKit is still working on.
        let onboardingRunGate = AsyncFfiGate()
        let onboardingRetryGate = AsyncFfiGate()
        /// Next session returned by `nip46New(configJson:)`. When `nil`, a fresh `FakeNip46SessionHandle`
        /// is created automatically.
        var nextNip46Session: FakeNip46SessionHandle?
        /// Factory override for tests that create multiple NIP-46 sessions in sequence.
        var nip46SessionFactory: (@Sendable (String) throws -> any Nip46SessionHandle)?
        var nip46NewConfigJSONs: [String] = []
        var nip46NewError: Error?
        var beginNip46OnboardingError: Error?
        var nip46LoginError: Error?
        var nip46RegisterError: Error?
        var nip46ReplaceError: Error?
        var nip46ResumeError: Error?
        var nip46RemoveError: Error?
        var nip46SessionsByAccountRef: [String: any Nip46SessionHandle] = [:]
        var nip46RegisteredAccountRefs: [String] = []
        var nip46ReplacedAccountRefs: [String] = []
        var nip46ReplaceCallCount = 0
        var nip46RemovedAccountRefs: [String] = []
        var nip46BegunOnboardingCount = 0
        var nip46LoginCallCount = 0
        var usageSettings = UsageDiagnosticsSettingsFfi(
            decision: .acceptanceRequired,
            policyRevision: "test-policy",
            registryRevision: "test-registry",
            updatedAtMs: 0,
            previouslyEnabled: false
        )
        var usageStatus = UsageDiagnosticsStatusFfi(
            consent: .acceptanceRequired,
            telemetry: .consentRequired,
            productAnalytics: .consentRequired,
            queuedEvents: 0,
            droppedEvents: 0,
            acceptedBatches: 0,
            failedBatches: 0
        )
        var productRecordResult: ProductRecordResultFfi = .recorded
        var recordedHostTimings: [(String, UInt64, HostPerformanceOutcomeFfi)] = []
        var recordedProductEvents: [ProductEventFfi] = []
        var productAnalyticsActivity: ProductAnalyticsActivityFfi?
        var productAnalyticsActivities: [ProductAnalyticsActivityFfi] = []
        var productAnalyticsFlushCount = 0
        /// Kind-3 follow lists keyed by `accountRef`, lowercased hex.
        var followsByAccountRef: [String: Set<String>] = [:]
        var followMutationCalls: [FollowMutationCall] = []
        /// Injected failure for `followUser` / `unfollowUser` — notably
        /// `MarmotKitError.FollowListUnavailable`, which is a refusal to publish, not a partial write.
        var followMutationError: Error?
        /// Injected failure for the network-free cached reads.
        var followReadError: Error?
        /// Forces the list a mutation returns, so a test can drive the case where the core
        /// published something other than what was requested.
        var followMutationResultOverride: [String]?
        var isFollowingCallCount = 0
        let followMutationGate = AsyncFfiGate()
        let followReadGate = BlockingFfiGate()
        let followListReadGate = BlockingFfiGate()
        var groups: [AppGroupRecordFfi] = []
        /// The successors of the chats MDK has replaced, by their old id. It answers for one with the
        /// chat that took its place.
        var reinitSuccessorIds: [String: String] = [:]
        var presentedChatListRowError: Error?
        /// Groups whose SelfRemove has published but not yet been committed by a remaining member —
        /// the durable, possibly permanent `leaveRequestPending` the chat list has to render.
        var pendingLeaveGroupIds: Set<String> = []
        var messagesByGroupId: [String: [AppMessageRecordFfi]] = [:]
        var timelinePagesByGroupId: [String: TimelinePageFfi] = [:]
        var mediaDownloadsByPlaintextSha256: [String: MediaDownloadResultFfi] = [:]
        var chatListUpdates: [ChatListSubscriptionUpdateFfi] = []
        var presentedChatListSnapshot: PresentedChatListSnapshotFfi?
        var presentedChatListUpdates: [PresentedChatListUpdateFfi] = []
        var chatListWindowInitialSnapshot: ChatListWindowSnapshotFfi?
        var chatListWindowUpdates: [ChatListWindowSnapshotFfi] = []
        var chatListWindowPageSnapshots: [ChatListWindowSnapshotFfi] = []
        var accountAttentionInitialSnapshot: AccountAttentionSnapshotFfi?
        var accountAttentionUpdates: [AccountAttentionSnapshotFfi] = []
        var conversationWindowInitialSnapshots: [String: ConversationWindowSnapshotFfi] = [:]
        var conversationWindowInitialSnapshotsByAccountRef: [String: [String: ConversationWindowSnapshotFfi]] = [:]
        var conversationWindowUpdates: [String: [ConversationWindowSnapshotFfi]] = [:]
        var conversationWindowUpdateDelayNanoseconds: UInt64 = 0
        var openedConversationWindowModes: [String: [ConversationOpenModeFfi]] = [:]
        var openedConversationWindows: [String: FakeConversationWindowSubscription] = [:]
        var openConversationWindowCallCount: Int {
            get { recordedStateLock.withLock { _openConversationWindowCallCount } }
            set { recordedStateLock.withLock { _openConversationWindowCallCount = newValue } }
        }
        var _openConversationWindowCallCount = 0
        /// The rows each conversation window was asked to open with, in call order.
        var openedConversationWindowRows: [UInt32?] {
            recordedStateLock.withLock { _openedConversationWindowRows }
        }
        var _openedConversationWindowRows: [UInt32?] = []
        var openConversationWindowHandler:
            (
                @Sendable (Int, String, ConversationOpenModeFfi, String?) async throws -> ConversationWindowSubscription
            )?
        {
            get { recordedStateLock.withLock { _openConversationWindowHandler } }
            set { recordedStateLock.withLock { _openConversationWindowHandler = newValue } }
        }
        var _openConversationWindowHandler:
            (
                @Sendable (Int, String, ConversationOpenModeFfi, String?) async throws -> ConversationWindowSubscription
            )?
        var editHistoryReadGate: BlockingFfiGate?
        var editHistoryReadError: Error?
        var messageEditHistoryPages: [String: [TimelineEditHistoryPageFfi]] = [:]
        var messageEditHistoryRequests:
            [(messageIdHex: String, beforeEditedAt: UInt64?, beforeMessageIdHex: String?, limit: UInt32)] = []
        /// Under `recordedStateLock`, so a draft write checks its revision, stores its body and
        /// replaces the revision in one step, as MDK's transaction does.
        var selectedDrafts: [String: SelectedMessageDraftFfi] {
            get { recordedStateLock.withLock { _selectedDrafts } }
            set { recordedStateLock.withLock { _selectedDrafts = newValue } }
        }
        var _selectedDrafts: [String: SelectedMessageDraftFfi] = [:]
        var localSendStatuses: [String: LocalSendStatusFfi] {
            get { recordedStateLock.withLock { _localSendStatuses } }
            set { recordedStateLock.withLock { _localSendStatuses = newValue } }
        }
        var _localSendStatuses: [String: LocalSendStatusFfi] = [:]
        var localSendStatusFallback: LocalSendStatusFfi?
        var sentTextClientTokens: [String] = []
        var localSendAcceptance: LocalSendAcceptanceFfi?
        var createdGroupMemberRefs: [String] = []
        /// Every group create in order, refused ones included — `createdGroupMemberRefs` records
        /// only the roster that went through, so it cannot show how a refusal was chased down.
        var createGroupAttempts: [[String]] = []
        /// Peers passed to `startDirectConversation`, in call order.
        var startDirectConversationPeers: [String] = []
        /// When set, `startDirectConversation` answers with this existing group instead of creating one.
        var startDirectConversationReusedGroupId: String?
        var createdGroupName: String?
        /// The founding options of the last group created through `createGroupWithOptions`.
        /// Recorded only when a group was created: a create that adds nobody leaves it untouched, as
        /// MDK founds nothing to carry them.
        var createdGroupOptions: CreateGroupOptionsFfi?
        /// Member refs whose KeyPackages lack the message-retention component. Mirrors MDK: a create
        /// with a nonzero `disappearingMessageSecs` requires it of every founding member, so these
        /// are reported as `incompatibleKeyPackage` and left out; a create without a timer adds them.
        var retentionIncapableMemberRefs: Set<String> = []
        /// Member refs MDK finds no published KeyPackage for, valued by the account id hex it reports.
        /// Since 0.17 `createGroupWithOptions` and `inviteMembersDetailed` report each as a
        /// `missingKeyPackage` outcome (or `obsoleteKeyPackage`, below) and go ahead with everyone else;
        /// `startDirectConversation`, which stays all-or-nothing, throws `MissingKeyPackage` instead.
        var missingKeyPackageAccountIdHexByMemberRef: [String: String] = [:]
        /// Of the refs in `missingKeyPackageAccountIdHexByMemberRef`, those whose only KeyPackages are
        /// from an outdated app: `obsoleteKeyPackage`, or `.obsoleteOnly` on the thrown error.
        var obsoleteKeyPackageMemberRefs: Set<String> = []
        /// Any other per-member outcome MDK can report, keyed by member ref.
        var memberResolutionOutcomeByMemberRef: [String: MemberResolutionOutcomeFfi] = [:]
        /// Thrown by every group create regardless of the roster, for failures that are errors rather than
        /// outcomes (storage, authorization, a directory fetch failure).
        var createGroupFailure: Error?
        var repliedMessage: SentReply?
        var recordedReplySubmissions: [RecordedReplySubmission] {
            recordedStateLock.withLock { _recordedReplySubmissions }
        }
        var _recordedReplySubmissions: [RecordedReplySubmission] = []
        var reactedMessage: SentReaction?
        var unreactedMessage: UnreactedMessage?
        // `castPollVote` is `nonisolated async`, so overlapping votes record from the cooperative pool
        // concurrently; like the upload recorders, poll state lives behind `recordedStateLock`.
        var createdPolls: [CreatedPoll] {
            recordedStateLock.withLock { _createdPolls }
        }
        var _createdPolls: [CreatedPoll] = []
        var castPollVotes: [CastPollVote] {
            recordedStateLock.withLock { _castPollVotes }
        }
        var _castPollVotes: [CastPollVote] = []
        /// Thrown by `createPoll` and `castPollVote` after recording the call.
        var pollActionError: Error? {
            get { recordedStateLock.withLock { _pollActionError } }
            set { recordedStateLock.withLock { _pollActionError = newValue } }
        }
        var _pollActionError: Error?
        var pollCreationGate: AsyncFfiGate? {
            get { recordedStateLock.withLock { _pollCreationGate } }
            set { recordedStateLock.withLock { _pollCreationGate = newValue } }
        }
        private var _pollCreationGate: AsyncFfiGate?
        /// The Nth `castPollVote` suspends at `pollVoteGates[N]` while that gate is armed, so a test can
        /// hold several votes in flight and settle them in an order of its choosing.
        var pollVoteGates: [AsyncFfiGate] {
            get { recordedStateLock.withLock { _pollVoteGates } }
            set { recordedStateLock.withLock { _pollVoteGates = newValue } }
        }
        var _pollVoteGates: [AsyncFfiGate] = []
        /// Pages `pollVotes` returns, one per call in order; an exhausted queue returns an empty page.
        /// `pollVotes` runs on `FFIExecutor`'s concurrent queue, so this lives behind the lock too.
        var pollVotePages: [PollVotePageFfi] {
            get { recordedStateLock.withLock { _pollVotePages } }
            set { recordedStateLock.withLock { _pollVotePages = newValue } }
        }
        var _pollVotePages: [PollVotePageFfi] = []
        /// Every `pollVotes` call, recorded before it blocks or throws.
        var pollVotesRequests: [PollVotesRequest] {
            recordedStateLock.withLock { _pollVotesRequests }
        }
        var _pollVotesRequests: [PollVotesRequest] = []
        /// Thrown by `pollVotes` after recording the call.
        var pollVotesError: Error? {
            get { recordedStateLock.withLock { _pollVotesError } }
            set { recordedStateLock.withLock { _pollVotesError = newValue } }
        }
        var _pollVotesError: Error?
        /// The Nth `pollVotes` call blocks at `pollVotesGates[N]` while that gate is armed. The page it
        /// returns is taken from the queue *after* the gate releases, so a held call answers with
        /// whatever page is next at that moment.
        var pollVotesGates: [BlockingFfiGate] {
            get { recordedStateLock.withLock { _pollVotesGates } }
            set { recordedStateLock.withLock { _pollVotesGates = newValue } }
        }
        var _pollVotesGates: [BlockingFfiGate] = []
        /// Lists `messageReactions` returns, one per call in order; an exhausted queue repeats
        /// `messageReactionsFallback`. Runs on `FFIExecutor`'s concurrent queue, so behind the lock.
        var messageReactionsResults: [[TimelineUserReactionFfi]] {
            get { recordedStateLock.withLock { _messageReactionsResults } }
            set { recordedStateLock.withLock { _messageReactionsResults = newValue } }
        }
        var _messageReactionsResults: [[TimelineUserReactionFfi]] = []
        var messageReactionsFallback: [TimelineUserReactionFfi] {
            get { recordedStateLock.withLock { _messageReactionsFallback } }
            set { recordedStateLock.withLock { _messageReactionsFallback = newValue } }
        }
        var _messageReactionsFallback: [TimelineUserReactionFfi] = []
        /// Every `messageReactions` call, recorded before it blocks or throws.
        var messageReactionsRequests: [MessageReactionsRequest] {
            recordedStateLock.withLock { _messageReactionsRequests }
        }
        var _messageReactionsRequests: [MessageReactionsRequest] = []
        /// Thrown by `messageReactions` after recording the call.
        var messageReactionsError: Error? {
            get { recordedStateLock.withLock { _messageReactionsError } }
            set { recordedStateLock.withLock { _messageReactionsError = newValue } }
        }
        var _messageReactionsError: Error?
        /// The Nth `messageReactions` call blocks at `messageReactionsGates[N]` while that gate is
        /// armed. Its answer is taken *after* the gate releases.
        var messageReactionsGates: [BlockingFfiGate] {
            get { recordedStateLock.withLock { _messageReactionsGates } }
            set { recordedStateLock.withLock { _messageReactionsGates = newValue } }
        }
        var _messageReactionsGates: [BlockingFfiGate] = []
        var deletedMessage: DeletedMessage?
        var editedMessage: EditedMessage?
        var sentText: SentText?
        /// Recorded on the far side of the FFI gate, unlike `sentText`, so the order here is the order
        /// the texts actually published in rather than the order the calls were made.
        var publishedTexts: [SentText] = []
        var retriedGroupIdHex: String?
        // Stage-time uploads run one detached task per attachment, and `uploadMedia` is `nonisolated
        // async`, so those tasks execute it concurrently on the cooperative pool rather than on the
        // caller's actor. Everything it records therefore lives behind `recordedStateLock`, read back
        // through the same lock so a test's assertions cannot race an upload still in flight.
        var uploadedMedia: UploadedMedia? {
            recordedStateLock.withLock { _uploadedMedia }
        }
        var _uploadedMedia: UploadedMedia?
        /// Every stage-time upload, in call order — attachments now upload one call each, so the last
        /// call alone no longer describes what the composer did.
        var uploadedMediaRequests: [UploadedMedia] {
            recordedStateLock.withLock { _uploadedMediaRequests }
        }
        var _uploadedMediaRequests: [UploadedMedia] = []
        var tokenizedMediaSubmissions: [TokenizedMediaSubmission] {
            recordedStateLock.withLock { _tokenizedMediaSubmissions }
        }
        var _tokenizedMediaSubmissions: [TokenizedMediaSubmission] = []
        /// Every file-backed send, in call order. Each also runs through
        /// `uploadMediaWithClientToken` with the files' bytes, so it shows up in
        /// `tokenizedMediaSubmissions` too.
        var fileBackedMediaSubmissions: [FileBackedMediaSubmission] {
            recordedStateLock.withLock { _fileBackedMediaSubmissions }
        }
        var _fileBackedMediaSubmissions: [FileBackedMediaSubmission] = []
        var sentMediaAttachments: [SentMediaAttachments] {
            recordedStateLock.withLock { _sentMediaAttachments }
        }
        var _sentMediaAttachments: [SentMediaAttachments] = []
        var sendMediaAttachmentsCallCount: Int {
            recordedStateLock.withLock { _sendMediaAttachmentsCallCount }
        }
        var _sendMediaAttachmentsCallCount = 0
        var sendMediaAttachmentsError: Error?
        let uploadReleaseGate = UploadReleaseGate()
        var _uploadedAttachmentSequence = 0
        var storedMessageDraftsByAccountRef: [String: [String: MessageDraftFfi]] = [:]
        /// Draft attachments held as files (`stageMessageDraftAttachmentFile`), by account and group.
        /// Their bytes sit in `storedMessageDraftsByAccountRef` like an inline body's.
        var fileBackedDraftAttachmentIds: [String: [String: Set<String>]] = [:]
        /// Bumped whenever a group's draft ends (a clear), as MDK's composition is: a file still
        /// copying into the ended draft never joins the next one.
        var draftCompositions: [String: [String: Int]] = [:]
        /// Every file a staging call read, in call order.
        var stagedDraftAttachmentFiles: [StagedDraftAttachmentFile] {
            recordedStateLock.withLock { _stagedDraftAttachmentFiles }
        }
        var _stagedDraftAttachmentFiles: [StagedDraftAttachmentFile] = []
        /// Every attachment list a revisioned inputs save was given, in call order.
        var savedDraftAttachmentInputs: [[MessageDraftAttachmentInputFfi]] {
            recordedStateLock.withLock { _savedDraftAttachmentInputs }
        }
        var _savedDraftAttachmentInputs: [[MessageDraftAttachmentInputFfi]] = []
        /// Holds a staging call after it read its source and before the attachment joins the draft,
        /// as MDK's copy into its media store would.
        let stageDraftAttachmentFileGate = AsyncFfiGate()
        /// Staging calls answered with `MessageDraftRevisionConflict` before any copy, as for a
        /// revision a concurrent save replaced.
        var stageDraftAttachmentFileConflicts: Int {
            get { recordedStateLock.withLock { _stageDraftAttachmentFileConflicts } }
            set { recordedStateLock.withLock { _stageDraftAttachmentFileConflicts = newValue } }
        }
        var _stageDraftAttachmentFileConflicts = 0
        var stageDraftAttachmentFileCallCount: Int {
            recordedStateLock.withLock { _stageDraftAttachmentFileCallCount }
        }
        var _stageDraftAttachmentFileCallCount = 0
        /// Draft handoff reads answered with `MessageDraftRevisionConflict` before opening a lease.
        var openMessageDraftAttachmentHandoffConflicts: Int {
            get { recordedStateLock.withLock { _openMessageDraftAttachmentHandoffConflicts } }
            set { recordedStateLock.withLock { _openMessageDraftAttachmentHandoffConflicts = newValue } }
        }
        var _openMessageDraftAttachmentHandoffConflicts = 0
        /// MDK's bound on the bytes one draft's attachments may total; a copy past it is refused.
        var draftAttachmentBytesLimit: Int? {
            get { recordedStateLock.withLock { _draftAttachmentBytesLimit } }
            set { recordedStateLock.withLock { _draftAttachmentBytesLimit = newValue } }
        }
        var _draftAttachmentBytesLimit: Int?
        var messageDraftTimestamp: Int64 = 1_700_000_000_000
        let messageDraftReadGate = BlockingFfiGate()
        var messageDraftReadGateEnabled: Bool {
            get { messageDraftReadGate.isEnabled }
            set { messageDraftReadGate.isEnabled = newValue }
        }
        var didReachMessageDraftReadGate: Bool {
            messageDraftReadGate.didReach
        }
        // Issue #78 reentrancy-test support: count message-action FFI calls so a test can prove
        // an overlapping duplicate was dropped by the WorkspaceState guard before reaching the runtime.
        var sendTextCallCount = 0
        var sendTextError: Error?
        var retryGroupConvergenceCallCount = 0
        var retryGroupConvergenceError: Error?
        var replyToMessageCallCount = 0
        var replyToMessageError: Error?
        var reactToMessageCallCount = 0
        var unreactFromMessageCallCount = 0
        /// Thrown by `unreactFromMessage` after it is counted.
        var unreactFromMessageError: Error?
        /// Thrown by `reactToMessage`, `deleteMessage` and `editMessage` after they are counted.
        var messageActionError: Error?
        var deleteMessageCallCount = 0
        var editMessageCallCount = 0
        var uploadMediaCallCount: Int {
            recordedStateLock.withLock { _uploadMediaCallCount }
        }
        var _uploadMediaCallCount = 0
        var downloadMediaCallCount: Int {
            recordedStateLock.withLock { _downloadMediaCallCount }
        }
        var _downloadMediaCallCount = 0
        var downloadedMediaReferences: [MediaAttachmentReferenceFfi] {
            recordedStateLock.withLock { _downloadedMediaReferences }
        }
        var _downloadedMediaReferences: [MediaAttachmentReferenceFfi] = []
        var downloadedMediaMessageIds: [String] {
            recordedStateLock.withLock { _downloadedMediaMessageIds }
        }
        var _downloadedMediaMessageIds: [String] = []
        /// Lowercased message ids for which `downloadMedia` throws `HeldForBlockedAccount`.
        var blockedMediaMessageIds: Set<String> = []
        var updatedGroupAvatar: UpdatedGroupAvatar?
        var updateGroupAvatarUrlCallCount = 0
        var updatedEncryptedGroupImage: Data?
        var updatedEncryptedGroupImageMediaType: String?
        var updateGroupImageCallCount = 0
        var clearGroupImageCallCount = 0
        /// Thrown by `updateGroupImage` / `clearGroupImage` after the call is counted and any
        /// advisory refusal is checked, before anything changes: a refused image commit.
        var groupImageChangeError: Error?
        /// Thrown by `updateGroupAvatarUrl` the same way.
        var updateGroupAvatarUrlError: Error?
        var downloadedGroupImage = Data([0x89, 0x50, 0x4E, 0x47])
        /// Advisory refusals the fake core raises on group changes, by group: each stands until the
        /// test clears it, exactly as MDK's does until the group catches up or the relay accepts.
        /// An acknowledgement of the matching kind admits one attempt past it.
        var groupChangeAdvisoryRefusals: [String: MarmotKitError] = [:]
        var admittedGroupChangeAttempts: [String: Int] = [:]
        /// `catchingUp:` / `commitUndelivered:` plus the group, in acknowledgement order.
        var groupChangeAdvisoryAcknowledgements: [String] = []
        /// Outcome returned by `catchUpGroup`; defaults to `.stillBehind` so tests simulating a
        /// stuck `GroupCatchingUp` refusal still reach the consent prompt unless they opt in.
        var catchUpGroupOutcome: GroupCatchUpOutcomeFfi = .stillBehind
        var catchUpGroupError: Error?
        /// When `catchUpGroupOutcome` is `.caughtUp` or `.notBehind`, clears a standing
        /// `.GroupCatchingUp` refusal for that group unless a test sets this to `false` to model
        /// a group that falls behind again immediately after catch-up.
        var catchUpGroupClearsRefusal = true
        var catchUpGroupCalls: [CatchUpGroupCall] = []
        var catchUpGroupGate = AsyncFfiGate()
        var updatedGroupProfile: UpdatedGroupProfile?
        var updateGroupProfileCallCount = 0
        /// Thrown by `updateGroupProfile` after the call is counted and any advisory refusal is
        /// checked, before anything changes.
        var updateGroupProfileError: Error?
        var archivedGroup: ArchivedGroup?
        var setGroupArchivedCallCount = 0
        var setGroupArchivedError: Error?
        var leftGroupIdHex: String?
        var leaveGroupCallCount = 0
        var leaveGroupError: Error?
        /// Ordered log of the group mutations a leave can issue, so tests can assert that a
        /// self-demote precedes the leave it unblocks rather than merely accompanying it.
        var groupMutationOrder: [String] = []
        var promoteAdminError: Error?
        var removeMembersError: Error?
        /// Suppresses the management-state recomputation a promotion normally triggers, so a test can
        /// pose as a core that still reports this account as the blocked sole admin after the promote
        /// committed.
        var keepsManagementStateAfterPromote = false
        var acceptedInviteGroupIds: [String] = []
        var acceptGroupInviteCallCount = 0
        var declinedInviteGroupIds: [String] = []
        var declineGroupInviteCallCount = 0
        var invitedMemberRefs: [String] = []
        /// Every invite call in order, refused ones included — `invitedMemberRefs` records only the
        /// roster that committed, so it cannot show how a refusal was chased down.
        var inviteMemberRefAttempts: [[String]] = []
        var inviteMembersDetailedCallCount = 0
        var promotedAdminRef: String?
        var promoteAdminDetailedCallCount = 0
        var demotedAdminRef: String?
        var demoteAdminDetailedCallCount = 0
        var selfDemotedGroupIdHex: String?
        var selfDemoteAdminDetailedCallCount = 0
        var removedMemberRefs: [String] = []
        var enableGroupDisbandingCallCount = 0
        var disbandGroupCallCount = 0
        var acknowledgeDisbandFailureCallCount = 0
        var enableGroupDisbandingError: Error?
        var disbandGroupError: Error?
        var acknowledgeDisbandFailureError: Error?
        /// What `enableGroupDisbanding` leaves `canDisband` at. A core that installs the lifecycle
        /// component but still finds a blocker reports `false` here.
        var canDisbandAfterEnabling = true
        /// Whether `disbandGroup` records the request on the group's details and management state
        /// before returning. `false` stands in for a core whose projections lag the durable acceptance.
        var disbandGroupUpdatesState = true
        var peerPqKeyAlertsList: [PeerPqKeyAlertFfi] = []
        var confirmedPeerPqKeys: [(peerAccountIdHex: String, observedPqKeyHashHex: String?)] = []
        var dismissedPeerPqKeyAlerts: [(peerAccountIdHex: String, observedPqKeyHashHex: String?)] = []
        var peerPqKeyActionError: Error?
        var dismissedReinitSuccessorGroupIds: [String] = []
        var dismissReinitSuccessorError: Error?
        var nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: nil)
        var nextRetentionSweepDueError: Error?
        let nextRetentionSweepDueGate = AsyncFfiGate()
        var nextRetentionSweepDueCallCount: Int {
            recordedStateLock.withLock { _nextRetentionSweepDueCallCount }
        }
        var _nextRetentionSweepDueCallCount = 0
        var removeMembersDetailedCallCount = 0
        /// The relays each of the two reads was given. The settings page starts both at once.
        var lastKeyPackageRefreshBootstrapRelays: [String] = []
        var lastKeyPackageRelayEventsBootstrapRelays: [String] = []
        var lastPublishedProfileAccountRef: String?
        /// How many times the profile was actually pushed at the network. A deterministic witness for
        /// "Cancel published nothing".
        var publishUserProfileCallCount = 0
        var lastPublishedProfile: UserProfileMetadataFfi?
        var uploadedProfileImageData: Data?
        var uploadedProfileImageMediaType: String?
        var uploadedProfileImageBlossomServer: String?
        var uploadedProfileImageURL = "https://blossom.example/profile-image.jpg"
        var relayPublishErrors: [RelayRole: Error] = [:]
        /// Thrown by `accountRelayLists` while set.
        var relayListsError: Error?
        /// Thrown by `userProfile` while set.
        var userProfileError: Error?
        var lastSetInboxBootstrapRelays: [String] = []
        var lastSetNip65BootstrapRelays: [String] = []
        var refreshedProfileIds: [String] {
            recordedStateLock.withLock { _refreshedProfileIds }
        }
        var _refreshedProfileIds: [String] = []
        /// Relay set the most recent `refreshProfile` searched.
        var lastProfileRefreshRelays: [String] {
            recordedStateLock.withLock { _lastProfileRefreshRelays }
        }
        var _lastProfileRefreshRelays: [String] = []
        var markedReadMessageIds: [String] = []
        var recordedMarkReadCalls: [RecordedMarkReadCall] {
            recordedStateLock.withLock { _recordedMarkReadCalls }
        }
        var _recordedMarkReadCalls: [RecordedMarkReadCall] = []
        var localAccountKeyPackagesCallCount = 0
        var refreshAccountKeyPackagesCallCount = 0
        var accountKeyPackageRelayEventsCallCount = 0
        var deviceSecurityStatusByAccountRef: [String: DeviceSecurityStatusFfi] = [:]
        /// Hold a settings page's read of its storage limits or quarantined groups, and of the key
        /// packages on this Mac. Each has its answer by then.
        let settingsReadGate = AsyncFfiGate()
        let localKeyPackagesGate = BlockingFfiGate()
        /// Number of times `userProfile` was queried — used to assert settings-load coalescing
        /// (issue #4 regression): overlapping `loadSettingsData()` calls for the same account must
        /// not duplicate the per-account profile fetch.
        /// Read from the FFI queue by concurrent callers, so it counts under the recorder lock.
        var userProfileCallCount: Int {
            recordedStateLock.withLock { _userProfileCallCount }
        }
        var _userProfileCallCount = 0
        var accountRelayListsCallCount = 0
        /// Per-group call count for `groupDetails`.
        var groupDetailsCallCounts: [String: Int] {
            recordedStateLock.withLock { _groupDetailsCallCounts }
        }
        var _groupDetailsCallCounts: [String: Int] = [:]
        /// The groups each `groupMemberIdsPage` call asked for.
        var groupMemberIdsPages: [[String]] {
            recordedStateLock.withLock { _groupMemberIdsPages }
        }
        var _groupMemberIdsPages: [[String]] = []
        /// Groups neither `groupDetails` nor `groupMemberIdsPage` can read.
        var groupDetailsFailureGroupIds = Set<String>()
        /// Details `groupDetails` answers for one account only, keyed by account ref then group id.
        /// Everything else in this fake is account-agnostic, so a test that needs two accounts to
        /// disagree about the same group (one accepted, one pending) installs the odd one out here.
        var groupDetailsByAccountRef: [String: [String: GroupDetailsFfi]] = [:]
        var chatListSubscriptionCount: Int {
            recordedStateLock.withLock { _chatListSubscriptionCount }
        }
        var _chatListSubscriptionCount = 0
        var chatListWindowSubscriptionCount = 0
        var lastChatListWindowInitialRows: UInt32?
        var notificationSubscriptionCount: Int {
            recordedStateLock.withLock { _notificationSubscriptionCount }
        }
        var _notificationSubscriptionCount = 0
        var chatListStreamEndsAfterUpdates = false
        /// Pauses a snapshot read while a test runs another operation.
        let presentedChatListGate = AsyncFfiGate()
        /// Simulates async relay/runtime latency before a chat-list subscription is ready.
        var chatListSubscriptionDelayNanoseconds: UInt64 = 0
        /// Ordered script of web-of-trust search updates every `searchUsers` subscription replays.
        var userSearchUpdates: [UserSearchUpdateFfi] = []
        /// Per-update latency, so a test can change the query or switch accounts mid-stream.
        var userSearchUpdateDelayNanoseconds: UInt64 = 0
        /// Optional gates keyed by 0-based `nextUpdate()` call index for deterministic mid-stream tests.
        var userSearchUpdateGates: [Int: AsyncFfiGate] = [:]
        /// Fired when a `FakeUserSearchSubscription` is released by its caller.
        var onUserSearchSubscriptionDeinit: (@Sendable () -> Void)?
        /// When set, `searchUsers` throws instead of returning a subscription.
        var searchUsersError: Error?
        var userSearchCalls: [UserSearchCall] {
            recordedStateLock.withLock { _userSearchCalls }
        }
        var _userSearchCalls: [UserSearchCall] = []
        /// Total `nextUpdate()` calls across every subscription this runtime handed out. A host that
        /// abandons a search must release the subscription rather than draining it, and this counter
        /// is the only observable consequence of getting that wrong.
        var userSearchNextUpdateCount: Int {
            recordedStateLock.withLock { _userSearchNextUpdateCount }
        }
        var _userSearchNextUpdateCount = 0
        var notificationStreamEndsImmediately = false
        var timelineMessageQueries: [TimelineMessageQueryFfi] = []
        var profileRefreshDelaysByAccountId: [String: UInt64] = [:]
        /// Awaited inside each `refreshProfile`, after any delay: lets a test park the relay refresh.
        var onRefreshProfile: (@Sendable (String) async -> Void)?
        var accountIdsMissingProfiles = Set<String>()
        var timelineMessagesHandler: ((TimelineMessageQueryFfi) throws -> TimelinePageFfi)?
        let syncCallThreadLock = NSLock()
        var syncCallThreads: [String: [Bool]] = [:]
        /// Guards recorded-call state mutated by concurrent runtime calls while tests poll it mid-flight.
        let recordedStateLock = NSLock()
        /// When set, `subscribeNotifications()` throws this error, simulating a background
        /// notification-listener failure for routing tests.
        var subscribeNotificationsError: Error?
        /// Issue #78 reentrancy-test support: when armed, the first message-action FFI call
        /// (`sendText`/`replyToMessage`/`reactToMessage`/`deleteMessage`) suspends until
        /// `releaseMessageActionGate()` is invoked, holding the first invocation in-flight so a
        /// test can issue an overlapping second call and assert the WorkspaceState guard dropped it.
        let messageActionGate = AsyncFfiGate()
        var messageActionGateEnabled: Bool {
            get { messageActionGate.isEnabled }
            set { messageActionGate.isEnabled = newValue }
        }
        var didReachMessageActionGate: Bool {
            messageActionGate.didReach
        }
        /// Issue #230 media-cache teardown-test support: when armed, the next `downloadMedia`
        /// call suspends after capturing the download bytes so a purge or cancel can complete
        /// before it returns. Assign a fresh gate to hold a later call.
        var mediaDownloadGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _mediaDownloadGate } }
            set { recordedStateLock.withLock { _mediaDownloadGate = newValue } }
        }
        var _mediaDownloadGate = AsyncFfiGate()
        /// The only message whose download waits on `mediaDownloadGate`. Nil holds the first one.
        var heldDownloadMessageId: String?
        var mediaDownloadGateEnabled: Bool {
            get { mediaDownloadGate.isEnabled }
            set { mediaDownloadGate.isEnabled = newValue }
        }
        var didReachMediaDownloadGate: Bool {
            mediaDownloadGate.didReach
        }
        let markTimelineMessageReadGate = BlockingFfiGate()
        var markTimelineMessageReadGateEnabled: Bool {
            get { markTimelineMessageReadGate.isEnabled }
            set { markTimelineMessageReadGate.isEnabled = newValue }
        }
        var didReachMarkTimelineMessageReadGate: Bool {
            markTimelineMessageReadGate.didReach
        }
        var markTimelineMessageReadError: Error?
        /// Groups whose chat rows report unread messages, also the row a read returns.
        var unreadGroupIds: Set<String> = []
        /// Issue #134 reentrancy-test support: when armed, the first group-avatar update FFI call
        /// suspends until `releaseGroupAvatarUpdateGate()` is invoked, holding the first invocation
        /// in-flight so a test can issue an overlapping clear/set action and assert the guard dropped it.
        let groupAvatarUpdateGate = AsyncFfiGate()
        var groupAvatarUpdateGateEnabled: Bool {
            get { groupAvatarUpdateGate.isEnabled }
            set { groupAvatarUpdateGate.isEnabled = newValue }
        }
        var didReachGroupAvatarUpdateGate: Bool {
            groupAvatarUpdateGate.didReach
        }
        /// Issue #553 reentrancy-test support: when armed, the first pending-invite FFI call (accept or
        /// decline) suspends until `releaseGroupInviteGate()` is invoked so a test can close group
        /// details mid-operation and assert overlapping accept/decline invocations do not reach FFI.
        let groupInviteGate = AsyncFfiGate()
        var groupInviteGateEnabled: Bool {
            get { groupInviteGate.isEnabled }
            set { groupInviteGate.isEnabled = newValue }
        }
        var didReachGroupInviteGate: Bool {
            groupInviteGate.didReach
        }
        /// Thrown by `acceptGroupInvite` and `declineGroupInvite` after they are counted.
        var groupInviteAnswerError: Error?
        /// Issue #310 reentrancy-test support: when armed, the first group mutation FFI call suspends
        /// until `releaseGroupMutationGate()` is invoked, holding the first invocation in-flight so a
        /// test can issue an overlapping duplicate and assert the WorkspaceState guard dropped it.
        let groupMutationGate = AsyncFfiGate()
        var groupMutationGateEnabled: Bool {
            get { groupMutationGate.isEnabled }
            set { groupMutationGate.isEnabled = newValue }
        }
        var didReachGroupMutationGate: Bool {
            groupMutationGate.didReach
        }
        /// Issue #135 last-request-wins-test support: when armed, the first `groupDetails` FFI call
        /// suspends until `releaseGroupDetailsGate()` is invoked, holding the older `loadGroupDetails`
        /// in-flight so a test can run a newer overlapping load to completion and then assert the stale
        /// older completion does not clobber the newer snapshot or drop the shared spinner.
        let groupDetailsGate = AsyncFfiGate()
        var groupDetailsGateEnabled: Bool {
            get { groupDetailsGate.isEnabled }
            set { groupDetailsGate.isEnabled = newValue }
        }
        var didReachGroupDetailsGate: Bool {
            groupDetailsGate.didReach
        }
        /// Reentrancy-test support for the two-phase chat leave: when armed, the first
        /// `groupManagementState` FFI call suspends until `releaseGroupManagementStateGate()` is
        /// invoked, so a test can hold one eligibility fetch in flight and run an overlapping
        /// preparation to completion against it. Without this the installed-state path returns without
        /// ever suspending, and two `async let` preparations on the main actor run strictly one after
        /// the other — never overlapping at all.
        let groupManagementStateGate = AsyncFfiGate()
        var groupManagementStateGateEnabled: Bool {
            get { groupManagementStateGate.isEnabled }
            set { groupManagementStateGate.isEnabled = newValue }
        }
        var didReachGroupManagementStateGate: Bool {
            groupManagementStateGate.didReach
        }
        /// Issue #229 stale-account-test support: when armed, the first group create suspends until
        /// `releaseCreateGroupGate()` is invoked, holding `createGroupFromDraft()` in-flight so a test can
        /// switch the active account before the create resolves and assert the freshly created group is
        /// not grafted onto / selected under the switched-to account.
        let createGroupGate = AsyncFfiGate()
        var createGroupGateEnabled: Bool {
            get { createGroupGate.isEnabled }
            set { createGroupGate.isEnabled = newValue }
        }
        var didReachCreateGroupGate: Bool {
            createGroupGate.didReach
        }
        /// Hold `createIdentityWithInitialProfile` / `login` in flight so a test can observe which
        /// authentication path is running while it runs — the state a progress label reads.
        let createIdentityGate = AsyncFfiGate()
        var createIdentityGateEnabled: Bool {
            get { createIdentityGate.isEnabled }
            set { createIdentityGate.isEnabled = newValue }
        }
        var didReachCreateIdentityGate: Bool {
            createIdentityGate.didReach
        }
        let loginGate = AsyncFfiGate()
        var loginGateEnabled: Bool {
            get { loginGate.isEnabled }
            set { loginGate.isEnabled = newValue }
        }
        var didReachLoginGate: Bool {
            loginGate.didReach
        }
        /// Issue #228 last-request-wins support for synchronous notification FFI reads: when armed,
        /// the first `notificationSettings` call blocks on the FFI queue until released, holding an
        /// older account's result while the test switches accounts and loads the newer snapshot.
        let notificationSettingsGate = BlockingFfiGate()
        var notificationSettingsGateEnabled: Bool {
            get { notificationSettingsGate.isEnabled }
            set { notificationSettingsGate.isEnabled = newValue }
        }
        var didReachNotificationSettingsGate: Bool {
            notificationSettingsGate.didReach
        }
        let productAnalyticsRuntimeConfigGate = BlockingFfiGate()
        var productAnalyticsRuntimeConfigGateEnabled: Bool {
            get { productAnalyticsRuntimeConfigGate.isEnabled }
            set { productAnalyticsRuntimeConfigGate.isEnabled = newValue }
        }
        var didReachProductAnalyticsRuntimeConfigGate: Bool {
            productAnalyticsRuntimeConfigGate.didReach
        }
        var setNativePushEnabledError: Error?
        var nativePushEnabledSet: Bool?
        var setNativePushEnabledCallCount = 0
        /// Issue #228 equivalent gate for the synchronous `setLocalNotificationsEnabled` FFI write.
        let setLocalNotificationsGate = BlockingFfiGate()
        var setLocalNotificationsGateEnabled: Bool {
            get { setLocalNotificationsGate.isEnabled }
            set { setLocalNotificationsGate.isEnabled = newValue }
        }
        var didReachSetLocalNotificationsGate: Bool {
            setLocalNotificationsGate.didReach
        }
        /// Issue #366 reentrancy-test support: when armed, the first synchronous
        /// `auditLogFiles` read blocks on the off-main FFI batch while a test issues
        /// an overlapping load that must be coalesced by WorkspaceState.
        let auditLogFilesGate = BlockingFfiGate()
        var auditLogFilesGateEnabled: Bool {
            get { auditLogFilesGate.isEnabled }
            set { auditLogFilesGate.isEnabled = newValue }
        }
        var didReachAuditLogFilesGate: Bool {
            auditLogFilesGate.didReach
        }
        /// Issue #283 stale-account-test support: when armed, the first synchronous `userProfile` FFI
        /// read blocks on the off-main FFI batch until released, holding `performSettingsLoad`'s profile
        /// fetch in-flight so a test can switch the active account and assert account A's stale profile
        /// is not written onto account B's `profileDraft` / `accounts[]` entry.
        let userProfileGate = BlockingFfiGate()
        var userProfileGateEnabled: Bool {
            get { userProfileGate.isEnabled }
            set { userProfileGate.isEnabled = newValue }
        }
        var didReachUserProfileGate: Bool {
            userProfileGate.didReach
        }
        /// Issue #287 stale-account-test support: when armed, the first `publishUserProfileUsingAccountRelays` FFI call
        /// suspends until `releasePublishUserProfileGate()` is invoked, holding `saveProfile()` in-flight
        /// so a test can switch the active account before the publish resolves and assert the just-saved
        /// profile is not misattributed to the switched-to account.
        let publishUserProfileGate = AsyncFfiGate()
        var publishUserProfileGateEnabled: Bool {
            get { publishUserProfileGate.isEnabled }
            set { publishUserProfileGate.isEnabled = newValue }
        }
        var didReachPublishUserProfileGate: Bool {
            publishUserProfileGate.didReach
        }
        /// Issue #287 equivalent gate for the `setAccountNip65Relays` / `setAccountInboxRelays` FFI
        /// writes: when armed, the first relay-save call suspends until `releaseSetAccountRelaysGate()`,
        /// holding `saveRelaySettings()` in-flight across an account switch.
        let setAccountRelaysGate = AsyncFfiGate()
        var setAccountRelaysGateEnabled: Bool {
            get { setAccountRelaysGate.isEnabled }
            set { setAccountRelaysGate.isEnabled = newValue }
        }
        var didReachSetAccountRelaysGate: Bool {
            setAccountRelaysGate.didReach
        }
        private var _profilesByAccountId: [String: UserProfileMetadataFfi] = [:]
        var profilesByAccountId: [String: UserProfileMetadataFfi] {
            get { recordedStateLock.withLock { _profilesByAccountId } }
            set { recordedStateLock.withLock { _profilesByAccountId = newValue } }
        }
        /// Shows a profile as it was last published, for the debug screens. Otherwise an installed one stays
        /// as it is.
        var keepsPublishedProfiles = false
        /// The only profile `groups` belong to, for the debug screens. Nil gives every profile the same chats.
        var chatsOwnerAccountRef: String?
        var memberLookupGates: [String: [AsyncFfiGate]] = [:]
        var nextReportsGate: BlockingFfiGate?
        var reportGate: AsyncFfiGate?
        var reportFailure: MarmotKitError?
        var dismissReportGate: AsyncFfiGate?
        var dismissReportFailure: MarmotKitError?
        var invalidMemberRefs: Set<String> = []
        var normalizedMembersByRef: [String: MemberRefFfi] = [:]
        var groupDetailsById: [String: GroupDetailsFfi] = [:]
        var groupManagementStateById: [String: GroupManagementStateFfi] = [:]
        var notificationSettings = NotificationSettingsFfi(
            accountRef: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localNotificationsEnabled: false,
            nativePushEnabled: false
        )
        var notificationSettingsByAccountRef: [String: NotificationSettingsFfi] = [:]
        var storedAuditLogSettings = AuditLogSettingsFfi(enabled: false)
        var storedAuditLogFiles: [AuditLogFileFfi] = []
        var usageDiagnosticsSettingsError: Error?
        var usageDiagnosticsStatusError: Error?
        /// Thrown by `setUsageDiagnosticsConsent` in place of recording the choice.
        var setUsageDiagnosticsConsentError: Error?
        /// MDK's defaults: 30 days and 256 MiB per account.
        var storedAuditLogRetention = AuditLogRetentionFfi(maxAgeDays: 30, maxBytesPerAccount: 256 << 20)
        var auditLogRetentionError: Error?
        /// Holds `auditLogRetention` after it has read the stored policy, so a test can save while a
        /// stale read is still in flight.
        let auditLogRetentionGate = BlockingFfiGate()
        var setAuditLogRetentionCalls: [AuditLogRetentionFfi] = []
        var auditLogDeleteFailurePaths: Set<String> = []
        var nextAuditLogTrackerUpdate = AuditLogTrackerUpdateResultV5Ffi(
            enabled: true,
            v5: nil
        )
        /// Thrown by `setAuditOtlpConfigV5`, standing in for the core rejecting a destination.
        var setAuditOtlpConfigV5Error: Error?
        var localNotificationsEnabledSet: Bool?
        // Two set-ups of the observability runtime can overlap, each on its own thread, so their calls
        // are counted from the locked record and what they set is not kept.
        var auditLogSourceSetCallCount: Int { syncCallThreadRecord("setAuditLogSource").count }
        var auditOtlpConfigV5SetCallCount: Int { syncCallThreadRecord("setAuditOtlpConfigV5").count }
        var productAnalyticsRuntimeConfigSetCallCount: Int {
            syncCallThreadRecord("setProductAnalyticsRuntimeConfig").count
        }
        var deletedAuditLogFilePaths: [String] = []
        var didPostAuditLogTrackerUpdate = false
        var relayTelemetryRuntimeConfig: RelayTelemetryRuntimeConfigFfi?
        var relayTelemetryRuntimeConfigSetCallCount = 0
        var productAnalyticsRuntimeConfigError: Error?
        var removedAccountRefs: [String] = []
        var removeAccountError: Error?
        /// Fails `notificationSettings` for these accounts only, so a settings load can fail for one
        /// identity while another loads cleanly.
        var notificationSettingsErrorByAccountRef: [String: Error] = [:]
        var didDeleteAllLocalData = false
        var deleteAllLocalDataError: Error?
        var signOutError: Error?
        /// When set, `publishUserProfile` throws instead of publishing — the failure that leaves a
        /// minted-but-unpublished identity behind for `cancelSignUp()` to carry forward into the app.
        var publishUserProfileError: Error?
        /// Optional hook fired after `deleteAllLocalData` starts but before storage is cleared,
        /// used to simulate a racing account mutation while a full wipe is in flight.
        var onDeleteAllLocalDataMidFlight: (@Sendable () async -> Void)?
        /// Optional hook fired inside `removeAccount` after the ref is recorded but before the
        /// account is actually dropped, used to simulate a racing UI action (e.g. the user
        /// selecting the account currently being removed) mid-await.
        var onRemoveAccountMidFlight: (@Sendable (String) async -> Void)?
        /// Optional hook fired inside `signOut` after the ref is recorded and the stored account is
        /// marked signed out, but before the call returns, used to simulate a racing UI action (e.g.
        /// the user selecting another account while sign-out is in flight) mid-await.
        var onSignOutAccountMidFlight: (@Sendable (String) async -> Void)?
        /// Optional hook fired inside `signInAccount` after the stored account is marked signed in,
        /// but before the call returns, used to simulate a racing UI action (e.g. the user selecting
        /// another account while sign-in is in flight) mid-await.
        var onSignInAccountMidFlight: (@Sendable (String) async -> Void)?
        /// Optional hook fired inside `userProfile`, on the off-main FFI batch thread. A test can
        /// use it to advance an injected clock and model a slow batch (whitenoise-mac#181).
        var onUserProfileLookup: (@Sendable (String) -> Void)?
        /// Thrown by `listAccounts` while set.
        var listAccountsError: Error?
        /// Returned by `listAccounts` while set, in place of what is stored: a read that lags MDK.
        var listedAccountsOverride: [AccountSummaryFfi]?
        let listAccountsGate = BlockingFfiGate()
        var listAccountsGateEnabled: Bool {
            get { listAccountsGate.isEnabled }
            set { listAccountsGate.isEnabled = newValue }
        }
        var didReachListAccountsGate: Bool { listAccountsGate.didReach }
        /// Tests do not call this: the test target's convenience initialiser picks a storage root
        /// isolated to the running test (`TestStorageRoot`).
        init(
            accounts: [AccountSummaryFfi],
            createdAccount: AccountSummaryFfi? = nil,
            storageRootPath: String
        ) {
            self.storedAccounts = accounts
            self.createdAccount = createdAccount
            self.storageRootPath = storageRootPath
        }
        func start() async throws {
            startCallCount += 1
            if let startError {
                throw startError
            }
            storedAccounts = storedAccounts.map { account in
                var runningAccount = account
                runningAccount.running = true
                return runningAccount
            }
        }
        func clearSyncCallThreadRecords() {
            syncCallThreadLock.lock()
            syncCallThreads = [:]
            syncCallThreadLock.unlock()
        }
        func syncCallThreadRecord(_ name: String) -> [Bool] {
            syncCallThreadLock.lock()
            let threads = syncCallThreads[name] ?? []
            syncCallThreadLock.unlock()
            return threads
        }
        func recordSyncCall(_ name: String) {
            syncCallThreadLock.lock()
            syncCallThreads[name, default: []].append(Thread.isMainThread)
            syncCallThreadLock.unlock()
        }
        var accountRelayArguments: [AccountRelayArguments] = []
        /// The profile each `createIdentityWithInitialProfile` call asked for, in order.
        var initialProfileArguments: [UserProfileMetadataFfi] = []
        /// Mimics a setup resumed past its first local step, which MDK says ignores the supplied
        /// profile and returns whatever its bootstrap already publishes.
        var ignoresInitialProfile = false
        var followReadGateEnabled: Bool {
            get { followReadGate.isEnabled }
            set { followReadGate.isEnabled = newValue }
        }
        var didReachFollowReadGate: Bool {
            followReadGate.didReach
        }
        var followListReadGateEnabled: Bool {
            get { followListReadGate.isEnabled }
            set { followListReadGate.isEnabled = newValue }
        }
        var didReachFollowListReadGate: Bool {
            followListReadGate.didReach
        }
        var followMutationGateEnabled: Bool {
            get { followMutationGate.isEnabled }
            set { followMutationGate.isEnabled = newValue }
        }
        var didReachFollowMutationGate: Bool {
            followMutationGate.didReach
        }
        var setAuditLogSettingsError: Error?
        var userEmojiListSets: [EmojiSetFfi] = []
        var nextEventHandler: (@Sendable (EventsSubscription) async throws -> MarmotEventFfi?)? {
            get { recordedStateLock.withLock { _nextEventHandler } }
            set { recordedStateLock.withLock { _nextEventHandler = newValue } }
        }
        var _nextEventHandler: (@Sendable (EventsSubscription) async throws -> MarmotEventFfi?)?
        func subscribeEvents() -> EventsSubscription {
            eventHub.subscribe()
        }
        func nextEvent(subscription: EventsSubscription) async throws -> MarmotEventFfi? {
            if let nextEventHandler {
                return try await nextEventHandler(subscription)
            }
            return await subscription.next()
        }
        func deleteAllLocalData() async throws {
            didDeleteAllLocalData = true
            await onDeleteAllLocalDataMidFlight?()
            if let deleteAllLocalDataError {
                throw deleteAllLocalDataError
            }
            storedAccounts = []
            groups = []
            messagesByGroupId = [:]
            timelinePagesByGroupId = [:]
            mediaDownloadsByPlaintextSha256 = [:]
            chatListUpdates = []
            storedAuditLogFiles = []
        }
        /// What `signOutAndWipe` reports. It removes the account the way `removeAccount` does, so a
        /// test of either path reads `removedAccountRefs`.
        var wipeOutcome = WipeOutcomeFfi(
            groupsLeft: 0, groupLeaveFailures: [], keyPackagesDeleted: 1, keyPackageFailures: [],
            localCleanup: LocalCleanupReportFfi(completed: true, reason: nil), groupsLeftToSiblings: 0,
            siblingsNotReached: false)
        var wipedAccountRefs: [String] = []
        /// Thrown by `accountDevicesActivation`: a read that fails after the change went through.
        var accountDevicesActivationError: Error?
        var openChatListWindowErrors: [Error] = []
        /// Overrides the ids `chatListIds` reports for a view; a view with no entry answers from `groups`.
        var chatListIdsByView: [ChatListViewFfi: [String]] = [:]
        /// Thrown, one per call and in order, by `chatListIds` and `revalidateChatListIds` before they answer.
        var chatListIdsErrors: [Error] = []
        var chatListIdsCallCount = 0
        var revalidateChatListIdsCalls: [(view: ChatListViewFfi, groupIds: [String])] = []
        /// The ids `chatListQueryIds` reports per query. An unscripted query with no filter answers as
        /// `chatListIds` does for its view; any other unscripted query matches nothing.
        var chatListQueryIdsByQuery: [ChatListViewQueryFfi: [String]] = [:]
        /// When set, an unscripted query carrying a `Text` node answers with the view's chats whose
        /// title contains that text, ignoring case, instead of nothing. Off by default, so a test
        /// still scripts every filtered answer it depends on; the UI fixture turns it on so its
        /// sidebar search finds chats.
        var answersTextFiltersFromTitles = false
        /// Thrown, one per call and in order, by the three query calls before they answer.
        var chatListQueryErrors: [Error] = []
        var chatListQueryIdsCalls: [ChatListViewQueryFfi] = []
        var revalidateChatListQueryIdsCalls: [(query: ChatListViewQueryFfi, groupIds: [String])] = []
        var openChatListQueryWindowCalls: [(query: ChatListViewQueryFfi, initialRows: UInt32?)] = []
        /// Every query window opened, oldest first.
        var chatListQueryWindows: [FakeChatListWindowSubscription] = []
        /// Shows this many rows in a query window instead of `initialRows`, so a test can page with
        /// a handful of chats.
        var chatListQueryWindowRowLimit: Int?
        /// Scripted for the next query window opened, then cleared: the snapshots its `page` serves,
        /// and the errors its `page` and `next` throw first.
        var chatListQueryWindowPages: [ChatListWindowSnapshotFfi] = []
        var chatListQueryWindowPageErrors: [Error] = []
        var chatListQueryWindowNextErrors: [Error] = []
        /// Query windows answer anchors and pages with the next sequence, as MDK does.
        var chatListQueryWindowAdvancesSequence = false
        /// Query windows end their `next()` stream instead of waiting, so a test can await the
        /// observing task.
        var chatListQueryWindowEndsWhenExhausted = false
        /// Thrown, one per call and in order, by `openChatListQueryWindow` alone, before the shared
        /// `chatListQueryErrors`.
        var openChatListQueryWindowErrors: [Error] = []
        var chatListQueryIdsHandler: (@Sendable (ChatListViewQueryFfi) async throws -> [String])?
        var scriptedChatListQueryWindows: [FakeChatListWindowSubscription] = []
        var openPresentedChatListErrors: [Error] = []
        var presentedChatListError: Error?
        var openPresentedChatListGate: AsyncFfiGate {
            get { recordedStateLock.withLock { _openPresentedChatListGate } }
            set { recordedStateLock.withLock { _openPresentedChatListGate = newValue } }
        }
        private var _openPresentedChatListGate = AsyncFfiGate()
        /// Per-account one-shot chat lists, for the accounts the app never subscribes to. An account
        /// with no entry answers from the shared `groups`, the way `subscribeChatList` does.
        var chatListRowsByAccountRef: [String: [ChatListRowFfi]] = [:]
        var chatListCallCount = 0
        var chatListAccountRefs: [String] = []
        var chatListError: Error?
        var selectedMessageDraftError: Error? {
            get { recordedStateLock.withLock { _selectedMessageDraftError } }
            set { recordedStateLock.withLock { _selectedMessageDraftError = newValue } }
        }
        var _selectedMessageDraftError: Error?
        var saveMessageDraftError: Error? {
            get { recordedStateLock.withLock { _saveMessageDraftError } }
            set { recordedStateLock.withLock { _saveMessageDraftError = newValue } }
        }
        var _saveMessageDraftError: Error?
        /// Every custom event sent, oldest first (agent answers and controls, kind 1202).
        var sentCustomEvents: [SentCustomEvent] {
            recordedStateLock.withLock { _sentCustomEvents }
        }
        var _sentCustomEvents: [SentCustomEvent] = []
        var sendCustomEventError: Error?
        /// When armed, holds the first `sendCustomEventWithClientToken` or
        /// `sendCustomEventToMembersWithClientToken` in flight until `releaseCustomEventGate()`,
        /// so a test can act while a kind-1202 send is on its way.
        let customEventGate = AsyncFfiGate()
        var customEventGateEnabled: Bool {
            get { customEventGate.isEnabled }
            set { customEventGate.isEnabled = newValue }
        }
        /// Thrown by `localSendStatus`, for a status that can't be read.
        var localSendStatusError: Error? {
            get { recordedStateLock.withLock { _localSendStatusError } }
            set { recordedStateLock.withLock { _localSendStatusError = newValue } }
        }
        var _localSendStatusError: Error?
        var parseMarkdownCallCount = 0
        var signOutCallCount = 0
        var signedOutAccountRefs: [String] = []
        var signInAccountCallCount = 0
        // Settings reads and changes that can be held or fail independently on each fake.
        var beforeKeyRead: (@Sendable () throws -> Void)?
        var beforeRelayRead: (@Sendable () throws -> Void)?
        var beforeInventoryRead: (@Sendable () throws -> Void)?
        var beforeSignerResume: (@Sendable () async -> Void)?
        let recoveryListGate = AsyncFfiGate()
        var beforeRecoveryRetry: (@Sendable () async -> Void)?
        var beforeStorageSave: (@Sendable () async throws -> Void)?
        var beforeUsageRead: (@Sendable () async -> Void)?
        var beforeChatSizes: (@Sendable (Bool) async throws -> Void)?
        var chatSizePageLength: Int?
        var beforeMemberDecode: (@Sendable (String) -> Void)?
        var beforeSignerRemoval: (@Sendable () async -> Void)?
        var beforeLargestFiles: (@Sendable (Bool) async throws -> Void)?
        var beforeBulkRemoval: (@Sendable () async -> Void)?
        var beforeConsentSave: (@Sendable () -> Void)?
        var beforeAuditSave: (@Sendable () async -> Void)?
        var beforeAuditDeletion: (@Sendable () async -> Void)?
        var beforeAuditUpload: (@Sendable () async -> Void)?
        var auditFilesError: MarmotKitError?
        @MainActor var copiedInDebugWindow = false
        var revealNsecCallCount = 0
        var revealedPrivateKey = "nsec1fake"
        var revealNsecError: (any Error)?
        var exportEncryptedSecretKeyCallCount = 0
        var deleteGroupLocalCallCount = 0
        var locallyDeletedGroupIds: [String] = []
        /// Groups whose `deleteGroupLocal` throws, and nothing is removed.
        var deleteGroupLocalFailingIds: Set<String> = []
        var updateMessageRetentionCallCount = 0
        var lastRetentionSecs: UInt64?
        /// The profiles `sweepExpiredRetention` ran for, by account ref, in order.
        var sweptRetentionAccountRefs: [String] {
            recordedStateLock.withLock { _sweptRetentionAccountRefs }
        }
        var _sweptRetentionAccountRefs: [String] = []
        var setChatManuallyUnreadCallCount = 0
        var lastManuallyUnreadValue: Bool?
        var setChatMutedCallCount = 0
        var clearChatMutedCallCount = 0
        var lastMutedUntilMs: Int64?
        var chatNotificationSettingsCallCount = 0
        var setChatNotificationModeCallCount = 0
        var setChatNotificationModeCalls: [(accountRef: String, groupIdHex: String, mode: ChatNotificationModeFfi)] = []
        /// Per-(accountRef, groupIdHex) chat notification settings stored inside the fake MDK.
        var chatNotificationSettingsByKey: [String: ChatNotificationSettingsFfi] = [:]
        /// Clock used when evaluating timed-mute expiry in `chatNotificationSettings`.
        var chatNotificationNowMs: (@Sendable () -> Int64)?
        /// Optional synchronous hook called when `chatNotificationSettings` runs (e.g., to test races).
        var onChatNotificationSettingsRead: (@Sendable (_ accountRef: String, _ groupIdHex: String) -> Void)?
        /// Optional synchronous hook called in `setChatNotificationMode` after updating state and
        /// before returning the snapshot (e.g., to test concurrent mute/unmute reconciliation).
        var onSetChatNotificationMode:
            (@Sendable (_ accountRef: String, _ groupIdHex: String, _ mode: ChatNotificationModeFfi) -> Void)?
        var chatNotificationSettingsError: Error?
        var setChatNotificationModeError: Error?
        var recordedHostPerformance: [(HostPerformanceOperationFfi, UInt64, HostPerformanceOutcomeFfi)] = []
        var accountAttentionFallbackRows: [AccountUnreadFfi] = []
        func parseMarkdown(text: String) -> MarkdownDocumentFfi {
            parseMarkdownCallCount += 1
            return MarkdownDocumentFfi(blocks: [], truncated: false)
        }
        /// What the next sweep of each profile reports, by account ref. MDK names what it pruned in one
        /// report only, so each is handed out once.
        var retentionSweepReports: [String: RetentionSweepReportFfi] {
            get { recordedStateLock.withLock { _retentionSweepReports } }
            set { recordedStateLock.withLock { _retentionSweepReports = newValue } }
        }
        var _retentionSweepReports: [String: RetentionSweepReportFfi] = [:]
        var setChatManuallyUnreadError: Error?
        var setChatMutedError: Error?
        var clearChatMutedError: Error?
        /// Every `setChatPinned` call in order, and the pinned section it leaves behind per account.
        var setChatPinnedCalls: [(accountRef: String, groupIdHex: String, pinned: Bool)] = []
        /// Not account-scoped where it is read: `chatListRow(for:)` reports a group as pinned when
        /// *any* account pinned it, so don't use the fake for cross-account pin tests.
        var pinnedGroupIdsByAccountRef: [String: [String]] = [:]
        var setChatPinnedError: Error?
    }

    enum FakeMarmotRuntimeError: Error, LocalizedError {
        case missingCreatedAccount
        case auditLogDeleteFailed
        case auditOtlpConfigRejected
        case observabilityConfigurationFailed
        case mediaUploadFailed
        case followListReadFailed
        case profilePublishFailed
        case nativePushWriteFailed
        case unused

        var errorDescription: String? {
            switch self {
            case .profilePublishFailed:
                return "Profile publish failed."
            case .missingCreatedAccount:
                return "Missing created account."
            case .auditLogDeleteFailed:
                return "Audit log delete failed."
            case .auditOtlpConfigRejected:
                return "Audit destination rejected."
            case .observabilityConfigurationFailed:
                return "Observability configuration failed."
            case .mediaUploadFailed:
                return "Media upload failed."
            case .followListReadFailed:
                return "Follow list read failed."
            case .nativePushWriteFailed:
                return "Native push write failed."
            case .unused:
                return "Unused fake runtime error."
            }
        }
    }
#endif
