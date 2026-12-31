import AppKit
import SwiftUI

struct SettingsWindowView: View {
    let coordinator: SettingsWindowCoordinator
    let workspace: WorkspaceState
    let session: SessionState
    var appLock: (any AppLockPresenting)?

    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var isPostQuantumReady = false
    @State private var postQuantumStatusAccountRef: String?
    @State private var securityStatusRefreshToken = 0

    private var isAppLocked: Bool {
        appLock?.isLocked == true
    }

    var body: some View {
        ZStack {
            Color.clear
            if !isAppLocked, workspace.showsMessengerChrome,
                let scope = session.accountScope,
                let account = workspace.activeAccount,
                scope.account.id == account.id,
                scope.account.id == coordinator.accountID
            {
                // The sidebar always shows (M-33): a fixed width, no toggle, no collapse.
                NavigationSplitView(columnVisibility: .constant(.all)) {
                    SettingsSearchSidebar(
                        coordinator: coordinator,
                        context: SettingsSearchContext(
                            devicesAvailable: scope.deviceLinking.isAvailable,
                            developerModeEnabled: workspace.developerMode,
                            localSigning: account.localSigning,
                            dictationSupported: Self.dictationSupported,
                            // Profile Keys shows the Remote Signer section under the same condition.
                            externalSigning: account.externalSigning && !account.localSigning
                        ),
                        isAccountMutationInProgress: workspace.isAccountMutationInProgress
                    ) {
                        sidebarContent(scope: scope, account: account)
                    }
                    .navigationSplitViewColumnWidth(MessagesLayout.settingsSidebarWidth)
                    .background(SplitColumnThicknessPin(width: MessagesLayout.settingsSidebarWidth))
                    .toolbar(removing: .sidebarToggle)
                } detail: {
                    SettingsPanelView(
                        model: scope.settingsModel,
                        deviceLinking: scope.deviceLinking,
                        appLock: appLock,
                        page: coordinator.page
                    )
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if workspace.isOffline { OfflineNoticeBubble() }
                    }
                    .settingsDetailTopScrollEdge()
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            SettingsHistoryControls(coordinator: coordinator)
                        }
                    }
                }
                // A window of its own, so it does not inherit the main window's: Manage Storage
                // draws people's avatars, and none of a blocked person's is fetched.
                .environment(\.mediaAutoDownloadPolicy, coordinator.mediaPolicy ?? scope.blockedUsers.mediaPolicy)
                .environment(\.avatarAssetStore, scope.avatarAssets)
                .environment(\.lockdownAvatarReveals, scope.lockdownAvatarReveals)
                .navigationTitle(
                    coordinator.title(in: workspace.preferredLocale) { groupIdHex in
                        scope.settingsModel.manageStorage.chat(
                            for: groupIdHex, nicknames: workspace.activeContactNicknames)?.title
                    }
                )
                .deviceLinkSheet(
                    coordinator.hostsDeviceLinkSheet ? scope.deviceLinking : nil,
                    profileName: account.displayName,
                    locale: workspace.preferredLocale,
                    suggestionAllowed: scope.onboarding.canEnterChats && scope.onboarding.hasShownIncompleteSetup,
                    onOpenDevicesSettings: openDevicesSettings
                )
                .id(scope.account.id)
            }

            if let appLock, appLock.isLocked {
                AppLockScreenView(controller: appLock, compact: true)
                    .navigationTitle(L10n.string("Locked", locale: workspace.preferredLocale))
                    .toolbarVisibility(.hidden, for: .windowToolbar)
            }
        }
        .background {
            SettingsWindowRegistration(
                coordinator: coordinator,
                sheetIsPresented: session.accountScope?.deviceLinking.presentedSheet != nil
            )
        }
        .frame(
            width: MessagesLayout.settingsWindowSize.width,
            height: MessagesLayout.settingsWindowSize.height
        )
        .environment(workspace)
        .environment(session)
        .environment(\.locale, workspace.preferredLocale)
        .environment(coordinator)
        .environment(\.settingsWindowOwnsNavigation, true)
        .environment(\.endingGroupIds, session.accountScope?.endingGroupIds ?? [])
        .environment(\.isBulkLeavingChats, session.accountScope?.chatListSelection.isLeaving == true)
        .environment(
            \.openURL,
            OpenURLAction { url in
                SupportLinks.openInSettingsWindow(url, messageLink: workspace.handleMessageLinkOpen)
            }
        )
        .preferredColorScheme(workspace.preferredColorScheme)
        .textSelection(.enabled)
        .onAppear {
            coordinator.installPresentationActions(
                showSettings: { openSettings() },
                showMain: { openWindow(id: whitenoise_macApp.mainWindowID) }
            )
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSWindow.willCloseNotification), perform: coordinator.didClose
        )
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            coordinator.cancelChatDictation(
                session.accountScope?.selectedConversationModel?.dictation,
                whenFocused: notification.object as? NSWindow)
            coordinator.updateDeviceLinkHost(
                sheetIsPresented: session.accountScope?.deviceLinking.presentedSheet != nil)
            if (notification.object as? NSWindow) === SettingsWindowIdentity.window {
                securityStatusRefreshToken &+= 1
            }
        }
        .onChange(of: session.accountScope?.deviceLinking.presentedSheet) {
            coordinator.updateDeviceLinkHost(
                sheetIsPresented: session.accountScope?.deviceLinking.presentedSheet != nil)
        }
        // These account-wide notices have a single host in the main window. Bring their host
        // forward when one appears while Settings is open; a notice already pending when Settings
        // opens waits in the main window rather than pulling it in front of Settings.
        .onChange(of: session.wipeReportToShow) {
            if coordinator.isPresented, SettingsWindowIdentity.isKey, session.wipeReportToShow != nil {
                coordinator.focusMainWindow()
            }
        }
        .onChange(of: session.deviceUnlinks.notice) {
            if coordinator.isPresented, SettingsWindowIdentity.isKey, session.deviceUnlinks.notice != nil {
                coordinator.focusMainWindow()
            }
        }
    }

    @ViewBuilder
    private func sidebarContent(scope: AccountScope, account: AccountItem) -> some View {
        SettingsSidebarView(
            coordinator: coordinator,
            account: account,
            devicesAvailable: scope.deviceLinking.isAvailable,
            devicesBadgeCount: scope.deviceLinking.devicesBadgeCount,
            isPostQuantumReady: isPostQuantumReady,
            isAccountMutationInProgress: workspace.isAccountMutationInProgress,
            preferredLocale: workspace.preferredLocale,
            signedInAccounts: workspace.signedInAccounts,
            onSelectAccount: { workspace.selectAccount($0) },
            attentionModel: scope.attentionModel
        )
        .task(id: "\(account.accountRef):\(securityStatusRefreshToken)") {
            await refreshPostQuantumReadiness(for: account.accountRef)
        }
        .onChange(of: scope.deviceLinking.devices) { _, _ in
            securityStatusRefreshToken &+= 1
        }
        .onChange(of: scope.settingsModel.keyPackageSettings.securityStatus) { _, status in
            if let status {
                isPostQuantumReady = PostQuantumPresentation.isDevicePostQuantumReady(status)
            }
        }
    }

    private func refreshPostQuantumReadiness(for accountRef: String) async {
        if postQuantumStatusAccountRef != accountRef {
            isPostQuantumReady = false
            postQuantumStatusAccountRef = accountRef
        }
        guard let client = workspace.client else { return }
        if let status = try? await client.deviceSecurityStatus(accountRef: accountRef),
            !Task.isCancelled
        {
            isPostQuantumReady = PostQuantumPresentation.isDevicePostQuantumReady(status)
        }
    }

    /// Preferences offers Dictate Messages only where `SpeechAnalyzer` exists.
    private static var dictationSupported: Bool {
        if #available(macOS 26.0, *) { true } else { false }
    }

    private func openDevicesSettings() {
        coordinator.open(at: .devices)
    }
}

