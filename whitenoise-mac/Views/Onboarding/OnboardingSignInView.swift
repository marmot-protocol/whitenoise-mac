//
//  OnboardingSignInView.swift
//  whitenoise-mac
//
//  Sign in with a private key or review a remote signer's permissions.
//

import SwiftUI

extension EnvironmentValues {
    @Entry var submittedPastedLink: Binding<Bool> = .constant(false)
}

/// The same masked field accepts a private key or a bunker link. A link changes the labels
/// in place and Continue opens permission review (M-227).
struct OnboardingSignInView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @Environment(\.submittedPastedLink) private var submittedPastedLink

    var addProfile: AddProfileSheetModel?
    @State private var actionHeight: CGFloat = 0
    @State private var feedbackHeight = OnboardingMessageLine.singleLineReservedHeight

    private var isCheckingLink: Bool {
        submittedPastedLink.wrappedValue && workspace.authenticationMode == .remoteSigner
    }

    private var draft: LoginIdentityDraft {
        LoginIdentityDraft(workspace.loginIdentity)
    }

    private var bunkerDraft: BunkerLinkDraft {
        BunkerLinkDraft(workspace.loginIdentity)
    }

    /// Offline, the key can still be pasted, but nothing is sent until the connection is back.
    private var canSubmit: Bool {
        !workspace.isOffline && (draft.isSubmittable || bunkerDraft.isSubmittable)
    }

    private var isLoggingIn: Bool {
        workspace.authenticationActivity == .login
    }

    /// The field's own complaint first, the core's second — and the core's only while the field
    /// still holds nothing.
    ///
    /// `lastError` is cleared when the next attempt starts, not when the field changes, so on its
    /// own it outlives the key it is about: `login()` scrubs the field on failure (issue #32), and
    /// the replacement key pasted into the empty field it leaves behind would inherit the previous
    /// key's error. `LoginIdentityDraft.showsLastAttemptError` is what decides that the complaint
    /// is no longer about what is in the field.
    private func message(isBunkerLink: Bool) -> String? {
        if isCheckingLink { return nil }
        if isBunkerLink {
            return bunkerDraft.isSubmittable
                ? nil
                : L10n.string("That bunker link isn’t valid. Copy it again from your signer.")
        }
        if draft == .invalid {
            return L10n.string("That private key isn’t valid. Check it and try again.")
        }
        return draft.showsLastAttemptError ? workspace.lastError : nil
    }

    var body: some View {
        @Bindable var workspace = workspace
        let isBunkerLink = isCheckingLink || BunkerLinkDraft.looksLikeBunkerLink(workspace.loginIdentity)
        let hint = isBunkerLink ? "You’ll review permissions before connecting." : "It starts with nsec."
        let submitTitle = isBunkerLink ? "Continue" : "Sign In"
        let workingTitle = isCheckingLink ? "Checking Link…" : "Signing In…"
        let placeholder = isBunkerLink ? "bunker://…" : "nsec1…"
        let isLoading = isLoggingIn || isCheckingLink
        // Either error can wrap when editing across the bunker:// prefix. Centre both modes
        // against the same two-line, two-action form when the card has space for it.
        let removedAction = isBunkerLink ? actionHeight + OnboardingLayout.actionSpacing : 0
        let removedHeight = max(0, removedAction + OnboardingMessageLine.reservedHeight - feedbackHeight)

        OnboardingScaffold(
            exit: .back { goBack() },
            // Back would pull the pane away from an attempt that is still running.
            isExitEnabled: !workspace.isAuthenticating,
            // The pane's name in the card's header row, so the hero can stay Welcome's (M-108).
            title: L10n.string("Sign In"),
            maximumHeroToContentSpacing: OnboardingLayout.titledHeroToContentSpacing
        ) {
            OnboardingMarkHero(
                title: L10n.string("White Noise"),
                subtitle: L10n.string("End-to-end encrypted group messaging.")
            )
        } content: {
            // Laid out as `WNInput` lays out a field: a flush label, the box, and the hint-or-error
            // line under it, so the key field and the sign-up fields are one family.
            VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
                // The label and the line under the field start where the field's text does.
                Text(L10n.string(isBunkerLink ? "Bunker Link" : "Private Key"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.leading, OnboardingKeyField.textInset)

                OnboardingKeyField(
                    text: $workspace.loginIdentity,
                    isEnabled: !workspace.isAuthenticating && !isCheckingLink,
                    // The pane is opened to paste a key, so typing starts without a click.
                    focusOnAppear: true,
                    placeholderKey: placeholder,
                    showLabelKey: isBunkerLink ? "Show bunker link" : "Show private key",
                    hideLabelKey: isBunkerLink ? "Hide bunker link" : "Hide private key",
                    onSubmit: submit
                )
                .transaction { [isCheckingLink] transaction in
                    // Scrubbing the link swaps Clear for Paste as the controls hide. Skip both
                    // the pane's crossfade and the eye's own animation for this field update.
                    guard isCheckingLink else { return }
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }

                OnboardingMessageLine(
                    message: message(isBunkerLink: isBunkerLink),
                    hint: L10n.string(hint),
                    minimumHeight: OnboardingMessageLine.singleLineReservedHeight
                )
                .padding(.leading, OnboardingKeyField.textInset)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { feedbackHeight = $0 }
            }
        } actions: {
            if !isBunkerLink {
                OnboardingActionButton(title: L10n.string("Use a Remote Signer"), tier: .secondary) {
                    // A second click on Continue can land here as Sign In fades out and reset the pasted link.
                    guard workspace.authenticationMode == .login else { return }
                    submittedPastedLink.wrappedValue = false
                    workspace.showRemoteSigner()
                }
                .disabled(workspace.isAuthenticating || workspace.isOffline)
                .accessibilityIdentifier("onboarding.use-remote-signer")
            }

            OnboardingActionButton(
                title: L10n.string(isLoading ? workingTitle : submitTitle),
                tier: .primary,
                isLoading: isLoading,
                action: submit
            )
            .transaction { [isCheckingLink] transaction in
                // Show Checking Link immediately so Continue doesn't fade over it.
                guard isCheckingLink else { return }
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .keyboardShortcut(.defaultAction)
            // Enabled while signing in, so it keeps its ink with the spinner on it; it takes no
            // clicks then (see `OnboardingActionButton`).
            .disabled(!isLoading && (!canSubmit || workspace.isAuthenticating))
            .accessibilityIdentifier("onboarding.submit-key")
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { actionHeight = $0 }
        }
        .signInViewport(removedHeight: removedHeight)
        .background {
            // While checking, the disabled editor loses focus and no longer receives onExitCommand.
            if isCheckingLink {
                Button(L10n.string("Back"), action: goBack)
                    .keyboardShortcut(.cancelAction)
                    .focusable(false)
                    .allowsHitTesting(false)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .onExitCommand(perform: goBack)
    }

    private func goBack() {
        guard !workspace.isAuthenticating else { return }
        if isCheckingLink {
            guard workspace.authenticationMode == .remoteSigner, workspace.remoteSignerSignIn.step == .enterLink else {
                return
            }
            submittedPastedLink.wrappedValue = false
            workspace.cancelRemoteSigner()
        } else if workspace.authenticationMode == .login {
            workspace.cancelLogin()
        }
    }

    private func submit() {
        guard workspace.authenticationMode == .login, canSubmit, !workspace.isAuthenticating else { return }
        if let validBunkerURI = bunkerDraft.validURI {
            submittedPastedLink.wrappedValue = true
            workspace.showRemoteSigner(pastedLink: validBunkerURI)
            return
        }
        let presentationID = addProfile?.presentationID
        Task {
            if let addProfile {
                guard let presentationID else { return }
                await session.signInForAddProfile(addProfile, in: workspace, presentationID: presentationID)
            } else {
                await session.signInFromWindow(in: workspace)
            }
        }
    }
}

private extension View {
    func signInViewport(removedHeight: CGFloat) -> some View {
        SignInViewport(removedHeight: removedHeight) { self }
    }
}

/// Ask for the visible content only. In a larger, centred card, use any surplus to keep the
/// editor at its two-action position. A fitted or scrolling card needs the entire viewport.
private struct SignInViewport: Layout {
    let removedHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let pane = subviews[0]
        let natural = pane.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let surplus = max(0, bounds.height - natural.height)
        let height = bounds.height - min(removedHeight, surplus)
        pane.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}

#Preview {
    OnboardingCard {
        OnboardingSignInView()
    }
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .padding(40)
}
