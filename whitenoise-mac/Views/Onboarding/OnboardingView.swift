//
//  OnboardingView.swift
//  whitenoise-mac
//
//  Which onboarding pane is showing.
//

import MarmotKit
import SwiftUI

/// The onboarding surface: the landing pane, the sign-in pane, or the sign-up pane.
///
/// The two panes were one view before this — a single stack that grew a key field and a
/// `Cancel`/`Log in` row underneath its buttons once `authenticationMode` flipped, so both states
/// were on screen at once and the pane's height changed under the pointer. They are two panes
/// now, and this is the only thing that knows there are two.
///
/// Swap the pane in one layout pass. A whole-pane crossfade would keep the outgoing form
/// in the measured card until the transition finished.
struct OnboardingView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onboardingPresentation) private var presentation
    @State private var submittedPastedLink = false
    let model: OnboardingCoordinator?
    let chatLinkNotice: ChatLinkNoticeViewModel
    var addProfile: AddProfileSheetModel?
    @State private var lastPaneHeight: CGFloat?
    @State private var sheetWasOnWelcome = true

    var body: some View {
        // Account setup inherits the card's hint. Other panes choose their own wording or placement.
        let needsSetup =
            model?.snapshot?.ready == false && model?.snapshot?.cancellationPending == false
            && model?.recoveryRequired == false
        presentedCard()
            .environment(\.onboardingHeaderChatLink, chatLink(needsSetup ? .setup : .received))
    }

    @ViewBuilder
    private func presentedCard() -> some View {
        // One card, wherever it stands (M-108): the Add Profile sheet over the signed-in app; in the
        // window's own content, the window itself when no other profile is signed in, and centred
        // in the window otherwise.
        if presentation == .sheet || workspace.signedInAccounts.count <= 1 {
            OnboardingNoticeCard(isOffline: workspace.isOffline) { panes }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    lastPaneHeight = $0
                }
        } else {
            OnboardingCardOverlay { panes }
                .modifier(OnboardingWindowChrome())
        }
    }

    private var panes: some View {
        let mode = visibleMode
        return panes(for: mode)
            .environment(\.submittedPastedLink, $submittedPastedLink)
            .onChange(of: mode) { _, _ in
                // Back from review must return to the signer's own link editor.
                submittedPastedLink = false
            }
    }

    /// The workspace switches modes and scrubs the field before the signer's permission
    /// snapshot arrives. Keep Sign In onscreen until there is a review or an entry error.
    private var visibleMode: WorkspaceState.AuthenticationMode {
        if submittedPastedLink, workspace.authenticationMode == .remoteSigner,
            workspace.remoteSignerSignIn.step == .enterLink, workspace.remoteSignerSignIn.entryError == nil
        {
            return .login
        }
        return workspace.authenticationMode
    }

    private func panes(for mode: WorkspaceState.AuthenticationMode) -> some View {
        let expectsSetup = addProfile?.showsNewProfileSetup(in: workspace) == true
        let needsRecovery =
            model?.recoveryRequired == true || (model?.hasReadCheckpoint == false && model?.error != nil)
        let showsSetup = Self.showsAccountSetup(model) || (expectsSetup && needsRecovery)
        // A fast sign-in can go straight from the form to Chats. On the final sheet
        // layout, keep Welcome only if it was already there when the user cancelled.
        let isClosing = addProfile?.isPresented(in: workspace) == false
        let isLoading = isClosing ? !sheetWasOnWelcome : !showsSetup && isWaitingForAccount(expectsSetup: expectsSetup)
        let showsWelcome = !showsSetup && !isLoading && workspace.authenticationMode == .landing
        return Group {
            if let model, showsSetup {
                AccountSetupView(model: model)
            } else if isLoading {
                OnboardingLoadingPane()
                    .environment(\.onboardingHeaderChatLink, chatLink(.received))
            } else {
                switch mode {
                case .landing:
                    OnboardingWelcomeView(chatLink: chatLink(isEnteringAccount ? .received : .welcome))
                        .environment(\.onboardingHeaderChatLink, nil)
                case .login:
                    OnboardingSignInView(addProfile: addProfile)
                        .environment(\.onboardingHeaderChatLink, chatLink(.received))
                case .remoteSigner:
                    OnboardingRemoteSignerView(addProfile: addProfile)
                        .environment(\.onboardingHeaderChatLink, chatLink(.received))
                case .signUp:
                    let hasIdentity = workspace.signUpCreatedAccountRef != nil
                    OnboardingSignUpView()
                        .environment(\.onboardingHeaderChatLink, chatLink(hasIdentity ? .setup : .received))
                }
            }
        }
        .frame(idealHeight: isLoading || isClosing ? lastPaneHeight : nil)
        .onChange(of: showsWelcome, initial: true) { _, visible in
            if presentation == .sheet, !isClosing { sheetWasOnWelcome = visible }
        }
        .transaction(value: workspace.authenticationMode) { transaction in
            transaction.animation = nil
            if reduceMotion { transaction.disablesAnimations = true }
        }
    }

    /// Welcome can appear while the new checkpoint loads or the shell opens chats.
    /// Add Profile gets a coordinator only for the new account, never for the one behind it.
    private var isEnteringAccount: Bool {
        if workspace.isAuthenticating { return true }
        guard let account = workspace.activeAccount, !account.signedOut else { return false }
        guard let model, model.accountRef == account.accountRef else { return addProfile == nil }
        return !model.hasReadCheckpoint || (model.canEnterChats && !model.hasEnteredChats)
    }

    private enum ChatLinkHint: String {
        case welcome = "Sign in or sign up to start this chat."
        case setup = "Finish setup to open this link."
        case received = "Chat link received."
    }

    private func chatLink(_ hint: ChatLinkHint) -> OnboardingChatLinkNotice? {
        guard workspace.phase == .onboarding, chatLinkNotice.presentation != .dismissed,
            workspace.backgroundStatus == nil,
            workspace.pendingDeepLink != nil
        else { return nil }
        return OnboardingChatLinkNotice(
            title: hint == .welcome ? L10n.string("Chat Link", locale: locale) : nil,
            message: L10n.string(hint.rawValue, locale: locale),
            dismiss: WNCalloutAction(title: L10n.string("Dismiss", locale: locale)) {
                chatLinkNotice.dismiss()
            }
        )
    }

    /// Whether the main window is the onboarding card right now (M-108): onboarding fills it, no
    /// matter whether it shows the launch screen, an error, profile choice or setup (M-230).
    /// A saved account ID is available before bootstrap reads the roster.
    static func isCardWindow(_ workspace: WorkspaceState, addProfile: AddProfileSheetModel) -> Bool {
        switch workspace.phase {
        case .bootstrapping:
            return workspace.activeAccountId == nil
        case .failed:
            return true
        case .onboarding:
            if addProfile.isPresented(in: workspace) { return addProfile.openedFromChooser }
            return workspace.signedInAccounts.count <= 1
        case .ready:
            // During sign-out the active profile disappears before the roster finishes
            // reloading. One survivor goes straight to Chats, without a stop at the chooser.
            return workspace.activeAccount?.signedOut != false && workspace.signedInAccounts.count != 1
        }
    }

    /// Sign-in returns to landing before the new checkpoint arrives. A ready checkpoint
    /// can still be waiting for the shell's roster reload. Keep Welcome's actions out of both.
    private func isWaitingForAccount(expectsSetup: Bool) -> Bool {
        guard workspace.phase == .onboarding, workspace.authenticationMode == .landing,
            workspace.activeAccount?.signedOut == false, workspace.lastError == nil,
            model?.recoveryRequired != true, model?.hasEnteredChats != true
        else { return false }
        // Chats can open Add Profile while the previous sign-in finishes reloading.
        // Only hold a direct sign-in here once the sheet has left its original account.
        if presentation == .sheet && !expectsSetup {
            return workspace.isAuthenticating && addProfile?.coversOrigin(in: workspace) == false
        }
        // Losing the subscription after a ready read doesn't stop the shell opening Chats.
        if model?.canEnterChats == true { return true }
        return model?.error == nil && (workspace.isAuthenticating || model?.hasReadCheckpoint != true)
    }

    /// Whether the account-setup pane stands in for the sign-in panes: only for a checkpoint the
    /// user is still being walked through.
    ///
    /// Not merely "there is a checkpoint". MarmotKit keeps a ready one, and Settings → Add
    /// Account reopens onboarding with the current account's scope still active — so that test
    /// put the current account's "You’re ready to chat" where Welcome belongs, with an Open Chats
    /// that changes nothing the shell waits on and a ✕ that cancels *that* account's onboarding.
    /// A checkpoint that was ready before anyone was walked through it, or whose chats were
    /// already entered, is excluded. One that is ready and waiting on Open Chats, or on the shell
    /// after it, still shows, so its spinner is not replaced by the sign-in pane mid-transition.
    static func showsAccountSetup(_ model: OnboardingCoordinator?) -> Bool {
        guard let model, model.snapshot != nil, !model.hasEnteredChats else { return false }
        return !(model.isDurablyReady && !model.hasShownIncompleteSetup)
    }
}

