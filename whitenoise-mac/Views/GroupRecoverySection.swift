import MarmotKit
import SwiftUI

struct GroupRecoverySection: View {
    let model: GroupSafetyViewModel
    @State private var selection: GroupRejoinSelection?
    @State private var isConfirmingSiblingRepair = false

    var body: some View {
        let historyNoticeIds = model.historyNoticeIds
        if !historyNoticeIds.isEmpty {
            Section {
                HistoryNoticeBanner(
                    message: model.historyNoticeMessage,
                    isDismissing: model.isDismissingHistoryNotice,
                    onDismiss: { Task { await model.dismissHistoryNotice() } }
                )
            }
        }
        let recovery = model.recovery
        let siblingPresentation = model.siblingRecoveryPresentation
        let hasRecoveryStatus =
            recovery?.requiresAttention == true
            || siblingPresentation != nil
            || model.siblingResyncError != nil
        if hasRecoveryStatus || model.canRepairFromAnotherDevice {
            Group {
                if hasRecoveryStatus {
                    Section(L10n.string("Chat Recovery")) {
                        if let recovery {
                            GroupRecoveryStatusRows(status: recovery)
                        }
                        if let siblingPresentation {
                            SiblingChatRecoveryStatusRows(presentation: siblingPresentation)
                        }
                        if model.showsSiblingGrantConfirmationActions {
                            SiblingGrantConfirmationRow(
                                isDisabled: model.isApplyingSiblingDecision,
                                onConfirm: { Task { await model.confirmSiblingChatResync() } },
                                onCancel: { Task { await model.cancelSiblingChatResync() } }
                            )
                        }
                        if let resyncError = model.siblingResyncError {
                            SettingsErrorView(error: resyncError)
                        }
                        if let recovery {
                            ForEach(recovery.rejoinInvitations, id: \.welcomeIdHex) { invitation in
                                Button {
                                    selection = GroupRejoinSelection(invitation: invitation)
                                } label: {
                                    Label(L10n.string("Invitation"), systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                        }
                        if model.canRepairFromAnotherDevice {
                            RepairFromAnotherDeviceButton(
                                isDisabled: model.isSiblingRepairInFlight,
                                onTap: { isConfirmingSiblingRepair = true }
                            )
                        }
                    }
                } else {
                    Section {
                        RepairFromAnotherDeviceButton(
                            isDisabled: model.isSiblingRepairInFlight,
                            onTap: { isConfirmingSiblingRepair = true }
                        )
                    }
                }
            }
            .alert(
                L10n.string("Repair from Another Device?"),
                isPresented: $isConfirmingSiblingRepair
            ) {
                Button(L10n.string("Cancel"), role: .cancel) {}
                Button(L10n.string("Repair from Another Device")) {
                    Task { await model.requestSiblingChatResync() }
                }
            } message: {
                Text(
                    L10n.string(
                        "This asks your other linked devices for a working copy of this chat. Keep White Noise open on a device where this chat works. Your message history stays on this device."
                    )
                )
            }
            .sheet(item: $selection) { selection in
                GroupRejoinInvitationSheet(
                    invitation: selection.invitation,
                    model: model,
                    dismiss: { self.selection = nil }
                )
            }
        }
        if let error = model.error {
            Section {
                SettingsErrorView(error: error)
                Button(L10n.string("Retry")) {
                    Task { await model.load(canModerate: model.canModerate) }
                }
            }
        }
    }
}

private struct RepairFromAnotherDeviceButton: View {
    let isDisabled: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Label(L10n.string("Repair from Another Device"), systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(isDisabled)
    }
}

private struct SiblingGrantConfirmationRow: View {
    let isDisabled: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Spacer()
            Button(L10n.string("Cancel"), role: .cancel, action: onCancel)
                .wnSecondaryButtonStyle()
                .disabled(isDisabled)
            Button(L10n.string("Confirm Repair"), action: onConfirm)
                .wnPrimaryButtonStyle()
                .disabled(isDisabled)
        }
    }
}

private struct SiblingChatRecoveryStatusRows: View {
    let presentation: SiblingChatRecoveryPresentation

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if presentation.showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else if let symbol = symbolName {
                Image(systemName: symbol)
                    .foregroundStyle(symbolColor)
            }
            Text(presentation.message)
                .font(.callout)
                .foregroundStyle(messageColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let missingNote = presentation.missingOwnMessagesNote {
            Text(missingNote)
                .font(.caption)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let adminNote = presentation.adminResyncNote {
            Text(adminNote)
                .font(.caption)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var symbolName: String? {
        switch presentation.tone {
        case .neutral: "arrow.triangle.2.circlepath"
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "exclamationmark.circle"
        }
    }

    private var symbolColor: Color {
        switch presentation.tone {
        case .neutral: WNColor.backgroundContentSecondary
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }

    private var messageColor: Color {
        switch presentation.tone {
        case .error: .red
        default: .primary
        }
    }
}

private struct GroupRejoinSelection: Identifiable {
    let invitation: GroupRejoinInvitationFfi
    var id: String { invitation.welcomeIdHex }
}

private struct GroupRecoveryStatusRows: View {
    let status: GroupRecoveryStatusFfi

    var body: some View {
        if status.automaticRecoveryFailed {
            Label(L10n.string("Pending commit recovery failed"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
        if status.pendingReinvites > 0 {
            SettingsValueRow(
                title: L10n.string("Pending"),
                value: String(status.pendingReinvites)
            )
        }
        if status.failedReinvites > 0 {
            SettingsValueRow(
                title: L10n.string("Failed"),
                value: String(status.failedReinvites)
            )
        }
    }
}

private struct GroupRejoinInvitationSheet: View {
    let invitation: GroupRejoinInvitationFfi
    let model: GroupSafetyViewModel
    let dismiss: () -> Void
    @State private var actionError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L10n.string("Invitation"))
                .font(.headline)

            SettingsValueRow(
                title: L10n.string("Public Key"),
                value: DisplayText.short(invitation.welcomerAccountIdHex, head: 12, tail: 8),
                isSelectable: true
            )
            SettingsValueRow(
                title: L10n.string("Epoch"),
                value: String(invitation.epoch)
            )

            Text(
                L10n.string(
                    "Accept this invite to confirm membership, or decline it to remove the group from your chat list."
                )
            )
            .font(.callout)
            .foregroundStyle(WNColor.backgroundContentSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if let actionError {
                SettingsErrorView(error: actionError)
            }

            // Decline leads, apart from Cancel and Accept, as Remove does in the nickname editor.
            HStack {
                Button(L10n.string("Decline"), role: .destructive) {
                    Task { await decide(confirm: false) }
                }
                .wnSecondaryButtonStyle()
                .disabled(model.isApplyingRecoveryDecision)
                Spacer()
                Button(L10n.string("Cancel"), action: dismiss)
                    .wnSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isApplyingRecoveryDecision)
                Button(L10n.string("Accept")) {
                    Task { await decide(confirm: true) }
                }
                .wnPrimaryButtonStyle()
                // No Return default: accepting follows checking the key and epoch above.
                .disabled(model.isApplyingRecoveryDecision)
            }
            .wnSheetFooterButtons()
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled(model.isApplyingRecoveryDecision)
    }

    private func decide(confirm: Bool) async {
        do {
            if confirm {
                try await model.confirm(invitation)
            } else {
                try await model.decline(invitation)
            }
            dismiss()
        } catch {
            actionError = UserFacingError.message(for: error)
        }
    }
}

private extension GroupRecoveryStatusFfi {
    var requiresAttention: Bool {
        automaticRecoveryFailed || pendingReinvites > 0 || failedReinvites > 0 || !rejoinInvitations.isEmpty
    }
}

#Preview {
    Form {
        Section(L10n.string("Chat Recovery")) {
            GroupRecoveryStatusRows(
                status: GroupRecoveryStatusFfi(
                    groupIdHex: "group",
                    automaticRecoveryFailed: true,
                    pendingReinvites: 1,
                    failedReinvites: 0,
                    rejoinInvitations: []
                )
            )
            SiblingChatRecoveryStatusRows(
                presentation: SiblingChatRecoveryPresentation(
                    SiblingChatRecoveryStatusFfi(
                        state: .awaitingGrantConfirmation,
                        trigger: .manual,
                        startedAt: 1,
                        updatedAt: 1,
                        confirmedMissingOwnMessageIds: [],
                        deliveryUnverified: true,
                        requiresAdminResync: false
                    )
                )
            )
            SiblingGrantConfirmationRow(isDisabled: false, onConfirm: {}, onCancel: {})
            RepairFromAnotherDeviceButton(isDisabled: true, onTap: {})
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}
