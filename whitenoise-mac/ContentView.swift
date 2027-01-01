//
//  ContentView.swift
//  whitenoise-mac
//
//  Created by Jeff Gardner on 26/05/2026.
//

import AppKit
import SwiftUI

private struct TimestampReferenceDateKey: EnvironmentKey {
    static let defaultValue = Date()
}

extension EnvironmentValues {
    var timestampReferenceDate: Date {
        get { self[TimestampReferenceDateKey.self] }
        set { self[TimestampReferenceDateKey.self] = newValue }
    }
}

struct ContentView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @Environment(\.openSettings) private var openSettings
    @State var externalLinkConfirmation = ExternalLinkConfirmationController()
    @Environment(\.openWindow) private var openWindow
    let settings: SettingsWindowCoordinator
    let addProfile: AddProfileSheetModel
    var appLock: AppLockController?
    var mediaLibrary: MediaLibraryWindowCoordinator? = nil
    var mediaPolicy: MediaAutoDownloadPolicy?
    @State private var timestampReferenceDate = Date()
    /// Session-only Lockdown Mode avatar reveals while signed out (e.g. `ProfileChooserView`).
    @State private var signedOutLockdownAvatarReveals = LockdownAvatarReveals()

    private var isAppLocked: Bool {
        appLock?.isLocked == true
    }

    /// Add Profile from a signed-in workspace: the onboarding card in a sheet over the chats, which
    /// stay as they were underneath (M-13, M-108). Suppressed while App Lock covers the window.
    private var showsAddProfileSheet: Bool {
        !isAppLocked && addProfile.isPresented(in: workspace)
    }

    private var isCardWindow: Bool {
        !isAppLocked && OnboardingView.isCardWindow(workspace, addProfile: addProfile)
    }

    /// Chat Info has been asked to close but its pane may still be on its way out: the minimum
    /// stays reduced until the pane is gone (#1419).
    @State private var minimumHold = ReducedMinimumHold()

    /// Whether the chat shown has a model the pane could belong to.
    private var chatInfoPaneBelongsToSelectedChat: Bool {
        guard let chat = workspace.selectedChat, let scope = session.accountScope else { return false }
        return scope.account.id == workspace.activeAccountId
            && scope.selectedConversationModel?.groupIdHex == chat.id
    }

    /// SwiftUI hosts Chat Info beside this whole view, so while it shows, this view gives it its
    /// 340 pt and the window's minimum stays the same. Asking for all 940 here as well would make
    /// the window need 1,280 pt: opening Chat Info in a narrower window then slid everything off the
    /// leading edge and snapped it back once the pane was in.
    private var minimumContentWidth: CGFloat {
        ChatInfoWindowMinimum.contentWidth(
            showsMessengerChrome: workspace.showsMessengerChrome,
            holdsReducedMinimum: minimumHold.isHolding,
            wantsChatInfoPane: workspace.wantsChatInfoPane,
            paneBelongsToSelectedChat: chatInfoPaneBelongsToSelectedChat)
    }

    var body: some View {
        @Bindable var workspace = workspace

        shellWithEnvironment
            .alert(
                L10n.string("Open External Link?"),
                isPresented: Binding(
                    get: { !isAppLocked && externalLinkConfirmation.pending != nil },
                    set: { if !$0 { externalLinkConfirmation.cancel() } }
                ),
                presenting: externalLinkConfirmation.pending
            ) { _ in
                Button(L10n.string("Open Link")) {
                    externalLinkConfirmation.confirmAndOpen()
                }
                Button(L10n.string("Copy Link")) {
                    externalLinkConfirmation.copyLink()
                }
                Button(L10n.string("Cancel"), role: .cancel) {
                    externalLinkConfirmation.cancel()
                }
            } message: { confirmation in
                Text(confirmation.message)
            }
            .onAppear {
                settings.installPresentationActions(
                    showSettings: { openSettings() },
                    showMain: { openWindow(id: whitenoise_macApp.mainWindowID) }
                )
                mediaLibrary?.installPresentationActions(
                    showLibrary: { openWindow(id: whitenoise_macApp.mediaLibraryWindowID) },
                    showMain: { openWindow(id: whitenoise_macApp.mainWindowID) }
                )
                applyAppearance(workspace.appearancePreference)
            }
            // Closing Settings returns the reader to the chat, which is marked read as it was when
            // Settings sat in this window. A no-op unless the chat window is key by then; if it
            // becomes key afterwards, the didBecomeKey handler below marks it instead.
            .onChange(of: settings.isPresented) { _, presented in
                guard !presented, !isAppLocked else { return }
                Task {
                    await workspace.handleConversationVisibilityChange(visibleMessageIds: visibleConversationMessageIds)
                }
            }
            .onChange(of: isAppLocked) { wasLocked, locked in
                if locked {
                    externalLinkConfirmation.cancel()
                } else if wasLocked {
                    Task {
                        await workspace.handleConversationVisibilityChange(
                            visibleMessageIds: visibleConversationMessageIds
                        )
                    }
                }
            }
            .onChange(of: session.accountScope?.deviceLinking.presentedSheet) {
                settings.updateDeviceLinkHost(
                    sheetIsPresented: session.accountScope?.deviceLinking.presentedSheet != nil)
            }
            .onChange(of: workspace.appearancePreference) { _, preference in
                applyAppearance(preference)
            }
            // Covers both an in-app language switch and a system one under "System".
            .onChange(of: workspace.preferredLocale) { _, _ in
                session.accountScope?.translationSettings.appLanguageDidChange()
            }
            .onChange(of: workspace.languagePreference) { _, _ in
                workspace.transcript.refreshDisplayItems(
                    referenceDate: timestampReferenceDate,
                    locale: workspace.preferredLocale
                )
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSLocale.currentLocaleDidChangeNotification
                )
            ) { _ in
                workspace.refreshSystemLanguageIfNeeded()
                workspace.transcript.refreshDisplayItems(
                    referenceDate: timestampReferenceDate,
                    locale: workspace.preferredLocale
                )
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            ) { _ in
                refreshTimestampReferenceDate(now: Date())
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSApplication.didBecomeActiveNotification
                )
            ) { _ in
                let foregroundStartedAt = DispatchTime.now().uptimeNanoseconds
                refreshTimestampReferenceDateIfNeeded()
                workspace.refreshSystemLanguageIfNeeded()
                // The app just regained focus. Flush any read-marking that was deferred
                // while it was in the background so the selected chat clears its unread
                // state now that the user may be looking at it again.
                // No Settings guard: marking read already requires the chat window to be key
                // (`selectedConversationIsVisible`), so nothing is marked while Settings is in front.
                Task {
                    if !isAppLocked {
                        await workspace.handleConversationVisibilityChange(
                            visibleMessageIds: visibleConversationMessageIds
                        )
                    }
                    workspace.recordForegroundLocalReady(since: foregroundStartedAt)
                    await workspace.refreshAccountProfiles()
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSWindow.didBecomeKeyNotification
                )
            ) { notification in
                settings.updateDeviceLinkHost(
                    sheetIsPresented: session.accountScope?.deviceLinking.presentedSheet != nil)
                guard !isAppLocked, ConversationWindowIdentity.matches(notification.object) else { return }
                Task {
                    await workspace.handleConversationVisibilityChange(visibleMessageIds: visibleConversationMessageIds)
                }
            }
            // Presented here rather than from the messenger shell because `\.locale` is injected
            // at this root, and a sheet is a separate presentation that does not inherit it.
            .sheet(
                isPresented: Binding(
                    get: { !isAppLocked && workspace.isImprovementsPromptPresented },
                    set: { if !$0 { workspace.dismissImprovementsPrompt() } }
                )
            ) {
                if let model = session.accountScope?.settingsModel.diagnostics {
                    HelpImproveWhiteNoiseSheet(model: model) {
                        workspace.dismissImprovementsPrompt()
                    }
                    .environment(\.locale, workspace.preferredLocale)
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSWindow.didDeminiaturizeNotification
                )
            ) { notification in
                guard !isAppLocked, ConversationWindowIdentity.matches(notification.object) else { return }
                Task {
                    await workspace.handleConversationVisibilityChange(visibleMessageIds: visibleConversationMessageIds)
                }
            }
    }

    private var shellWithPresentations: some View {
        ZStack {
            if let appLock, appLock.isLocked {
                AppLockScreenView(controller: appLock)
                    .navigationTitle(L10n.string("Locked", locale: workspace.preferredLocale))
                    .toolbarVisibility(.hidden, for: .windowToolbar)
            } else {
                MessengerShellView(settings: settings, addProfile: addProfile, mediaLibrary: mediaLibrary)
                    // Attached here, not on the conversation pane: a chat-list delete is most likely with
                    // no chat selected, and the sidebar row menu cannot host its own dialog.
                    .chatDestructiveActionsConfirmation()
            }
        }
        .background { MainWindowRegistration() }
        // Group changes made from the panes ask here. Sheets that make one host their own.
        // Held while the Add Profile sheet or App Lock covers the window; the prompt stays
        // pending and asks once the card or lock closes.
        .groupChangeAdvisoryAlert(
            isAppLocked || showsAddProfileSheet ? nil : session.accountScope?.groupChangeAdvisory
        )
        // Device-linking sheets open only on explicit user action (or when the user already
        // opened Add Device to wait for a request). Held, not closed, while Add Profile or
        // App Lock is up.
        .deviceLinkSheet(
            isAppLocked || settings.hostsDeviceLinkSheet || showsAddProfileSheet
                ? nil : currentAccountScope?.deviceLinking,
            profileName: workspace.activeAccount?.displayName,
            locale: workspace.preferredLocale,
            suggestionAllowed: currentAccountScope.map {
                $0.onboarding.canEnterChats && $0.onboarding.hasShownIncompleteSetup
            } == true,
            onOpenDevicesSettings: { settings.open(at: .devices) }
        )
        // While the Add Profile sheet or App Lock is up, do not reveal account alerts here.
        .modifier(DeviceUnlinkAlertHost(isEnabled: !isAppLocked && !showsAddProfileSheet))
        // Driven by the onboarding state alone: Cancel and finishing both end it there.
        .sheet(isPresented: .constant(!isAppLocked && showsAddProfileSheet)) {
            AddProfileSheet(
                addProfile: addProfile, onboarding: currentAccountScope?.onboarding,
                chatLinkNotice: session.chatLinkNotice
            )
            .environment(\.locale, workspace.preferredLocale)
        }
        .accountWipeReportAlert(session, isEnabled: !isAppLocked && !showsAddProfileSheet)
    }

    private var shellWithEnvironment: some View {
        shellWithPresentations
            // The account's blocked people, for every avatar in the window and its sheets: none of
            // their pictures is fetched (`ProfileImageAvatarView`), nor anyone's before the list has
            // loaded. A transcript cell is its own hosting view and gets the conversation's policy.
            // When signed out (e.g. `ProfileChooserView`), preserve Lockdown Mode protection.
            .environment(
                \.mediaAutoDownloadPolicy,
                Self.resolvedMediaAutoDownloadPolicy(
                    scopePolicy: mediaPolicy ?? currentAccountScope?.blockedUsers.mediaPolicy,
                    lockdownEnabled: LockdownModeMonitor.shared.isEnabled
                )
            )
            // App-wide default: static text is selectable, so anything on screen — a startup
            // failure message, a relay URL, an npub, a profile field — can be selected and
            // copied without the view having to opt in. `.textSelection` propagates through the
            // environment, so this single application covers every descendant.
            //
            // The one deliberate exception is the chat transcript, which re-disables it and
            // re-enables per bubble on hover; see ConversationView (whitenoise-mac#205).
            .textSelection(.enabled)
            // Not while the window is the onboarding card, which takes the card's size (M-108).
            .frame(minWidth: isCardWindow ? nil : minimumContentWidth, minHeight: isCardWindow ? nil : 620)
            .preferredColorScheme(workspace.preferredColorScheme)
            // The hold starts where the close is seen, so the first pass after it can still ask for
            // 940 pt; SwiftUI applies the follow-up pass (reduced again) before AppKit lays the
            // window out, which is what #1419 was measured against.
            .onChange(of: workspace.wantsChatInfoPane) { wasWanted, wants in
                if wasWanted, !wants { minimumHold.begin() }
            }
            .environment(\.locale, workspace.preferredLocale)
            .environment(\.timestampReferenceDate, timestampReferenceDate)
            // End Group runs in a per-group model, outside `hasInFlightGroupCommit`; surfaces that
            // start a group commit read this to hold off until it is done.
            .environment(\.endingGroupIds, session.accountScope?.endingGroupIds ?? [])
            // A bulk leave from the chat list publishes one commit per chat; the same surfaces wait
            // it out.
            .environment(\.isBulkLeavingChats, session.accountScope?.chatListSelection.isLeaving == true)
            // Every download entry point in the window reports to the account's one toast. Transcript
            // rows live in their own hosting views and get it through `TranscriptRowCell`.
            .environment(\.mediaDownloadNotices, session.accountScope?.mediaDownloadNotices)
            // Retained avatars and local invitation reveals belong to the viewing account.
            .environment(\.avatarAssetStore, currentAccountScope?.avatarAssets)
            .environment(\.inviteImageReveals, session.accountScope?.inviteImageReveals)
            .environment(
                \.lockdownAvatarReveals,
                session.accountScope?.lockdownAvatarReveals ?? signedOutLockdownAvatarReveals
            )
            .onChange(of: session.accountScope?.account.id) { _, activeAccountID in
                if activeAccountID != nil {
                    signedOutLockdownAvatarReveals.reset()
                }
            }
            .environment(
                \.openURL,
                OpenURLAction { url in
                    workspace.handleMessageLinkOpen(url, confirmationController: externalLinkConfirmation)
                }
            )
            // No blanket `.tint` or `.foregroundStyle` on the window root (F01–F07 / #1034 / #1035):
            // native controls, selection, focus rings, links, and destructive roles keep system
            // semantics, while primary monochrome controls apply scoped `.tint(WNColor.fillPrimary)`
            // and switches apply dark-safe `.tint(WNColor.switchOnTint)`.
            .onOpenURL { url in
                if let appLock {
                    appLock.enqueueOrRouteDeepLink(url) {
                        workspace.handleDeepLinkURL($0, onQueued: session.chatLinkNotice.present)
                    }
                } else {
                    workspace.handleDeepLinkURL(url, onQueued: session.chatLinkNotice.present)
                }
            }
    }

    static func resolvedMediaAutoDownloadPolicy(
        scopePolicy: MediaAutoDownloadPolicy?,
        lockdownEnabled: Bool
    ) -> MediaAutoDownloadPolicy {
        scopePolicy ?? MediaAutoDownloadPolicy(isLockdownModeEnabled: lockdownEnabled)
    }

    private var currentAccountScope: AccountScope? {
        guard workspace.activeAccount?.signedOut == false,
            let scope = session.accountScope, scope.account.id == workspace.activeAccountId
        else { return nil }
        return scope
    }

    /// The open transcript's on-screen messages, so regaining focus marks only what the user can
    /// see. Nil without a projected conversation, which keeps the legacy path marking the latest.
    private var visibleConversationMessageIds: Set<String>? {
        session.accountScope?.selectedConversationModel?.readableMessageIds
    }

    private func applyAppearance(_ preference: AppearancePreference) {
        NativeAppearanceController.apply(preference)
    }

    private func refreshTimestampReferenceDateIfNeeded(now: Date = Date()) {
        guard !Calendar.autoupdatingCurrent.isDate(timestampReferenceDate, inSameDayAs: now) else { return }
        refreshTimestampReferenceDate(now: now)
    }

    private func refreshTimestampReferenceDate(now: Date) {
        timestampReferenceDate = now
        workspace.transcript.refreshDisplayItems(referenceDate: now, locale: workspace.preferredLocale)
    }
}