/// The onboarding card with the offline notice under its header row, which each pane draws
/// (`OnboardingCardHeader`). The card covers whatever else would
/// say the network is down: as the window it is all there is, and under the Add Profile sheet the
/// shell holds its own notice back.
private struct OnboardingNoticeCard<Content: View>: View {
    let isOffline: Bool
    @ViewBuilder let content: Content

    var body: some View {
        OnboardingCard { content }
            .environment(\.onboardingCardIsOffline, isOffline)
    }
}

/// While the new account's checkpoint loads, only a visible notice needs a header.
struct OnboardingLoadingPane: View {
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 0) {
            OnboardingCardHeader(exit: nil, topInset: OnboardingLayout.cardEdgeInset)
                .padding(.horizontal, OnboardingLayout.cardEdgeInset)
            OnboardingActionLabel(
                title: L10n.string("Loading Setup…", locale: locale),
                isLoading: true, fillsWidth: false
            )
            .font(.body)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A new profile's setup over the window runs under a clean titlebar: no window title and no
/// toolbar hairline, only the traffic lights over the dimmed window.
private struct OnboardingWindowChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationTitle("")
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}

#Preview {
    OnboardingView(model: nil, chatLinkNotice: ChatLinkNoticeViewModel())
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}

#Preview("Loading, offline with a chat link") {
    OnboardingNoticeCard(isOffline: true) { OnboardingLoadingPane() }
        .environment(
            \.onboardingHeaderChatLink,
            OnboardingChatLinkNotice(
                message: L10n.string("Chat link received."),
                dismiss: WNCalloutAction(title: L10n.string("Dismiss")) {}
            )
        )
}

#Preview("Offline card") {
    OnboardingNoticeCard(isOffline: true) { OnboardingWelcomeView() }
        .environment(WorkspaceState.preview())
}
