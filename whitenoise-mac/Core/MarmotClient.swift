import Foundation
import MarmotKit
import OSLog
import Security

private nonisolated let marmotClientLogger = Logger(
    subsystem: "com.whitenoise.storage",
    category: "MarmotClient"
)

private nonisolated let marmotStorageLogger = Logger(
    subsystem: "com.whitenoise.storage",
    category: "MarmotStorageRoot"
)

// The project defaults to `@MainActor` isolation, but every MarmotRuntime method is a
// thread-safe bridge into the Rust core. Marking the protocol `nonisolated` lets these
// calls run off the main thread (see FFIExecutor.run) instead of blocking the UI.
nonisolated protocol MarmotRuntime: Sendable {
    var storageRootPath: String { get }
    /// Whether device linking is available on this runtime. Always true for `MarmotClient`: since
    /// MarmotKit 0.18.0 every open has device groups on. Test doubles can turn it off.
    var deviceGroupsEnabled: Bool { get }

    func start() async throws
    func listAccounts() throws -> [AccountSummaryFfi]
    func npub(accountIdHex: String) -> String?
    func displayName(accountIdHex: String) -> String?
    func userProfile(accountIdHex: String) throws -> UserProfileMetadataFfi?
    func normalizeMemberRef(memberRef: String) throws -> MemberRefFfi
    func refreshProfile(accountIdHex: String, relays: [String]) async throws
    func createIdentityWithInitialProfile(
        profile: UserProfileMetadataFfi, defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> IdentityCreationResultFfi
    func login(
        identity: String, defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> AccountSummaryFfi
    func beginOnboarding(nsec: String, options: OnboardingOptionsFfi) async throws -> OnboardingSnapshotFfi
    func beginExternalSignerOnboarding(
        publicKey: String,
        signer: ExternalAccountSignerFfi,
        options: OnboardingOptionsFfi
    ) async throws -> OnboardingSnapshotFfi
    func nip46New(configJson: String) throws -> any Nip46SessionHandle
    func beginNip46Onboarding(
        session: any Nip46SessionHandle,
        options: OnboardingOptionsFfi
    ) async throws -> OnboardingSnapshotFfi
    func nip46Login(
        session: any Nip46SessionHandle,
        defaultRelays: [String],
        bootstrapRelays: [String],
        inboxRelays: [String]
    ) async throws -> AccountSummaryFfi
    func nip46Register(accountRef: String, session: any Nip46SessionHandle) async throws
    func nip46Replace(current: any Nip46SessionHandle, replacement: any Nip46SessionHandle) async throws
    func nip46Resume(accountRef: String) async throws -> any Nip46SessionHandle
    func nip46Remove(accountRef: String) async throws
    func publishUserProfileUsingAccountRelays(
        accountRef: String, profile: UserProfileMetadataFfi
    ) async throws -> UserProfileMetadataFfi
    func uploadProfileImage(accountRef: String, data: Data, mediaType: String, blossomServer: String?) async throws
        -> String
    func accountRelayLists(accountRef: String) throws -> AccountRelayListsFfi
    func localAccountKeyPackages(accountRef: String) throws -> [AccountKeyPackageInventoryEntryFfi]
    func refreshAccountKeyPackages(accountRef: String, bootstrapRelays: [String]) async throws
        -> [AccountKeyPackageInventoryEntryFfi]
    func accountKeyPackageRelayEvents(accountRef: String, bootstrapRelays: [String]) async throws
        -> [AccountKeyPackageRelayEventFfi]
    func accountFollows(accountRef: String) throws -> [String]
    func isFollowing(accountRef: String, userRef: String) throws -> Bool
    func followUser(accountRef: String, userRef: String) async throws -> [String]
    func unfollowUser(accountRef: String, userRef: String) async throws -> [String]
    func auditLogFiles() throws -> [AuditLogFileFfi]
    func auditLogSettings() throws -> AuditLogSettingsFfi
    func deleteAuditLogFile(path: String) async throws -> AuditLogDeleteResultFfi
    func notificationSettings(accountRef: String) throws -> NotificationSettingsFfi
    func postAuditLogTrackerUpdateV5() async throws -> AuditLogTrackerUpdateResultV5Ffi
    func auditLogRetention() throws -> AuditLogRetentionFfi
    /// Persists the policy; MDK clamps the age to 1–30 days and the budget to at least 16 MiB and
    /// returns what it stored.
    func setAuditLogRetention(retention: AuditLogRetentionFfi) throws -> AuditLogRetentionFfi
    func setAuditLogSettings(settings: AuditLogSettingsFfi) async throws -> AuditLogSettingsFfi
    func setAuditLogSource(source: AuditLogSourceFfi) throws -> AuditLogSourceFfi
    func setAuditOtlpConfigV5(config: AuditOtlpConfigV5Ffi) throws -> AuditOtlpConfigV5Ffi
    func setLocalNotificationsEnabled(accountRef: String, enabled: Bool) throws -> NotificationSettingsFfi
    func setNativePushEnabled(accountRef: String, enabled: Bool) async throws -> NotificationSettingsFfi
    func setRelayTelemetryRuntimeConfig(config: RelayTelemetryRuntimeConfigFfi) async throws
    func usageDiagnosticsSettings() throws -> UsageDiagnosticsSettingsFfi
    func usageDiagnosticsStatus() throws -> UsageDiagnosticsStatusFfi
    func setUsageDiagnosticsConsent(enabled: Bool) throws -> UsageDiagnosticsSettingsFfi
    func recordHostTiming(
        name: String,
        durationMs: UInt64,
        outcome: HostPerformanceOutcomeFfi
    ) throws -> ProductRecordResultFfi
    func recordProductEvent(event: ProductEventFfi) throws -> ProductRecordResultFfi
    func setProductAnalyticsRuntimeConfig(config: ProductAnalyticsRuntimeConfigFfi) throws
    func setProductAnalyticsActivity(activity: ProductAnalyticsActivityFfi) async throws
    func flushProductAnalytics() async throws
    func accountSetupReadiness(accountRef: String) throws -> AccountSetupReadinessFfi
    func attachmentDownloadPolicy(accountRef: String) async throws -> AttachmentDownloadPolicyFfi
    func setAttachmentDownloadPolicy(accountRef: String, policy: AttachmentDownloadPolicyFfi) async throws
    func beginAttachmentPermissionUpdate(accountRef: String) async throws -> String
    func setAttachmentAutomaticPermission(
        accountRef: String, generation: String, permission: AttachmentAutomaticPermissionFfi
    ) async throws -> Bool
    func accountAttachmentHistoryPage(
        accountRef: String, query: AccountAttachmentQueryFfi, limit: UInt32, cursor: AccountAttachmentCursor?
    ) async throws -> AccountAttachmentPageReadFfi
    func accountAttachmentHistoryVersion(accountRef: String) async throws -> AccountAttachmentVersion
    func attachmentHistoryPage(
        accountRef: String, groupIdHex: String, limit: UInt32, cursor: AttachmentHistoryCursor?
    ) async throws -> AttachmentPageReadFfi
    func attachmentLocalAssets(
        accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
    ) async throws -> [AttachmentLocalAssetFfi]
    func attachmentTransferSnapshot(
        accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
    ) async throws -> AttachmentTransferSnapshotFfi
    func subscribeAttachmentTransfers(
        accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
    ) async throws -> AttachmentTransferSubscription
    func nextAttachmentTransferSnapshot(subscription: AttachmentTransferSubscription) async throws
        -> AttachmentTransferSnapshotFfi?
    func cancelAttachmentTransfers(subscription: AttachmentTransferSubscription)
    func requestAutomaticAttachment(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
    ) async throws -> AutomaticAttachmentRequestFfi
    func requestExplicitAttachment(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
    ) async throws -> String?
    func downloadAttachmentAgain(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
    ) async throws -> String?
    func controlAttachment(accountRef: String, reference: String, control: AttachmentControlFfi) async throws -> Bool
    func readAttachmentAsset(accountRef: String, reference: String, offset: UInt64, limit: UInt32) async throws
        -> AttachmentLocalBytesFfi
    func requestAvatarAssets(accountRef: String, targets: [String]) async throws -> [AvatarAssetFfi]
    func requestExplicitAvatarAssets(accountRef: String, targets: [String]) async throws -> [AvatarAssetFfi]
    func readAvatarAssets(accountRef: String, references: [String], maxBytes: UInt64) async throws -> [AvatarBytesFfi]
    func clearAvatarCache(accountRef: String) async throws
    /// Fetches one untrusted kind:0 `picture` URL under MDK's dial-safe HTTPS policy, address
    /// pinning and bounded streaming. The app's only way to fetch a profile picture
    /// (`ProfileImageLoader`); it decodes the bytes itself.
    func downloadProfileImage(
        accountRef: String,
        profileAccountIdHex: String,
        url: String,
        maxBytes: UInt64
    ) async throws -> Data
    /// Manage Storage: one profile's retained-attachment figures, largest-first listings and bulk
    /// removals. MDK owns the bytes; these only read and ask it to remove.
    func attachmentStorageUsage(accountRef: String) async throws -> AttachmentStorageUsageFfi
    func attachmentStorageByChat(accountRef: String, limit: UInt32, cursor: ChatStorageCursor?) async throws
        -> ChatStoragePageFfi
    func largestRetainedAttachments(
        accountRef: String, groupIdHex: String?, limit: UInt32, cursor: RetainedAttachmentsCursor?
    ) async throws -> RetainedAttachmentsPageFfi
    func removeChatAttachments(accountRef: String, groupIdHex: String) async throws -> UInt64
    func removeAttachmentsOlderThan(accountRef: String, receivedBefore: UInt64, groupIdHex: String?) async throws
        -> UInt64
    /// A private plaintext copy of one retained attachment for an OS surface (opening a document in
    /// another app). Nil when MDK holds no local copy of that slot. Cancel only through `control`.
    func openAttachmentHandoff(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi,
        control: MediaFileTransferControlFfi
    ) async throws -> AttachmentHandoffFfi?
    /// Deletes a handoff copy. Idempotent; leases are process-wide, not per runtime.
    func releaseAttachmentHandoff(lease: String) async throws
    func getBlockedUsers(accountRef: String) throws -> [BlockedUserFfi]
    func subscribeBlockedUsers(accountRef: String) throws -> BlockListSubscription
    func blockedUsersSnapshot(subscription: BlockListSubscription) -> BlockListSnapshotFfi?
    func nextBlockedUsersSnapshot(subscription: BlockListSubscription) async throws -> BlockListSnapshotFfi?
    func blockUser(accountRef: String, userAccountIdHex: String) async throws
    func unblockUser(accountRef: String, userAccountIdHex: String) async throws
    func quarantinedGroups(accountRef: String) async throws -> [AppQuarantinedGroupFfi]
    func retryHydrateQuarantinedGroup(accountRef: String, groupIdHex: String) async throws -> Bool
    func groupRecoveryStatus(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi
    /// Explicitly requests trusted device-group sibling chat healing for `groupIdHex`. Broadcasts a
    /// read-only probe inside the account's trusted device group and returns the updated recovery
    /// status. Re-read `groupRecoveryStatus` on `GroupStateUpdated`.
    func requestSiblingChatResync(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi
    /// Explicitly confirms a pending pre-grant sibling chat recovery offer
    /// (`.awaitingGrantConfirmation`) and signs/sends its grant.
    func confirmSiblingChatResync(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi
    /// Cancels an active sibling chat recovery episode without discarding the local chat copy.
    func cancelSiblingChatResync(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi
    func historyNotices(accountRef: String) async throws -> [HistoryNoticeFfi]
    func dismissHistoryNotice(accountRef: String, noticeId: String) async throws -> Bool
    /// Groups still fetching history, whether the inbox is, and every history notice (0.15).
    func accountRecoveryStatus(accountRef: String) async throws -> AccountRecoveryStatusFfi
    /// Cancels a leave that became blocked (this account is now the last admin), on this device only.
    func cancelLeave(accountRef: String, groupIdHex: String) async throws

    // Device linking.
    func deviceLinkSnapshot(accountRef: String) async throws -> DeviceLinkSnapshotFfi
    func deviceLinkActivity(accountRef: String) async throws -> [DeviceLinkAttemptFfi]?
    func deviceSecurityStatus(accountRef: String) async throws -> DeviceSecurityStatusFfi
    func startDeviceLink(accountRef: String) async throws -> DeviceLinkSnapshotFfi
    func confirmDeviceLinkMatch(accountRef: String) async throws -> DeviceLinkSnapshotFfi
    func reportDeviceLinkMismatch(accountRef: String) async throws -> DeviceLinkSnapshotFfi
    func cancelDeviceLink(accountRef: String) async throws -> DeviceLinkSnapshotFfi
    func linkDevice(
        accountRef: String, promptId: String, label: String, addToAllChats: Bool, bringHistory: Bool
    ) async throws -> DeviceLinkSnapshotFfi
    func reportDeviceLinkPromptMismatch(accountRef: String, promptId: String) async throws -> DeviceLinkSnapshotFfi
    func declineDeviceLink(accountRef: String, promptId: String) async throws -> DeviceLinkSnapshotFfi
    func dismissDeviceGroupMoveSibling(accountRef: String, moveId: String, slotIdHex: String) async throws
        -> DeviceLinkSnapshotFfi
    func resetDeviceGroupForRepair(accountRef: String) async throws -> DeviceLinkSnapshotFfi
    func linkedDevices(accountRef: String) async throws -> [LinkedDeviceFfi]
    func renameLinkedDevice(accountRef: String, slotIdHex: String, label: String) async throws
    func updateLinkedDeviceSettings(
        accountRef: String, slotIdHex: String, addToAllChats: Bool?, bringHistory: Bool?, keepWhileInactive: Bool?
    ) async throws
    func removeLinkedDevice(accountRef: String, slotIdHex: String) async throws
    func chatsClosedToLinkedDevices(accountRef: String) async throws -> [ChatClosedToLinkedDevicesFfi]
    func removedDeviceLeftoverChats(accountRef: String) async throws -> UInt32
    func keyPackageRefreshOverdue(accountRef: String) async throws -> Bool
    func unrecognizedSignIns(accountRef: String) async throws -> [UnrecognizedSignInFfi]
    func checkSignIns(accountRef: String) async throws -> [UnrecognizedSignInFfi]
    func answerSignIn(accountRef: String, slotIdHex: String, response: SignInResponseFfi) async throws
    func startFresh(accountRef: String) async throws
    func startedFresh(accountRef: String) async throws -> Bool
    func compromiseWarning(accountRef: String) async throws -> [CompromiseWarningItemFfi]
    func dismissCompromiseWarning(accountRef: String) async throws
    func peerPqKeyAlerts(accountRef: String) async throws -> [PeerPqKeyAlertFfi]
    func confirmPeerPqKey(
        accountRef: String, peerAccountIdHex: String, observedPqKeyHashHex: String?
    ) async throws
    func dismissPeerPqKeyAlert(
        accountRef: String, peerAccountIdHex: String, observedPqKeyHashHex: String?
    ) async throws
    func dismissReinitSuccessorNotice(accountRef: String, groupIdHex: String) async throws
    /// Publishes a fresh KeyPackage for this device; linking needs one after a device-group reset.
    func rotateKeyPackage(accountRef: String) async throws -> UInt64
    /// What turning on account-devices in the group waits on, so linked devices can join.
    func accountDevicesActivation(accountRef: String, groupIdHex: String) async throws -> AccountDevicesReadinessFfi
    /// Turns account-devices on, for good, in one admin commit. A group change: run it through
    /// `GroupChangeAdvisoryRetry`.
    func enableAccountDevices(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi
    /// Each held chat's history from another of the account's devices: receiving, or imported.
    func chatHistoryImports(accountRef: String) async throws -> [ChatHistoryImportFfi]
    /// Signs out, leaves what the account's other devices can't take this device out of, deletes
    /// its KeyPackage slot and wipes it. With linked devices it first hands its removal to them
    /// (about 30 seconds).
    func signOutAndWipe(accountRef: String) async throws -> WipeOutcomeFfi
    /// One custom-emoji reaction's encrypted artwork as an attachment source slot, or nil.
    func reactionAttachment(
        accountRef: String, groupIdHex: String, reactionMessageIdHex: String
    ) async throws -> AttachmentEntryFfi?
    /// Verified public events a message references (`note`, `nevent`, `naddr`), as MDK holds them
    /// now: no network, at most 16 references, one result each in input order. A cold call may
    /// open the account's encrypted cache, so call it off the main actor.
    func cachedPublicEventPreviews(accountRef: String, references: [String]) throws -> [PublicEventPreviewFfi]
    /// Fetches one referenced public event from relays when it is missing or stale, then returns
    /// its local state. Queries the reference's relay hints, so only on the viewer's opt-in.
    func resolvePublicEventPreview(accountRef: String, reference: String) async throws -> PublicEventPreviewFfi
    /// Sonar sticker packs (kind 30031) from MDK's encrypted local projection. A synchronous
    /// storage read: call it off the main actor.
    func stickerPacks(accountRef: String, installedOnly: Bool, search: String?, limit: UInt32?) throws
        -> [StickerPackFfi]
    /// Refreshes discoverable packs and the account's public installed list from relays.
    func syncStickerPacks(accountRef: String) async throws -> StickerSyncResultFfi
    /// Fetches a pack by Sonar link, coordinate or `naddr` into local storage without installing it.
    func fetchStickerPack(accountRef: String, input: String) async throws -> StickerPackFfi
    func installStickerPack(accountRef: String, input: String) async throws -> StickerPackFfi
    func uninstallStickerPack(accountRef: String, input: String) async throws
    /// Downloads and validates one sticker image from the public URL its pack names, which reveals
    /// this device's IP address to that server. MDK keeps no copy.
    func fetchStickerAsset(accountRef: String, stickerRef: StickerRefFfi) async throws -> StickerAssetFfi
    /// Sends a sticker; `messageTags` carries a reply's `e`/`q` rows (empty for none). A second
    /// `sticker` or an `imeta` row is refused (MarmotKit 0.17.0).
    func sendTaggedSticker(
        accountRef: String, groupIdHex: String, stickerRef: StickerRefFfi, messageTags: [[String]]
    ) async throws -> SendSummaryFfi
    /// The canonical Sonar viewer link for a pack, built locally with up to eight relay hints.
    /// No network work (MarmotKit 0.17.0).
    func stickerPackShareLink(accountRef: String, coordinate: String) throws -> String
    /// NIP-51 emoji sets (kind 30030). Stored-set reads are local; `syncEmojiSets` and
    /// `fetchEmojiSet` contact relays (text only); asset and install calls download from the hosts
    /// a set's author chose, revealing this device's IP address to them.
    func emojiSet(accountRef: String, coordinate: String) async throws -> EmojiSetFfi?
    func emojiSets(accountRef: String, installedOnly: Bool, search: String?, limit: UInt32?) async throws
        -> [EmojiSetFfi]
    func syncEmojiSets(accountRef: String, search: String?) async throws -> EmojiSetSyncResultFfi
    func fetchEmojiSet(accountRef: String, input: String) async throws -> EmojiSetFfi
    func fetchEmojiSetAsset(
        accountRef: String, coordinate: String, expectedEventIdHex: String, shortcode: String
    ) async throws -> EmojiSetAssetFfi
    func fetchEmojiSetCover(accountRef: String, coordinate: String, expectedEventIdHex: String) async throws
        -> EmojiSetCoverFfi
    func installEmojiSet(
        accountRef: String, coordinate: String, expectedEventIdHex: String, control: EmojiSetInstallControlFfi
    ) async throws -> EmojiSetInstallResultFfi
    func uninstallEmojiSet(accountRef: String, coordinate: String) async throws -> Bool
    /// The account's own kind-10030 emoji list and the sets it points to. Text only.
    func userEmojiList(accountRef: String) async throws -> UserEmojiListFfi
    func installedCustomEmoji(accountRef: String) async throws -> [InstalledCustomEmojiFfi]
    func readInstalledCustomEmoji(accountRef: String, coordinate: String, shortcode: String) async throws
        -> InstalledCustomEmojiAssetFfi
    /// A kind-9 carrying `attachments` plus application tags, e.g. NIP-30 `emoji` tags naming them.
    func sendTaggedMedia(
        accountRef: String, groupIdHex: String, attachments: [MediaAttachmentReferenceFfi], caption: String?,
        tags: [[String]]
    ) async throws -> SendSummaryFfi
    /// A kind-7 whose content is `:shortcode:`, carrying its image as an attachment named by `tags`.
    func reactWithMedia(
        accountRef: String, groupIdHex: String, targetMessageId: String, emoji: String, tags: [[String]],
        attachments: [MediaAttachmentReferenceFfi]
    ) async throws -> SendSummaryFfi
    func subscribeEvents() -> EventsSubscription
    func nextEvent(subscription: EventsSubscription) async throws -> MarmotEventFfi?
    func confirmGroupRejoin(
        accountRef: String, welcomeIdHex: String, localStateToken: String
    ) async throws -> GroupRecoveryStatusFfi
    func declineGroupRejoin(accountRef: String, welcomeIdHex: String) async throws
    func reportMessage(
        accountRef: String,
        groupIdHex: String,
        messageId: String,
        reason: ReportReasonFfi,
        explanation: String
    ) async throws -> SendSummaryFfi
    /// True when this build installed a valid White Noise moderation-report destination.
    func moderationReportingAvailable() -> Bool
    /// A private report to the White Noise team (NIP-56, NIP-59 gift-wrapped). Additive to the
    /// in-group `reportMessage`; MDK sends only the reported key, the reason and the explanation.
    func submitModerationReport(
        accountRef: String,
        reportedPubkey: String,
        reason: ReportReasonFfi,
        explanation: String,
        origin: ModerationReportOriginFfi
    ) async throws -> ModerationReportOutcomeFfi
    func contentReports(
        accountRef: String, groupIdHex: String, messageId: String?, after: String?, limit: UInt32
    ) throws -> ContentReportPageFfi
    func dismissReports(
        accountRef: String, groupIdHex: String, reportIds: [String], explanation: String
    ) async throws -> SendSummaryFfi
    func reportedMessage(accountRef: String, groupIdHex: String, messageId: String) throws
        -> TimelineMessageRecordFfi?
    func forgetGroupLocal(accountRef: String, groupIdHex: String) async throws -> Bool
    func onboardingRecoveryRequired(accountRef: String) throws -> Bool
    func onboardingSnapshot(accountRef: String) throws -> OnboardingSnapshotFfi?
    func subscribeOnboarding(accountRef: String) throws -> OnboardingSubscription
    func onboardingSubscriptionSnapshot(subscription: OnboardingSubscription) -> OnboardingSnapshotFfi
    func nextOnboardingSnapshot(subscription: OnboardingSubscription) async throws -> OnboardingSnapshotFfi?
    func runOnboarding(accountRef: String) async throws -> OnboardingSnapshotFfi
    func retryOnboardingStep(accountRef: String, step: OnboardingStepFfi) async throws -> OnboardingSnapshotFfi
    func continueOnboardingWithout(accountRef: String, step: OnboardingStepFfi) async throws -> OnboardingSnapshotFfi
    func approveOnboardingRepair(accountRef: String, revision: UInt64) async throws -> OnboardingSnapshotFfi
    func acknowledgeOnboardingSingleDevice(accountRef: String, revision: UInt64) async throws -> OnboardingSnapshotFfi
    func cancelOnboardingRepair(accountRef: String) async throws -> OnboardingSnapshotFfi
    func cancelOnboarding(accountRef: String) async throws
    func recoverOnboarding(accountRef: String, acknowledgeLatestOnlyEvidence: Bool) async throws -> String
    func proposeOnboardingProfile(accountRef: String, profile: UserProfileMetadataFfi) async throws
        -> OnboardingSnapshotFfi
    func proposeOnboardingFollows(accountRef: String, follows: [String]) async throws -> OnboardingSnapshotFfi
    func proposeOnboardingRelays(
        accountRef: String,
        step: OnboardingStepFfi,
        readRelays: [String],
        writeRelays: [String]
    ) async throws -> OnboardingSnapshotFfi
    func proposeOnboardingRecommendedRelays(accountRef: String, step: OnboardingStepFfi) async throws
        -> OnboardingSnapshotFfi
    func setOnboardingDiscoveryRelays(accountRef: String, discoveryRelays: [String]) async throws
        -> OnboardingSnapshotFfi
    func deleteAllLocalData() async throws
    func removeAccount(accountRef: String) async throws
    func setAccountInboxRelays(accountRef: String, relays: [String], bootstrapRelays: [String]) async throws
        -> AccountRelayListsFfi
    func setAccountNip65Relays(accountRef: String, relays: [String], bootstrapRelays: [String]) async throws
        -> AccountRelayListsFfi
    /// Creates the group with the members MDK can reach (MarmotKit 0.17.0). `groupIdHex` is nil when
    /// a nonempty roster had nobody available, and nothing was created; `memberOutcomes` names every
    /// requested account either way. Read it through `MemberResolutionReport`.
    ///
    /// The options are written into the group's first MLS state and Welcome, so the members never
    /// see the group without them and no follow-up commit is made:
    /// - `initialImage`: MDK uploads it as the encrypted group-image component.
    /// - `disappearingMessageSecs`: nonzero makes the retention component a founding capability
    ///   requirement, so a member whose app lacks it is left out and reported as
    ///   `incompatibleKeyPackage` in `memberOutcomes` rather than joining without the timer.
    /// - `initialAdmins`: founding member references granted admin rights in the initial Welcome
    ///   alongside the creator.
    func createGroupWithOptions(
        accountRef: String,
        name: String,
        memberRefs: [String],
        options: CreateGroupOptionsFfi
    ) async throws -> GroupCreationResultFfi
    /// Reuse this account's direct chat with the peer, or create one with both accounts as
    /// founding admins (MarmotKit 0.16.0). Retry-safe: a retry after a cancellation, lost
    /// response or error reuses the same group.
    func startDirectConversation(accountRef: String, peerAccountId: String) async throws -> String
    func acceptGroupInvite(accountRef: String, groupIdHex: String) async throws -> AppGroupRecordFfi
    func declineGroupInvite(accountRef: String, groupIdHex: String) async throws -> GroupInviteDeclineResultFfi
    func groupDetails(accountRef: String, groupIdHex: String) async throws -> GroupDetailsFfi
    /// Who is in each of these groups and who their admins are, in the order asked. All of them or none; the app
    /// reads through `GroupMemberIds`, which knows the limits.
    func groupMemberIdsPage(accountRef: String, groupIdsHex: [String]) async throws -> [AppGroupMemberIdsFfi]
    func groupManagementState(accountRef: String, groupIdHex: String) async throws -> GroupManagementStateFfi
    /// `groupDetails` and `groupManagementState` of the same moment. Each of the two reads the whole group, so ask
    /// for both like this. The details name the encryption state too.
    func groupConversationSnapshot(accountRef: String, groupIdHex: String) async throws -> GroupConversationSnapshotFfi
    /// Invites the members MDK can reach (MarmotKit 0.17.0). `invite.summary` is nil when nobody was
    /// available and no commit was made; `invite.memberOutcomes` names every requested account.
    func inviteMembersDetailed(accountRef: String, groupIdHex: String, memberRefs: [String]) async throws
        -> GroupInviteResultFfi
    func leaveGroup(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi
    func promoteAdminDetailed(accountRef: String, groupIdHex: String, memberRef: String) async throws
        -> GroupMutationResultFfi
    func demoteAdminDetailed(accountRef: String, groupIdHex: String, memberRef: String) async throws
        -> GroupMutationResultFfi
    func removeMembersDetailed(accountRef: String, groupIdHex: String, memberRefs: [String]) async throws
        -> GroupMutationResultFfi
    func selfDemoteAdminDetailed(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi
    /// Installs the lifecycle component a group needs before it can be disbanded, in one admin
    /// commit. Required once per group, when `canEnableDisbanding` is set and `canDisband` is not.
    func enableGroupDisbanding(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi
    /// Durably accepts an irreversible request to end the group for everyone. Completion arrives
    /// through ordinary group-state updates, not through this call's return.
    func disbandGroup(accountRef: String, groupIdHex: String) async throws -> DisbandRequestFfi
    /// Clears a `failed` disband request once the user has seen it. `false` means there was no
    /// failure left to clear.
    func acknowledgeDisbandFailure(accountRef: String, groupIdHex: String) async throws -> Bool
    /// Runs a bounded, targeted history catch-up for a single group's routes (mdk#2283), bypassing
    /// per-route recovery backoff for that group alone. Call after `GroupCatchingUp`: if this
    /// returns `.caughtUp` or `.notBehind`, retry the group change once before prompting to call
    /// `acknowledgeGroupCatchingUp`.
    func catchUpGroup(accountRef: String, groupIdHex: String, maxWaitMs: UInt32?) async throws
        -> GroupCatchUpOutcomeFfi
    /// Admits one group-change attempt after the user accepts a `GroupCatchingUp` refusal. Not
    /// persisted; `false` means the group is no longer catching up, and retrying is still correct.
    func acknowledgeGroupCatchingUp(accountRef: String, groupIdHex: String) async throws -> Bool
    /// Admits one group-change attempt after the user accepts a `GroupCommitUndelivered` refusal.
    /// Not persisted; `false` means no relay is owed the last change any more.
    func acknowledgeGroupCommitUndelivered(accountRef: String, groupIdHex: String) async throws -> Bool
    func setGroupArchived(accountRef: String, groupIdHex: String, archived: Bool) async throws -> AppGroupRecordFfi
    func updateGroupAvatarUrl(accountRef: String, groupIdHex: String, url: String?, dim: String?, thumbhash: String?)
        async throws -> SendSummaryFfi
    func updateGroupImage(accountRef: String, groupIdHex: String, plaintext: Data, mediaType: String) async throws
        -> SendSummaryFfi
    func clearGroupImage(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi
    func updateGroupProfile(accountRef: String, groupIdHex: String, name: String?, description: String?) async throws
        -> SendSummaryFfi
    func openChatListWindow(accountRef: String, view: ChatListViewFfi, initialRows: UInt32?) async throws
        -> ChatListWindowSubscription
    /// Every chat id in `view`, in display order, including chats beyond any open window.
    func chatListIds(accountRef: String, view: ChatListViewFfi) async throws -> [String]
    /// The subset of `groupIds` still in `view`, in the caller's order; never adds a chat.
    func revalidateChatListIds(accountRef: String, view: ChatListViewFfi, groupIds: [String]) async throws
        -> [String]
    /// A live window over the chats `query` matches. Refuses a `MessageText` node
    /// (`InvalidChatListQuery(.messageTextInWindow)`).
    func openChatListQueryWindow(accountRef: String, query: ChatListViewQueryFfi, initialRows: UInt32?) async throws
        -> ChatListWindowSubscription
    /// Every chat id `query` matches, in display order. Fails with `ChatPresentationNotReady`, never a
    /// partial list, while the presentation a text node reads is still being prepared.
    func chatListQueryIds(accountRef: String, query: ChatListViewQueryFfi) async throws -> [String]
    /// The subset of `groupIds` still matching `query`, in the caller's order; never adds a chat.
    func revalidateChatListQueryIds(accountRef: String, query: ChatListViewQueryFfi, groupIds: [String])
        async throws -> [String]
    func chatListWindowSnapshot(subscription: ChatListWindowSubscription) -> ChatListWindowSnapshotFfi?
    func nextChatListWindowSnapshot(subscription: ChatListWindowSubscription) async throws -> ChatListWindowSnapshotFfi?
    func openPresentedChatList(accountRef: String, includeArchived: Bool) async throws
        -> PresentedChatListSubscription
    func presentedChatListSubscriptionSnapshot(subscription: PresentedChatListSubscription)
        -> PresentedChatListUpdateFfi?
    func nextPresentedChatListUpdate(subscription: PresentedChatListSubscription) async throws
        -> PresentedChatListUpdateFfi?
    func presentedChatList(accountRef: String, includeArchived: Bool) async throws -> PresentedChatListSnapshotFfi
    func presentedChatListRow(accountRef: String, groupIdHex: String) async throws -> PresentedChatRowFfi?
    /// One-shot read of an account's chat-list projection.
    func chatList(accountRef: String, includeArchived: Bool) throws -> [ChatListRowFfi]
    func subscribeNotifications() async throws -> NotificationsSubscription
    /// The one MarmotRuntime call that is not a local DB read: it traverses the searcher's web of
    /// trust over relays and streams matches as each radius resolves. Note the parameter is an
    /// `accountIdHex`, not the `accountRef` every neighbouring call takes.
    func searchUsers(accountIdHex: String, query: String, radiusStart: UInt8, radiusEnd: UInt8) async throws
        -> UserSearchSubscription
    func timelineMessages(accountRef: String, query: TimelineMessageQueryFfi) throws -> TimelinePageFfi
    func messageEditHistory(
        accountRef: String,
        groupIdHex: String,
        targetMessageIdHex: String,
        beforeEditedAt: UInt64?,
        beforeMessageIdHex: String?,
        limit: UInt32
    ) throws -> TimelineEditHistoryPageFfi
    func openConversationWindow(
        accountRef: String,
        groupIdHex: String,
        mode: ConversationOpenModeFfi,
        messageIdHex: String?,
        initialRows: UInt32?,
        timeoutMs: UInt32
    ) async throws -> ConversationWindowSubscription
    func conversationWindowSnapshot(subscription: ConversationWindowSubscription) -> ConversationWindowSnapshotFfi?
    func nextConversationWindowSnapshot(subscription: ConversationWindowSubscription) async throws
        -> ConversationWindowSnapshotFfi?
    func cancelConversationWindow(subscription: ConversationWindowSubscription) async
    func markTimelineMessageRead(accountRef: String, groupIdHex: String, messageIdHex: String) throws -> ChatListRowFfi?
    func messageDrafts(accountRef: String) throws -> [MessageDraftSummaryFfi]
    func messageDraft(accountRef: String, groupIdHex: String) throws -> MessageDraftFfi?
    func selectedMessageDraft(accountRef: String, groupIdHex: String) throws -> SelectedMessageDraftFfi
    func messageDraftAttachmentIfRevision(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        attachmentId: String
    ) throws -> Data?
    /// Keeps every attachment the draft holds that `mediaAttachments` does not name; remove one with
    /// `.removed(id:)`. `.retained(id:)` keeps a held body without copying it again.
    func saveMessageDraftInputsIfRevision(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        content: String,
        replyToMessageIdHex: String?,
        mediaAttachments: [MessageDraftAttachmentInputFfi]
    ) throws -> SelectedMessageDraftFfi
    /// Copies a host file into the account's encrypted media store as a file-backed draft
    /// attachment. A draft cleared or sent during the copy discards it with
    /// `MessageDraftRevisionConflict`. Cancel only through `control`.
    func stageMessageDraftAttachmentFile(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        request: MessageDraftAttachmentFileRequestFfi,
        control: MediaFileTransferControlFfi
    ) async throws -> SelectedMessageDraftFfi
    /// A private plaintext copy of one draft attachment, inline or file-backed, released with
    /// `releaseAttachmentHandoff`. Nil when the draft holds no such attachment.
    func openMessageDraftAttachmentHandoff(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        attachmentId: String,
        control: MediaFileTransferControlFfi
    ) async throws -> AttachmentHandoffFfi?
    func clearMessageDraftIfRevision(accountRef: String, revision: MessageDraftRevisionFfi) throws
        -> SelectedMessageDraftFfi
    func downloadMedia(
        accountRef: String,
        groupIdHex: String,
        messageIdHex: String,
        reference: MediaAttachmentReferenceFfi
    ) async throws -> MediaDownloadResultFfi
    func uploadMedia(accountRef: String, groupIdHex: String, request: MediaUploadRequestFfi) async throws
        -> MediaUploadResultFfi
    func uploadMediaWithClientToken(
        accountRef: String,
        groupIdHex: String,
        request: MediaUploadRequestFfi,
        clientToken: String
    ) async throws -> MediaUploadSubmissionFfi
    /// File-backed `uploadMediaWithClientToken`: MDK copies each source file into its encrypted
    /// store with bounded buffers, so a large attachment never crosses the FFI as one byte array.
    /// Cancel only through `control`.
    func uploadMediaFilesWithClientToken(
        accountRef: String,
        groupIdHex: String,
        request: MediaFileUploadRequestFfi,
        control: MediaFileTransferControlFfi,
        clientToken: String
    ) async throws -> MediaUploadSubmissionFfi
    func sendTextWithClientToken(accountRef: String, groupIdHex: String, text: String, clientToken: String) async throws
        -> LocalSendAcceptanceFfi
    func replyToMessageWithClientToken(
        accountRef: String,
        groupIdHex: String,
        targetMessageId: String,
        text: String,
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi
    /// Durably admits an app-defined event, such as an answer or a control for an agent (kind
    /// 1202). The same token after a restart returns the same event and sends nothing.
    func sendCustomEventWithClientToken(
        accountRef: String,
        groupIdHex: String,
        kind: UInt64,
        tags: [[String]],
        content: String,
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi
    /// Durably admits an app-defined event that only `members` (64-char hex account pubkeys,
    /// including the sender) may receive. Right before encrypting, MDK checks the member accounts
    /// present in the selected encryption epoch; if an unlisted account is present, the event is
    /// not sent and `localSendStatus` settles to `.refusedNewMembers`.
    func sendCustomEventToMembersWithClientToken(
        accountRef: String,
        groupIdHex: String,
        kind: UInt64,
        tags: [[String]],
        content: String,
        members: [String],
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi
    func sendMessageDraftWithClientToken(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        attachments: [MediaAttachmentReferenceFfi],
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi
    func localSendStatus(accountRef: String, groupIdHex: String, clientToken: String) throws -> LocalSendStatusFfi?
    func retryGroupConvergence(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi
    func reactToMessage(accountRef: String, groupIdHex: String, targetMessageId: String, emoji: String) async throws
        -> SendSummaryFfi
    func unreactFromMessage(accountRef: String, groupIdHex: String, targetMessageId: String) async throws
        -> SendSummaryFfi
    /// Creates a poll; `messageTags` carries a reply's `e`/`q` rows (empty for none). Context may
    /// not hold `imeta`, `option`, `polltype`, `endsAt` or `response` rows (MarmotKit 0.17.0).
    func createTaggedPoll(
        accountRef: String,
        groupIdHex: String,
        question: String,
        options: [String],
        pollType: PollTypeFfi,
        endsAt: UInt64?,
        messageTags: [[String]]
    ) async throws -> SendSummaryFfi
    /// Removes a failed own send from this device and publishes nothing (MarmotKit 0.17.0).
    func discardFailedSend(accountRef: String, groupIdHex: String, messageIdHex: String) async throws
        -> DiscardFailedSendResultFfi
    func castPollVote(accountRef: String, groupIdHex: String, pollEventId: String, optionIds: [String]) async throws
        -> SendSummaryFfi
    /// One page of a poll's voters and their effective selections, ordered by
    /// `(votedAt, voterAccountIdHex)`. A synchronous local read: call it off the main thread.
    func pollVotes(
        accountRef: String,
        groupIdHex: String,
        pollEventId: String,
        afterVotedAt: UInt64?,
        afterVoterAccountIdHex: String?,
        limit: UInt32
    ) throws -> PollVotePageFfi
    /// Every effective reaction on one message, one entry per sender and emoji. A synchronous
    /// local read: call it off the main thread.
    func messageReactions(accountRef: String, groupIdHex: String, messageIdHex: String) throws
        -> [TimelineUserReactionFfi]
    func deleteMessage(accountRef: String, groupIdHex: String, targetMessageId: String) async throws -> SendSummaryFfi
    func editMessage(accountRef: String, groupIdHex: String, targetMessageId: String, content: String) async throws
        -> SendSummaryFfi
    func parseMarkdown(text: String) -> MarkdownDocumentFfi
    func subscribeAccountAttention() async throws -> AccountAttentionSubscription
    func accountAttentionSnapshot(subscription: AccountAttentionSubscription) -> AccountAttentionSnapshotFfi?
    func nextAccountAttentionSnapshot(subscription: AccountAttentionSubscription) async throws
        -> AccountAttentionSnapshotFfi?
    func signOut(accountRef: String, deleteKeyPackages: Bool) async throws -> SignOutOutcomeFfi
    func signInAccount(accountRef: String) async throws -> AccountSummaryFfi
    func revealNsec(accountRef: String) throws -> String
    func exportEncryptedSecretKey(accountRef: String, passphrase: String) throws -> String
    func deleteGroupLocal(accountRef: String, groupIdHex: String) async throws -> Bool
    func updateMessageRetention(accountRef: String, groupIdHex: String, disappearingMessageSecs: UInt64) async throws
        -> SendSummaryFfi
    func sweepExpiredRetention(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepReportFfi
    func nextRetentionSweepDue(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepDueFfi
    func setChatManuallyUnread(accountRef: String, groupIdHex: String, manuallyUnread: Bool) throws -> ChatListRowFfi?
    func chatNotificationSettings(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi
    func setChatMuted(accountRef: String, groupIdHex: String, mutedUntilMs: Int64?) throws
        -> ChatNotificationSettingsFfi
    func clearChatMuted(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi
    func setChatNotificationMode(accountRef: String, groupIdHex: String, mode: ChatNotificationModeFfi) throws
        -> ChatNotificationSettingsFfi
    /// Pins or unpins one chat in the account-device's pinned section. A newly pinned chat enters
    /// at the top; the result is the complete pinned order, and the chat-list projections publish
    /// the reordered rows on their own.
    func setChatPinned(accountRef: String, groupIdHex: String, pinned: Bool) throws -> ChatPinStateFfi
    func recordHostPerformance(
        operation: HostPerformanceOperationFfi,
        durationMs: UInt64,
        outcome: HostPerformanceOutcomeFfi
    )
}

/// MarmotKit's own `Marmot`, opened the way White Noise needs it. A call that `MarmotRuntime` spells as
/// MarmotKit does is answered by `Marmot` itself; only what the app asks for differently is here.
///
/// The Rust object behind it is Send + Sync and the stored properties never change, so it is safe to
/// share across threads.
nonisolated final class MarmotClient: Marmot, MarmotRuntime, @unchecked Sendable {
    static let seedRelays: [String] = [
        "wss://relay.eu.whitenoise.chat",
        "wss://relay.us.whitenoise.chat",
    ]

    /// General-purpose relays added to new accounts' NIP-65 (kind 10002) lists. White Noise
    /// relays accept only the event kinds White Noise needs, so other Nostr clients need these
    /// to publish and read the account's other events.
    static let generalPurposeRelays: [String] = [
        "wss://nos.lol",
        "wss://relay.primal.net",
        "wss://whitenoise.nostrdev.com",
    ]

    /// NIP-65 defaults for new accounts and onboarding relay repairs. The inbox (kind 10050)
    /// list keeps `seedRelays`, passed separately as `inboxRelays`.
    static let accountRelays: [String] = seedRelays + generalPurposeRelays

    let storageRootPath: String
    let deviceGroupsEnabled = true

    convenience init() throws {
        try self.init(rootPath: MarmotStorageRoot.resolve(), relayUrls: Self.seedRelays)
    }

    static func defaultStorageRootPath() -> String {
        MarmotStorageRoot.expectedPath()
    }

    init(
        rootPath: String,
        relayUrls: [String],
        cursorPersistence: CursorPersistenceFfi = .advance
    ) throws {
        let options = MarmotOptions(
            cursorPersistence: cursorPersistence,
            clientName: "whitenoise",
            // With `clientName`, fills this Mac's entry on the account's Devices list.
            devicePlatform: "macOS",
            attachmentAcquisitionMode: .hostManaged,
            // Kept on, as on iOS: MDK's background acquisition of public avatar URLs is what
            // fills the retained assets chat rows, the conversation header and identity sidecars
            // draw (`AvatarAssetStore`). An asset never falls back to a URL download.
            disablePublicAvatarAcquisition: false,
            // White Noise's deployment keeps the keychain service existing installs
            // already use (`com.marmot.whitenoise`); never substitute the neutral one.
            // A staging build keeps the same deployment under its own keychain service.
            deployment: AppFlavor.current.marmotDeployment()
        )
        let opened = try Marmot.newWithConfiguration(rootPath: rootPath, relayUrls: relayUrls, options: options)
        storageRootPath = rootPath
        // MarmotKit's constructors return a plain `Marmot`. This one takes a handle of its own to the same
        // Rust object, which stays open until the last handle is gone.
        super.init(unsafeFromRawPointer: opened.uniffiClonePointer())
        // Installed after construction rather than through `MarmotOptions`: MDK rejects an
        // invalid destination whole, and a bad build setting must hide the report-to-White-Noise
        // options, never stop the runtime from opening.
        if let moderationReportConfig = ModerationReportBuildConfig.current() {
            do {
                try configureModerationReporting(config: moderationReportConfig.ffi)
            } catch {
                marmotClientLogger.error(
                    "Failed to configure moderation reporting: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
        }
    }

    @available(*, unavailable)
    required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
        fatalError("Open it with init(rootPath:relayUrls:cursorPersistence:)")
    }

    func createIdentityWithInitialProfile(
        profile: UserProfileMetadataFfi, defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> IdentityCreationResultFfi {
        try await super.createIdentityWithInitialProfile(
            profile: profile, defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays,
            inboxRelays: inboxRelays)
    }

    func login(
        identity: String, defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> AccountSummaryFfi {
        try await super.login(
            identity: identity, defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays,
            inboxRelays: inboxRelays)
    }

    func nip46New(configJson: String) throws -> any Nip46SessionHandle {
        LiveNip46SessionHandle(rawSession: try super.nip46New(configJson: configJson))
    }

    func beginNip46Onboarding(
        session: any Nip46SessionHandle,
        options: OnboardingOptionsFfi
    ) async throws -> OnboardingSnapshotFfi {
        guard let liveSession = session as? LiveNip46SessionHandle else {
            throw MarmotKitError.ExternalSignerMismatch
        }
        return try await super.beginNip46Onboarding(session: liveSession.rawSession, options: options)
    }

    func nip46Login(
        session: any Nip46SessionHandle,
        defaultRelays: [String],
        bootstrapRelays: [String],
        inboxRelays: [String]
    ) async throws -> AccountSummaryFfi {
        guard let liveSession = session as? LiveNip46SessionHandle else {
            throw MarmotKitError.ExternalSignerMismatch
        }
        return try await super.nip46Login(
            session: liveSession.rawSession,
            defaultRelays: defaultRelays,
            bootstrapRelays: bootstrapRelays,
            inboxRelays: inboxRelays
        )
    }

    func nip46Register(accountRef: String, session: any Nip46SessionHandle) async throws {
        guard let liveSession = session as? LiveNip46SessionHandle else {
            throw MarmotKitError.ExternalSignerMismatch
        }
        try await super.nip46Register(accountRef: accountRef, session: liveSession.rawSession)
    }

    func nip46Replace(current: any Nip46SessionHandle, replacement: any Nip46SessionHandle) async throws {
        guard let liveCurrent = current as? LiveNip46SessionHandle,
            let liveReplacement = replacement as? LiveNip46SessionHandle
        else {
            throw MarmotKitError.ExternalSignerMismatch
        }
        try await super.nip46Replace(current: liveCurrent.rawSession, replacement: liveReplacement.rawSession)
    }

    func nip46Resume(accountRef: String) async throws -> any Nip46SessionHandle {
        LiveNip46SessionHandle(rawSession: try await super.nip46Resume(accountRef: accountRef))
    }

    func nextAttachmentTransferSnapshot(subscription: AttachmentTransferSubscription) async throws
        -> AttachmentTransferSnapshotFfi?
    {
        try await subscription.nextCancellable()
    }

    func cancelAttachmentTransfers(subscription: AttachmentTransferSubscription) {
        subscription.cancel()
    }

    func blockedUsersSnapshot(subscription: BlockListSubscription) -> BlockListSnapshotFfi? {
        subscription.snapshot()
    }

    func nextBlockedUsersSnapshot(subscription: BlockListSubscription) async throws -> BlockListSnapshotFfi? {
        try await subscription.nextCancellable()
    }

    func nextEvent(subscription: EventsSubscription) async throws -> MarmotEventFfi? {
        try await subscription.nextCancellable()
    }

    func onboardingSubscriptionSnapshot(subscription: OnboardingSubscription) -> OnboardingSnapshotFfi {
        subscription.snapshot()
    }

    func nextOnboardingSnapshot(subscription: OnboardingSubscription) async throws -> OnboardingSnapshotFfi? {
        try await subscription.nextCancellable()
    }

    func deleteAllLocalData() async throws {
        try await Self.deleteAllLocalData(
            shutdown: { await shutdown() },
            rootPath: storageRootPath
        )
    }

    static func deleteAllLocalData(
        purgeAccountKeychain: () throws -> Void = { try MarmotAccountKeychain.purgeAllAccountKeys() },
        shutdown: () async -> Void,
        rootPath: String,
        fileManager: FileManager = .default
    ) async throws {
        try purgeAccountKeychain()
        await shutdown()

        do {
            if fileManager.fileExists(atPath: rootPath) {
                try fileManager.removeItem(atPath: rootPath)
            }
            try fileManager.createDirectory(atPath: rootPath, withIntermediateDirectories: true)
        } catch {
            // Keychain credentials are already gone and the runtime has already shut down. Mark
            // the error so callers never attempt to revive this invalidated client.
            throw MarmotLocalDataDeletionError.runtimeInvalidated(underlying: error)
        }
    }

    func chatListWindowSnapshot(subscription: ChatListWindowSubscription) -> ChatListWindowSnapshotFfi? {
        subscription.snapshot()
    }

    func nextChatListWindowSnapshot(subscription: ChatListWindowSubscription) async throws
        -> ChatListWindowSnapshotFfi?
    {
        try await subscription.nextCancellable()
    }

    func presentedChatListSubscriptionSnapshot(subscription: PresentedChatListSubscription)
        -> PresentedChatListUpdateFfi?
    {
        subscription.snapshot()
    }

    func nextPresentedChatListUpdate(subscription: PresentedChatListSubscription) async throws
        -> PresentedChatListUpdateFfi?
    {
        try await subscription.nextCancellable()
    }

    func conversationWindowSnapshot(subscription: ConversationWindowSubscription) -> ConversationWindowSnapshotFfi? {
        subscription.snapshot()
    }

    func nextConversationWindowSnapshot(subscription: ConversationWindowSubscription) async throws
        -> ConversationWindowSnapshotFfi?
    {
        try await subscription.nextCancellable()
    }

    func cancelConversationWindow(subscription: ConversationWindowSubscription) async {
        await subscription.cancel()
    }

    func accountAttentionSnapshot(subscription: AccountAttentionSubscription) -> AccountAttentionSnapshotFfi? {
        subscription.snapshot()
    }

    func nextAccountAttentionSnapshot(subscription: AccountAttentionSubscription) async throws
        -> AccountAttentionSnapshotFfi?
    {
        try await subscription.nextCancellable()
    }
}

nonisolated enum MarmotLocalDataDeletionError: LocalizedError {
    case runtimeInvalidated(underlying: Error)

    var errorDescription: String? {
        switch self {
        case .runtimeInvalidated(let error):
            error.localizedDescription
        }
    }
}

nonisolated enum MarmotAccountKeychainPurgeError: LocalizedError, Equatable {
    case deleteFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .deleteFailed(let status):
            return String(
                format: L10n.string("Unable to delete Marmot account keys from Keychain (%@)."), String(status))
        }
    }
}

nonisolated enum MarmotAccountKeychain {
    private static let service = AppFlavor.current.marmotKeychainService

    /// One `SecItemDelete` call removes one login-keychain item on macOS, however many match, so
    /// this repeats it until the keychain says none is left.
    static func purgeAllAccountKeys(delete: (CFDictionary) -> OSStatus = SecItemDelete) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        var status: OSStatus
        repeat { status = delete(query as CFDictionary) } while status == errSecSuccess
        guard status == errSecItemNotFound else {
            throw MarmotAccountKeychainPurgeError.deleteFailed(status)
        }
    }
}

enum MarmotStorageRootError: LocalizedError {
    case applicationSupportUnavailable(Error)
    case createDirectoryFailed(path: String, underlying: Error)
    case rootIsNotDirectory(path: String)

    var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable(let error):
            return String(
                format: L10n.string(
                    "Unable to resolve a durable Application Support directory for Marmot storage: %@"),
                error.localizedDescription)
        case .createDirectoryFailed(let path, let error):
            return String(
                format: L10n.string("Unable to create durable Marmot storage directory at %@: %@"), path,
                error.localizedDescription)
        case .rootIsNotDirectory(let path):
            return String(
                format: L10n.string("Marmot storage path exists but is not a directory: %@"), path)
        }
    }
}

nonisolated enum MarmotStorageRoot {
    private static let appSupportDirectoryName = AppFlavor.current.applicationSupportDirectoryName
    private static let marmotDirectoryName = "Marmot"

    static func resolve(
        fileManager: FileManager = .default,
        applicationSupportDirectory: (FileManager) throws -> URL = { fileManager in
            try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }
    ) throws -> String {
        let base: URL
        do {
            base = try applicationSupportDirectory(fileManager)
        } catch {
            throw MarmotStorageRootError.applicationSupportUnavailable(error)
        }

        return try resolve(baseURL: base, fileManager: fileManager)
    }

    static func resolve(baseURL: URL, fileManager: FileManager = .default) throws -> String {
        let root = storageRootURL(baseURL: baseURL)
        var isDirectory: ObjCBool = false

        if fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw MarmotStorageRootError.rootIsNotDirectory(path: root.path)
            }
            excludeFromBackup(root)
            return root.path
        }

        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw MarmotStorageRootError.createDirectoryFailed(path: root.path, underlying: error)
        }

        excludeFromBackup(root)
        return root.path
    }

    /// MDK keeps account databases and encrypted `media/` files here with
    /// device-bound keys, so a restored copy is unreadable; MDK requires hosts
    /// to keep the account directory out of backups (Time Machine and iCloud).
    /// Best-effort: a failure must not block opening the store.
    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try url.setResourceValues(values)
        } catch {
            marmotStorageLogger.error(
                "Failed to exclude Marmot storage root from backups: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
        }
    }

    // Best-effort display label used before bootstrap; resolve() is the authoritative path.
    static func expectedPath(fileManager: FileManager = .default) -> String {
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return L10n.string("Application Support unavailable")
        }
        return storageRootURL(baseURL: base).path
    }

    private static func storageRootURL(baseURL: URL) -> URL {
        baseURL
            .appendingPathComponent(appSupportDirectoryName, isDirectory: true)
            .appendingPathComponent(marmotDirectoryName, isDirectory: true)
    }
}
