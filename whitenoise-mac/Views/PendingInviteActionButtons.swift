//
//  PendingInviteActionButtons.swift
//  whitenoise-mac
//
//  The two buttons a pending invite is answered with, shared by the composer
//  prompt and by chat info.
//

import SwiftUI

/// `Decline` and `Accept` as two equal-width capsules: neutral `Decline` leading, primary `Accept`
/// trailing, the whole row at most `maxRowWidth` wide and free to shrink (M-6, M-4).
///
/// One view for both places an invite can be answered, because it is one decision offered twice —
/// and the two copies drifted every time they were touched separately: different icons, `Accept`
/// against `Accept Invite`, and for a while a destructive `role` on one of the two Declines. What
/// broke visibly was the shape, since only one of them named a radius at all.
///
/// The actions arrive as closures because the two prompts answer different invites: the composer
/// answers the chat it is standing in, chat info answers the details it has open.
struct PendingInviteActionButtons: View {
    /// M-6: the whole row, gap included, never grows past this; it may shrink below it.
    private static let maxRowWidth: CGFloat = 360

    @Environment(WorkspaceState.self) private var workspace
    let accept: () async -> Void
    /// Declines; calls the closure it is handed to ask before stepping down as admin
    /// (`AdminInviteDecline`), and answers `false` if the user cancels.
    let decline: (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void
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
                    isInFlight: workspace.isDecliningGroupInvite
                )
            }
            .wnSecondaryButtonStyle()
            .help(L10n.string("Decline invite"))
            .accessibilityLabel(
                workspace.isDecliningGroupInvite ? L10n.string("Declining…") : L10n.string("Decline invite")
            )
            .accessibilityIdentifier("invite.decline")

            Button {
                Task { await accept() }
            } label: {
                PendingInviteActionLabel(
                    title: L10n.string("Accept"),
                    inFlightTitle: L10n.string("Accepting…"),
                    isInFlight: workspace.isAcceptingGroupInvite
                )
            }
            .wnPrimaryButtonStyle()
            .help(L10n.string("Accept invite"))
            // Follows the visible title, so VoiceOver says "Accepting…" while the call is out.
            .accessibilityLabel(
                workspace.isAcceptingGroupInvite ? L10n.string("Accepting…") : L10n.string("Accept invite")
            )
            .accessibilityIdentifier("invite.accept")
        }
        // The control size comes from the caller: large capsules in the composer prompt, regular
        // ones in chat info's Form (M-4).
        .wnButtonShape(.capsule)
        .frame(maxWidth: Self.maxRowWidth)
        // Answering is one commit either way, so neither button is offered while the other is
        // waiting on the core.
        .disabled(workspace.isAcceptingGroupInvite || workspace.isDecliningGroupInvite)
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

/// One button's label: its title, led by a spinner once the call is in flight.
///
/// Filling the width it is offered is what makes the pair equal halves of the row. Height is left
/// to each style, so both buttons stand at the caller's control size.
private struct PendingInviteActionLabel: View {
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
        .frame(maxWidth: .infinity)
    }
}