private struct SettingsWindowRegistration: NSViewRepresentable {
    let coordinator: SettingsWindowCoordinator
    let sheetIsPresented: Bool

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(coordinator: coordinator, sheetIsPresented: sheetIsPresented)
    }

    func updateNSView(_ nsView: RegistrationView, context: Context) {
        nsView.sheetIsPresented = sheetIsPresented
    }

    final class RegistrationView: NSView {
        let coordinator: SettingsWindowCoordinator
        var sheetIsPresented: Bool

        init(coordinator: SettingsWindowCoordinator, sheetIsPresented: Bool) {
            self.coordinator = coordinator
            self.sheetIsPresented = sheetIsPresented
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            guard let window else { return }
            window.tabbingMode = .disallowed
            SettingsWindowIdentity.window = window
            TextSelectionAppearance.shared.register(window)
            Self.applyFixedChrome(to: window)
            coordinator.register(window, sheetIsPresented: sheetIsPresented)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window)
        }

        @objc private func windowBecameKey() {
            guard let window else { return }
            Self.applyFixedChrome(to: window)
            coordinator.register(window, sheetIsPresented: sheetIsPresented)
        }

        /// A fixed-size window (M-33): no resizing, and minimize and zoom dimmed. The toolbar is
        /// unified, as in System Settings: Back and Forward sit at the leading edge beside the
        /// page title rather than in a band of their own under a centred title, which is what the
        /// `Settings` scene's preference-style toolbar draws. SwiftUI has no modifier for either,
        /// so this sets them on the window directly; it is idempotent and repeats when the window
        /// becomes key.
        private static func applyFixedChrome(to window: NSWindow) {
            if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
            window.titleVisibility = .visible
            window.styleMask.remove([.resizable, .miniaturizable])
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        }
    }
}

