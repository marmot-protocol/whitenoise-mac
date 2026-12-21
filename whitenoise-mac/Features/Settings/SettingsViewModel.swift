import Observation

@MainActor
@Observable
final class SettingsViewModel {
    let agentSettings: AgentSettingsViewModel
    let blockedUsersModel: BlockedUsersViewModel?
    let keyPackageSettings: KeyPackageSettingsViewModel
    let profileKeys: ProfileKeysViewModel
    let remoteSigner: RemoteSignerSettingsViewModel
    let relays: RelaySettingsViewModel
    let quarantinedGroups: QuarantinedGroupsViewModel
    let storage: StorageSettingsViewModel
    let manageStorage: ManageStorageViewModel
    let historyBackups: HistoryBackupsViewModel
    let diagnostics: DiagnosticsSettingsViewModel
    let deleteProfile: DeleteProfileViewModel
    let support: SupportChatViewModel

    init(
        account: AccountItem,
        runtime: (any MarmotRuntime)?,
        attachmentPolicyController: AttachmentPolicyController? = nil,
        blockedUsersModel: BlockedUsersViewModel? = nil,
        productAnalytics: ProductAnalyticsRecorder? = nil,
        chatListModel: ChatListViewModel? = nil,
        relayListsDidChange: @escaping @MainActor () -> Void = {},
        attachmentsDidChange: @escaping @MainActor () async -> Void = {},
        clearAvatarCache: (@MainActor () async throws -> Void)? = nil,
        removeAccount: DeleteProfileViewModel.RemoveAccount? = nil,
        onBackupScheduleNeedsSync: @escaping @MainActor () async -> Void = {}
    ) {
        agentSettings = AgentSettingsViewModel(account: account)
        self.blockedUsersModel = blockedUsersModel
        keyPackageSettings = KeyPackageSettingsViewModel(accountRef: account.accountRef, runtime: runtime)
        profileKeys = ProfileKeysViewModel(accountRef: account.accountRef, runtime: runtime)
        remoteSigner = RemoteSignerSettingsViewModel(
            accountRef: account.accountRef,
            isExternalSigner: account.externalSigning,
            runtime: runtime
        )
        relays = RelaySettingsViewModel(
            accountRef: account.accountRef,
            runtime: runtime,
            relayListsDidChange: relayListsDidChange
        )
        quarantinedGroups = QuarantinedGroupsViewModel(accountRef: account.accountRef, runtime: runtime)
        storage = StorageSettingsViewModel(
            accountRef: account.accountRef,
            runtime: runtime,
            attachmentPolicyController: attachmentPolicyController
        )
        manageStorage = ManageStorageViewModel(
            accountRef: account.accountRef,
            activeAccountIdHex: account.accountIdHex,
            runtime: runtime,
            chatList: chatListModel,
            attachmentsDidChange: attachmentsDidChange,
            clearAvatarCache: clearAvatarCache
        )
        historyBackups = HistoryBackupsViewModel(
            accountRef: account.accountRef,
            runtime: runtime,
            onScheduleNeedsSync: onBackupScheduleNeedsSync
        )
        diagnostics = DiagnosticsSettingsViewModel(
            runtime: runtime,
            productAnalytics: productAnalytics
        )
        deleteProfile = DeleteProfileViewModel(removeAccount: removeAccount)
        support = SupportChatViewModel(pubkey: SupportContactBuildConfig.current()?.pubkey, runtime: runtime)
    }

    static func preview() -> SettingsViewModel {
        SettingsViewModel(account: AccountItem.samples[0], runtime: nil)
    }

    func deactivate() {
        relays.deactivate()
        profileKeys.reset()
        remoteSigner.reset()
        historyBackups.deactivate()
    }
}
