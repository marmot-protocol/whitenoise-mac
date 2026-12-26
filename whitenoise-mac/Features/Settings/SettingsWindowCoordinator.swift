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
        return sequence(first: window, next: \.attachedSheet).contains(where: \.isKeyWindow)
    }
}

/// A step a settings page draws in place of itself: one relay, or one of Manage Storage's
/// attachment lists. It is a place in the window's history like a page, so the window title names
/// it and toolbar Back (⌘[) returns from it, while the sidebar keeps its page selected.
enum SettingsStep: Hashable {
    /// A relay's detail, by `RelayEndpointItem.id`, with the name it was opened under.
    case relay(id: String, name: String)
    case largestAttachments
    /// One chat's attachments, identified independently of its current display name.
    case storageChat(groupIdHex: String)

    /// The page that draws this step.
    var page: SettingsPage {
        switch self {
        case .relay:
            .relays
        case .largestAttachments, .storageChat:
            .manageStorage
        }
    }

}

/// Where the Settings window is: a page, and the step inside it when one is open.
struct SettingsLocation: Hashable {
    let page: SettingsPage
    var step: SettingsStep?
}

/// A search result's control to bring into view on the page now shown: scrolled to, outlined for a
/// moment and, when the reader chose it with Return or VoiceOver, focused. A new value for every
/// choice, so choosing the same result again reveals it again.
struct SettingsSearchReveal: Equatable {
    let id = UUID()
    let target: SettingsSearchTarget
    /// Move keyboard and VoiceOver focus to the control. Browsing results with the arrow keys
    /// leaves focus in the list.
    let movesFocus: Bool
}

/// Routes Settings for the current workspace. An account's form and sheet state lives in
/// the Settings scene and is discarded when its account changes.
@MainActor
@Observable
final class SettingsWindowCoordinator {
    // Replacements for what the Mac answers, and where a page starts. The app sets none of them.
    var loginController: LaunchAtLoginController?
    var speechModelStatus: DictationModelStatus?
    var qrInput: ((String) async -> String)?
    var mediaPolicy: MediaAutoDownloadPolicy?
    var hoveredRelayID: String?
    var hoveredReactionPosition: Int?
    var initialChatRemoval: ManageStoragePresentation.RemovalCutoff?
    var requestedStorageLimitMiB: Int?
    var expandsSignerPermissions = false

    private(set) var page: SettingsPage = .profile
    /// The step open inside `page`, if any. Always one of `page`'s own steps.
    private(set) var step: SettingsStep?
    private(set) var accountID: String?
    private(set) var pendingPage: SettingsPage?
    private(set) var hostsDeviceLinkSheet = false
    /// Settings-owned error text so Settings and main-window Chat Info never clobber or display
    /// each other's failures.
    private(set) var lastError: String?
    /// Pages to step back and forward through from the window toolbar, in memory for this app
    /// session only. Cleared when the window closes or the active profile changes.
    private(set) var backHistory: [SettingsLocation] = []
    private(set) var forwardHistory: [SettingsLocation] = []
    /// The control a search result asked the page to reveal, until the page has revealed it.
    /// Any other move through the window drops it.
    private(set) var searchReveal: SettingsSearchReveal?

    var isPresented: Bool { accountID != nil }
    var canGoBack: Bool { !backHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }
    var parentPage: SettingsPage { page.drawerPage }
    var location: SettingsLocation { SettingsLocation(page: page, step: step) }

    /// The window title: the open step, or else the page (M-33).
    func title(in locale: Locale, storageChatTitle: (String) -> String?) -> String {
        switch step {
        case .relay(_, let name):
            name
        case .largestAttachments:
            L10n.string("Largest Attachments", locale: locale)
        case .storageChat(let groupIdHex):
            storageChatTitle(groupIdHex) ?? L10n.string("Conversation unavailable", locale: locale)
        case nil:
            page.title(in: locale)
        }
    }

    func isPresented(in scope: AccountScope?) -> Bool {
        guard let workspace, let scope else { return false }
        return workspace.showsMessengerChrome && scope.account.id == workspace.activeAccount?.id
            && scope.account.id == accountID
    }

