import Combine
import Foundation
import MarmotKit
import OSLog
import Observation

private let accountScopeLogger = Logger(subsystem: "com.whitenoise.session", category: "AccountScope")

/// A weak path back to the scope for the models built in its `init`, before `self` can be captured.
@MainActor
private final class AccountScopeReference {
    weak var scope: AccountScope?
}

/// Owns everything whose lifetime is exactly one signed-in account.
///
/// Feature subscriptions register their cancellation with this scope instead of
/// relying on account-id checks after every await. Replacing the scope therefore
/// tears down the old account before the new account can publish view state.
@MainActor
@Observable
final class AccountScope {
    let account: AccountItem
    @ObservationIgnored let runtime: any MarmotRuntime
    let settingsModel: SettingsViewModel
    let chatListModel: ChatListViewModel
    let chatListSelection: ChatListSelectionViewModel
    let chatListSearch: ChatListSearchViewModel
    let globalMessageSearch: SidebarGlobalSearchViewModel
    let attentionModel: AccountAttentionViewModel
    let attachmentPolicy: AttachmentPolicyController
    /// Account-wide retained media & files across every conversation of this profile.
    let attachmentLibrary: AccountAttachmentLibraryViewModel
    let avatarAssets: AvatarAssetStore
    let blockedUsers: BlockedUsersViewModel
    let onboarding: OnboardingCoordinator
    let historyNotices: HistoryNoticesViewModel
    /// Linking this account's devices, its device list, unrecognized sign-ins and the compromise
    /// warning. Inert unless the runtime reports `deviceGroupsEnabled`.
    let deviceLinking: DeviceLinkingViewModel
    /// Which groups, and whether the inbox, are still catching up after time offline.
    let recoveryStatus: AccountRecoveryStatusViewModel
    /// Toasts for queued sends MDK dropped once their group settled (`QueuedIntentRefused`).
    let refusedIntents: RefusedIntentNoticesViewModel
    /// Peer post-quantum key-change alerts (`Marmot.peerPqKeyAlerts`).
    let peerPqKeyAlerts: PeerPqKeyAlertsViewModel
    /// Reports to the White Noise team and Block and Report, with their transient feedback.
    let moderationReporter: ModerationReporter
    /// The download toast: what attachment downloads saved, and which failed in which chat.
    let mediaDownloadNotices = MediaDownloadNoticesViewModel()
    /// The pending invitations whose pictures the user chose to load (`InviteImageHold.swift`).
    let inviteImageReveals = InviteImageReveals()
    /// Session-only avatar reveals under macOS Lockdown Mode (`LockdownModePolicy.swift`).
    let lockdownAvatarReveals = LockdownAvatarReveals()
    /// Installed and discoverable sticker packs, and the sticker images this account has loaded.
    let stickers: StickerLibrary
    /// Installed and discoverable NIP-51 emoji sets, whose emoji every chat's picker offers.
    let emojiSets: EmojiSetLibrary
    /// Asks before a group change MDK refused as advisory (`GroupCatchingUp`,
    /// `GroupCommitUndelivered`) is acknowledged and retried.
    let groupChangeAdvisory: GroupChangeAdvisoryPrompter
    let productAnalytics: ProductAnalyticsRecorder
    /// Answers and controls this account sends to AI agents, pending until an item settles them.
    let agentRequests: AgentRequestLedger
    /// The language this account's messages are translated into, whether that happens without being
    /// asked, and whether translation exists.
    let translationSettings: MessageTranslationSettingsViewModel
    /// The languages being downloaded for this account's translations, and their toast.
    let translationDownloads: TranslationDownloadsViewModel
    /// Per-chat MDK notification mode (`All` / `Only Direct Mentions`) and mute state.
    let chatNotifications: ChatNotificationSettingsController
    /// Read Aloud, one for the account: a passage stays attached to its chat while others are opened.
    let readAloud: ReadAloudViewModel
    /// The one thing in this account's chats that may be making sound.
    private let playbackFocus: MessagePlaybackFocus
    /// Dictations still settling into the draft of a chat this account has left.
    let dictationSettlements = DictationSettlements()
    private(set) var selectedConversationModel: ConversationViewModel?
    /// Groups whose End Group run is in flight. Kept here, observed, rather than read off the
    /// per-group models: those are created lazily from view bodies, so a query over them would not
    /// re-render a surface that rendered before the model existed.
    private(set) var endingGroupIds: Set<String> = []
    @ObservationIgnored private var attachmentPolicyTask: Task<Void, Never>?
    /// Requests for the pictures of invitations the user chose to load, by chat id.
    @ObservationIgnored private var invitationPictureLoads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var cancellations: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var conversations: [String: (model: ConversationViewModel, cancellation: UUID)] = [:]
    @ObservationIgnored private var attachments: [String: (model: AttachmentViewModel, cancellation: UUID)] = [:]
    @ObservationIgnored private var groupSafety: [String: GroupSafetyViewModel] = [:]
    @ObservationIgnored private var groupDisband: [String: GroupDisbandViewModel] = [:]
    @ObservationIgnored private var groupAccountDevices: [String: GroupAccountDevicesViewModel] = [:]
    @ObservationIgnored private let linkedDevicesNotices: LinkedDevicesNoticeFileStore
    @ObservationIgnored private let groupDisbandHooks: GroupDisbandHooks
    /// Keeps what this scope holds under a chat's id with the chat when MDK replaces it.
    @ObservationIgnored private var chatReplacements: AnyCancellable?
    /// Drops what this scope holds under a chat's id once this account deleted the chat.
    @ObservationIgnored private var chatDeletions: AnyCancellable?
    /// The shell's part of deleting a chat, wherever in this scope it was deleted.
    @ObservationIgnored private let chatWasDeleted: @MainActor (_ groupIdHex: String) async -> Void
    @ObservationIgnored private let preferences: AppPreferencesStore
    /// Whether the workspace's voice recorder has the microphone, which Read Aloud must not talk into.
    @ObservationIgnored private let isRecordingVoiceMessage: @MainActor () -> Bool