#if DEBUG
    #Preview("Settings window") {
        let workspace = WorkspaceState.preview()
        let coordinator = SettingsWindowCoordinator(workspace: workspace)
        let session = SessionState()
        SettingsWindowView(coordinator: coordinator, workspace: workspace, session: session)
            .task {
                await session.activate(
                    account: workspace.activeAccount,
                    runtime: FakeMarmotRuntime(
                        accounts: [], storageRootPath: URL.temporaryDirectory.appending(path: UUID().uuidString).path),
                    connectivityAvailable: false
                )
                coordinator.open(show: {})
            }
    }

#endif

extension View {
    /// A hard top scroll edge on macOS 26 and later: the toolbar band keeps its own background, so
    /// a page scrolled up never reads through behind the title and the Back and Forward arrows.
    /// Earlier releases draw the opaque unified toolbar already.
    @ViewBuilder
    fileprivate func settingsDetailTopScrollEdge() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
    }
}

/// Back and forward through the pages visited in this window (M-33), joined like System
/// Settings' toolbar arrows.
private struct SettingsHistoryControls: View {
    @Environment(\.locale) private var locale
    let coordinator: SettingsWindowCoordinator

    var body: some View {
        ControlGroup {
            Button(action: coordinator.goBack) {
                Label(L10n.string("Go Back", locale: locale), systemImage: "chevron.backward")
            }
            .disabled(!coordinator.canGoBack)
            .keyboardShortcut("[", modifiers: .command)
            .help(L10n.string("Go Back", locale: locale))
            .accessibilityIdentifier("settings.toolbar.back")

            Button(action: coordinator.goForward) {
                Label(L10n.string("Go Forward", locale: locale), systemImage: "chevron.forward")
            }
            .disabled(!coordinator.canGoForward)
            .keyboardShortcut("]", modifiers: .command)
            .help(L10n.string("Go Forward", locale: locale))
            .accessibilityIdentifier("settings.toolbar.forward")
        }
        .controlGroupStyle(.navigation)
    }
}

#Preview("Settings history controls") {
    let coordinator = SettingsWindowCoordinator(workspace: .preview())
    SettingsHistoryControls(coordinator: coordinator)
        .padding()
}

#Preview("Settings window registration") {
    Color.clear.background {
        SettingsWindowRegistration(
            coordinator: SettingsWindowCoordinator(workspace: .preview()), sheetIsPresented: false)
    }
}
