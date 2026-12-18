//
//  GroupDeveloperSection.swift
//  whitenoise-mac
//
//  Group info's developer-mode section: transcript export, member list copy and the raw group
//  state, folded away behind one row until asked for.
//

import MarmotKit
import SwiftUI

struct GroupDeveloperSection: View {
    @Environment(WorkspaceState.self) private var workspace
    let snapshot: GroupDetailsSnapshot
    /// The MLS epoch from the live conversation header, so it advances with every commit
    /// without a separate `groupMlsState` read. `nil` until the window's header arrives.
    let epoch: UInt64?
    let memberListModel: GroupMemberListViewModel
    /// Folded away like Relays: it is a long list nobody but a developer reads.
    @State private var isExpanded = false

    var body: some View {
        Section {
            DetailsExpandableRow(title: L10n.string("Developer"), isExpanded: $isExpanded)
            if isExpanded {
                GroupDeveloperRows(
                    snapshot: snapshot, epoch: epoch, memberListModel: memberListModel)
            }
        }
    }
}

/// The developer rows: transcript export, member list copy and the raw group state.
private struct GroupDeveloperRows: View {
    @Environment(WorkspaceState.self) private var workspace
    let snapshot: GroupDetailsSnapshot
    let epoch: UInt64?
    let memberListModel: GroupMemberListViewModel

    var body: some View {
        Group {
            HStack(spacing: 10) {
                Button {
                    workspace.startExportSelectedGroupTranscript()
                } label: {
                    Label(
                        workspace.isExportingGroupTranscript
                            ? L10n.string("Exporting Transcript…")
                            : L10n.string("Export Transcript…"),
                        systemImage: "square.and.arrow.down"
                    )
                }
                .disabled(workspace.isExportingGroupTranscript)

                if workspace.isExportingGroupTranscript {
                    ProgressView()
                        .controlSize(.small)
                    Button(L10n.string("Cancel"), role: .cancel) {
                        workspace.cancelGroupTranscriptExport()
                    }
                } else if let status = workspace.groupTranscriptExportStatus {
                    Label(status, systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(WNColor.intentionSuccessContent)
                }
            }

            HStack(spacing: 10) {
                Button {
                    memberListModel.copy(snapshot: snapshot, workspace: workspace)
                } label: {
                    Label(L10n.string("Copy Member List"), systemImage: "doc.on.doc")
                }
                .disabled(memberListModel.isCopying || snapshot.members.isEmpty || workspace.client == nil)

                if memberListModel.isCopying {
                    ProgressView()
                        .controlSize(.small)
                } else if let error = memberListModel.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(WNColor.intentionErrorContent)
                } else if memberListModel.didCopy {
                    Label(L10n.string("Copied"), systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(WNColor.intentionSuccessContent)
                }
            }

            GroupDiagnosticsValueRow(title: L10n.string("Group ID"), value: snapshot.groupIdHex)
            GroupDiagnosticsValueRow(
                title: L10n.string("Nostr group ID"), value: snapshot.nostrGroupIdHex)
            GroupDiagnosticsValueRow(
                title: L10n.string("Epoch"),
                value: (epoch ?? snapshot.mlsState?.epoch).map(String.init) ?? "",
                copyable: false)
            if let mlsState = snapshot.mlsState {
                GroupRequiredComponentsRow(components: mlsState.requiredAppComponents)
            }
            GroupDiagnosticsValueRow(title: L10n.string("Endpoint"), value: snapshot.endpoint)
            GroupDiagnosticsValueRow(title: L10n.string("Avatar URL"), value: snapshot.avatarURL ?? "")
            GroupDiagnosticsValueRow(
                title: L10n.string("Avatar dimension"), value: snapshot.avatarDimension ?? "")
            GroupDiagnosticsValueRow(
                title: L10n.string("Relays"), value: snapshot.relays.joined(separator: "\n"),
                lineLimit: 4)
            GroupDiagnosticsValueRow(
                title: L10n.string("Admins"), value: snapshot.adminIds.joined(separator: "\n"),
                lineLimit: 4)
            GroupDiagnosticsValueRow(
                title: L10n.string("Self admin"),
                value: snapshot.isSelfAdmin ? L10n.string("Yes") : L10n.string("No"), copyable: false)
            GroupDiagnosticsValueRow(
                title: L10n.string("Last admin"),
                value: snapshot.isLastAdmin ? L10n.string("Yes") : L10n.string("No"), copyable: false)
            GroupDiagnosticsValueRow(
                title: L10n.string("Can invite"),
                value: snapshot.canInvite ? L10n.string("Yes") : L10n.string("No"),
                copyable: false)
            GroupDiagnosticsValueRow(
                title: L10n.string("Can leave"),
                value: snapshot.canLeave ? L10n.string("Yes") : L10n.string("No"),
                copyable: false)
            GroupDiagnosticsValueRow(
                title: L10n.string("Leave request pending"),
                value: snapshot.leaveRequestPending ? L10n.string("Yes") : L10n.string("No"),
                copyable: false)
            GroupDiagnosticsValueRow(
                title: L10n.string("Leave requested at (ms)"),
                value: snapshot.leaveRequestedAtMs.map(String.init) ?? "",
                copyable: false)
            GroupDiagnosticsValueRow(
                title: L10n.string("Pending confirmation"),
                value: snapshot.pendingConfirmation ? L10n.string("Yes") : L10n.string("No"),
                copyable: false)
            GroupDiagnosticsValueRow(
                title: L10n.string("Self membership"),
                value: snapshot.selfMembership.statusLabel ?? L10n.string("Member"),
                copyable: false)
        }
    }
}

private struct GroupRequiredComponentsRow: View {
    let components: [UInt16]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.string("Required components"))
                .font(.subheadline.weight(.medium))

            if components.isEmpty {
                Text(L10n.string("None"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(components, id: \.self) { id in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(PostQuantumPresentation.appComponentName(for: id))
                                .font(.caption)
                                .foregroundStyle(.primary)

                            Spacer(minLength: 8)

                            Text(PostQuantumPresentation.hexID(id))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}
