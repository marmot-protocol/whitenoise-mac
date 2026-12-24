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
    func createIdentityWithProfile(
        defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> IdentityCreationResultFfi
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
    func cancelDeviceLink(accountRef: String) async throws -> DeviceLinkSnapshotFfi
    func linkDevice(
        accountRef: String, promptId: String, label: String, addToAllChats: Bool, bringHistory: Bool
    ) async throws -> DeviceLinkSnapshotFfi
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
    func createGroup(accountRef: String, name: String, memberRefs: [String], description: String?) async throws
        -> GroupCreationResultFfi
    /// `createGroup` with founding options, written into the group's first MLS state and Welcome so
    /// the members never see the group without them and no follow-up commit is made:
    /// - `initialImage`: MDK uploads it as the encrypted group-image component.
    /// - `disappearingMessageSecs`: nonzero makes the retention component a founding capability
    ///   requirement, so a member whose app lacks it is left out and reported as
    ///   `incompatibleKeyPackage` in `memberOutcomes` rather than joining without the timer.
    /// - `initialAdmins`: founding member references granted admin rights in the initial Welcome
    ///   alongside the creator.
    /// Same roster semantics as `createGroup`.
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
    func groupManagementState(accountRef: String, groupIdHex: String) async throws -> GroupManagementStateFfi
    func groupMlsState(accountRef: String, groupIdHex: String) async throws -> AppGroupMlsStateFfi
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
    func downloadGroupBlossomImage(accountRef: String, groupIdHex: String) async throws -> Data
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
    func listMedia(accountRef: String, groupIdHex: String, limit: UInt32?) throws -> [MediaRecordFfi]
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
    func secureDeleteExpired(accountRef: String, groupIdHex: String) async throws -> SecureDeleteExpiredResultFfi
    func sweepExpiredRetention(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepReportFfi
    func nextRetentionSweepDue(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepDueFfi
    func setChatManuallyUnread(accountRef: String, groupIdHex: String, manuallyUnread: Bool) throws -> ChatListRowFfi?
    func chatNotificationSettings(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi
    func setChatMuted(accountRef: String, groupIdHex: String, mutedUntilMs: Int64?) throws
        -> ChatNotificationSettingsFfi
    func clearChatMuted(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi
    /// Pins or unpins one chat in the account-device's pinned section. A newly pinned chat enters
    /// at the top; the result is the complete pinned order, and the chat-list projections publish
    /// the reordered rows on their own.
    func setChatPinned(accountRef: String, groupIdHex: String, pinned: Bool) throws -> ChatPinStateFfi
    func recordHostPerformance(
        operation: HostPerformanceOperationFfi,
        durationMs: UInt64,
        outcome: HostPerformanceOutcomeFfi
    )
    func backupSettings(accountRef: String) async throws -> BackupSettingsFfi
    func beginRecoveryWords(accountRef: String) async throws -> RecoveryWordsFfi
    func confirmRecoveryWords(accountRef: String, answers: [String]) async throws
    func cancelRecoveryWords(accountRef: String) async throws
    func turnOffBackups(accountRef: String) async throws
    func runDueBackupPass(accountRef: String) async throws -> BackgroundBackupOutcomeFfi
    func setRuntimeBackupBackgroundConditions(wifi: Bool, charging: Bool) async throws
    func backupRestoreStatus(accountRef: String) async throws -> BackupRestoreStatusFfi
    func beginBackupRestore(accountRef: String, words: String) async throws -> BackupRestoreStatusFfi
    func cancelBackupRestore(accountRef: String, operation: String) async throws -> Bool
    func watchBackupRestore(accountRef: String) async throws -> BackupRestoreSubscription
    func backupRestoreSubscriptionSnapshot(subscription: BackupRestoreSubscription) -> BackupRestoreStatusFfi?
    func nextBackupRestoreStatus(subscription: BackupRestoreSubscription) async throws -> BackupRestoreStatusFfi?
}

// `marmot` is a UniFFI handle whose Rust object is internally Send + Sync, and all
// stored properties are immutable, so MarmotClient is safe to share across threads.
nonisolated final class MarmotClient: MarmotRuntime, @unchecked Sendable {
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

    let marmot: Marmot
    let rootPath: String
    let deviceGroupsEnabled = true
    var storageRootPath: String { rootPath }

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
        self.rootPath = rootPath
        let options = MarmotOptions(
            cursorPersistence: cursorPersistence,
            clientName: "whitenoise",
            // With `clientName`, fills this Mac's entry on the account's Devices list.
            devicePlatform: "macOS",
            attachmentAcquisitionMode: .hostManaged,
            // Kept on, as on iOS: MDK's background acquisition of public avatar URLs is what
            // fills the retained assets chat rows, the conversation header and identity sidecars
            // draw (`AvatarAssetStore`). Turning it off would leave those empty and push every
            // avatar onto on-demand `downloadProfileImage`. The app has no "load remote images"
            // preference for it to follow; if one returns, it maps here.
            disablePublicAvatarAcquisition: false,
            // White Noise's deployment keeps the keychain service existing installs
            // already use (`com.marmot.whitenoise`); never substitute the neutral one.
            // A staging build keeps the same deployment under its own keychain service.
            deployment: AppFlavor.current.marmotDeployment()
        )
        self.marmot = try Marmot.newWithConfiguration(rootPath: rootPath, relayUrls: relayUrls, options: options)
        // Installed after construction rather than through `MarmotOptions`: MDK rejects an
        // invalid destination whole, and a bad build setting must hide the report-to-White-Noise
        // options, never stop the runtime from opening.
        if let moderationReportConfig = ModerationReportBuildConfig.current() {
            do {
                try marmot.configureModerationReporting(config: moderationReportConfig.ffi)
            } catch {
                marmotClientLogger.error(
                    "Failed to configure moderation reporting: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
                )
            }
        }
    }

    func start() async throws {
        try await marmot.start()
    }

    func listAccounts() throws -> [AccountSummaryFfi] {
        try marmot.listAccounts()
    }

    func npub(accountIdHex: String) -> String? {
        marmot.npub(accountIdHex: accountIdHex)
    }

    func displayName(accountIdHex: String) -> String? {
        marmot.displayName(accountIdHex: accountIdHex)
    }

    func userProfile(accountIdHex: String) throws -> UserProfileMetadataFfi? {
        try marmot.userProfile(accountIdHex: accountIdHex)
    }

    func normalizeMemberRef(memberRef: String) throws -> MemberRefFfi {
        try marmot.normalizeMemberRef(memberRef: memberRef)
    }

    func refreshProfile(accountIdHex: String, relays: [String]) async throws {
        try await marmot.refreshProfile(accountIdHex: accountIdHex, relays: relays)
    }

    func createIdentityWithProfile(
        defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> IdentityCreationResultFfi {
        try await marmot.createIdentityWithProfile(
            defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays, inboxRelays: inboxRelays)
    }

    func createIdentityWithInitialProfile(
        profile: UserProfileMetadataFfi, defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> IdentityCreationResultFfi {
        try await marmot.createIdentityWithInitialProfile(
            profile: profile, defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays,
            inboxRelays: inboxRelays)
    }

    func login(
        identity: String, defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
    ) async throws -> AccountSummaryFfi {
        try await marmot.login(
            identity: identity, defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays,
            inboxRelays: inboxRelays)
    }

    func beginOnboarding(nsec: String, options: OnboardingOptionsFfi) async throws -> OnboardingSnapshotFfi {
        try await marmot.beginOnboarding(nsec: nsec, options: options)
    }

    func beginExternalSignerOnboarding(
        publicKey: String,
        signer: ExternalAccountSignerFfi,
        options: OnboardingOptionsFfi
    ) async throws -> OnboardingSnapshotFfi {
        try await marmot.beginExternalSignerOnboarding(publicKey: publicKey, signer: signer, options: options)
    }

    func nip46New(configJson: String) throws -> any Nip46SessionHandle {
        LiveNip46SessionHandle(rawSession: try marmot.nip46New(configJson: configJson))
    }

    func beginNip46Onboarding(
        session: any Nip46SessionHandle,
        options: OnboardingOptionsFfi
    ) async throws -> OnboardingSnapshotFfi {
        guard let liveSession = session as? LiveNip46SessionHandle else {
            throw MarmotKitError.ExternalSignerMismatch
        }
        return try await marmot.beginNip46Onboarding(session: liveSession.rawSession, options: options)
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
        return try await marmot.nip46Login(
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
        try await marmot.nip46Register(accountRef: accountRef, session: liveSession.rawSession)
    }

    func nip46Replace(current: any Nip46SessionHandle, replacement: any Nip46SessionHandle) async throws {
        guard let liveCurrent = current as? LiveNip46SessionHandle,
            let liveReplacement = replacement as? LiveNip46SessionHandle
        else {
            throw MarmotKitError.ExternalSignerMismatch
        }
        try await marmot.nip46Replace(current: liveCurrent.rawSession, replacement: liveReplacement.rawSession)
    }

    func nip46Resume(accountRef: String) async throws -> any Nip46SessionHandle {
        LiveNip46SessionHandle(rawSession: try await marmot.nip46Resume(accountRef: accountRef))
    }

    func nip46Remove(accountRef: String) async throws {
        try await marmot.nip46Remove(accountRef: accountRef)
    }

    func publishUserProfileUsingAccountRelays(
        accountRef: String, profile: UserProfileMetadataFfi
    ) async throws -> UserProfileMetadataFfi {
        try await marmot.publishUserProfileUsingAccountRelays(
            accountRef: accountRef,
            profile: profile
        )
    }

    func uploadProfileImage(accountRef: String, data: Data, mediaType: String, blossomServer: String?) async throws
        -> String
    {
        try await marmot.uploadProfileImage(
            accountRef: accountRef,
            data: data,
            mediaType: mediaType,
            blossomServer: blossomServer
        )
    }

    func accountRelayLists(accountRef: String) throws -> AccountRelayListsFfi {
        try marmot.accountRelayLists(accountRef: accountRef)
    }

    func localAccountKeyPackages(accountRef: String) throws -> [AccountKeyPackageInventoryEntryFfi] {
        try marmot.localAccountKeyPackages(accountRef: accountRef)
    }

    func refreshAccountKeyPackages(accountRef: String, bootstrapRelays: [String]) async throws
        -> [AccountKeyPackageInventoryEntryFfi]
    {
        try await marmot.refreshAccountKeyPackages(accountRef: accountRef, bootstrapRelays: bootstrapRelays)
    }

    func accountKeyPackageRelayEvents(accountRef: String, bootstrapRelays: [String]) async throws
        -> [AccountKeyPackageRelayEventFfi]
    {
        try await marmot.accountKeyPackageRelayEvents(accountRef: accountRef, bootstrapRelays: bootstrapRelays)
    }

    func accountFollows(accountRef: String) throws -> [String] {
        try marmot.accountFollows(accountRef: accountRef)
    }

    func isFollowing(accountRef: String, userRef: String) throws -> Bool {
        try marmot.isFollowing(accountRef: accountRef, userRef: userRef)
    }

    func followUser(accountRef: String, userRef: String) async throws -> [String] {
        try await marmot.followUser(accountRef: accountRef, userRef: userRef)
    }

    func unfollowUser(accountRef: String, userRef: String) async throws -> [String] {
        try await marmot.unfollowUser(accountRef: accountRef, userRef: userRef)
    }

    func auditLogFiles() throws -> [AuditLogFileFfi] {
        try marmot.auditLogFiles()
    }

    func auditLogSettings() throws -> AuditLogSettingsFfi {
        try marmot.auditLogSettings()
    }

    func deleteAuditLogFile(path: String) async throws -> AuditLogDeleteResultFfi {
        try await marmot.deleteAuditLogFile(path: path)
    }

    func notificationSettings(accountRef: String) throws -> NotificationSettingsFfi {
        try marmot.notificationSettings(accountRef: accountRef)
    }

    func auditLogRetention() throws -> AuditLogRetentionFfi {
        try marmot.auditLogRetention()
    }

    func setAuditLogRetention(retention: AuditLogRetentionFfi) throws -> AuditLogRetentionFfi {
        try marmot.setAuditLogRetention(retention: retention)
    }

    func postAuditLogTrackerUpdateV5() async throws -> AuditLogTrackerUpdateResultV5Ffi {
        try await marmot.postAuditLogTrackerUpdateV5()
    }

    func setAuditLogSettings(settings: AuditLogSettingsFfi) async throws -> AuditLogSettingsFfi {
        try await marmot.setAuditLogSettings(settings: settings)
    }

    func setAuditLogSource(source: AuditLogSourceFfi) throws -> AuditLogSourceFfi {
        try marmot.setAuditLogSource(source: source)
    }

    func setAuditOtlpConfigV5(config: AuditOtlpConfigV5Ffi) throws -> AuditOtlpConfigV5Ffi {
        try marmot.setAuditOtlpConfigV5(config: config)
    }

    func setLocalNotificationsEnabled(accountRef: String, enabled: Bool) throws -> NotificationSettingsFfi {
        try marmot.setLocalNotificationsEnabled(accountRef: accountRef, enabled: enabled)
    }

    func setNativePushEnabled(accountRef: String, enabled: Bool) async throws -> NotificationSettingsFfi {
        try await marmot.setNativePushEnabled(accountRef: accountRef, enabled: enabled)
    }

    func setRelayTelemetryRuntimeConfig(config: RelayTelemetryRuntimeConfigFfi) async throws {
        try await marmot.setRelayTelemetryRuntimeConfig(config: config)
    }

    func usageDiagnosticsSettings() throws -> UsageDiagnosticsSettingsFfi {
        try marmot.usageDiagnosticsSettings()
    }

    func usageDiagnosticsStatus() throws -> UsageDiagnosticsStatusFfi {
        try marmot.usageDiagnosticsStatus()
    }

    func setUsageDiagnosticsConsent(enabled: Bool) throws -> UsageDiagnosticsSettingsFfi {
        try marmot.setUsageDiagnosticsConsent(enabled: enabled)
    }

    func recordHostTiming(
        name: String,
        durationMs: UInt64,
        outcome: HostPerformanceOutcomeFfi
    ) throws -> ProductRecordResultFfi {
        try marmot.recordHostTiming(name: name, durationMs: durationMs, outcome: outcome)
    }

    func recordProductEvent(event: ProductEventFfi) throws -> ProductRecordResultFfi {
        try marmot.recordProductEvent(event: event)
    }

    func setProductAnalyticsRuntimeConfig(config: ProductAnalyticsRuntimeConfigFfi) throws {
        try marmot.setProductAnalyticsRuntimeConfig(config: config)
    }

    func setProductAnalyticsActivity(activity: ProductAnalyticsActivityFfi) async throws {
        try await marmot.setProductAnalyticsActivity(activity: activity)
    }

    func flushProductAnalytics() async throws {
        try await marmot.flushProductAnalytics()
    }

    func accountSetupReadiness(accountRef: String) throws -> AccountSetupReadinessFfi {
        try marmot.accountSetupReadiness(accountRef: accountRef)
    }

    func attachmentDownloadPolicy(accountRef: String) async throws -> AttachmentDownloadPolicyFfi {
        try await marmot.attachmentDownloadPolicy(accountRef: accountRef)
    }

    func setAttachmentDownloadPolicy(accountRef: String, policy: AttachmentDownloadPolicyFfi) async throws {
        try await marmot.setAttachmentDownloadPolicy(accountRef: accountRef, policy: policy)
    }

    func beginAttachmentPermissionUpdate(accountRef: String) async throws -> String {
        try await marmot.beginAttachmentPermissionUpdate(accountRef: accountRef)
    }

    func setAttachmentAutomaticPermission(
        accountRef: String, generation: String, permission: AttachmentAutomaticPermissionFfi
    ) async throws -> Bool {
        try await marmot.setAttachmentAutomaticPermission(
            accountRef: accountRef, generation: generation, permission: permission
        )
    }

    func accountAttachmentHistoryPage(
        accountRef: String, query: AccountAttachmentQueryFfi, limit: UInt32, cursor: AccountAttachmentCursor?
    ) async throws -> AccountAttachmentPageReadFfi {
        try await marmot.accountAttachmentHistoryPage(
            accountRef: accountRef, query: query, limit: limit, cursor: cursor
        )
    }

    func accountAttachmentHistoryVersion(accountRef: String) async throws -> AccountAttachmentVersion {
        try await marmot.accountAttachmentHistoryVersion(accountRef: accountRef)
    }

    func attachmentHistoryPage(
        accountRef: String, groupIdHex: String, limit: UInt32, cursor: AttachmentHistoryCursor?
    ) async throws -> AttachmentPageReadFfi {
        try await marmot.attachmentHistoryPage(
            accountRef: accountRef, groupIdHex: groupIdHex, limit: limit, cursor: cursor
        )
    }

    func attachmentLocalAssets(
        accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
    ) async throws -> [AttachmentLocalAssetFfi] {
        try await marmot.attachmentLocalAssets(accountRef: accountRef, groupIdHex: groupIdHex, targets: targets)
    }

    func attachmentTransferSnapshot(
        accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
    ) async throws -> AttachmentTransferSnapshotFfi {
        try await marmot.attachmentTransferSnapshot(accountRef: accountRef, groupIdHex: groupIdHex, targets: targets)
    }

    func subscribeAttachmentTransfers(
        accountRef: String, groupIdHex: String, targets: [AttachmentLocalTargetFfi]
    ) async throws -> AttachmentTransferSubscription {
        try await marmot.subscribeAttachmentTransfers(accountRef: accountRef, groupIdHex: groupIdHex, targets: targets)
    }

    func nextAttachmentTransferSnapshot(subscription: AttachmentTransferSubscription) async throws
        -> AttachmentTransferSnapshotFfi?
    {
        try await subscription.nextCancellable()
    }

    func cancelAttachmentTransfers(subscription: AttachmentTransferSubscription) {
        subscription.cancel()
    }

    func requestAutomaticAttachment(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
    ) async throws -> AutomaticAttachmentRequestFfi {
        try await marmot.requestAutomaticAttachment(accountRef: accountRef, groupIdHex: groupIdHex, target: target)
    }

    func requestExplicitAttachment(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
    ) async throws -> String? {
        try await marmot.requestExplicitAttachment(accountRef: accountRef, groupIdHex: groupIdHex, target: target)
    }

    func downloadAttachmentAgain(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi
    ) async throws -> String? {
        try await marmot.downloadAttachmentAgain(accountRef: accountRef, groupIdHex: groupIdHex, target: target)
    }

    func controlAttachment(accountRef: String, reference: String, control: AttachmentControlFfi) async throws -> Bool {
        try await marmot.controlAttachment(accountRef: accountRef, reference: reference, control: control)
    }

    func readAttachmentAsset(accountRef: String, reference: String, offset: UInt64, limit: UInt32) async throws
        -> AttachmentLocalBytesFfi
    {
        try await marmot.readAttachmentAsset(accountRef: accountRef, reference: reference, offset: offset, limit: limit)
    }

    func requestAvatarAssets(accountRef: String, targets: [String]) async throws -> [AvatarAssetFfi] {
        try await marmot.requestAvatarAssets(accountRef: accountRef, targets: targets)
    }

    func readAvatarAssets(accountRef: String, references: [String], maxBytes: UInt64) async throws -> [AvatarBytesFfi] {
        try await marmot.readAvatarAssets(accountRef: accountRef, references: references, maxBytes: maxBytes)
    }

    func clearAvatarCache(accountRef: String) async throws {
        try await marmot.clearAvatarCache(accountRef: accountRef)
    }

    func downloadProfileImage(
        accountRef: String,
        profileAccountIdHex: String,
        url: String,
        maxBytes: UInt64
    ) async throws -> Data {
        try await marmot.downloadProfileImage(
            accountRef: accountRef,
            profileAccountIdHex: profileAccountIdHex,
            url: url,
            maxBytes: maxBytes
        )
    }

    func attachmentStorageUsage(accountRef: String) async throws -> AttachmentStorageUsageFfi {
        try await marmot.attachmentStorageUsage(accountRef: accountRef)
    }

    func attachmentStorageByChat(accountRef: String, limit: UInt32, cursor: ChatStorageCursor?) async throws
        -> ChatStoragePageFfi
    {
        try await marmot.attachmentStorageByChat(accountRef: accountRef, limit: limit, cursor: cursor)
    }

    func largestRetainedAttachments(
        accountRef: String, groupIdHex: String?, limit: UInt32, cursor: RetainedAttachmentsCursor?
    ) async throws -> RetainedAttachmentsPageFfi {
        try await marmot.largestRetainedAttachments(
            accountRef: accountRef, groupIdHex: groupIdHex, limit: limit, cursor: cursor)
    }

    func removeChatAttachments(accountRef: String, groupIdHex: String) async throws -> UInt64 {
        try await marmot.removeChatAttachments(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func removeAttachmentsOlderThan(accountRef: String, receivedBefore: UInt64, groupIdHex: String?) async throws
        -> UInt64
    {
        try await marmot.removeAttachmentsOlderThan(
            accountRef: accountRef, receivedBefore: receivedBefore, groupIdHex: groupIdHex)
    }

    func openAttachmentHandoff(
        accountRef: String, groupIdHex: String, target: AttachmentLocalTargetFfi,
        control: MediaFileTransferControlFfi
    ) async throws -> AttachmentHandoffFfi? {
        try await marmot.openAttachmentHandoff(
            accountRef: accountRef, groupIdHex: groupIdHex, target: target, control: control)
    }

    func releaseAttachmentHandoff(lease: String) async throws {
        try await marmot.releaseAttachmentHandoff(lease: lease)
    }

    func getBlockedUsers(accountRef: String) throws -> [BlockedUserFfi] {
        try marmot.getBlockedUsers(accountRef: accountRef)
    }

    func subscribeBlockedUsers(accountRef: String) throws -> BlockListSubscription {
        try marmot.subscribeBlockedUsers(accountRef: accountRef)
    }

    func blockedUsersSnapshot(subscription: BlockListSubscription) -> BlockListSnapshotFfi? {
        subscription.snapshot()
    }

    func nextBlockedUsersSnapshot(subscription: BlockListSubscription) async throws -> BlockListSnapshotFfi? {
        try await subscription.nextCancellable()
    }

    func blockUser(accountRef: String, userAccountIdHex: String) async throws {
        try await marmot.blockUser(accountRef: accountRef, userAccountIdHex: userAccountIdHex)
    }

    func unblockUser(accountRef: String, userAccountIdHex: String) async throws {
        try await marmot.unblockUser(accountRef: accountRef, userAccountIdHex: userAccountIdHex)
    }

    func quarantinedGroups(accountRef: String) async throws -> [AppQuarantinedGroupFfi] {
        try await marmot.quarantinedGroups(accountRef: accountRef)
    }

    func retryHydrateQuarantinedGroup(accountRef: String, groupIdHex: String) async throws -> Bool {
        try await marmot.retryHydrateQuarantinedGroup(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func groupRecoveryStatus(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi {
        try await marmot.groupRecoveryStatus(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func historyNotices(accountRef: String) async throws -> [HistoryNoticeFfi] {
        try await marmot.historyNotices(accountRef: accountRef)
    }

    func dismissHistoryNotice(accountRef: String, noticeId: String) async throws -> Bool {
        try await marmot.dismissHistoryNotice(accountRef: accountRef, noticeId: noticeId)
    }

    func accountRecoveryStatus(accountRef: String) async throws -> AccountRecoveryStatusFfi {
        try await marmot.accountRecoveryStatus(accountRef: accountRef)
    }

    func deviceLinkSnapshot(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
        try await marmot.deviceLinkSnapshot(accountRef: accountRef)
    }

    func deviceLinkActivity(accountRef: String) async throws -> [DeviceLinkAttemptFfi]? {
        try await marmot.deviceLinkActivity(accountRef: accountRef)
    }

    func deviceSecurityStatus(accountRef: String) async throws -> DeviceSecurityStatusFfi {
        try await marmot.deviceSecurityStatus(accountRef: accountRef)
    }

    func startDeviceLink(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
        try await marmot.startDeviceLink(accountRef: accountRef)
    }

    func confirmDeviceLinkMatch(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
        try await marmot.confirmDeviceLinkMatch(accountRef: accountRef)
    }

    func cancelDeviceLink(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
        try await marmot.cancelDeviceLink(accountRef: accountRef)
    }

    func linkDevice(
        accountRef: String, promptId: String, label: String, addToAllChats: Bool, bringHistory: Bool
    ) async throws -> DeviceLinkSnapshotFfi {
        try await marmot.linkDevice(
            accountRef: accountRef, promptId: promptId, label: label, addToAllChats: addToAllChats,
            bringHistory: bringHistory)
    }

    func declineDeviceLink(accountRef: String, promptId: String) async throws -> DeviceLinkSnapshotFfi {
        try await marmot.declineDeviceLink(accountRef: accountRef, promptId: promptId)
    }

    func dismissDeviceGroupMoveSibling(accountRef: String, moveId: String, slotIdHex: String) async throws
        -> DeviceLinkSnapshotFfi
    {
        try await marmot.dismissDeviceGroupMoveSibling(accountRef: accountRef, moveId: moveId, slotIdHex: slotIdHex)
    }

    func resetDeviceGroupForRepair(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
        try await marmot.resetDeviceGroupForRepair(accountRef: accountRef)
    }

    func linkedDevices(accountRef: String) async throws -> [LinkedDeviceFfi] {
        try await marmot.linkedDevices(accountRef: accountRef)
    }

    func renameLinkedDevice(accountRef: String, slotIdHex: String, label: String) async throws {
        try await marmot.renameLinkedDevice(accountRef: accountRef, slotIdHex: slotIdHex, label: label)
    }

    func updateLinkedDeviceSettings(
        accountRef: String, slotIdHex: String, addToAllChats: Bool?, bringHistory: Bool?, keepWhileInactive: Bool?
    ) async throws {
        try await marmot.updateLinkedDeviceSettings(
            accountRef: accountRef, slotIdHex: slotIdHex, addToAllChats: addToAllChats, bringHistory: bringHistory,
            keepWhileInactive: keepWhileInactive)
    }

    func removeLinkedDevice(accountRef: String, slotIdHex: String) async throws {
        try await marmot.removeLinkedDevice(accountRef: accountRef, slotIdHex: slotIdHex)
    }

    func chatsClosedToLinkedDevices(accountRef: String) async throws -> [ChatClosedToLinkedDevicesFfi] {
        try await marmot.chatsClosedToLinkedDevices(accountRef: accountRef)
    }

    func removedDeviceLeftoverChats(accountRef: String) async throws -> UInt32 {
        try await marmot.removedDeviceLeftoverChats(accountRef: accountRef)
    }

    func keyPackageRefreshOverdue(accountRef: String) async throws -> Bool {
        try await marmot.keyPackageRefreshOverdue(accountRef: accountRef)
    }

    func unrecognizedSignIns(accountRef: String) async throws -> [UnrecognizedSignInFfi] {
        try await marmot.unrecognizedSignIns(accountRef: accountRef)
    }

    func checkSignIns(accountRef: String) async throws -> [UnrecognizedSignInFfi] {
        try await marmot.checkSignIns(accountRef: accountRef)
    }

    func answerSignIn(accountRef: String, slotIdHex: String, response: SignInResponseFfi) async throws {
        try await marmot.answerSignIn(accountRef: accountRef, slotIdHex: slotIdHex, response: response)
    }

    func startFresh(accountRef: String) async throws {
        try await marmot.startFresh(accountRef: accountRef)
    }

    func startedFresh(accountRef: String) async throws -> Bool {
        try await marmot.startedFresh(accountRef: accountRef)
    }

    func compromiseWarning(accountRef: String) async throws -> [CompromiseWarningItemFfi] {
        try await marmot.compromiseWarning(accountRef: accountRef)
    }

    func dismissCompromiseWarning(accountRef: String) async throws {
        try await marmot.dismissCompromiseWarning(accountRef: accountRef)
    }

    func peerPqKeyAlerts(accountRef: String) async throws -> [PeerPqKeyAlertFfi] {
        try await marmot.peerPqKeyAlerts(accountRef: accountRef)
    }

    func confirmPeerPqKey(
        accountRef: String, peerAccountIdHex: String, observedPqKeyHashHex: String?
    ) async throws {
        try await marmot.confirmPeerPqKey(
            accountRef: accountRef,
            peerAccountIdHex: peerAccountIdHex,
            observedPqKeyHashHex: observedPqKeyHashHex
        )
    }

    func dismissPeerPqKeyAlert(
        accountRef: String, peerAccountIdHex: String, observedPqKeyHashHex: String?
    ) async throws {
        try await marmot.dismissPeerPqKeyAlert(
            accountRef: accountRef,
            peerAccountIdHex: peerAccountIdHex,
            observedPqKeyHashHex: observedPqKeyHashHex
        )
    }

    func dismissReinitSuccessorNotice(accountRef: String, groupIdHex: String) async throws {
        try await marmot.dismissReinitSuccessorNotice(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func rotateKeyPackage(accountRef: String) async throws -> UInt64 {
        try await marmot.rotateKeyPackage(accountRef: accountRef)
    }

    func accountDevicesActivation(accountRef: String, groupIdHex: String) async throws -> AccountDevicesReadinessFfi {
        try await marmot.accountDevicesActivation(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func enableAccountDevices(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi {
        try await marmot.enableAccountDevices(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func chatHistoryImports(accountRef: String) async throws -> [ChatHistoryImportFfi] {
        try await marmot.chatHistoryImports(accountRef: accountRef)
    }

    func signOutAndWipe(accountRef: String) async throws -> WipeOutcomeFfi {
        try await marmot.signOutAndWipe(accountRef: accountRef)
    }

    func cancelLeave(accountRef: String, groupIdHex: String) async throws {
        try await marmot.cancelLeave(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func reactionAttachment(
        accountRef: String, groupIdHex: String, reactionMessageIdHex: String
    ) async throws -> AttachmentEntryFfi? {
        try await marmot.reactionAttachment(
            accountRef: accountRef, groupIdHex: groupIdHex, reactionMessageIdHex: reactionMessageIdHex)
    }

    func cachedPublicEventPreviews(accountRef: String, references: [String]) throws -> [PublicEventPreviewFfi] {
        try marmot.cachedPublicEventPreviews(accountRef: accountRef, references: references)
    }

    func resolvePublicEventPreview(accountRef: String, reference: String) async throws -> PublicEventPreviewFfi {
        try await marmot.resolvePublicEventPreview(accountRef: accountRef, reference: reference)
    }

    func stickerPacks(accountRef: String, installedOnly: Bool, search: String?, limit: UInt32?) throws
        -> [StickerPackFfi]
    {
        try marmot.stickerPacks(accountRef: accountRef, installedOnly: installedOnly, search: search, limit: limit)
    }

    func syncStickerPacks(accountRef: String) async throws -> StickerSyncResultFfi {
        try await marmot.syncStickerPacks(accountRef: accountRef)
    }

    func fetchStickerPack(accountRef: String, input: String) async throws -> StickerPackFfi {
        try await marmot.fetchStickerPack(accountRef: accountRef, input: input)
    }

    func installStickerPack(accountRef: String, input: String) async throws -> StickerPackFfi {
        try await marmot.installStickerPack(accountRef: accountRef, input: input)
    }

    func uninstallStickerPack(accountRef: String, input: String) async throws {
        try await marmot.uninstallStickerPack(accountRef: accountRef, input: input)
    }

    func fetchStickerAsset(accountRef: String, stickerRef: StickerRefFfi) async throws -> StickerAssetFfi {
        try await marmot.fetchStickerAsset(accountRef: accountRef, stickerRef: stickerRef)
    }

    func sendTaggedSticker(
        accountRef: String, groupIdHex: String, stickerRef: StickerRefFfi, messageTags: [[String]]
    ) async throws -> SendSummaryFfi {
        try await marmot.sendTaggedSticker(
            accountRef: accountRef, groupIdHex: groupIdHex, stickerRef: stickerRef, messageTags: messageTags)
    }

    func stickerPackShareLink(accountRef: String, coordinate: String) throws -> String {
        try marmot.stickerPackShareLink(accountRef: accountRef, coordinate: coordinate)
    }

    func emojiSet(accountRef: String, coordinate: String) async throws -> EmojiSetFfi? {
        try await marmot.emojiSet(accountRef: accountRef, coordinate: coordinate)
    }

    func emojiSets(accountRef: String, installedOnly: Bool, search: String?, limit: UInt32?) async throws
        -> [EmojiSetFfi]
    {
        try await marmot.emojiSets(accountRef: accountRef, installedOnly: installedOnly, search: search, limit: limit)
    }

    func syncEmojiSets(accountRef: String, search: String?) async throws -> EmojiSetSyncResultFfi {
        try await marmot.syncEmojiSets(accountRef: accountRef, search: search)
    }

    func fetchEmojiSet(accountRef: String, input: String) async throws -> EmojiSetFfi {
        try await marmot.fetchEmojiSet(accountRef: accountRef, input: input)
    }

    func fetchEmojiSetAsset(
        accountRef: String, coordinate: String, expectedEventIdHex: String, shortcode: String
    ) async throws -> EmojiSetAssetFfi {
        try await marmot.fetchEmojiSetAsset(
            accountRef: accountRef, coordinate: coordinate, expectedEventIdHex: expectedEventIdHex,
            shortcode: shortcode)
    }

    func fetchEmojiSetCover(accountRef: String, coordinate: String, expectedEventIdHex: String) async throws
        -> EmojiSetCoverFfi
    {
        try await marmot.fetchEmojiSetCover(
            accountRef: accountRef, coordinate: coordinate, expectedEventIdHex: expectedEventIdHex)
    }

    func installEmojiSet(
        accountRef: String, coordinate: String, expectedEventIdHex: String, control: EmojiSetInstallControlFfi
    ) async throws -> EmojiSetInstallResultFfi {
        try await marmot.installEmojiSet(
            accountRef: accountRef, coordinate: coordinate, expectedEventIdHex: expectedEventIdHex, control: control)
    }

    func uninstallEmojiSet(accountRef: String, coordinate: String) async throws -> Bool {
        try await marmot.uninstallEmojiSet(accountRef: accountRef, coordinate: coordinate)
    }

    func userEmojiList(accountRef: String) async throws -> UserEmojiListFfi {
        try await marmot.userEmojiList(accountRef: accountRef)
    }

    func installedCustomEmoji(accountRef: String) async throws -> [InstalledCustomEmojiFfi] {
        try await marmot.installedCustomEmoji(accountRef: accountRef)
    }

    func readInstalledCustomEmoji(accountRef: String, coordinate: String, shortcode: String) async throws
        -> InstalledCustomEmojiAssetFfi
    {
        try await marmot.readInstalledCustomEmoji(accountRef: accountRef, coordinate: coordinate, shortcode: shortcode)
    }

    func sendTaggedMedia(
        accountRef: String, groupIdHex: String, attachments: [MediaAttachmentReferenceFfi], caption: String?,
        tags: [[String]]
    ) async throws -> SendSummaryFfi {
        try await marmot.sendTaggedMedia(
            accountRef: accountRef, groupIdHex: groupIdHex, attachments: attachments, caption: caption, tags: tags)
    }

    func reactWithMedia(
        accountRef: String, groupIdHex: String, targetMessageId: String, emoji: String, tags: [[String]],
        attachments: [MediaAttachmentReferenceFfi]
    ) async throws -> SendSummaryFfi {
        try await marmot.reactWithMedia(
            accountRef: accountRef, groupIdHex: groupIdHex, targetMessageId: targetMessageId, emoji: emoji,
            tags: tags, attachments: attachments)
    }

    func subscribeEvents() -> EventsSubscription {
        marmot.subscribeEvents()
    }

    func nextEvent(subscription: EventsSubscription) async throws -> MarmotEventFfi? {
        try await subscription.nextCancellable()
    }

    func confirmGroupRejoin(
        accountRef: String, welcomeIdHex: String, localStateToken: String
    ) async throws -> GroupRecoveryStatusFfi {
        try await marmot.confirmGroupRejoin(
            accountRef: accountRef, welcomeIdHex: welcomeIdHex, localStateToken: localStateToken
        )
    }

    func declineGroupRejoin(accountRef: String, welcomeIdHex: String) async throws {
        try await marmot.declineGroupRejoin(accountRef: accountRef, welcomeIdHex: welcomeIdHex)
    }

    func reportMessage(
        accountRef: String,
        groupIdHex: String,
        messageId: String,
        reason: ReportReasonFfi,
        explanation: String
    ) async throws -> SendSummaryFfi {
        try await marmot.reportMessage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            messageId: messageId,
            reason: reason,
            explanation: explanation
        )
    }

    func moderationReportingAvailable() -> Bool {
        marmot.moderationReportingAvailable()
    }

    func submitModerationReport(
        accountRef: String,
        reportedPubkey: String,
        reason: ReportReasonFfi,
        explanation: String,
        origin: ModerationReportOriginFfi
    ) async throws -> ModerationReportOutcomeFfi {
        try await marmot.submitModerationReport(
            accountRef: accountRef,
            reportedPubkey: reportedPubkey,
            reason: reason,
            explanation: explanation,
            origin: origin
        )
    }

    func contentReports(
        accountRef: String, groupIdHex: String, messageId: String?, after: String?, limit: UInt32
    ) throws -> ContentReportPageFfi {
        try marmot.contentReports(
            accountRef: accountRef, groupIdHex: groupIdHex, messageId: messageId, after: after, limit: limit
        )
    }

    func dismissReports(
        accountRef: String, groupIdHex: String, reportIds: [String], explanation: String
    ) async throws -> SendSummaryFfi {
        try await marmot.dismissReports(
            accountRef: accountRef, groupIdHex: groupIdHex, reportIds: reportIds, explanation: explanation
        )
    }

    func reportedMessage(accountRef: String, groupIdHex: String, messageId: String) throws
        -> TimelineMessageRecordFfi?
    {
        try marmot.reportedMessage(accountRef: accountRef, groupIdHex: groupIdHex, messageId: messageId)
    }

    func forgetGroupLocal(accountRef: String, groupIdHex: String) async throws -> Bool {
        try await marmot.forgetGroupLocal(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func onboardingRecoveryRequired(accountRef: String) throws -> Bool {
        try marmot.onboardingRecoveryRequired(accountRef: accountRef)
    }

    func onboardingSnapshot(accountRef: String) throws -> OnboardingSnapshotFfi? {
        try marmot.onboardingSnapshot(accountRef: accountRef)
    }

    func subscribeOnboarding(accountRef: String) throws -> OnboardingSubscription {
        try marmot.subscribeOnboarding(accountRef: accountRef)
    }

    func onboardingSubscriptionSnapshot(subscription: OnboardingSubscription) -> OnboardingSnapshotFfi {
        subscription.snapshot()
    }

    func nextOnboardingSnapshot(subscription: OnboardingSubscription) async throws -> OnboardingSnapshotFfi? {
        try await subscription.nextCancellable()
    }

    func runOnboarding(accountRef: String) async throws -> OnboardingSnapshotFfi {
        try await marmot.runOnboarding(accountRef: accountRef)
    }

    func retryOnboardingStep(accountRef: String, step: OnboardingStepFfi) async throws -> OnboardingSnapshotFfi {
        try await marmot.retryOnboardingStep(accountRef: accountRef, step: step)
    }

    func continueOnboardingWithout(accountRef: String, step: OnboardingStepFfi) async throws -> OnboardingSnapshotFfi {
        try await marmot.continueOnboardingWithout(accountRef: accountRef, step: step)
    }

    func approveOnboardingRepair(accountRef: String, revision: UInt64) async throws -> OnboardingSnapshotFfi {
        try await marmot.approveOnboardingRepair(accountRef: accountRef, revision: revision)
    }

    func acknowledgeOnboardingSingleDevice(accountRef: String, revision: UInt64) async throws
        -> OnboardingSnapshotFfi
    {
        try await marmot.acknowledgeOnboardingSingleDevice(accountRef: accountRef, revision: revision)
    }

    func cancelOnboardingRepair(accountRef: String) async throws -> OnboardingSnapshotFfi {
        try await marmot.cancelOnboardingRepair(accountRef: accountRef)
    }

    func cancelOnboarding(accountRef: String) async throws {
        try await marmot.cancelOnboarding(accountRef: accountRef)
    }

    func recoverOnboarding(accountRef: String, acknowledgeLatestOnlyEvidence: Bool) async throws -> String {
        try await marmot.recoverOnboarding(
            accountRef: accountRef, acknowledgeLatestOnlyEvidence: acknowledgeLatestOnlyEvidence
        )
    }

    func proposeOnboardingProfile(accountRef: String, profile: UserProfileMetadataFfi) async throws
        -> OnboardingSnapshotFfi
    {
        try await marmot.proposeOnboardingProfile(accountRef: accountRef, profile: profile)
    }

    func proposeOnboardingFollows(accountRef: String, follows: [String]) async throws -> OnboardingSnapshotFfi {
        try await marmot.proposeOnboardingFollows(accountRef: accountRef, follows: follows)
    }

    func proposeOnboardingRelays(
        accountRef: String,
        step: OnboardingStepFfi,
        readRelays: [String],
        writeRelays: [String]
    ) async throws -> OnboardingSnapshotFfi {
        try await marmot.proposeOnboardingRelays(
            accountRef: accountRef, step: step, readRelays: readRelays, writeRelays: writeRelays
        )
    }

    func proposeOnboardingRecommendedRelays(accountRef: String, step: OnboardingStepFfi) async throws
        -> OnboardingSnapshotFfi
    {
        try await marmot.proposeOnboardingRecommendedRelays(accountRef: accountRef, step: step)
    }

    func setOnboardingDiscoveryRelays(accountRef: String, discoveryRelays: [String]) async throws
        -> OnboardingSnapshotFfi
    {
        try await marmot.setOnboardingDiscoveryRelays(
            accountRef: accountRef,
            discoveryRelays: discoveryRelays
        )
    }

    func deleteAllLocalData() async throws {
        try await Self.deleteAllLocalData(
            shutdown: { await marmot.shutdown() },
            rootPath: rootPath
        )
    }

    static func deleteAllLocalData(
        purgeAccountKeychain: () throws -> Void = MarmotAccountKeychain.purgeAllAccountKeys,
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

    func removeAccount(accountRef: String) async throws {
        try await marmot.removeAccount(accountRef: accountRef)
    }

    func setAccountInboxRelays(accountRef: String, relays: [String], bootstrapRelays: [String]) async throws
        -> AccountRelayListsFfi
    {
        try await marmot.setAccountInboxRelays(
            accountRef: accountRef,
            relays: relays,
            bootstrapRelays: bootstrapRelays
        )
    }

    func setAccountNip65Relays(accountRef: String, relays: [String], bootstrapRelays: [String]) async throws
        -> AccountRelayListsFfi
    {
        try await marmot.setAccountNip65Relays(
            accountRef: accountRef,
            relays: relays,
            bootstrapRelays: bootstrapRelays
        )
    }

    func createGroup(accountRef: String, name: String, memberRefs: [String], description: String?) async throws
        -> GroupCreationResultFfi
    {
        try await marmot.createGroup(
            accountRef: accountRef,
            name: name,
            memberRefs: memberRefs,
            description: description
        )
    }

    func createGroupWithOptions(
        accountRef: String,
        name: String,
        memberRefs: [String],
        options: CreateGroupOptionsFfi
    ) async throws -> GroupCreationResultFfi {
        try await marmot.createGroupWithOptions(
            accountRef: accountRef,
            name: name,
            memberRefs: memberRefs,
            options: options
        )
    }

    func startDirectConversation(accountRef: String, peerAccountId: String) async throws -> String {
        try await marmot.startDirectConversation(accountRef: accountRef, peerAccountId: peerAccountId)
    }

    func acceptGroupInvite(accountRef: String, groupIdHex: String) async throws -> AppGroupRecordFfi {
        try await marmot.acceptGroupInvite(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func declineGroupInvite(accountRef: String, groupIdHex: String) async throws -> GroupInviteDeclineResultFfi {
        try await marmot.declineGroupInvite(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func groupDetails(accountRef: String, groupIdHex: String) async throws -> GroupDetailsFfi {
        try await marmot.groupDetails(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func groupManagementState(accountRef: String, groupIdHex: String) async throws -> GroupManagementStateFfi {
        try await marmot.groupManagementState(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func groupMlsState(accountRef: String, groupIdHex: String) async throws -> AppGroupMlsStateFfi {
        try await marmot.groupMlsState(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func inviteMembersDetailed(accountRef: String, groupIdHex: String, memberRefs: [String]) async throws
        -> GroupInviteResultFfi
    {
        try await marmot.inviteMembersDetailed(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            memberRefs: memberRefs
        )
    }

    func leaveGroup(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi {
        try await marmot.leaveGroup(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func promoteAdminDetailed(accountRef: String, groupIdHex: String, memberRef: String) async throws
        -> GroupMutationResultFfi
    {
        try await marmot.promoteAdminDetailed(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            memberRef: memberRef
        )
    }

    func demoteAdminDetailed(accountRef: String, groupIdHex: String, memberRef: String) async throws
        -> GroupMutationResultFfi
    {
        try await marmot.demoteAdminDetailed(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            memberRef: memberRef
        )
    }

    func removeMembersDetailed(accountRef: String, groupIdHex: String, memberRefs: [String]) async throws
        -> GroupMutationResultFfi
    {
        try await marmot.removeMembersDetailed(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            memberRefs: memberRefs
        )
    }

    func selfDemoteAdminDetailed(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi {
        try await marmot.selfDemoteAdminDetailed(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func enableGroupDisbanding(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi {
        try await marmot.enableGroupDisbanding(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func disbandGroup(accountRef: String, groupIdHex: String) async throws -> DisbandRequestFfi {
        try await marmot.disbandGroup(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func acknowledgeDisbandFailure(accountRef: String, groupIdHex: String) async throws -> Bool {
        try await marmot.acknowledgeDisbandFailure(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func acknowledgeGroupCatchingUp(accountRef: String, groupIdHex: String) async throws -> Bool {
        try await marmot.acknowledgeGroupCatchingUp(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func acknowledgeGroupCommitUndelivered(accountRef: String, groupIdHex: String) async throws -> Bool {
        try await marmot.acknowledgeGroupCommitUndelivered(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func setGroupArchived(accountRef: String, groupIdHex: String, archived: Bool) async throws -> AppGroupRecordFfi {
        try await marmot.setGroupArchived(accountRef: accountRef, groupIdHex: groupIdHex, archived: archived)
    }

    func updateGroupAvatarUrl(accountRef: String, groupIdHex: String, url: String?, dim: String?, thumbhash: String?)
        async throws -> SendSummaryFfi
    {
        try await marmot.updateGroupAvatarUrl(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            url: url,
            dim: dim,
            thumbhash: thumbhash
        )
    }

    func updateGroupImage(accountRef: String, groupIdHex: String, plaintext: Data, mediaType: String) async throws
        -> SendSummaryFfi
    {
        try await marmot.updateGroupImage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            plaintext: plaintext,
            mediaType: mediaType
        )
    }

    func clearGroupImage(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi {
        try await marmot.clearGroupImage(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func downloadGroupBlossomImage(accountRef: String, groupIdHex: String) async throws -> Data {
        try await marmot.downloadGroupBlossomImage(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func updateGroupProfile(accountRef: String, groupIdHex: String, name: String?, description: String?) async throws
        -> SendSummaryFfi
    {
        try await marmot.updateGroupProfile(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            name: name,
            description: description
        )
    }

    func openChatListWindow(accountRef: String, view: ChatListViewFfi, initialRows: UInt32?) async throws
        -> ChatListWindowSubscription
    {
        try await marmot.openChatListWindow(accountRef: accountRef, view: view, initialRows: initialRows)
    }

    func chatListIds(accountRef: String, view: ChatListViewFfi) async throws -> [String] {
        try await marmot.chatListIds(accountRef: accountRef, view: view)
    }

    func revalidateChatListIds(accountRef: String, view: ChatListViewFfi, groupIds: [String]) async throws
        -> [String]
    {
        try await marmot.revalidateChatListIds(accountRef: accountRef, view: view, groupIds: groupIds)
    }

    func openChatListQueryWindow(accountRef: String, query: ChatListViewQueryFfi, initialRows: UInt32?) async throws
        -> ChatListWindowSubscription
    {
        try await marmot.openChatListQueryWindow(accountRef: accountRef, query: query, initialRows: initialRows)
    }

    func chatListQueryIds(accountRef: String, query: ChatListViewQueryFfi) async throws -> [String] {
        try await marmot.chatListQueryIds(accountRef: accountRef, query: query)
    }

    func revalidateChatListQueryIds(accountRef: String, query: ChatListViewQueryFfi, groupIds: [String])
        async throws -> [String]
    {
        try await marmot.revalidateChatListQueryIds(accountRef: accountRef, query: query, groupIds: groupIds)
    }

    func chatListWindowSnapshot(subscription: ChatListWindowSubscription) -> ChatListWindowSnapshotFfi? {
        subscription.snapshot()
    }

    func nextChatListWindowSnapshot(subscription: ChatListWindowSubscription) async throws
        -> ChatListWindowSnapshotFfi?
    {
        try await subscription.nextCancellable()
    }

    func openPresentedChatList(accountRef: String, includeArchived: Bool) async throws
        -> PresentedChatListSubscription
    {
        try await marmot.openPresentedChatList(accountRef: accountRef, includeArchived: includeArchived)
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

    func presentedChatList(accountRef: String, includeArchived: Bool) async throws -> PresentedChatListSnapshotFfi {
        try await marmot.presentedChatList(accountRef: accountRef, includeArchived: includeArchived)
    }

    func presentedChatListRow(accountRef: String, groupIdHex: String) async throws -> PresentedChatRowFfi? {
        try await marmot.presentedChatListRow(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func chatList(accountRef: String, includeArchived: Bool) throws -> [ChatListRowFfi] {
        try marmot.chatList(accountRef: accountRef, includeArchived: includeArchived)
    }

    func subscribeNotifications() async throws -> NotificationsSubscription {
        try await marmot.subscribeNotifications()
    }

    func searchUsers(accountIdHex: String, query: String, radiusStart: UInt8, radiusEnd: UInt8) async throws
        -> UserSearchSubscription
    {
        try await marmot.searchUsers(
            accountIdHex: accountIdHex,
            query: query,
            radiusStart: radiusStart,
            radiusEnd: radiusEnd
        )
    }

    func timelineMessages(accountRef: String, query: TimelineMessageQueryFfi) throws -> TimelinePageFfi {
        try marmot.timelineMessages(accountRef: accountRef, query: query)
    }

    func messageEditHistory(
        accountRef: String,
        groupIdHex: String,
        targetMessageIdHex: String,
        beforeEditedAt: UInt64?,
        beforeMessageIdHex: String?,
        limit: UInt32
    ) throws -> TimelineEditHistoryPageFfi {
        try marmot.messageEditHistory(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            targetMessageIdHex: targetMessageIdHex,
            beforeEditedAt: beforeEditedAt,
            beforeMessageIdHex: beforeMessageIdHex,
            limit: limit
        )
    }

    func openConversationWindow(
        accountRef: String,
        groupIdHex: String,
        mode: ConversationOpenModeFfi,
        messageIdHex: String?,
        initialRows: UInt32?,
        timeoutMs: UInt32
    ) async throws -> ConversationWindowSubscription {
        try await marmot.openConversationWindow(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            mode: mode,
            messageIdHex: messageIdHex,
            initialRows: initialRows,
            timeoutMs: timeoutMs
        )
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

    func markTimelineMessageRead(accountRef: String, groupIdHex: String, messageIdHex: String) throws -> ChatListRowFfi?
    {
        try marmot.markTimelineMessageRead(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            messageIdHex: messageIdHex
        )
    }

    func messageDrafts(accountRef: String) throws -> [MessageDraftSummaryFfi] {
        try marmot.messageDrafts(accountRef: accountRef)
    }

    func messageDraft(accountRef: String, groupIdHex: String) throws -> MessageDraftFfi? {
        try marmot.messageDraft(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func selectedMessageDraft(accountRef: String, groupIdHex: String) throws -> SelectedMessageDraftFfi {
        try marmot.selectedMessageDraft(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func messageDraftAttachmentIfRevision(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        attachmentId: String
    ) throws -> Data? {
        try marmot.messageDraftAttachmentIfRevision(
            accountRef: accountRef,
            revision: revision,
            attachmentId: attachmentId
        )
    }

    func saveMessageDraftInputsIfRevision(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        content: String,
        replyToMessageIdHex: String?,
        mediaAttachments: [MessageDraftAttachmentInputFfi]
    ) throws -> SelectedMessageDraftFfi {
        try marmot.saveMessageDraftInputsIfRevision(
            accountRef: accountRef,
            revision: revision,
            content: content,
            replyToMessageIdHex: replyToMessageIdHex,
            mediaAttachments: mediaAttachments
        )
    }

    func stageMessageDraftAttachmentFile(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        request: MessageDraftAttachmentFileRequestFfi,
        control: MediaFileTransferControlFfi
    ) async throws -> SelectedMessageDraftFfi {
        try await marmot.stageMessageDraftAttachmentFile(
            accountRef: accountRef, revision: revision, request: request, control: control)
    }

    func openMessageDraftAttachmentHandoff(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        attachmentId: String,
        control: MediaFileTransferControlFfi
    ) async throws -> AttachmentHandoffFfi? {
        try await marmot.openMessageDraftAttachmentHandoff(
            accountRef: accountRef, revision: revision, attachmentId: attachmentId, control: control)
    }

    func clearMessageDraftIfRevision(accountRef: String, revision: MessageDraftRevisionFfi) throws
        -> SelectedMessageDraftFfi
    {
        try marmot.clearMessageDraftIfRevision(accountRef: accountRef, revision: revision)
    }

    func listMedia(accountRef: String, groupIdHex: String, limit: UInt32?) throws -> [MediaRecordFfi] {
        try marmot.listMedia(accountRef: accountRef, groupIdHex: groupIdHex, limit: limit)
    }

    func downloadMedia(
        accountRef: String,
        groupIdHex: String,
        messageIdHex: String,
        reference: MediaAttachmentReferenceFfi
    ) async throws -> MediaDownloadResultFfi {
        try await marmot.downloadMedia(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            messageIdHex: messageIdHex,
            reference: reference
        )
    }

    func uploadMedia(accountRef: String, groupIdHex: String, request: MediaUploadRequestFfi) async throws
        -> MediaUploadResultFfi
    {
        try await marmot.uploadMedia(accountRef: accountRef, groupIdHex: groupIdHex, request: request)
    }

    func uploadMediaWithClientToken(
        accountRef: String,
        groupIdHex: String,
        request: MediaUploadRequestFfi,
        clientToken: String
    ) async throws -> MediaUploadSubmissionFfi {
        try await marmot.uploadMediaWithClientToken(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            request: request,
            clientToken: clientToken
        )
    }

    func uploadMediaFilesWithClientToken(
        accountRef: String,
        groupIdHex: String,
        request: MediaFileUploadRequestFfi,
        control: MediaFileTransferControlFfi,
        clientToken: String
    ) async throws -> MediaUploadSubmissionFfi {
        try await marmot.uploadMediaFilesWithClientToken(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            request: request,
            control: control,
            clientToken: clientToken
        )
    }

    func sendTextWithClientToken(accountRef: String, groupIdHex: String, text: String, clientToken: String) async throws
        -> LocalSendAcceptanceFfi
    {
        try await marmot.sendTextWithClientToken(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            text: text,
            clientToken: clientToken
        )
    }

    func replyToMessageWithClientToken(
        accountRef: String,
        groupIdHex: String,
        targetMessageId: String,
        text: String,
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi {
        try await marmot.replyToMessageWithClientToken(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            targetMessageId: targetMessageId,
            text: text,
            clientToken: clientToken
        )
    }

    func sendCustomEventWithClientToken(
        accountRef: String,
        groupIdHex: String,
        kind: UInt64,
        tags: [[String]],
        content: String,
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi {
        try await marmot.sendCustomEventWithClientToken(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            kind: kind,
            tags: tags,
            content: content,
            clientToken: clientToken
        )
    }

    func sendCustomEventToMembersWithClientToken(
        accountRef: String,
        groupIdHex: String,
        kind: UInt64,
        tags: [[String]],
        content: String,
        members: [String],
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi {
        try await marmot.sendCustomEventToMembersWithClientToken(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            kind: kind,
            tags: tags,
            content: content,
            members: members,
            clientToken: clientToken
        )
    }

    func sendMessageDraftWithClientToken(
        accountRef: String,
        revision: MessageDraftRevisionFfi,
        attachments: [MediaAttachmentReferenceFfi],
        clientToken: String
    ) async throws -> LocalSendAcceptanceFfi {
        try await marmot.sendMessageDraftWithClientToken(
            accountRef: accountRef,
            revision: revision,
            attachments: attachments,
            clientToken: clientToken
        )
    }

    func localSendStatus(accountRef: String, groupIdHex: String, clientToken: String) throws -> LocalSendStatusFfi? {
        try marmot.localSendStatus(accountRef: accountRef, groupIdHex: groupIdHex, clientToken: clientToken)
    }

    func retryGroupConvergence(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi {
        try await marmot.retryGroupConvergence(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func reactToMessage(accountRef: String, groupIdHex: String, targetMessageId: String, emoji: String) async throws
        -> SendSummaryFfi
    {
        try await marmot.reactToMessage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            targetMessageId: targetMessageId,
            emoji: emoji
        )
    }

    func unreactFromMessage(accountRef: String, groupIdHex: String, targetMessageId: String) async throws
        -> SendSummaryFfi
    {
        try await marmot.unreactFromMessage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            targetMessageId: targetMessageId
        )
    }

    func createTaggedPoll(
        accountRef: String,
        groupIdHex: String,
        question: String,
        options: [String],
        pollType: PollTypeFfi,
        endsAt: UInt64?,
        messageTags: [[String]]
    ) async throws -> SendSummaryFfi {
        try await marmot.createTaggedPoll(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            question: question,
            options: options,
            pollType: pollType,
            endsAt: endsAt,
            messageTags: messageTags
        )
    }

    func discardFailedSend(accountRef: String, groupIdHex: String, messageIdHex: String) async throws
        -> DiscardFailedSendResultFfi
    {
        try await marmot.discardFailedSend(accountRef: accountRef, groupIdHex: groupIdHex, messageIdHex: messageIdHex)
    }

    func castPollVote(accountRef: String, groupIdHex: String, pollEventId: String, optionIds: [String]) async throws
        -> SendSummaryFfi
    {
        try await marmot.castPollVote(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            pollEventId: pollEventId,
            optionIds: optionIds
        )
    }

    func pollVotes(
        accountRef: String,
        groupIdHex: String,
        pollEventId: String,
        afterVotedAt: UInt64?,
        afterVoterAccountIdHex: String?,
        limit: UInt32
    ) throws -> PollVotePageFfi {
        try marmot.pollVotes(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            pollEventId: pollEventId,
            afterVotedAt: afterVotedAt,
            afterVoterAccountIdHex: afterVoterAccountIdHex,
            limit: limit
        )
    }

    func messageReactions(accountRef: String, groupIdHex: String, messageIdHex: String) throws
        -> [TimelineUserReactionFfi]
    {
        try marmot.messageReactions(accountRef: accountRef, groupIdHex: groupIdHex, messageIdHex: messageIdHex)
    }

    func deleteMessage(accountRef: String, groupIdHex: String, targetMessageId: String) async throws -> SendSummaryFfi {
        try await marmot.deleteMessage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            targetMessageId: targetMessageId
        )
    }

    func editMessage(accountRef: String, groupIdHex: String, targetMessageId: String, content: String) async throws
        -> SendSummaryFfi
    {
        try await marmot.editMessage(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            targetMessageId: targetMessageId,
            content: content
        )
    }

    func parseMarkdown(text: String) -> MarkdownDocumentFfi {
        marmot.parseMarkdown(text: text)
    }

    func subscribeAccountAttention() async throws -> AccountAttentionSubscription {
        try await marmot.subscribeAccountAttention()
    }

    func accountAttentionSnapshot(subscription: AccountAttentionSubscription) -> AccountAttentionSnapshotFfi? {
        subscription.snapshot()
    }

    func nextAccountAttentionSnapshot(subscription: AccountAttentionSubscription) async throws
        -> AccountAttentionSnapshotFfi?
    {
        try await subscription.nextCancellable()
    }

    func signOut(accountRef: String, deleteKeyPackages: Bool) async throws -> SignOutOutcomeFfi {
        try await marmot.signOut(accountRef: accountRef, deleteKeyPackages: deleteKeyPackages)
    }

    func signInAccount(accountRef: String) async throws -> AccountSummaryFfi {
        try await marmot.signInAccount(accountRef: accountRef)
    }

    func revealNsec(accountRef: String) throws -> String {
        try marmot.revealNsec(accountRef: accountRef)
    }

    func exportEncryptedSecretKey(accountRef: String, passphrase: String) throws -> String {
        try marmot.exportEncryptedSecretKey(accountRef: accountRef, passphrase: passphrase)
    }

    func deleteGroupLocal(accountRef: String, groupIdHex: String) async throws -> Bool {
        try await marmot.deleteGroupLocal(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func updateMessageRetention(accountRef: String, groupIdHex: String, disappearingMessageSecs: UInt64) async throws
        -> SendSummaryFfi
    {
        try await marmot.updateMessageRetention(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            disappearingMessageSecs: disappearingMessageSecs
        )
    }

    func secureDeleteExpired(accountRef: String, groupIdHex: String) async throws -> SecureDeleteExpiredResultFfi {
        try await marmot.secureDeleteExpired(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func sweepExpiredRetention(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepReportFfi {
        try await marmot.sweepExpiredRetention(accountRef: accountRef, nowMs: nowMs)
    }

    func nextRetentionSweepDue(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepDueFfi {
        try await marmot.nextRetentionSweepDue(accountRef: accountRef, nowMs: nowMs)
    }

    func setChatManuallyUnread(accountRef: String, groupIdHex: String, manuallyUnread: Bool) throws -> ChatListRowFfi? {
        try marmot.setChatManuallyUnread(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            manuallyUnread: manuallyUnread
        )
    }

    func chatNotificationSettings(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi {
        try marmot.chatNotificationSettings(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func setChatMuted(accountRef: String, groupIdHex: String, mutedUntilMs: Int64?) throws
        -> ChatNotificationSettingsFfi
    {
        try marmot.setChatMuted(accountRef: accountRef, groupIdHex: groupIdHex, mutedUntilMs: mutedUntilMs)
    }

    func clearChatMuted(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi {
        try marmot.clearChatMuted(accountRef: accountRef, groupIdHex: groupIdHex)
    }

    func setChatPinned(accountRef: String, groupIdHex: String, pinned: Bool) throws -> ChatPinStateFfi {
        try marmot.setChatPinned(accountRef: accountRef, groupIdHex: groupIdHex, pinned: pinned)
    }

    func recordHostPerformance(
        operation: HostPerformanceOperationFfi,
        durationMs: UInt64,
        outcome: HostPerformanceOutcomeFfi
    ) {
        marmot.recordHostPerformance(operation: operation, durationMs: durationMs, outcome: outcome)
    }

    func backupSettings(accountRef: String) async throws -> BackupSettingsFfi {
        try await marmot.backupSettings(accountRef: accountRef)
    }

    func beginRecoveryWords(accountRef: String) async throws -> RecoveryWordsFfi {
        try await marmot.beginRecoveryWords(accountRef: accountRef)
    }

    func confirmRecoveryWords(accountRef: String, answers: [String]) async throws {
        try await marmot.confirmRecoveryWords(accountRef: accountRef, answers: answers)
    }

    func cancelRecoveryWords(accountRef: String) async throws {
        try await marmot.cancelRecoveryWords(accountRef: accountRef)
    }

    func turnOffBackups(accountRef: String) async throws {
        try await marmot.turnOffBackups(accountRef: accountRef)
    }

    func runDueBackupPass(accountRef: String) async throws -> BackgroundBackupOutcomeFfi {
        try await marmot.runDueBackupPass(accountRef: accountRef)
    }

    func setRuntimeBackupBackgroundConditions(wifi: Bool, charging: Bool) async throws {
        try await marmot.setRuntimeBackupBackgroundConditions(wifi: wifi, charging: charging)
    }

    func backupRestoreStatus(accountRef: String) async throws -> BackupRestoreStatusFfi {
        try await marmot.backupRestoreStatus(accountRef: accountRef)
    }

    func beginBackupRestore(accountRef: String, words: String) async throws -> BackupRestoreStatusFfi {
        try await marmot.beginBackupRestore(accountRef: accountRef, words: words)
    }

    func cancelBackupRestore(accountRef: String, operation: String) async throws -> Bool {
        try await marmot.cancelBackupRestore(accountRef: accountRef, operation: operation)
    }

    func watchBackupRestore(accountRef: String) async throws -> BackupRestoreSubscription {
        try await marmot.watchBackupRestore(accountRef: accountRef)
    }

    func backupRestoreSubscriptionSnapshot(subscription: BackupRestoreSubscription) -> BackupRestoreStatusFfi? {
        subscription.snapshot()
    }

    func nextBackupRestoreStatus(subscription: BackupRestoreSubscription) async throws -> BackupRestoreStatusFfi? {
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

    static func purgeAllAccountKeys() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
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