#Preview {
    let workspace = WorkspaceState.preview()
    ContentView(settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel())
        .environment(workspace)
        .environment(SessionState())
}

private struct MainWindowRegistration: NSViewRepresentable {
    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView()
    }

    func updateNSView(_ nsView: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.tabbingMode = .disallowed
            ConversationWindowIdentity.window = window
            TextSelectionAppearance.shared.register(window)
        }
    }
}

#Preview("Main window registration") {
    Color.clear.background { MainWindowRegistration() }
}

/// Add Profile keeps sign-in and the new profile’s setup in one onboarding card over the chats (M-108).
private struct AddProfileSheet: View {
    @Environment(WorkspaceState.self) private var workspace
    let addProfile: AddProfileSheetModel
    let onboarding: OnboardingCoordinator?
    let chatLinkNotice: ChatLinkNoticeViewModel

    var body: some View {
        OnboardingView(
            model: addProfile.showsNewProfileSetup(in: workspace) ? onboarding : nil,
            chatLinkNotice: chatLinkNotice, addProfile: addProfile
        )
        .environment(\.onboardingPresentation, .sheet)
        .modifier(DeviceUnlinkAlertHost(isEnabled: true))
        .modifier(AccountWipeReportAlertHost())
        .presentationSizing(.fitted)
        .interactiveDismissDisabled()
    }
}

