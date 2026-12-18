//
//  AddToGroupSheet.swift
//  whitenoise-mac
//
//  Add to Group: pick one of your groups to add a person to. Opened from Groups in Common on a
//  direct chat's info and on a profile; laid out like the Add Members sheet.
//

import MarmotKit
import SwiftUI

struct AddToGroupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: AddToGroupViewModel
    /// Another group change is running (this window's, an End Group, or a bulk leave).
    let isGroupCommitInFlight: Bool
    /// Called after the person was added, before the sheet closes.
    let onAdded: () -> Void

    /// Owned and hosted here: the window cannot show an alert from under this sheet.
    @State private var advisory = GroupChangeAdvisoryPrompter()
    /// Bumped by Retry, which reruns the load.
    @State private var loadAttempt = 0
    /// The row press in flight. Cancelled with the sheet; once the invite is running, the commit is
    /// already on its way and cancelling does not stop it.
    @State private var inviteTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            AddToGroupHeader()
            Divider()
            AddToGroupContent(
                model: model,
                isDisabled: isGroupCommitInFlight || inviteTask != nil,
                onPick: { group in
                    guard inviteTask == nil else { return }
                    inviteTask = Task {
                        defer { inviteTask = nil }
                        guard !Task.isCancelled else { return }
                        if await model.add(to: group, advisory: advisory), !Task.isCancelled {
                            onAdded()
                            dismiss()
                        }
                    }
                },
                onRetry: { if inviteTask == nil { loadAttempt += 1 } }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let error = model.inviteError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentDestructive)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            Divider()
            // Held while an invite runs, so its answer has somewhere to land.
            AddToGroupFooter(isDisabled: inviteTask != nil, onCancel: { dismiss() })
        }
        .frame(width: 420, height: 440)
        .task(id: loadAttempt) { await model.load() }
        .groupChangeAdvisoryAlert(advisory)
        .onDisappear {
            advisory.close()
            inviteTask?.cancel()
        }
    }
}

private struct AddToGroupHeader: View {
    var body: some View {
        HStack {
            Text(L10n.string("Add to Group"))
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct AddToGroupFooter: View {
    let isDisabled: Bool
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            Button(L10n.string("Cancel"), role: .cancel, action: onCancel)
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                .disabled(isDisabled)
        }
        .padding(16)
    }
}

/// The list, or what stands in for it while loading, when nothing could be read, or when no group
/// takes the person.
private struct AddToGroupContent: View {
    let model: AddToGroupViewModel
    let isDisabled: Bool
    let onPick: (AddableGroup) -> Void
    let onRetry: () -> Void

    var body: some View {
        if model.isLoading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Checking your groups…"))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        } else if model.groups.isEmpty, model.hadFailures {
            ContentUnavailableView {
                Label(L10n.string("Couldn’t check your groups"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(L10n.string("Some groups could not be checked."))
            } actions: {
                Button(L10n.string("Try Again"), action: onRetry)
            }
        } else if model.groups.isEmpty {
            ContentUnavailableView {
                Label(L10n.string("No groups to add them to"), systemImage: "person.2.slash")
            }
        } else {
            Form {
                Section {
                    ForEach(model.groups) { group in
                        AddToGroupRow(
                            group: group,
                            isInviting: model.invitingGroupId == group.id,
                            onPick: { onPick(group) }
                        )
                        .disabled(isDisabled || model.invitingGroupId != nil)
                    }
                } footer: {
                    AddToGroupListFooter(
                        personName: model.person.title,
                        hadFailures: model.hadFailures,
                        onRetry: onRetry
                    )
                    .disabled(isDisabled)
                }
            }
            .formStyle(.grouped)
        }
    }
}

private struct AddToGroupRow: View {
    let group: AddableGroup
    let isInviting: Bool
    let onPick: () -> Void

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 10) {
                ProfileImageAvatarView(
                    seed: group.chat.avatarSeed,
                    initials: group.chat.title,
                    sanitizedPictureURL: group.chat.sanitizedPictureURL,
                    localImagePayload: group.chat.groupImagePayload,
                    size: 34,
                    isSelected: false
                )
                // Another chat, shown inside an open one (perhaps an invitation): held by its own state.
                .holdingInviteImages(chatID: group.chat.id, isPendingInvitation: group.chat.pendingConfirmation)
                VStack(alignment: .leading, spacing: 2) {
                    // The Groups in Common rows' title style.
                    Text(group.chat.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(WNColor.backgroundContentPrimary)
                        .lineLimit(1)
                    Text(L10n.plural("%lld members", Int64(group.memberCount)))
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if isInviting {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct AddToGroupListFooter: View {
    let personName: String
    let hadFailures: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: L10n.string("Adds %@ to the group you pick."), personName))
            if hadFailures {
                HStack(spacing: 6) {
                    Text(L10n.string("Some groups could not be checked."))
                    Button(L10n.string("Try Again"), action: onRetry)
                        .buttonStyle(.link)
                }
            }
        }
        .font(.caption)
    }
}

#if DEBUG
    private enum AddToGroupPreview {
        static let person = NewChatRecipient(
            sourceQuery: "theo",
            memberRef: "npub1theo",
            accountIdHex: "7e0",
            npub: "npub1theo",
            displayName: "Theo Alder",
            pictureURL: nil
        )

        static func model(groups: [(String, Int)], failing: Bool = false) -> AddToGroupViewModel {
            let chats = groups.map { title, _ in
                ChatItem(
                    id: title.lowercased(), title: title, subtitle: "", preview: "", updatedAt: nil,
                    avatarSeed: title, pictureURL: nil, unreadCount: 0)
            }
            let counts = Dictionary(uniqueKeysWithValues: groups.map { ($0.0.lowercased(), $0.1) })
            return AddToGroupViewModel(
                person: person,
                source: AddToGroupSource(
                    conversations: { chats },
                    members: { groupIdHex in
                        if failing { return nil }
                        let others = (1..<(counts[groupIdHex] ?? 1)).map {
                            GroupMemberDetailsFfi(
                                memberIdHex: "\(groupIdHex)-\($0)", account: nil, local: false, isAdmin: false,
                                isSelf: false, npub: "", displayName: nil)
                        }
                        return [
                            GroupMemberDetailsFfi(
                                memberIdHex: "self", account: nil, local: true, isAdmin: true, isSelf: true,
                                npub: "", displayName: nil)
                        ] + others
                    },
                    invite: { _, _, _ in .added }
                )
            )
        }
    }

    #Preview("Groups") {
        AddToGroupSheet(
            model: AddToGroupPreview.model(groups: [("Trail Crew Roster", 4), ("Contact Sheet", 4)]),
            isGroupCommitInFlight: false,
            onAdded: {}
        )
    }

    #Preview("No groups") {
        AddToGroupSheet(model: AddToGroupPreview.model(groups: []), isGroupCommitInFlight: false, onAdded: {})
    }

    #Preview("Failed") {
        AddToGroupSheet(
            model: AddToGroupPreview.model(groups: [("Trail Crew Roster", 4)], failing: true),
            isGroupCommitInFlight: false,
            onAdded: {}
        )
    }
#endif
