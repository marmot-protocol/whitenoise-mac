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
/// The crossfade rather than a slide: nothing has navigated: the two `Spacer`s stay put and the
/// column between them is replaced, which is what actually happened. The sign-up
/// pane swaps the hero out too — the avatar being created stands where the mark stands — which is
/// the only thing any pane is allowed to change about the scaffold. See `OnboardingScaffold`.
struct OnboardingView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onboardingPresentation) private var presentation
    @State private var submittedPastedLink = false
    let model: OnboardingCoordinator?
    var addProfile: AddProfileSheetModel?

    var body: some View {
        // One card, wherever it stands (M-108): the Add Profile sheet over the signed-in app; in the
        // window's own content, the window itself when no other profile is signed in, and centred
        // in the window otherwise.
        switch presentation {
        case .sheet:
            OnboardingNoticeCard(isOffline: workspace.isOffline) { panes }
        case .window:
            if workspace.signedInAccounts.count <= 1 {
                OnboardingNoticeCard(isOffline: workspace.isOffline) { panes }
                    .onboardingCardWindow()
            } else {
                OnboardingCardOverlay { panes }
                    .modifier(OnboardingWindowChrome())
            }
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
                switch mode {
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
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: workspace.authenticationMode)
    }

    /// Whether the main window is the onboarding card right now (M-108): onboarding fills it, no
    /// other profile is signed in, and Add Profile is not covering the app. The window then drops
    /// its messenger size floor and background so it can take the card's size and shape.
    static func isCardWindow(_ workspace: WorkspaceState, coveredByAddProfile: Bool) -> Bool {
        guard !coveredByAddProfile, workspace.signedInAccounts.count <= 1 else { return false }
        switch workspace.phase {
        case .onboarding:
            return true
        case .ready:
            // The pane's defensive branch: nothing signed in shows onboarding too.
            return workspace.activeAccount?.signedOut != false && workspace.signedInAccounts.isEmpty
        case .bootstrapping, .failed:
            return false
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
