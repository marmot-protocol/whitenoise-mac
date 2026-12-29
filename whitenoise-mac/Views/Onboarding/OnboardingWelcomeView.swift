//
//  OnboardingWelcomeView.swift
//  whitenoise-mac
//
//  The first thing a new install shows: the mark, what the app is, and the two ways in.
//

import SwiftUI

/// The onboarding landing pane.
///
/// Not only a first launch's: this is also Settings → Add Account, which used to raise a sheet of
/// its own with a second key field and a second pair of buttons for the same two actions. The
/// prototype does not have a second one either — `AddProfileFlow` presents this pane and pushes
/// the real `LoginView` and `SignUpView` behind it. The only thing the two entrances differ by is
/// the way out; see `exit`.
///
/// `wn-ios-prototype`'s `WelcomeView` and Flutter's `WnAuthButtonsContainer` agree on the
/// ordering, and it is the opposite of what this pane used to do: **the lesser action sits on
/// top and the primary one sits at the bottom**, closest to the edge the hand or the pointer
/// arrives from. This pane previously led with `Create New Identity` and put logging in
/// underneath it as a `.plain` button — which is to say as a link, a third tier below both push
/// buttons, for one of the two things this screen exists to do.
///
/// Both actions are now push buttons, one tier apart: the raised secondary
/// (`.wnSecondaryButtonStyle()`) for signing in, and `.wnPrimaryButtonStyle()` for signing up.
///
/// `Sign Up` no longer creates anything. It opens `OnboardingSignUpView`, which is where the
/// identity is made — the button that minted one outright, in the time it took to press it, is
/// what left every new account sitting under a hex id with no profile. The pane behind it is the
/// prototype's `SignUpView` and Flutter's `SignupScreen`, and neither creates anything either
/// until its own button is pressed. On a first launch either button does work before its pane:
/// it saves the proxy choice and opens the runtime (`WelcomeExit`), and shows a spinner meanwhile.
///
/// The copy is the prototype's, two words each. `Log in with Key` and `Create New Identity` were
/// more precise and were also the two longest strings on the pane — and neither precision was
/// load-bearing, because the pane behind each button says the same thing at more length: the
/// sign-in pane asks for a private key and its field takes nothing else. In German
/// `Neue Identität erstellen` is 24 characters inside a 360pt column, which is a button that reads
/// as a sentence. `Sign Up` is the string the other clients use for the same action —
/// Flutter's `WnAuthButtonsContainer` calls `l10n.signUp` — so all nine translations came from
/// there rather than being invented here.
struct OnboardingWelcomeView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @State private var proxySheet: ProxySettingsModel?
    /// The button whose tap is saving the proxy choice and opening the runtime.
    @State private var opening: WelcomeExit.Destination?

    /// Present only when this pane is not the end of the line — see
    /// `WorkspaceState.canLeaveAccountOnboarding`. Reached from Settings → Add Account there is an
    /// app behind this pane to cancel back to. On a first launch, or after the last identity was
    /// signed out or removed, there is not, and a control that returned to a blank window would be
    /// a lie.
    ///
    /// With no app behind it, the card is the window and its ✕ closes the window instead (M-108).
    private var exit: OnboardingExitControl {
        if workspace.canLeaveAccountOnboarding {
            return .cancel { workspace.leaveAccountOnboarding() }
        }
        return .closeWindow { ConversationWindowIdentity.window?.performClose(nil) }
    }

    /// Both ways in need the network, so offline neither opens a pane that could only fail.
    /// Neither opens while only a restart can apply the saved proxy setting.
    private var canStart: Bool {
        !workspace.isAuthenticating && !workspace.isOffline && !workspace.launchRoute.settings.restartPending
    }

    private func leave(for destination: WelcomeExit.Destination) {
        guard opening == nil else { return }
        guard WelcomeExit.opensRuntime(in: workspace) else {
            WelcomeExit.enter(destination, in: workspace)
            return
        }
        opening = destination
        Task {
            await WelcomeExit.leave(for: destination, in: workspace)
            opening = nil
        }
    }

    /// Before any profile exists the proxy is set here, so the first connection already uses it.
    /// Hidden for Add Profile: the app behind it already connects, and Settings → Proxy is there.
    private var showsProxyEntry: Bool {
        !workspace.canLeaveAccountOnboarding
    }

    private var proxyEntry: AnyView? {
        guard showsProxyEntry else { return nil }
        return AnyView(
            OnboardingProxyButton(kind: workspace.launchRoute.settings.savedKind) {
                proxySheet = ProxySettingsModel.forWorkspace(workspace)
            }
            .disabled(workspace.isAuthenticating || opening != nil || !ProxySettingsModel.canEdit(in: workspace))
        )
    }

    private func refreshProxyEntry() {
        guard showsProxyEntry, ProxySettingsModel.canEdit(in: workspace) else { return }
        let target = ProxySettingsModel.target(in: workspace)
        Task { await workspace.launchRoute.settings.refreshSavedKind(on: target) }
    }

    var body: some View {
        OnboardingScaffold(
            exit: exit,
            isExitEnabled: !workspace.isAuthenticating && opening == nil,
            trailing: proxyEntry,
            maximumHeroToContentSpacing: OnboardingLayout.titledHeroToContentSpacing
        ) {
            // The mark, the app's name and one line on what it is, centred with the actions as one
            // stack. The same on every entrance, Add Profile included (M-108).
            OnboardingMarkHero(
                title: L10n.string("White Noise"),
                subtitle: L10n.string("End-to-end encrypted group messaging.")
            )
        } content: {
            // Only while there is something to say: an empty reserved line was a gap between the
            // hero and the actions on a pane that is almost never in error.
            if workspace.launchRoute.settings.restartPending {
                OnboardingMessageLine(
                    message: nil,
                    hint: L10n.string("Close and reopen White Noise to use the new proxy setting.", locale: locale),
                    minimumHeight: 0
                )
                .accessibilityIdentifier("welcome.proxy-restart")
            } else if workspace.lastError != nil {
                OnboardingMessageLine(message: workspace.lastError, minimumHeight: 0)
            }
        } actions: {
            OnboardingActionButton(
                title: L10n.string("Sign In"),
                tier: .secondary,
                isLoading: opening == .signIn
            ) {
                leave(for: .signIn)
            }
            .disabled(!canStart || opening == .signUp)
            .accessibilityIdentifier("onboarding.log-in")

            OnboardingActionButton(
                title: L10n.string("Sign Up"),
                tier: .primary,
                isLoading: opening == .signUp
            ) {
                leave(for: .signUp)
            }
            // Return answers the pane's primary (S08).
            .keyboardShortcut(.defaultAction)
            .disabled(!canStart || opening == .signIn)
            .accessibilityIdentifier("onboarding.create-identity")
        }
        .sheet(item: $proxySheet, onDismiss: refreshProxyEntry) { model in
            ProxySettingsSheet(model: model) { _ in
                if workspace.launchRoute.settings.restartPending {
                    AccessibilityNotification.Announcement(
                        L10n.string("Close and reopen White Noise to use the new proxy setting.", locale: locale)
                    ).post()
                }
            }
        }
        .task { refreshProxyEntry() }
        .onChange(of: ProxySettingsModel.canEdit(in: workspace)) { _, canEdit in
            if canEdit { refreshProxyEntry() }
        }
    }
}