    private var interruptedPage: SettingsPage?
    private var addProfileReturn: AddProfileReturn?
    /// The relay ids the Relays page last listed, and for which profile, so a history entry for a
    /// relay that has since gone resolves to the list instead of a detail that cannot draw.
    @ObservationIgnored private var listedRelays: (accountID: String, ids: Set<String>)?
    private var lastErrorAccountID: String?
    @ObservationIgnored private weak var workspace: WorkspaceState?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var handoffs: AnyCancellable?
    @ObservationIgnored private var showWindow: (() -> Void)?
    @ObservationIgnored private var showMainWindow: (() -> Void)?
    @ObservationIgnored private var showAddProfile: (() -> Void)?
    @ObservationIgnored private var shouldDeferPresentation: (@MainActor (SettingsPage?) -> Bool)?
    /// Waiting for Add Profile's sheet to end before Settings comes back (`returnFromAddProfile`).
    @ObservationIgnored private var sheetEndObserver: NSObjectProtocol?
    /// Brings Settings back if that sheet's end is never announced; cancelled once it is.
    @ObservationIgnored private var sheetEndFallback: Task<Void, Never>?

    /// Where Settings was when Add Profile took over, so a cancelled Add Profile puts it back:
    /// the page, any step open inside it, and the window's Back and Forward history.
    private struct AddProfileReturn {
        let accountID: String
        let location: SettingsLocation
        let backHistory: [SettingsLocation]
        let forwardHistory: [SettingsLocation]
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
                    self.cancelDeferredReopen()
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

    /// Opens Add Profile where the shell presents it: a sheet on the main window. Installed once by
    /// the app, apart from the window actions each window reinstalls when it appears.
    func installAddProfileAction(_ addProfile: @escaping () -> Void) {
        showAddProfile = addProfile
    }

    /// Defers Settings opens while App Lock covers private content.
    func installAppLockGuard(_ shouldDefer: @escaping @MainActor (SettingsPage?) -> Bool) {
        shouldDeferPresentation = shouldDefer
    }

    func register(_ window: NSWindow, sheetIsPresented: Bool = false) {
        self.window = window
        adoptVisibleWindow()
        updateDeviceLinkHost(sheetIsPresented: sheetIsPresented)
    }

    func didClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow,
            closed === window || closed === SettingsWindowIdentity.window
        else { return }
        window = nil
        accountID = nil
        hostsDeviceLinkSheet = false
        clearHistory()
    }