    init(
        account: AccountItem,
        runtime: any MarmotRuntime,
        preferences: AppPreferencesStore? = nil,
        linkedDevicesNotices: LinkedDevicesNoticeFileStore? = nil,
        translationSettingsStore: (any MessageTranslationSettingsStoring)? = nil,
        translationCatalog: MessageTranslationLanguageCatalog? = nil,
        relayListsDidChange: @escaping @MainActor () -> Void = {},
        attachmentsDidChange: @escaping @MainActor () async -> Void = {},
        removeAccount: DeleteProfileViewModel.RemoveAccount? = nil,
        groupDisbandHooks: GroupDisbandHooks = GroupDisbandHooks(),
        chatsDidChange: @escaping @MainActor (ChatListBatchChanges) async -> Void = { _ in },
        chatWasDeleted: @escaping @MainActor (_ groupIdHex: String) async -> Void = { _ in },
        globalMessageSearchScopes: @escaping @MainActor () -> [GlobalMessageSearchScope] = { [] },
        globalMessageSearchNicknames: @escaping @MainActor () -> ContactNicknames = { .none },
        openAttachmentSource: (@MainActor (_ groupIdHex: String, _ messageIdHex: String) async -> Void)? = nil,
        isRecordingVoiceMessage: @escaping @MainActor () -> Bool = { false },
        chatNotificationsMuteDidChange: @escaping @MainActor () async -> Void = {},
        chatNotificationsErrorDidOccur: @escaping @MainActor (String) -> Void = { _ in },
        isConversationVisible: @escaping @MainActor (_ groupIdHex: String) -> Bool = { _ in false },
        isMessageHidden: @escaping @MainActor (_ groupIdHex: String, _ messageId: String) -> Bool = { _, _ in false },
        readAloudSystem: ReadAloudSystem = ReadAloudSystem(),
        autoReadStore: (any ReadAloudAutoReadStoring)? = nil
    ) {
        self.isRecordingVoiceMessage = isRecordingVoiceMessage
        let resolvedPreferences = preferences ?? AppPreferencesStore.makeDefaultForCurrentProcess()
        self.preferences = resolvedPreferences
        let attachmentPolicy = AttachmentPolicyController(accountRef: account.accountRef, runtime: runtime)
        let blockedUsers = BlockedUsersViewModel(accountRef: account.accountRef, runtime: runtime)
        let productAnalytics = ProductAnalyticsRecorder()
        let groupChangeAdvisory = GroupChangeAdvisoryPrompter()
        let chatListModel = ChatListViewModel(
            account: account,
            runtime: runtime,
            blockedUsersModel: blockedUsers
        )
        let avatarAssets = AvatarAssetStore(accountRef: account.accountRef, runtime: runtime)
        let attachmentLibrary = AccountAttachmentLibraryViewModel(
            accountRef: account.accountRef,
            runtime: runtime,
            onOpenSourceMessage: openAttachmentSource
        )
        let scopeReference = AccountScopeReference()
        let playbackFocus = MessagePlaybackFocus()
        self.playbackFocus = playbackFocus
        let autoReadStore =
            autoReadStore ?? ReadAloudAutoReadFileStore(storageRootPath: runtime.storageRootPath)
        let readAloud = ReadAloudViewModel(
            source: { scopeReference.scope?.selectedConversationModel?.translationSource(messageId: $0) },
            playbackFocus: playbackFocus,
            voices: readAloudSystem.voices,
            makeSpeaker: readAloudSystem.makeSpeaker,
            // The microphone would take the spoken passage into the take or the transcript.
            isMicrophoneBusy: {
                isRecordingVoiceMessage() || scopeReference.scope?.selectedConversationModel?.dictation.isActive == true
            },
            continuation: ReadAloudContinuation(
                makeFeed: { groupIdHex, target, onEvent in
                    ReadAloudFeed(
                        account: account, groupIdHex: groupIdHex, target: target, runtime: runtime,
                        nicknames: globalMessageSearchNicknames, onEvent: onEvent)
                },
                isChatVisible: isConversationVisible,
                blockedAccountIDs: { [blockedUsers] in blockedUsers.knownBlockedAccountIDs },
                isHidden: isMessageHidden,
                autoReadGroupIds: Self.autoReadGroupIds(in: autoReadStore, accountId: account.id),
                saveAutoRead: { isOn, groupIdHex in
                    try autoReadStore.setAutoRead(isOn, groupIdHex: groupIdHex, forAccountId: account.id)
                },
                makeMediaControls: readAloudSystem.makeMediaControls
            )
        )
        self.readAloud = readAloud
        self.account = account
        self.runtime = runtime
        self.groupDisbandHooks = groupDisbandHooks
        self.chatWasDeleted = chatWasDeleted
        self.groupChangeAdvisory = groupChangeAdvisory
        self.settingsModel = SettingsViewModel(
            account: account,
            runtime: runtime,
            attachmentPolicyController: attachmentPolicy,
            blockedUsersModel: blockedUsers,
            productAnalytics: productAnalytics,
            chatListModel: chatListModel,
            relayListsDidChange: relayListsDidChange,
            attachmentsDidChange: { [attachmentLibrary] in
                await attachmentsDidChange()
                await attachmentLibrary.handleAccountHistoryInvalidation()
            },
            clearAvatarCache: { [avatarAssets, chatListModel] in
                try await avatarAssets.clearCache()
                chatListModel.clearAvatarCacheBytes()
            },
            removeAccount: removeAccount
        )
        self.chatListModel = chatListModel
        self.chatListSelection = ChatListSelectionViewModel(
            accountRef: account.accountRef,
            runtime: runtime,
            advisory: groupChangeAdvisory,
            chatsDidChange: chatsDidChange,
            chatWasDeleted: chatWasDeleted
        )
        self.chatListSearch = ChatListSearchViewModel(accountRef: account.accountRef, runtime: runtime)
        let accountRef = account.accountRef
        let localAccountId = account.accountIdHex
        let localDisplayName = account.displayName
        self.globalMessageSearch = SidebarGlobalSearchViewModel(
            filteredSearchRunner: { [blockedUsers] request, cursor, checkCancellation in
                let scopes = globalMessageSearchScopes()
                let nicknames = globalMessageSearchNicknames()
                // The engine drops senders blocked when the page is read; `isBlockedSender` below
                // covers blocks that land later and the list before its first read.
                let blockedSenders = blockedUsers.blockedAccountIDs
                return try await FFIExecutor.runCancellable { ffiCheckCancellation in
                    try GlobalMessageSearchEngine.searchPage(
                        client: runtime,
                        accountRef: accountRef,
                        localAccountId: localAccountId,
                        localDisplayName: localDisplayName,
                        nicknames: nicknames,
                        scopes: scopes,
                        blockedSenders: blockedSenders,
                        query: request.query,
                        filters: request.filters,
                        cursor: cursor,
                        checkCancellation: {
                            try checkCancellation()
                            try ffiCheckCancellation()
                        }
                    )
                }
            },
            isBlockedSender: { [blockedUsers] sender in
                blockedUsers.hidesMessageText(from: sender, selfAccountID: localAccountId)
            },
            validateResult: { [blockedUsers] result, checkCancellation in
                let scopes = globalMessageSearchScopes()
                let blockedSenders = blockedUsers.blockedAccountIDs
                return try await FFIExecutor.runCancellable { ffiCheckCancellation in
                    try GlobalMessageSearchEngine.isResultAdmissible(
                        result,
                        client: runtime,
                        accountRef: accountRef,
                        scopes: scopes,
                        blockedSenders: blockedSenders,
                        checkCancellation: {
                            try checkCancellation()
                            try ffiCheckCancellation()
                        }
                    )
                }
            },
            groupSenderLoader: { groupIdHex in
                let details = try await runtime.groupDetails(accountRef: accountRef, groupIdHex: groupIdHex)
                let nicknames = globalMessageSearchNicknames()
                // Return all members unfiltered here; `SidebarMessageSearchFilterOptions.senderOptions`
                // applies block-list visibility (including unknown block-list state) reactively on
                // render so members are never permanently dropped before the block list loads or
                // after someone is unblocked.
                return details.members.compactMap { member in
                    member.messageSearchSenderOption(
                        localAccountIdHex: localAccountId,
                        localDisplayName: localDisplayName,
                        nicknames: nicknames,
                        isBlocked: false,
                        fallbackDisplayName: { runtime.displayName(accountIdHex: $0) }
                    )
                }
            }
        )
        self.attentionModel = AccountAttentionViewModel(runtime: runtime)
        self.attachmentPolicy = attachmentPolicy
        self.avatarAssets = avatarAssets
        self.blockedUsers = blockedUsers
        self.onboarding = OnboardingCoordinator(
            accountRef: account.accountRef,
            runtime: runtime,
            isExternalSigner: account.externalSigning
        )
        self.historyNotices = HistoryNoticesViewModel(
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            runtime: runtime
        )
        let linkedDevicesNotices =
            linkedDevicesNotices ?? LinkedDevicesNoticeFileStore(storageRootPath: runtime.storageRootPath)
        self.linkedDevicesNotices = linkedDevicesNotices
        self.deviceLinking = DeviceLinkingViewModel(
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            runtime: runtime,
            noticeStore: linkedDevicesNotices,
            requestLedger: DeviceLinkRequestLedger(defaults: resolvedPreferences.defaults)
        )
        self.recoveryStatus = AccountRecoveryStatusViewModel(
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            runtime: runtime
        )
        self.refusedIntents = RefusedIntentNoticesViewModel(
            accountIdHex: account.accountIdHex,
            runtime: runtime
        )
        self.peerPqKeyAlerts = PeerPqKeyAlertsViewModel(
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            runtime: runtime
        )
        self.productAnalytics = productAnalytics
        self.moderationReporter = ModerationReporter(
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            runtime: runtime,
            blockedUsers: blockedUsers
        )
        self.stickers = StickerLibrary(
            accountRef: account.accountRef,
            runtime: runtime,
            defaultPackLedger: StickerDefaultPackLedger(defaults: resolvedPreferences.defaults)
        )
        self.emojiSets = EmojiSetLibrary(accountRef: account.accountRef, runtime: runtime)
        self.agentRequests = AgentRequestLedger(
            accountRef: account.accountRef,
            accountIdHex: account.accountIdHex,
            runtime: runtime
        )
        self.attachmentLibrary = attachmentLibrary
        self.translationSettings = MessageTranslationSettingsViewModel(
            accountId: account.id,
            store: translationSettingsStore
                ?? MessageTranslationSettingsFileStore(storageRootPath: runtime.storageRootPath),
            catalog: translationCatalog
        )
        self.translationDownloads = TranslationDownloadsViewModel(
            hooks: .init(isInstalled: { [translationSettings] language, other in
                await translationSettings.isInstalled(language, with: other)
            })
        )
        self.chatNotifications = ChatNotificationSettingsController(
            accountId: account.id,
            accountRef: account.accountRef,
            runtime: runtime,
            onMuteChanged: chatNotificationsMuteDidChange,
            onBackgroundError: chatNotificationsErrorDidOccur
        )
        scopeReference.scope = self
        translationSettings.targetDidChange = { [weak self] target in
            guard let self else { return }
            for owned in conversations.values {
                owned.model.translation.setTarget(target)
            }
        }
        translationSettings.automaticDidChange = { [weak self] in
            guard let self else { return }
            for owned in conversations.values {
                owned.model.translation.automaticModeDidChange()
            }
        }
        chatReplacements = ChatReplacement.announcements(from: runtime)
            .filter { $0.accountId == account.id }
            .sink { [translationSettings] in
                readAloud.conversationWasReplaced(groupIdHex: $0.oldGroupIdHex, by: $0.newGroupIdHex)
                translationSettings.chatWasReplaced($0.oldGroupIdHex, by: $0.newGroupIdHex)
            }
        chatDeletions = DeletedChat.announcements(from: runtime)
            .filter { $0.accountId == account.id }
            .sink { readAloud.conversationWasDeleted(groupIdHex: $0.groupIdHex) }
        chatListSelection.isEnding = { [weak self] groupIdHex in
            self?.endingGroupIds.contains(groupIdHex) == true
        }
        chatListSelection.chatNotificationsMutationVersion = { [weak chatNotifications] groupIdHex in
            chatNotifications?.currentMutationVersion(for: groupIdHex)
        }
        chatListSelection.chatNotificationsDidUpdate = { [weak chatNotifications] settings, expectedVersion in
            chatNotifications?.record(settings, expectedVersion: expectedVersion)
        }
        deviceLinking.onDidEnableGroupAccountDevices = { [weak self] groupIdHex in
            await self?.groupAccountDevices[groupIdHex]?.markEnabledAndRefresh()
        }
        inviteImageReveals.loadPictures = { [weak self] chatID in
            self?.loadInvitationPictures(chatID: chatID)
        }
    }

