import MarmotKit
import SwiftUI

struct BlockedUsersSettingsView: View {
    let model: BlockedUsersViewModel?

    /// The explanation the page gives for blocking: the empty state's description, and the list's
    /// footer once there is someone on it.
    private var explanation: String {
        L10n.string(
            "Blocking hides someone’s messages and prevents sending to them in direct chats. Existing history is retained."
        )
    }

    /// Empty only after a read has said so: a load in flight or a failed first read is not "no one".
    private var isKnownEmpty: Bool {
        guard let model else { return false }
        return model.isLoaded && model.users.isEmpty
    }

    var body: some View {
        SettingsScaffold(
            title: L10n.string("Blocked Users"),
            back: SettingsBackDestination(
                route: .page(.privacySecurity),
                help: "Back to settings"
            )
        ) {
            if !isKnownEmpty {
                SettingsSection(footer: explanation) {
                    // One state at a time: the list, a failed first read, or a spinner until a
                    // read has answered.
                    if let model, !model.users.isEmpty {
                        ForEach(model.users, id: \.publicKey) { user in
                            BlockedUserSettingsRow(
                                user: user,
                                isSaving: model.mutatingUserIDs.contains(user.publicKey.lowercased()),
                                onUnblock: {
                                    Task { await model.setBlocked(false, accountID: user.publicKey) }
                                }
                            )
                        }
                    } else if let error = model?.error {
                        SettingsErrorView(error: error)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }

            // A failed change after the list loaded; a failed first read is shown in the list.
            if let error = model?.error, model?.isLoaded == true || model?.users.isEmpty == false {
                SettingsSection {
                    SettingsErrorView(error: error)
                }
            }
        }
        // Nothing to list and nothing to add from here, so the pane's own empty state, centred
        // in the pane (E01) rather than a lone row in a card; no button.
        .overlay {
            if isKnownEmpty {
                WNEmptyStateView(
                    title: L10n.string("No Blocked Users"),
                    description: explanation,
                    systemImage: "hand.raised"
                )
            }
        }
    }
}

/// One blocked account: its key, as the page has always identified it, and the one action,
/// text only and trailing (M-33). No glyph — the page title already says who these are.
private struct BlockedUserSettingsRow: View {
    let user: BlockedUserFfi
    let isSaving: Bool
    let onUnblock: () -> Void

    var body: some View {
        LabeledContent {
            Button(action: onUnblock) {
                SettingsBusyLabel(title: L10n.string("Unblock"), isBusy: isSaving)
            }
            .wnSecondaryButtonStyle()
            .disabled(isSaving)
        } label: {
            // The whole key, cut by layout rather than in the string, so selecting and copying it
            // copies the real value.
            Text(user.publicKey)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

#Preview {
    BlockedUsersSettingsView(model: nil)
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}
