//
//  PendingInviteActionButtons.swift
//  whitenoise-mac
//
//  The buttons a pending invite is answered with, shared by the composer prompt
//  and by a blocked direct chat's footer.
//

import SwiftUI

/// `Decline` and `Accept` as two equal-width capsules: neutral `Decline` leading, primary `Accept`
/// trailing, the whole row at most `maxRowWidth` wide and free to shrink (M-6, M-4).
///
/// One view wherever an invite can be answered: written out twice, the copies drifted every time
/// they were touched separately — different icons, `Accept` against `Accept Invite`, and for a
/// while a destructive `role` on one of the two Declines.
///
/// The actions arrive as closures, so the caller names the invite it answers.
struct PendingInviteActionButtons: View {
    /// M-6: the whole row, gap included, never grows past this; it may shrink below it.
    private static let maxRowWidth: CGFloat = 360

    /// Nil leaves Decline alone, half the row wide: a direct chat whose inviter you blocked can
    /// still be declined, but accepting it would only open a chat you cannot write to.
    let accept: (() async -> Void)?
    /// Declines; calls the closure it is handed to ask before stepping down as admin
    /// (`AdminInviteDecline`), and answers `false` if the user cancels.
    let decline: (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void
    /// An accept of this invitation is waiting on the core.
    let isAccepting: Bool
    /// A decline of this invitation is waiting on the core.
    let isDeclining: Bool
    /// Disables Accept while a peer post-quantum key-change alert holds the invitation.
    var isAcceptDisabled = false
    /// The invitation footer's Liquid Glass pair (M-186): Decline in clear glass, Accept in the
    /// ink's prominent glass. Elsewhere, and before macOS 26, the bordered pair.
    var usesGlass = false
    /// The decline waiting on the admin step-down confirmation, if any.
    @State private var stepDownConfirmation: CheckedContinuation<Bool, Never>?

    var body: some View {
        HStack(spacing: 12) {
            // No destructive `role`: Decline is a routine secondary action beside Accept.
            Button {
                Task { await decline(askToStepDown) }
            } label: {
                PendingInviteActionLabel(
                    title: L10n.string("Decline"),
                    inFlightTitle: L10n.string("Declining…"),
                    isInFlight: isDeclining
                )
            }
            .modifier(PendingInviteButtonChrome(isPrimary: false, usesGlass: usesGlass))
            .help(L10n.string("Decline invite"))
            .accessibilityLabel(
                isDeclining ? L10n.string("Declining…") : L10n.string("Decline invite")
            )
            .accessibilityIdentifier("invite.decline")

            if let accept {
                Button {
                    Task { await accept() }
                } label: {
                    PendingInviteActionLabel(
                        title: L10n.string("Accept"),
                        inFlightTitle: L10n.string("Accepting…"),
                        isInFlight: isAccepting
                    )
                }
                .modifier(PendingInviteButtonChrome(isPrimary: true, usesGlass: usesGlass))
                .help(L10n.string("Accept invite"))
                // Follows the visible title, so VoiceOver says "Accepting…" while the call is out.
                .accessibilityLabel(
                    isAccepting ? L10n.string("Accepting…") : L10n.string("Accept invite")
                )
                .accessibilityIdentifier("invite.accept")
                .disabled(isAcceptDisabled)
            }
        }
        // The control size comes from the caller: large capsules in the conversation footer (M-4).
        .wnButtonShape(.capsule)
        .frame(maxWidth: accept == nil ? (Self.maxRowWidth - 12) / 2 : Self.maxRowWidth)
        // Answering is one commit either way, so neither button is offered while the other is
        // waiting on the core.
        .disabled(isAccepting || isDeclining)
        .confirmationDialog(
            AdminInviteDecline.confirmationTitle,
            isPresented: Binding(
                get: { stepDownConfirmation != nil },
                set: { if !$0 { resolveStepDown(false) } }
            ),
            titleVisibility: .visible
        ) {
            Button(AdminInviteDecline.confirmAction, role: .destructive) { resolveStepDown(true) }
            Button(L10n.string("Cancel"), role: .cancel) { resolveStepDown(false) }
        } message: {
            Text(AdminInviteDecline.confirmationMessage)
        }
        // A prompt nobody can answer any more must not hold the decline open.
        .onDisappear { resolveStepDown(false) }
    }

    private func askToStepDown() async -> Bool {
        resolveStepDown(false)
        return await withCheckedContinuation { stepDownConfirmation = $0 }
    }

    private func resolveStepDown(_ confirmed: Bool) {
        guard let continuation = stepDownConfirmation else { return }
        stepDownConfirmation = nil
        continuation.resume(returning: confirmed)
    }
}

/// One answer button's chrome: the glass pair on macOS 26 where the caller asks for it, else the
/// app's bordered primary and secondary styles.
///
/// Accept is ink only while it is enabled in the key window. Otherwise prominent glass fades to
/// light grey and its forced fill-content label (white in Light) vanishes on it, so it draws the
/// neutral glass, as `OnboardingActionButton` does.
private struct PendingInviteButtonChrome: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive
    let isPrimary: Bool
    let usesGlass: Bool

    func body(content: Content) -> some View {
        if usesGlass, #available(macOS 26.0, *) {
            if isPrimary && isEnabled && appearsActive {
                content
                    .buttonStyle(.glassProminent)
                    .tint(WNColor.fillPrimary)
                    .foregroundStyle(WNColor.fillContentPrimary)
            } else {
                content
                    .buttonStyle(.glass)
                    .foregroundStyle(WNColor.textPrimary)
            }
        } else if isPrimary {
            content.wnPrimaryButtonStyle()
        } else {
            content.wnSecondaryButtonStyle()
        }
    }
}

/// One button's label: its title, led by a spinner once the call is in flight.
///
/// Filling the width it is offered is what makes the pair equal halves of the row. Height is left
/// to each style, so both buttons stand at the caller's control size.
///
/// Disabled, in flight included, it names its own colour: one set outside the button is dimmed
/// again by the native style.
private struct PendingInviteActionLabel: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let inFlightTitle: String
    let isInFlight: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isInFlight {
                ProgressView()
                    .controlSize(.small)
            }

            Text(isInFlight ? inFlightTitle : title)
        }
        .foregroundStyle(isEnabled ? AnyShapeStyle(.foreground) : AnyShapeStyle(WNColor.fillContentDisabled))
        .frame(maxWidth: .infinity)
    }
}

#Preview("Invite answer buttons") {
    VStack(spacing: 20) {
        PendingInviteActionButtons(
            accept: {}, decline: { _ in }, isAccepting: false, isDeclining: false, usesGlass: true
        )
        .controlSize(.extraLarge)
        PendingInviteActionButtons(
            accept: {}, decline: { _ in }, isAccepting: true, isDeclining: false, usesGlass: true
        )
        .controlSize(.extraLarge)
        PendingInviteActionButtons(accept: {}, decline: { _ in }, isAccepting: false, isDeclining: false)
            .controlSize(.large)
    }
    .padding()
    .frame(width: 520)
}
