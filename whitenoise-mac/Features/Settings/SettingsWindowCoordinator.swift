import AppKit
import Combine
import Observation

/// The Settings window, so chat-window code can tell "Settings is in front" apart from the other
/// reasons the chat window is not key (launch, a notification click, another app).
enum SettingsWindowIdentity {
    static weak var window: NSWindow?

    /// The Settings window, or a sheet on it, is the key window.
    static var isKey: Bool {
        guard let window else { return false }
        return window.isKeyWindow || window.attachedSheet?.isKeyWindow == true
    }
}

/// Routes Settings for the current workspace. An account's form and sheet state lives in
/// the Settings scene and is discarded when its account changes.
@MainActor
@Observable
final class SettingsWindowCoordinator {
    private(set) var page: SettingsPage = .profile
    private(set) var accountID: String?
    private(set) var pendingPage: SettingsPage?
    private(set) var hostsDeviceLinkSheet = false
    /// Settings-owned error text so Settings and main-window Chat Info never clobber or display
    /// each other's failures.
    private(set) var lastError: String?
    /// Pages to step back and forward through from the window toolbar, in memory for this app
    /// session only. Cleared when the window closes or the active profile changes.
    private(set) var backHistory: [SettingsPage] = []
    private(set) var forwardHistory: [SettingsPage] = []

    var isPresented: Bool { accountID != nil }
    var canGoBack: Bool { !backHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }
    var parentPage: SettingsPage { page == .overview ? .profile : page.drawerPage }

    private var interruptedPage: SettingsPage?
    private var addProfileReturn: AddProfileReturn?
    private var lastErrorAccountID: String?
    @ObservationIgnored private weak var workspace: WorkspaceState?
    @ObservationIgnored private weak var window: NSWindow?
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

    func register(_ window: NSWindow, sheetIsPresented: Bool = false) {
        self.window = window
        adoptVisibleWindow()
        updateDeviceLinkHost(sheetIsPresented: sheetIsPresented)
    }

