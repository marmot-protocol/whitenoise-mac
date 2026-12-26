import MarmotKit
import SwiftUI

extension EnvironmentValues { @Entry var initiallyShowsDeviceBlockers = false }

/// Informational Linked Devices status section shown to every member in Group Info so anyone can
/// see whether linked devices are on, turning on automatically, or what the chat is waiting on.
///
/// - `alreadyEnabled`: On.
/// - `eligible` or `notAdmin`: Turning on automatically (MDK commits activation from an admin's
///   device after a random delay of up to 15 minutes). When `eligible`, also offers an optional
///   secondary "Turn On Now…" admin shortcut.
/// - Otherwise: shows what the chat waits on, plus an explicit note when `ownAccount` indicates
///   this user's own devices hold activation back, and MDK's admin-only `blockingAccounts` list
///   resolved against `members` so admins know whom to ask.
struct GroupLinkedDevicesStatusSection: View {
    let model: GroupAccountDevicesViewModel
    var members: [GroupMemberItem] = []
    var isDisabled = false
    @Environment(\.initiallyShowsDeviceBlockers) private var initiallyExpanded
    @State private var confirming = false

    var body: some View {
        if model.isAvailable, let activation = model.activation {
            let blockers = GroupAccountDevicesPresentation.resolvedBlockers(
                model.blockingAccounts,
                members: members
            )
            Section {
                LabeledContent {
                    Text(GroupAccountDevicesPresentation.statusLabel(for: activation))
                        .foregroundStyle(.secondary)
                } label: {
                    Label(L10n.string("Linked devices"), systemImage: "laptopcomputer.and.iphone")
                }

                if activation == .eligible {
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            confirming = true
                        } label: {
                            HStack(spacing: 6) {
                                if model.isEnabling {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(L10n.string("Turn On Now…"))
                            }
                        }
                        .wnSecondaryButtonStyle()
                        .controlSize(.small)
                        .disabled(isDisabled || model.isEnabling)
                    }
                    if let error = model.error {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(WNColor.backgroundContentDestructive)
                    }
                }

                if let ownBlock = model.ownAccountBlock {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .accessibilityHidden(true)
                        Text(GroupAccountDevicesPresentation.ownAccountMessage(for: ownBlock))
                            .font(.callout)
                            .foregroundStyle(WNColor.backgroundContentPrimary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("group.details.linkedDevices.ownAccountBlocker")
                }

                if !blockers.isEmpty {
                    GroupLinkedDevicesBlockersList(blockers: blockers, isExpanded: initiallyExpanded)
                }
            } footer: {
                Text(GroupAccountDevicesPresentation.detailMessage(for: activation))
            }
            .confirmationDialog(L10n.string("Turn on linked devices now?"), isPresented: $confirming) {
                Button(L10n.string("Turn On Now")) {
                    Task { await model.enable() }
                }
            } message: {
                Text(
                    L10n.string(
                        "Linked devices will turn on automatically soon, or you can turn them on for this chat now. This can’t be turned off."
                    ))
            }
        }
    }
}

private struct GroupLinkedDevicesBlockersList: View {
    private static let inlineLimit = 5
    let blockers: [ResolvedAccountDevicesBlocker]
    let isExpanded: Bool

    var body: some View {
        if blockers.count <= Self.inlineLimit {
            Text(L10n.plural("Waiting on %lld members", Int64(blockers.count)))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ForEach(blockers) { blocker in
                GroupLinkedDevicesBlockerRow(blocker: blocker)
            }
        } else {
            GroupLinkedDevicesBlockersDisclosure(blockers: blockers, isExpanded: isExpanded)
        }
    }
}

private struct GroupLinkedDevicesBlockersDisclosure: View {
    let blockers: [ResolvedAccountDevicesBlocker]
    @State var isExpanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(blockers) { blocker in
                GroupLinkedDevicesBlockerRow(blocker: blocker)
            }
        } label: {
            Text(L10n.plural("Waiting on %lld members", Int64(blockers.count)))
        }
    }
}

private struct GroupLinkedDevicesBlockerRow: View {
    let blocker: ResolvedAccountDevicesBlocker

    var body: some View {
        LabeledContent {
            Text(GroupAccountDevicesPresentation.blockerStatusLabel(for: blocker.block))
                .font(.caption)
                .foregroundStyle(.secondary)
        } label: {
            Text(blocker.displayName)
                .font(.subheadline)
                .lineLimit(1)
        }
    }
}

#Preview("Turning on automatically (admin shortcut)") {
    Form {
        GroupLinkedDevicesStatusSection(model: .preview(.eligible))
        GroupLinkedDevicesStatusSection(model: .preview(.notAdmin))
    }
    .formStyle(.grouped)
    .frame(width: 480, height: 280)
}

#Preview("Statuses and blockers") {
    Form {
        GroupLinkedDevicesStatusSection(model: .preview(.alreadyEnabled))
        GroupLinkedDevicesStatusSection(model: .preview(.membersNeedUpdate, ownAccount: .needsUpdate))
        GroupLinkedDevicesStatusSection(
            model: .preview(
                .membersNeedUpdate,
                ownAccount: .needsUpdate,
                blockingAccounts: [
                    AccountDevicesBlockerFfi(accountIdHex: "self-id", block: .needsUpdate),
                    AccountDevicesBlockerFfi(accountIdHex: "bob-id", block: .needsReplacement),
                ]
            ),
            members: [
                GroupMemberItem(
                    id: "self-id", displayName: "Alice", publishedDisplayName: nil, profileName: "Alice",
                    npub: "npub1alice", accountLabel: nil, isLocal: true, isAdmin: true, isSelf: true,
                    canRemove: false, canPromote: false, canDemote: false),
                GroupMemberItem(
                    id: "bob-id", displayName: "Bob", publishedDisplayName: nil, profileName: "Bob",
                    npub: "npub1bob", accountLabel: nil, isLocal: false, isAdmin: false, isSelf: false,
                    canRemove: true, canPromote: true, canDemote: false),
            ]
        )
        GroupLinkedDevicesStatusSection(model: .preview(.legacyGroup))
    }
    .formStyle(.grouped)
    .frame(width: 480, height: 520)
}