/// Welcome's Proxy entry: a quiet capsule at the trailing end of the header row, across from the
/// ✕, so it reads as part of the card rather than a third way in. It names the saved route.
struct OnboardingProxyButton: View {
    @Environment(\.locale) private var locale
    let kind: NetworkChoice.Kind?
    let open: () -> Void

    private var title: String {
        switch kind {
        case .tor: L10n.string("Proxy: Tor", locale: locale)
        case .socks5: L10n.string("Proxy: SOCKS5", locale: locale)
        case .direct, nil: L10n.string("Proxy", locale: locale)
        }
    }

    var body: some View {
        let button = Button(action: open) {
            Label(title, systemImage: "network.badge.shield.half.filled")
                .labelStyle(.titleAndIcon)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .help(L10n.string("Set up Tor or another proxy before White Noise connects", locale: locale))
        .accessibilityLabel(L10n.string("Proxy", locale: locale))
        .accessibilityValue(ProxySettingsPresentation.entryValue(kind, locale: locale))
        .accessibilityIdentifier("welcome.proxy")

        if #available(macOS 26.0, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

#Preview {
    OnboardingCard {
        OnboardingWelcomeView()
    }
    .environment(WorkspaceState.preview())
    .padding(40)
}

#Preview("Proxy entry") {
    HStack {
        OnboardingProxyButton(kind: .direct) {}
        OnboardingProxyButton(kind: .tor) {}
        OnboardingProxyButton(kind: .socks5) {}
    }
    .padding(40)
}