    func didClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === window else { return }
        window = nil
        accountID = nil
        hostsDeviceLinkSheet = false
        clearHistory()
    }

    func updateDeviceLinkHost(sheetIsPresented: Bool) {
        // A sheet already on screen stays on its originating window.
        guard !sheetIsPresented else { return }
        guard let window, accountID != nil else {
            hostsDeviceLinkSheet = false
            return
        }
        hostsDeviceLinkSheet = window.isKeyWindow || NSApp.keyWindow?.sheetParent === window
    }

    func focusMainWindow() {
        showMainWindow?()
    }

    /// A device-link sheet already open on the chat window shares the account's one
    /// `presentedSheet`, so a Devices action in Settings would replace it out of sight. Bring that
    /// window and its sheet forward instead; returns whether it did, so the caller stops there.
    func revealDeviceLinkSheetElsewhere(sheetIsPresented: Bool) -> Bool {
        guard sheetIsPresented, !hostsDeviceLinkSheet else { return false }
        focusMainWindow()
        return true
    }

    func open(at destination: SettingsPage? = nil, show: (() -> Void)? = nil) {
        guard let workspace, workspace.showsMessengerChrome, let account = workspace.activeAccount else { return }
        if let lastErrorAccountID, lastErrorAccountID != account.id {
            lastError = nil
            self.lastErrorAccountID = nil
        }
        if accountID == nil {
            // Reopening starts a fresh history at the requested page, or at the last page of this
            // app session (in memory only), never straight into a profile's deletion.
            showPage(
                availablePage(
                    destination ?? page.pageAfterActiveAccountChange, developerModeEnabled: workspace.developerMode))
        } else if let destination {
            navigate(to: destination)
        }
        accountID = account.id
        pendingPage = nil
        interruptedPage = nil
        if let window, window.isVisible {
            (window.attachedSheet ?? window).makeKeyAndOrderFront(nil)
        } else {
            (show ?? showWindow)?()
        }
    }

    func navigate(to destination: SettingsPage) {
        guard let workspace, workspace.showsMessengerChrome else { return }
        let resolved = availablePage(destination, developerModeEnabled: workspace.developerMode)
        if resolved != page {
            Self.record(page, in: &backHistory)
            forwardHistory.removeAll()
        }
        page = resolved
        trimHistory()
        lastError = nil
        lastErrorAccountID = nil
    }

    func goBack() {
        guard let workspace, workspace.showsMessengerChrome else { return }
        while let previous = backHistory.popLast() {
            let resolved = availablePage(previous, developerModeEnabled: workspace.developerMode)
            guard resolved != page else { continue }
            Self.record(page, in: &forwardHistory)
            showPage(resolved)
            return
        }
    }

    func goForward() {
        guard let workspace, workspace.showsMessengerChrome else { return }
        while let next = forwardHistory.popLast() {
            let resolved = availablePage(next, developerModeEnabled: workspace.developerMode)
            guard resolved != page else { continue }
            Self.record(page, in: &backHistory)
            showPage(resolved)
            return
        }
    }

    private func showPage(_ destination: SettingsPage) {
        page = destination
        trimHistory()
        lastError = nil
        lastErrorAccountID = nil
    }

    /// Delete Profile is never one history step away: it is reached only from its sidebar row.
    private static func record(_ page: SettingsPage, in history: inout [SettingsPage]) {
        guard page != .deleteProfile, history.last != page else { return }
        history.append(page)
    }

    /// Back and Forward always lead somewhere else. Leaving Delete Profile records nothing, so the
    /// page before it can end up on top of the stack (Profile, Delete Profile, Profile); a page
    /// that resolves to the current one (Key Packages with Developer Tools off) is dropped too.
    private func trimHistory() {
        guard let workspace else { return }
        let current = page
        let leadsNowhere = { (entry: SettingsPage) in
            self.availablePage(entry, developerModeEnabled: workspace.developerMode) == current
        }
        while let last = backHistory.last, leadsNowhere(last) { backHistory.removeLast() }
        while let last = forwardHistory.last, leadsNowhere(last) { forwardHistory.removeLast() }
    }

    private func clearHistory() {
        backHistory.removeAll()
        forwardHistory.removeAll()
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
            if accountID != nil || window != nil {
                if accountID != nil, !workspace.signedInAccounts.isEmpty { interruptedPage = page }
                close()
                focusMainWindow()
            }
            return
        }
        if let lastErrorAccountID, lastErrorAccountID != activeID {
            lastError = nil
            self.lastErrorAccountID = nil
        }
        if accountID == nil, window != nil {
            adoptVisibleWindow()
            updateDeviceLinkHost(sheetIsPresented: window?.attachedSheet != nil)
            return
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
            clearHistory()
        }
        page = availablePage(page, developerModeEnabled: workspace.developerMode)
    }

    /// Reconciles a Settings window opened directly by AppKit (e.g. macOS window restoration)
    /// without going through `open(at:show:)`.
    private func adoptVisibleWindow() {
        guard let workspace else { return }
        // Cold-launch restoration can register the window before bootstrap finishes; keep it
        // parked until startup either resolves to a signed-in account or leaves messenger chrome.
        if case .bootstrapping = workspace.phase {
            return
        }
        guard workspace.showsMessengerChrome, let activeID = workspace.activeAccount?.id else {
            close()
            focusMainWindow()
            return
        }
        guard accountID == nil else { return }
        if let lastErrorAccountID, lastErrorAccountID != activeID {
            lastError = nil
            self.lastErrorAccountID = nil
        }
        page = availablePage(pendingPage ?? page, developerModeEnabled: workspace.developerMode)
        pendingPage = nil
        interruptedPage = nil
        accountID = activeID
    }

    private func close() {
        accountID = nil
        hostsDeviceLinkSheet = false
        clearHistory()
        lastError = nil
        lastErrorAccountID = nil
        window?.close()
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
            clearHistory()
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
        clearHistory()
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