    /// The chats opted into Auto-Read. Choices that cannot be read are off: nothing speaks unasked.
    private static func autoReadGroupIds(in store: any ReadAloudAutoReadStoring, accountId: String) -> Set<String> {
        do {
            return try store.load(forAccountId: accountId)
        } catch {
            accountScopeLogger.error(
                "Failed to read Auto-Read choices: \(StorageErrorDiagnostics.publicSummary(for: error), privacy: .public)"
            )
            return []
        }
    }

    /// Asks MDK for the pictures of an invitation the user chose to load: its chat-list avatar
    /// and, when the invitation is open, its header and everyone in its transcript. MDK fetches a
    /// pending invitation's avatars only once asked; a blocked person's stay held (`AvatarDemand`).
    func loadInvitationPictures(chatID: String) {
        let blocked = blockedUsers.knownBlockedAccountIDs
        var demand = AvatarDemand()
        if let row = chatListModel.presentedRow(groupIdHex: chatID) {
            demand.addChat(row.avatarAsset, presentation: row.presentation, blockedAccountIDs: blocked)
        }
        if let model = selectedConversationModel, model.groupIdHex == chatID, let snapshot = model.snapshot {
            demand.append(.conversation(snapshot, isHeldInvitation: false, blockedAccountIDs: blocked))
        }
        guard !demand.assets.isEmpty else { return }
        invitationPictureLoads[chatID]?.cancel()
        invitationPictureLoads[chatID] = Task { [weak self, avatarAssets] in
            await avatarAssets.load(demand)
            guard !Task.isCancelled else { return }
            self?.invitationPictureLoads[chatID] = nil
        }
    }

