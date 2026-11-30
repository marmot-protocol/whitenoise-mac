import MarmotKit
import SwiftUI

struct BlockedUsersSettingsView: View {
    let model: BlockedUsersViewModel?

    var body: some View {
        SettingsScaffold(
            title: L10n.string("Blocked Users"),
            back: SettingsBackDestination(
                route: .page(.privacySecurity),
                help: "Back to settings"
            )
        ) {
            SettingsSection(
                footer: L10n.string(
                    "Blocking hides someone’s messages and prevents sending to them in direct chats. Existing history is retained."
                )
            ) {
                // One state at a time. The list is called empty only after a read has said so:
                // until then a spinner, and a failed first read shows its error here instead.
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
                } else if model?.isLoaded == true {
                    // One line and no art (M-33); there is nothing to add from here, so no button.
                    Text(L10n.string("No blocked users"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else if let error = model?.error {
                    SettingsErrorView(error: error)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            // A failed change after the list loaded; a failed first read is shown in the list.
            if let error = model?.error, model?.isLoaded == true || model?.users.isEmpty == false {
                SettingsSection {
                    SettingsErrorView(error: error)
                }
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
