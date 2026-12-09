import MarmotKit
import SwiftUI

struct QuarantinedGroupsSettingsView: View {
    let model: QuarantinedGroupsViewModel
    @State private var requestedModel: ObjectIdentifier?

    enum EmptyListState {
        case loading, retry, empty

        init(model: QuarantinedGroupsViewModel, requested: Bool) {
            if model.isLoading || !requested {
                self = .loading
            } else {
                self = model.hasReadGroups ? .empty : .retry
            }
        }
    }

    var body: some View {
        SettingsScaffold(
            title: L10n.string("Quarantined Groups"),
            back: .developerMode
        ) {
            // One state at a time: the list, or else loading, a failed read, or a successful empty
            // read, never two of them claiming different things about the same list.
            if !model.groups.isEmpty {
                QuarantinedGroupsListSection(model: model)
                if let recoveryError = model.recoveryError {
                    // A failed recovery leaves the group listed; Retry Recovery on its row tries
                    // again.
                    SettingsSection {
                        SettingsErrorView(error: recoveryError.message)
                    }
                }
                if let error = model.error {
                    // The list may be out of date after a failed read, so a fresh read stays one
                    // click away.
                    SettingsSection {
                        SettingsErrorView(error: error.message)
                        Button(L10n.string("Retry Loading")) {
                            Task { await model.load() }
                        }
                        .wnSecondaryButtonStyle()
                        .disabled(model.isLoading)
                    }
                }
            } else if let error = model.error, !model.isLoading {
                QuarantinedGroupsLoadFailedSection(message: error.message) {
                    Task { await model.load() }
                }
            } else {
                SettingsSection(footer: QuarantinedGroupReason.explanation) {
                    switch EmptyListState(model: model, requested: requestedModel == ObjectIdentifier(model)) {
                    case .loading:
                        ManageStorageLoadingRow()
                    case .retry:
                        Button(L10n.string("Retry Loading")) { Task { await model.load() } }
                            .wnSecondaryButtonStyle()
                    case .empty:
                        Text(L10n.string("No quarantined groups"))
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                    }
                }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.load()
            if !Task.isCancelled { requestedModel = ObjectIdentifier(model) }
        }
    }
}

/// The quarantined groups. What a retry does is explained only when one of them can be retried.
private struct QuarantinedGroupsListSection: View {
    let model: QuarantinedGroupsViewModel

    private var hasRetryableGroup: Bool {
        model.groups.contains { QuarantinedGroupReason.canRetry($0.reason) }
    }

    var body: some View {
        SettingsSection(
            footer: hasRetryableGroup
                ? L10n.string(
                    "Marmot quarantines a stored group when it cannot safely hydrate its MLS state. Retrying is non-destructive: it does not delete history, bypass validation, or rejoin the group."
                ) : QuarantinedGroupReason.explanation
        ) {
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
}

/// A first read that failed: the reason and the one way to try again, in place of the list.
private struct QuarantinedGroupsLoadFailedSection: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        SettingsSection(title: L10n.string("Load Failed")) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(WNColor.intentionErrorContent)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.string("Retry Loading"), action: onRetry)
                .wnSecondaryButtonStyle()
        }
    }
}

private struct QuarantinedGroupSettingsRow: View {
    let group: AppQuarantinedGroupFfi
    let isRetrying: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The whole identifier, cut by layout rather than in the string, so selecting and
            // copying it copies the real value.
            SettingsValueRow(
                title: L10n.string("Group ID"),
                value: group.groupIdHex,
                truncatesMiddle: true,
                isSelectable: true
            )

            // Monochrome (M-22): the reason is information about the group, not an alarm.
            Text(QuarantinedGroupReason.title(group.reason))
                .font(.subheadline)
                .foregroundStyle(WNColor.backgroundContentSecondary)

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
    /// What the page lists, for every state that does not already explain it: a group is held
    /// here when its stored state fails to load safely at account open.
    static var explanation: String {
        L10n.string(
            "A group is quarantined when White Noise can’t safely load its stored encryption state on this Mac.")
    }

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

#Preview("Load failed") {
    Form {
        QuarantinedGroupsLoadFailedSection(message: "The account is not open.", onRetry: {})
    }
    .formStyle(.grouped)
    .frame(width: 520)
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