    func start(connectivityAvailable: Bool) {
        chatListModel.start()
        attentionModel.start()
        blockedUsers.start()
        onboarding.start()
        historyNotices.start()
        recoveryStatus.start()
        refusedIntents.start()
        peerPqKeyAlerts.start()
        deviceLinking.start()
        agentRequests.start()
        translationSettings.refreshAvailabilityIfNeeded()
        let lockdownObserverID = LockdownModeMonitor.shared.observeChanges { [weak self] _ in
            guard let self else { return }
            self.attachmentPolicyTask?.cancel()
            self.attachmentPolicyTask = Task { [attachmentPolicy = self.attachmentPolicy] in
                await attachmentPolicy.refreshForCurrentConnectivity()
            }
        }
        let diagnosticsTask = Task { [settingsModel] in
            await settingsModel.diagnostics.load()
        }
        addCancellation {
            [
                chatListModel, attentionModel, blockedUsers, onboarding, historyNotices, recoveryStatus,
                refusedIntents, peerPqKeyAlerts, productAnalytics, settingsModel,
                groupChangeAdvisory,
                moderationReporter, stickers,
                emojiSets, chatListSelection, chatListSearch, globalMessageSearch, deviceLinking, agentRequests,
                translationSettings, translationDownloads, chatNotifications, attachmentLibrary, lockdownAvatarReveals
            ] in
            LockdownModeMonitor.shared.removeObserver(lockdownObserverID)
            lockdownAvatarReveals.reset()
            translationSettings.stop()
            translationDownloads.stop()
            chatNotifications.stop()
            agentRequests.stop()
            attachmentLibrary.stop()
            peerPqKeyAlerts.stop()
            chatListModel.stop()
            chatListSelection.stop()
            chatListSearch.stop()
            globalMessageSearch.stop()
            attentionModel.stop()
            blockedUsers.stop()
            onboarding.stop()
            historyNotices.stop()
            recoveryStatus.stop()
            refusedIntents.stop()
            deviceLinking.stop()
            // Close this retired account's prompter so a waiting or late advisory never strands
            // an in-flight group commit after the alert host switches to another account.
            groupChangeAdvisory.close()
            productAnalytics.deactivate()
            settingsModel.deactivate()
            moderationReporter.stop()
            stickers.stop()
            emojiSets.stop()
        }
        own(diagnosticsTask)
        updateConnectivity(available: connectivityAvailable)
    }

