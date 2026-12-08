import MarmotKit
import SwiftUI

struct QuarantinedGroupsSettingsView: View {
    let model: QuarantinedGroupsViewModel

    var body: some View {
        SettingsScaffold(
            title: L10n.string("Quarantined Groups"),
            back: .developerMode
        ) {
            SettingsSection(
                footer: L10n.string(
                    "Marmot quarantines a stored group when it cannot safely hydrate its MLS state. Retrying is non-destructive: it does not delete history, bypass validation, or rejoin the group."
                )
            ) {
                if model.groups.isEmpty {
                    Label(L10n.string("No Quarantined Groups"), systemImage: "checkmark.shield")
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else {
                    ForEach(model.groups, id: \.groupIdHex) { group in
                        QuarantinedGroupSettingsRow(
                            group: group,
                            isRetrying: model.retryingGroupIDs.contains(group.groupIdHex),
                            onRetry: {
                                Task { await model.retry(group.groupIdHex) }
                            }
                        )
                    }
                }
            }

            if let error = model.error {
                SettingsSection(title: L10n.string("Load Failed")) {
                    Text(error.message)
                        .font(.subheadline)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L10n.string("Retry Loading")) {
                        Task { await model.load() }
                    }
                    .wnSecondaryButtonStyle()
                    .disabled(model.isLoading)
                }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.load()
        }
    }
}

private struct QuarantinedGroupSettingsRow: View {
    let group: AppQuarantinedGroupFfi
    let isRetrying: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsValueRow(
                title: L10n.string("Group ID"),
                value: DisplayText.short(group.groupIdHex, head: 12, tail: 8),
                monospaced: true,
                isSelectable: true
            )

            Label(QuarantinedGroupReason.title(group.reason), systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(WNColor.intentionWarningContent)

            if QuarantinedGroupReason.canRetry(group.reason) {
                Button(action: onRetry) {
                    SettingsBusyLabel(
                        title: L10n.string("Retry Recovery"),
                        systemImage: "arrow.clockwise",
                        isBusy: isRetrying
                    )
                }
                .wnSecondaryButtonStyle()
                .disabled(isRetrying)
            } else if let guidance = QuarantinedGroupReason.recoveryGuidance(group.reason) {
                Text(guidance)
                    .font(.subheadline)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

nonisolated enum QuarantinedGroupReason {
    static func title(_ reason: AppGroupHydrationQuarantineReasonFfi) -> String {
        switch reason {
        case .openMlsLoadFailed: L10n.string("OpenMLS load failed")
        case .openMlsGroupMissing: L10n.string("OpenMLS group missing")
        case .memberValidationFailed: L10n.string("Member validation failed")
        case .groupRecordLoadFailed: L10n.string("Group record load failed")
        case .pendingCommitRecoveryFailed: L10n.string("Pending commit recovery failed")
        case .rewindRestoreFailed: L10n.string("Rewind restore failed")
        case .unsupportedCiphersuite: L10n.string("Unsupported ciphersuite")
        }
    }

    /// MarmotKit 0.16.0: a group whose rewind could not be restored is retried only by the next
    /// account open. MarmotKit 0.23.0: a group using an unsupported ciphersuite cannot be hydrated
    /// in-process because the running engine's configured ciphersuites do not change at runtime.
    static func canRetry(_ reason: AppGroupHydrationQuarantineReasonFfi) -> Bool {
        switch reason {
        case .openMlsLoadFailed,
            .openMlsGroupMissing,
            .memberValidationFailed,
            .groupRecordLoadFailed,
            .pendingCommitRecoveryFailed:
            true
        case .rewindRestoreFailed, .unsupportedCiphersuite:
            false
        }
    }

    static func recoveryGuidance(_ reason: AppGroupHydrationQuarantineReasonFfi) -> String? {
        switch reason {
        case .openMlsLoadFailed,
            .openMlsGroupMissing,
            .memberValidationFailed,
            .groupRecordLoadFailed,
            .pendingCommitRecoveryFailed:
            nil
        case .rewindRestoreFailed:
            L10n.string("Quit and reopen White Noise to restore this group.")
        case .unsupportedCiphersuite:
            L10n.string(
                "This group uses an MLS ciphersuite not supported by this version of White Noise. Reopen with a version that supports it to recover this group."
            )
        }
    }
}

#Preview("Empty") {
    QuarantinedGroupsSettingsView(model: .preview())
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}

#if DEBUG
    #Preview("Quarantined") {
        QuarantinedGroupsSettingsView(
            model: .preview(groups: [
                AppQuarantinedGroupFfi(
                    groupIdHex: String(repeating: "a", count: 64),
                    reason: .openMlsLoadFailed
                ),
                AppQuarantinedGroupFfi(
                    groupIdHex: String(repeating: "b", count: 64),
                    reason: .rewindRestoreFailed
                ),
            ])
        )
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
    }
#endif
