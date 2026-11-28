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
                    "Blocking hides this person’s messages and prevents sending to them in direct chats. Existing history is retained."
                )
            ) {
                // One line and no art (M-33); there is nothing to add from here, so no button.
                if model?.users.isEmpty != false {
                    Text(L10n.string("No blocked users"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else {
                    ForEach(model?.users ?? [], id: \.publicKey) { user in
                        BlockedUserSettingsRow(
                            user: user,
                            isSaving: model?.mutatingUserIDs.contains(user.publicKey.lowercased()) == true,
                            onUnblock: {
                                Task { await model?.setBlocked(false, accountID: user.publicKey) }
                            }
                        )
                    }
                }
            }

            if let error = model?.error {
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
            Text(DisplayText.short(user.publicKey, head: 12, tail: 8))
                .font(.callout.monospaced())
                .textSelection(.enabled)
        }
    }
}

#Preview {
    BlockedUsersSettingsView(model: nil)
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}