    func updateConnectivity(available: Bool) {
        attachmentPolicyTask?.cancel()
        attachmentPolicyTask = Task { [attachmentPolicy] in
            await attachmentPolicy.refresh(connectivityAvailable: available)
        }
    }

    @discardableResult
    func own(_ task: Task<Void, Never>) -> UUID {
        addCancellation { task.cancel() }
    }

    @discardableResult
    func addCancellation(_ cancellation: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        cancellations[id] = cancellation
        return id
    }

    func releaseCancellation(_ id: UUID) {
        cancellations[id] = nil
    }

    /// Conversations open in `.automatic`: MarmotKit anchors the window on the first unread row,
    /// which the transcript positions under a "New messages" divider, else on the latest row.
    func conversationModel(
        groupIdHex: String,
        mode: ConversationOpenModeFfi = .automatic,
        messageIdHex: String? = nil
    ) -> ConversationViewModel {
        if let existing = conversations[groupIdHex]?.model {
            return existing
        }
        let model = ConversationViewModel(
            account: account,
            groupIdHex: groupIdHex,
            runtime: runtime,
            productAnalytics: productAnalytics,
            stickers: stickers,
            emojiSets: emojiSets,
            isBlocked: { [blockedUsers = self.blockedUsers] in blockedUsers.isBlocked(accountID: $0) },
            mayFetchLinkPreviews: { [preferences = self.preferences] in preferences.linkPreview.showsPreviews },
            agentRequests: agentRequests,
            dictationSettlements: dictationSettlements,
            translationSettings: translationSettings,
            translationDownloads: translationDownloads,
            readAloud: readAloud,
            playbackFocus: playbackFocus,
            isRecordingVoiceMessage: isRecordingVoiceMessage
        )
        let cancellation = addCancellation { [model] in model.stop() }
        conversations[groupIdHex] = (model, cancellation)
        model.start(mode: mode, messageIdHex: messageIdHex)
        return model
    }

