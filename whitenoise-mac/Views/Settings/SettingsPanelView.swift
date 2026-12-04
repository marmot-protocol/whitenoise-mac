//
//  SettingsPanelView.swift
//  whitenoise-mac
//
//  The settings surface's router: one page per `SettingsPage`, each of them a file of
//  its own beside this one. Switching identities is not a page here — it lives in the
//  switcher at the top of the settings drawer, in SettingsAccountSwitcherViews.swift.
//

import SwiftUI

struct SettingsPanelView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    let model: SettingsViewModel
    let deviceLinking: DeviceLinkingViewModel

    var page: SettingsPage = .profile
    @State private var loadedLegacyAccountID: String?
    /// The embedded support chat's "delete selected messages" confirmation, as the detail pane keeps its own.
    @State private var isDeletingSupportMessageSelection = false

    private var loadKey: SettingsPanelLoadKey {
        SettingsPanelLoadKey(accountID: workspace.activeAccountId, page: page)
    }

    var body: some View {
        Group {
            switch page {
            case .overview:
                ProfileSettingsView()
            case .preferences:
                PreferencesSettingsView()
            case .profile:
                ProfileSettingsView()
            case .identityKeys:
                ProfileKeysSettingsView(model: model.profileKeys)
            case .devices:
                DevicesSettingsView(
                    model: deviceLinking,
                    profileName: workspace.activeAccount?.displayName,
                    otherProfileRequests: session.linkRequests.requests(
                        excluding: workspace.activeAccount?.accountIdHex, accounts: workspace.signedInAccounts),
                    onReviewOtherProfile: { request in
                        if let account = workspace.signedInAccounts.first(where: {
                            $0.accountIdHex.lowercased() == request.accountIdHex
                        }) {
                            workspace.selectAccount(account)
                        }
                    }
                )
            case .relays:
                RelaySettingsView(model: model.relays)
            case .keyPackages:
                KeyPackageSettingsView(model: model.keyPackageSettings)
            case .appearance:
                AppearanceSettingsView()
            case .privacySecurity:
                PrivacySecuritySettingsView(model: model.diagnostics)
            case .blockedUsers:
                BlockedUsersSettingsView(model: model.blockedUsersModel)
            case .notifications:
                NotificationsSettingsView()
            case .storage:
                StorageSettingsView(model: model.storage)
            case .manageStorage:
                ManageStorageSettingsView(
                    model: model.manageStorage,
                    nicknames: workspace.activeContactNicknames
                )
            case .agents:
                AIAgentsSettingsView(model: model.agentSettings)
            case .support:
                SupportSettingsView(
                    model: model.support,
                    source: .workspace(workspace),
                    selectedChatId: workspace.selectedChat?.id
                ) {
                    // The selected conversation exactly as the main window's detail pane draws it.
                    if let chat = workspace.selectedChat,
                        let scope = session.accountScope,
                        scope.account.id == workspace.activeAccountId
                    {
                        if let conversation = scope.selectedConversationModel,
                            conversation.groupIdHex == chat.id
                        {
                            ConversationView(
                                chat: chat,
                                model: conversation,
                                scope: scope,
                                isDeletingMessageSelection: $isDeletingSupportMessageSelection
                            )
                        } else {
                            ConversationSwitchingPlaceholderView(
                                chat: chat,
                                metadata: workspace.conversationMetadataByChat[chat.id]
                            )
                        }
                    }
                }
            case .donate:
                DonateSettingsView()
            case .developerMode:
                DeveloperModeSettingsView(model: model.diagnostics)
            case .quarantinedGroups:
                QuarantinedGroupsSettingsView(model: model.quarantinedGroups)
            case .deleteProfile:
                if let account = workspace.activeAccount {
                    DeleteProfileSettingsView(
                        model: model.deleteProfile,
                        account: account,
                        isAccountMutationInProgress: workspace.isAccountMutationInProgress,
                        handsOffToLinkedDevices: session.accountScope.map {
                            $0.account.id == account.id && !$0.deviceLinking.otherDevices.isEmpty
                        } == true
                    )
                }
            }
        }
        .task(id: loadKey) {
            guard page.usesLegacyWorkspaceSettings,
                let accountID = workspace.activeAccountId,
                loadedLegacyAccountID != accountID
            else { return }
            loadedLegacyAccountID = accountID
            await workspace.loadSettingsData()
        }
    }
}

private struct SettingsPanelLoadKey: Equatable {
    let accountID: String?
    let page: SettingsPage
}

private extension SettingsPage {
    var usesLegacyWorkspaceSettings: Bool {
        switch self {
        case .overview, .profile, .identityKeys, .notifications:
            true
        case .preferences, .devices, .relays, .keyPackages, .appearance, .privacySecurity, .blockedUsers, .storage,
            .manageStorage, .agents, .support, .donate, .developerMode, .quarantinedGroups, .deleteProfile:
            false
        }
    }
}

#Preview {
    SettingsPanelView(model: .preview(), deviceLinking: .preview())
        .environment(WorkspaceState.preview())
        .environment(SessionState())
        .frame(width: 760, height: 640)
}
