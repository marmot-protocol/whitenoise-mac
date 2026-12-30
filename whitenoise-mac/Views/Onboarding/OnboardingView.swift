//
//  OnboardingView.swift
//  whitenoise-mac
//
//  Which onboarding pane is showing.
//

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onboardingPresentation) private var presentation
    let model: OnboardingCoordinator?
    var addProfile: AddProfileSheetModel?
    @State private var lastPaneHeight: CGFloat?

    var body: some View {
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
        let expectsSetup = addProfile?.showsNewProfileSetup(in: workspace) == true
        // Sign-in returns to landing while the new account's checkpoint or Chats loads.
        // Its temporary Welcome or spinner must not shrink the window or sheet in between.
        let enteringAccount =
            workspace.authenticationMode == .landing
            && (workspace.isAuthenticating || (presentation == .window && workspace.activeAccount?.signedOut == false))
        // An already-ready checkpoint can still be waiting for the shell's roster reload.
        let awaitingChats = model?.canEnterChats == true && model?.hasEnteredChats == false
        let isLoading =
            (expectsSetup || enteringAccount) && (model?.hasReadCheckpoint != true || awaitingChats)
            && model?.error == nil && model?.recoveryRequired != true && !Self.showsAccountSetup(model)
        return Group {
            if let model,
                Self.showsAccountSetup(model)
                    || (expectsSetup && (model.recoveryRequired || (!model.hasReadCheckpoint && model.error != nil)))
            {
                AccountSetupView(model: model)
            } else if expectsSetup && model?.hasReadCheckpoint != true {
                // The new account owns the sheet while its existing checkpoint loads.
                OnboardingLoadingPane()
            } else {
                switch workspace.authenticationMode {
                case .landing:
                    OnboardingWelcomeView()
                case .login:
                    OnboardingSignInView(addProfile: addProfile)
                case .remoteSigner:
                    OnboardingRemoteSignerView(addProfile: addProfile)
                case .signUp:
                    OnboardingSignUpView()
                }
            }
        }
        .frame(idealHeight: isLoading ? lastPaneHeight : nil)
        .transaction(value: workspace.authenticationMode) { transaction in
            transaction.animation = nil
            if reduceMotion { transaction.disablesAnimations = true }
        }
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

/// The card while a new account's checkpoint loads. It keeps the header row, with no way out yet,
/// because that row is what carries the offline notice.
struct OnboardingLoadingPane: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                OnboardingCardHeader(exit: nil)
                    .padding(OnboardingLayout.cardEdgeInset)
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
    OnboardingView(model: nil)
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}

#Preview("Loading, offline") {
    OnboardingNoticeCard(isOffline: true) { OnboardingLoadingPane() }
}

#Preview("Offline card") {
    OnboardingNoticeCard(isOffline: true) { OnboardingWelcomeView() }
        .environment(WorkspaceState.preview())
}