    @discardableResult
    func selectConversation(
        groupIdHex: String,
        mode: ConversationOpenModeFfi = .automatic,
        messageIdHex: String? = nil
    ) -> ConversationViewModel {
        if let selectedConversationModel, selectedConversationModel.groupIdHex == groupIdHex {
            return selectedConversationModel
        }
        let staleGroupIds = conversations.keys.filter { $0 != groupIdHex }
        for existingGroupId in staleGroupIds {
            releaseConversation(groupIdHex: existingGroupId)
        }
        let model = conversationModel(groupIdHex: groupIdHex, mode: mode, messageIdHex: messageIdHex)
        selectedConversationModel = model
        return model
    }

    func releaseSelectedConversation() {
        guard let groupIdHex = selectedConversationModel?.groupIdHex else { return }
        selectedConversationModel = nil
        releaseConversation(groupIdHex: groupIdHex)
    }

    func releaseConversation(groupIdHex: String) {
        guard let owned = conversations.removeValue(forKey: groupIdHex) else { return }
        if selectedConversationModel === owned.model {
            selectedConversationModel = nil
        }
        releaseCancellation(owned.cancellation)
        owned.model.stop()
        releaseAttachments(groupIdHex: groupIdHex)
        groupSafety[groupIdHex] = nil
        groupDisband[groupIdHex] = nil
        groupAccountDevices[groupIdHex] = nil
    }

