import Combine
import Foundation
import Observation

/// Routes inline Settings for the current workspace. An account's form and sheet state is
/// discarded when its account changes.
@MainActor
@Observable
final class SettingsWindowCoordinator {
    private(set) var page: SettingsPage = .profile
    private(set) var accountID: String?
    private(set) var pendingPage: SettingsPage?
    /// Settings-owned error text so Settings and main-window Chat Info never clobber or display
    /// each other's failures.
    private(set) var lastError: String?

    var isPresented: Bool { accountID != nil }
    var parentPage: SettingsPage { page == .overview ? .profile : page.drawerPage }

    private var interruptedPage: SettingsPage?
    private var addProfileReturn: AddProfileReturn?
    private var lastErrorAccountID: String?
    @ObservationIgnored private weak var workspace: WorkspaceState?
    @ObservationIgnored private var handoffs: AnyCancellable?
    @ObservationIgnored private var showWindow: (() -> Void)?
    @ObservationIgnored private var showMainWindow: (() -> Void)?

    private struct AddProfileReturn {
        let accountID: String
        let page: SettingsPage
    }

    init(workspace: WorkspaceState) {
        self.workspace = workspace
        handoffs = NotificationCenter.default.publisher(for: .workspaceAccountPresentation)
            .sink { [weak self, weak workspace] notification in
                guard let self, let workspace, notification.object as? WorkspaceState === workspace,
                    let event = notification.userInfo?[WorkspaceAccountPresentation.eventKey]
                        as? WorkspaceAccountPresentation
                else { return }

                switch event {
                case .settingsHandoff:
                    self.routeAccountMutation()
                case .chooserSelectedAccount:
                    self.completeChooserHandoff()
                case .cancelledAddProfile:
                    self.returnFromAddProfile()
                case .focusMainWindow:
                    self.addProfileReturn = nil
                    self.focusMainWindow()
                case .settingsError(let message, let originAccountID):
                    let currentAccountID = self.accountID ?? workspace.activeAccountId
                    if let originAccountID, let currentAccountID, originAccountID != currentAccountID {
                        return
                    }
                    self.lastError = message
                    self.lastErrorAccountID = message == nil ? nil : (originAccountID ?? currentAccountID)
                case .clearSettingsErrorIfEquals(let expected):
                    if self.lastError == expected {
                        self.lastError = nil
                        self.lastErrorAccountID = nil
                    }
                }
            }
    }

    func installPresentationActions(showSettings: @escaping () -> Void, showMain: @escaping () -> Void) {
        showWindow = showSettings
        showMainWindow = showMain
    }

    func focusMainWindow() {
        showMainWindow?()
    }

    func open(at destination: SettingsPage? = nil, show: (() -> Void)? = nil) {
        guard let workspace, workspace.showsMessengerChrome, let account = workspace.activeAccount else { return }
        if let lastErrorAccountID, lastErrorAccountID != account.id {
            lastError = nil
            self.lastErrorAccountID = nil
        }
        if let destination {
            navigate(to: destination)
        } else if accountID == nil {
            navigate(to: .profile)
        }
        accountID = account.id
        pendingPage = nil
        interruptedPage = nil
        (show ?? showWindow)?()
    }

    func navigate(to destination: SettingsPage) {
        guard let workspace, workspace.showsMessengerChrome else { return }
        page = availablePage(destination, developerModeEnabled: workspace.developerMode)
        lastError = nil
        lastErrorAccountID = nil
    }

    func beginAddProfile() {
        guard let workspace, workspace.showsMessengerChrome, let accountID,
            accountID == workspace.activeAccountId
        else { return }
        addProfileReturn = AddProfileReturn(accountID: accountID, page: page)
        close()
        workspace.showAccountOnboarding()
        focusMainWindow()
    }

    /// Called when the account, readiness, or available destinations change. A disappearing
    /// account removes its forms immediately, even if the account mutation is still finishing.
    func synchronize() {
        guard let workspace else { return }
        if case .bootstrapping = workspace.phase {
            return
        }
        if let origin = addProfileReturn,
            !workspace.signedInAccounts.contains(where: { $0.id == origin.accountID })
                || workspace.phase == .ready
        {
            addProfileReturn = nil
        }
        if workspace.signedInAccounts.isEmpty {
            pendingPage = nil
            interruptedPage = nil
        }
        guard workspace.showsMessengerChrome, let activeID = workspace.activeAccount?.id else {
            if accountID != nil {
                if !workspace.signedInAccounts.isEmpty { interruptedPage = page }
                close()
                focusMainWindow()
            }
            return
        }
        if let lastErrorAccountID, lastErrorAccountID != activeID {
            lastError = nil
            self.lastErrorAccountID = nil
        }
        // Switching via the chooser delivers its route synchronously. Reaching a ready account
        // through another path (for example, adding a profile from the chooser) consumes the chooser.
        pendingPage = nil
        interruptedPage = nil
        if let accountID, accountID != activeID {
            page = page.pageAfterActiveAccountChange
            self.accountID = activeID
            lastError = nil
            lastErrorAccountID = nil
        }
        page = availablePage(page, developerModeEnabled: workspace.developerMode)
    }

    func close() {
        accountID = nil
        lastError = nil
        lastErrorAccountID = nil
    }

    private func routeAccountMutation() {
        guard let workspace else { return }
        let destination =
            pendingPage ?? (accountID == nil ? interruptedPage : page)?.pageAfterActiveAccountChange
        interruptedPage = nil

        if workspace.showsMessengerChrome {
            pendingPage = nil
            // Preserve errors from the account operation. Page changes initiated in the Settings
            // window clear the old form's error, while a handoff may carry one for the survivor.
            page = availablePage(destination ?? .overview, developerModeEnabled: workspace.developerMode)
            accountID = workspace.activeAccount?.id
            showWindow?()
        } else if workspace.phase == .ready, !workspace.signedInAccounts.isEmpty {
            pendingPage = destination ?? .overview
            close()
            focusMainWindow()
        } else {
            pendingPage = nil
        }
    }

    /// Reopens Settings after a profile-chooser selection only when an explicit Settings operation
    /// left a pending destination. Cold-launch and remote-unlink choosers leave `pendingPage` nil
    /// so picking a survivor stays in the main window.
    private func completeChooserHandoff() {
        guard let workspace, workspace.showsMessengerChrome else { return }
        interruptedPage = nil
        guard let destination = pendingPage else { return }
        pendingPage = nil
        page = availablePage(destination, developerModeEnabled: workspace.developerMode)
        accountID = workspace.activeAccount?.id
        showWindow?()
    }

    private func returnFromAddProfile() {
        defer { addProfileReturn = nil }
        guard let workspace, let origin = addProfileReturn,
            workspace.activeAccountId == origin.accountID,
            workspace.signedInAccounts.contains(where: { $0.id == origin.accountID })
        else { return }
        open(at: origin.page)
    }

    private func availablePage(_ destination: SettingsPage, developerModeEnabled: Bool) -> SettingsPage {
        if !developerModeEnabled, destination == .keyPackages || destination == .quarantinedGroups {
            return .developerMode
        }
        return destination
    }
}