    /// Crop can be a sheet of the profile-picture sheet. Refocusing either belongs to Settings.
    func cancelChatDictation(_ dictation: ComposerDictationController?, whenFocused keyWindow: NSWindow?) {
        guard let window, let keyWindow,
            sequence(first: keyWindow, next: \.sheetParent).contains(where: { $0 === window })
        else { return }
        dictation?.cancel(restoringDraft: true)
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

    /// Return to chats from embedded Settings. A separate Settings window can stay open behind the chat.
    func showSupportConversation() {
        if window == nil { close() }
        focusMainWindow()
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
        if shouldDeferPresentation?(destination) == true {
            return
        }
        guard let workspace, workspace.showsMessengerChrome, let account = workspace.activeAccount else { return }
        cancelDeferredReopen()
        if let lastErrorAccountID, lastErrorAccountID != account.id {
            lastError = nil
            self.lastErrorAccountID = nil
        }
        if accountID != account.id {
            // Reopening or switching profiles keeps the page, but its steps and history belong
            // to the previous profile. Delete Profile always returns to Profile on that handoff.
            clearHistory()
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
        visit(SettingsLocation(page: resolved))
    }

    /// Opens a step inside its page, as a place of its own in the window's history.
    func show(_ step: SettingsStep) {
        guard let workspace, workspace.showsMessengerChrome else { return }
        visit(SettingsLocation(page: step.page, step: step))
    }

    /// Opens a search result: its page, as a step in the window's history like a sidebar click, and
    /// then the control on it. Delete Profile is refused while an account change runs, as from
    /// the sidebar.
    func reveal(_ entry: SettingsSearchEntry, movingFocus: Bool) {
        guard let workspace, workspace.showsMessengerChrome else { return }
        if entry.page == .deleteProfile && workspace.isAccountMutationInProgress { return }
        navigate(to: entry.page)
        guard page == entry.page, let target = entry.target else { return }
        searchReveal = SettingsSearchReveal(target: target, movesFocus: movingFocus)
    }

    /// The page has revealed the control; a later redraw of it must not do so again.
    func finishReveal(_ id: UUID) {
        if searchReveal?.id == id { searchReveal = nil }
    }

    /// The Relays page reports the relays it lists, whenever that list changes. A relay that is
    /// gone takes its detail with it: the open step closes, and Back or Forward to it shows the
    /// list, so the body, the window title and the arrows always describe the same place.
    func relaysDidChange(listing ids: Set<String>) {
        guard let accountID else { return }
        listedRelays = (accountID, ids)
        if case .relay(let id, _)? = step, !ids.contains(id) {
            step = nil
        }
        trimHistory()
    }

    /// Returns from a step whose subject is going away (a relay being removed) to its page,
    /// leaving no way Back or Forward into the step.
    func leaveStep() {
        guard step != nil else { return }
        let left = location
        backHistory.removeAll { $0 == left }
        forwardHistory.removeAll { $0 == left }
        step = nil
        trimHistory()
    }

    func goBack() {
        guard let workspace, workspace.showsMessengerChrome else { return }
        while let previous = backHistory.popLast() {
            guard let resolved = historyDestination(for: previous) else { continue }
            Self.record(location, in: &forwardHistory)
            show(resolved)
            return
        }
    }

    func goForward() {
        guard let workspace, workspace.showsMessengerChrome else { return }
        while let next = forwardHistory.popLast() {
            guard let resolved = historyDestination(for: next) else { continue }
            Self.record(location, in: &backHistory)
            show(resolved)
            return
        }
    }

    private func visit(_ destination: SettingsLocation) {
        if destination != location {
            Self.record(location, in: &backHistory)
            forwardHistory.removeAll()
        }
        show(destination)
    }

    private func showPage(_ destination: SettingsPage) {
        show(SettingsLocation(page: destination))
    }

    private func show(_ destination: SettingsLocation) {
        page = destination.page
        step = destination.step
        searchReveal = nil
        trimHistory()
        lastError = nil
        lastErrorAccountID = nil
    }

    /// Delete Profile is never one history step away: it is reached only from its sidebar row.
    private static func record(_ location: SettingsLocation, in history: inout [SettingsLocation]) {
        guard location.page != .deleteProfile, history.last != location else { return }
        history.append(location)
    }

    /// Skip pages that became unavailable. A missing relay still leads to its own Relays page.
    private func historyDestination(for entry: SettingsLocation) -> SettingsLocation? {
        let resolved = resolve(entry)
        guard resolved.page == entry.page, resolved != location else { return nil }
        return resolved
    }

    private func trimHistory() {
        while let last = backHistory.last, historyDestination(for: last) == nil { backHistory.removeLast() }
        while let last = forwardHistory.last, historyDestination(for: last) == nil { forwardHistory.removeLast() }
    }

    /// Also closes any open step: a step is a place in that history, never a starting point.
    private func clearHistory() {
        step = nil
        searchReveal = nil
        backHistory.removeAll()
        forwardHistory.removeAll()
    }

    func beginAddProfile() {
        guard let workspace, workspace.showsMessengerChrome, let accountID,
            accountID == workspace.activeAccountId
        else { return }
        if ConversationWindowIdentity.window?.attachedSheet != nil || workspace.isImprovementsPromptPresented {
            focusMainWindow()
            return
        }
        addProfileReturn = AddProfileReturn(
            accountID: accountID,
            location: location,
            backHistory: backHistory,
            forwardHistory: forwardHistory
        )
        close()
        if let showAddProfile {
            showAddProfile()
        } else {
            workspace.showAccountOnboarding()
        }
        focusMainWindow()
    }

    /// Called when the account, readiness, or available destinations change. A disappearing
    /// account removes its forms immediately, even if the account mutation is still finishing.
    func synchronize() {
        guard let workspace else { return }
        if case .bootstrapping = workspace.phase {
            return
        }
        if workspace.phase == .onboarding { cancelDeferredReopen() }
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
        let resolved = availablePage(page, developerModeEnabled: workspace.developerMode)
        if resolved != page {
            step = nil
            page = resolved
        }
        trimHistory()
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
        let adopted = availablePage(
            pendingPage ?? page.pageAfterActiveAccountChange, developerModeEnabled: workspace.developerMode)
        if adopted != page { step = nil }
        page = adopted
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
        // A restored Settings window can be visible before it becomes key and re-registers.
        let settingsWindow = window ?? SettingsWindowIdentity.window
        if settingsWindow?.isVisible == true { settingsWindow?.close() }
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
        // Add Profile is a sheet on the main window (M-13), still attached while its Cancel runs.
        // Settings shown now would fall behind the main window when the sheet ends and hands key
        // status back to it, so it comes back once the sheet has gone.
        if let sheetParent = ConversationWindowIdentity.window, sheetParent.attachedSheet != nil {
            reopen(origin, afterSheetEndsOn: sheetParent)
        } else {
            reopen(restoring: origin)
        }
    }

    private func reopen(_ origin: AddProfileReturn, afterSheetEndsOn sheetParent: NSWindow) {
        cancelDeferredReopen()
        sheetEndObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didEndSheetNotification, object: sheetParent, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishReopen(restoring: origin) }
        }
        // In case the sheet ends without the notification, Settings still comes back. Each
        // Cancel's fallback ends with that Cancel, so it can never restore an earlier origin over
        // a later one.
        sheetEndFallback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.finishReopen(restoring: origin)
        }
    }

    /// Runs once per Cancel, whichever of the sheet's end or the fallback comes first.
    private func finishReopen(restoring origin: AddProfileReturn) {
        guard sheetEndObserver != nil else { return }
        cancelDeferredReopen()
        guard let workspace, workspace.activeAccountId == origin.accountID else { return }
        reopen(restoring: origin)
    }

    private func cancelDeferredReopen() {
        if let sheetEndObserver { NotificationCenter.default.removeObserver(sheetEndObserver) }
        sheetEndObserver = nil
        sheetEndFallback?.cancel()
        sheetEndFallback = nil
    }

    /// Opens Settings where Add Profile found it: the same page, the step inside it when that
    /// still exists, and the same Back and Forward history. If Settings was opened again some
    /// other way in the meantime, keep its newer destination.
    private func reopen(restoring origin: AddProfileReturn) {
        guard accountID == nil else { return }
        open(at: origin.location.page)
        guard accountID == origin.accountID else { return }
        let restored = resolve(origin.location)
        if restored.page == page { step = restored.step }
        backHistory = origin.backHistory
        forwardHistory = origin.forwardHistory
        trimHistory()
    }

    /// A history entry as it can be shown now: a page Developer mode hides falls back to
    /// Developer Tools, a step goes with its page, and a relay the Relays page no longer lists
    /// falls back to that list.
    private func resolve(_ entry: SettingsLocation) -> SettingsLocation {
        let developerModeEnabled = workspace?.developerMode ?? false
        let resolvedPage = availablePage(entry.page, developerModeEnabled: developerModeEnabled)
        guard resolvedPage == entry.page else { return SettingsLocation(page: resolvedPage) }
        if case .relay(let id, _)? = entry.step, let listedRelays, listedRelays.accountID == accountID,
            !listedRelays.ids.contains(id)
        {
            return SettingsLocation(page: resolvedPage)
        }
        return entry
    }

    private func availablePage(_ destination: SettingsPage, developerModeEnabled: Bool) -> SettingsPage {
        if !developerModeEnabled, destination == .keyPackages || destination == .quarantinedGroups {
            return .developerMode
        }
        return destination == .overview ? .profile : destination
    }
}