    func attachmentModel(groupIdHex: String) -> AttachmentViewModel {
        if let existing = attachments[groupIdHex]?.model {
            return existing
        }
        let model = AttachmentViewModel(accountRef: account.accountRef, groupIdHex: groupIdHex, runtime: runtime)
        let cancellation = addCancellation { [model] in model.stopTransferObservation() }
        attachments[groupIdHex] = (model, cancellation)
        return model
    }

    func releaseAttachments(groupIdHex: String) {
        guard let owned = attachments.removeValue(forKey: groupIdHex) else { return }
        releaseCancellation(owned.cancellation)
        owned.model.stopTransferObservation()
    }

    func safetyModel(groupIdHex: String) -> GroupSafetyViewModel {
        if let existing = groupSafety[groupIdHex] { return existing }
        let model = GroupSafetyViewModel(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            runtime: runtime,
            historyNotices: historyNotices,
            moderation: moderationReporter,
            chatWasDeleted: chatWasDeleted
        )
        groupSafety[groupIdHex] = model
        return model
    }

    func disbandModel(groupIdHex: String) -> GroupDisbandViewModel {
        if let existing = groupDisband[groupIdHex] { return existing }
        // A bulk leave from the chat list is a group commit too: End Group waits it out, as it
        // waits out the shell's own commits.
        var hooks = groupDisbandHooks
        let isShellCommitInFlight = hooks.isOtherGroupCommitInFlight
        hooks.isOtherGroupCommitInFlight = { [chatListSelection] in
            isShellCommitInFlight() || chatListSelection.isLeaving
        }
        let model = GroupDisbandViewModel(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            runtime: runtime,
            hooks: hooks,
            onEndingChanged: { [weak self] ending in
                if ending {
                    self?.endingGroupIds.insert(groupIdHex)
                } else {
                    self?.endingGroupIds.remove(groupIdHex)
                }
            }
        )
        groupDisband[groupIdHex] = model
        return model
    }

    /// Whether this group lets members' linked devices join, and the optional admin shortcut to
    /// turn it on immediately. Pane changes ask through the account's shared advisory prompter,
    /// hosted in `ContentView`.
    func accountDevicesModel(groupIdHex: String) -> GroupAccountDevicesViewModel {
        if let existing = groupAccountDevices[groupIdHex] { return existing }
        let model = GroupAccountDevicesViewModel(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            runtime: runtime,
            advisory: groupChangeAdvisory
        )
        groupAccountDevices[groupIdHex] = model
        return model
    }

    func cancelAll() async {
        // First: nothing of this account may be heard once another is being opened.
        readAloud.end()
        attachmentPolicyTask?.cancel()
        attachmentPolicyTask = nil
        for load in invitationPictureLoads.values {
            load.cancel()
        }
        invitationPictureLoads.removeAll()
        let pending = Array(cancellations.values)
        cancellations.removeAll()
        selectedConversationModel = nil
        conversations.removeAll()
        attachments.removeAll()
        groupSafety.removeAll()
        groupDisband.removeAll()
        groupAccountDevices.removeAll()
        for cancel in pending {
            cancel()
        }
        // After the conversations stop: a dictation they handed off writes nothing once the
        // account is gone.
        dictationSettlements.retireAll()
        await attachmentPolicy.revoke()
    }
}