#Preview("Add Profile sheet") {
    AddProfileSheet(addProfile: AddProfileSheetModel(), onboarding: nil, chatLinkNotice: ChatLinkNoticeViewModel())
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}

/// The account wipe report while the Add Profile sheet hosts it: deleting an unlinked profile
/// from the sheet's unlink alert reports here.
private struct AccountWipeReportAlertHost: ViewModifier {
    @Environment(SessionState.self) private var session

    func body(content: Content) -> some View {
        content.accountWipeReportAlert(session, isEnabled: true)
    }
}

/// The "This Mac was unlinked" alert and what its two answers do. One host at a time: the window,
/// or the Add Profile sheet while it is up.
private struct DeviceUnlinkAlertHost: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    let isEnabled: Bool

    func body(content: Content) -> some View {
        content.deviceUnlinkAlert(
            session.deviceUnlinks,
            isEnabled: isEnabled,
            accountName: { account(forUnlinked: $0)?.displayName },
            onRemove: { notice in
                Task {
                    await session.deviceUnlinks.finishLeaving(notice.accountIdHex)
                    let noticeStore = workspace.client.map { session.linkedDevicesNoticeStore(for: $0) }
                    let removal = await AccountExit.removeUnlinkedAccount(
                        accountIdHex: notice.accountIdHex, in: workspace)
                    // Didn't go: the notice comes back, so Delete Everything can be tried again.
                    // Otherwise it went, and the report says if anything was left undone.
                    if let account = removal.leftBehind {
                        session.deviceUnlinks.present(account)
                    } else {
                        noticeStore?.clear(accountIdHex: notice.accountIdHex)
                        session.reportWipe(removal.outcome)
                    }
                }
            },
            onLater: { notice in
                // The app left the account when the event arrived; this only retries that if it
                // failed then.
                if let account = account(forUnlinked: notice), !account.signedOut {
                    Task {
                        await AccountExit.leaveSignedOutAccount(accountIdHex: notice.accountIdHex, in: workspace)
                    }
                }
            }
        )
    }

    private func account(forUnlinked notice: DeviceUnlinkMonitor.Notice) -> AccountItem? {
        workspace.accounts.first { $0.accountIdHex.lowercased() == notice.accountIdHex }
    }
}
