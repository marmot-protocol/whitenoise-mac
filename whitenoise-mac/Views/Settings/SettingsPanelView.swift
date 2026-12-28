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
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let model: SettingsViewModel
    let deviceLinking: DeviceLinkingViewModel
    var appLock: (any AppLockPresenting)?

    var page: SettingsPage = .profile
    @State private var loadedLegacyAccountID: String?

    private var loadKey: SettingsPanelLoadKey {
        SettingsPanelLoadKey(accountID: workspace.activeAccountId, page: page)
    }

    var body: some View {
        Group {
            switch page {
            case .overview:
                ProfileSettingsView()
            case .preferences:
                PreferencesSettingsView(translationSettings: session.accountScope?.translationSettings)
            case .profile:
                ProfileSettingsView()
            case .identityKeys:
                ProfileKeysSettingsView(model: model.profileKeys, remoteSigner: model.remoteSigner)
            case .devices:
                DevicesSettingsView(
                    model: deviceLinking,
                    // An unnamed account has no profile caption in the device sheet.
                    profileName: workspace.activeAccount.flatMap { account in
                        let name = AccountWipeConfirmation.challenge(for: account, fallback: "")
                        return name.isEmpty ? nil : name
                    },
                    otherProfileRequests: session.linkRequests.requests(
                        excluding: workspace.activeAccount?.accountIdHex,
                        accounts: workspace.signedInAccounts,
                        requestLedger: DeviceLinkRequestLedger(defaults: workspace.preferences.defaults)
                    ),
                    onReviewOtherProfile: { request in
                        if let account = workspace.signedInAccounts.first(where: {
                            $0.accountIdHex.lowercased() == request.accountIdHex
                        }) {
                            if request.hasRepeatedRequests {
                                session.requestRepeatedLinkRequestsAction(forAccountIdHex: request.accountIdHex)
                            } else {
                                session.requestLinkPromptReview(forAccountIdHex: request.accountIdHex)
                            }
                            workspace.selectAccount(account)
                        }
                    }
                )
            case .relays:
                RelaySettingsView(model: model.relays)
            case .proxy:
                ProxySettingsPage(model: ProxySettingsModel.forWorkspace(workspace))
            case .keyPackages:
                KeyPackageSettingsView(model: model.keyPackageSettings)
            case .appearance:
                AppearanceSettingsView()
            case .privacySecurity:
                PrivacySecuritySettingsView(
                    model: model.diagnostics,
                    blockedUsers: model.blockedUsersModel,
                    gifPreference: workspace.preferences.remoteGIFLoading,
                    stickerPreference: workspace.preferences.stickerLoading,
                    linkPreviewPreference: workspace.preferences.linkPreview,
                    appLock: appLock
                )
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
                    source: .workspace(
                        workspace,
                        isVisiting: { settings?.isPresented == true && settings?.page == .support },
                        showMain: { settings?.showSupportConversation() }
                    )
                )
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
                loadedLegacyAccountID != accountID || workspace.publishedProfile == nil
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
        case .preferences, .devices, .relays, .proxy, .keyPackages, .appearance, .privacySecurity, .blockedUsers,
            .storage,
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
