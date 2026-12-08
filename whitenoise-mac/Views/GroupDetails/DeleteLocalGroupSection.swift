//
//  DeleteLocalGroupSection.swift
//  whitenoise-mac
//
//  An admin's Delete Local Group, a row of the destructive section at the foot of group info
//  rather than an action inside the Reports sheet.
//

import SwiftUI

/// Resets the group on this device only, behind a destructive alert (M-9, M-31). The action, its
/// eligibility (admins of a group) and its result handling are the ones the Reports sheet used.
struct DeleteLocalGroupRow: View {
    let model: GroupSafetyViewModel
    /// The group's own name (`GroupDetailsSnapshot.customName`), nil when nobody named it. Not the
    /// chat title, which for an unnamed group is a stand-in label.
    let groupName: String?
    /// Runs after MDK confirms the reset, to close the pane.
    let onForgotten: () -> Void
    @State private var showsConfirmation = false
    @State private var isDeleting = false
    @State private var error: String?

    /// What the row does, drawn beneath its title.
    static var caption: String {
        L10n.string("Delete this conversation locally without notifying the group")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DetailsDestructiveRow(
                title: L10n.string("Delete Local Group…"),
                systemImage: "trash",
                isInProgress: isDeleting,
                caption: Self.caption
            ) {
                error = nil
                showsConfirmation = true
            }
            .disabled(model.isModerating)

            SettingsErrorView(error: error)
        }
        .alert(confirmationTitle, isPresented: $showsConfirmation) {
            Button(L10n.string("Cancel"), role: .cancel) {}
            Button(L10n.string("Delete Local Group"), role: .destructive) {
                Task { await forgetGroup() }
            }
        } message: {
            Text(
                L10n.string(
                    "This erases the group’s history and state on this Mac. You won’t leave the group or end it for other members. You’ll need a new invitation to rejoin on this Mac."
                )
            )
        }
    }

    /// Names the group when it has a name; an unnamed group's stand-in label is not quoted.
    private var confirmationTitle: String {
        if let name = PeerDisplayText.sanitize(groupName) {
            return String(
                format: L10n.string("Delete local group “%@”?"),
                PeerDisplayText.templateFragment(name)
            )
        }
        return L10n.string("Delete local group?")
    }

    private func forgetGroup() async {
        isDeleting = true
        defer { isDeleting = false }
        do {
            if try await model.forgetLocally() {
                error = nil
                onForgotten()
            }
        } catch {
            self.error = UserFacingError.message(for: error)
        }
    }
}

#if DEBUG
    #Preview {
        Form {
            Section {
                DeleteLocalGroupRow(
                    model: GroupSafetyViewModel(
                        accountRef: "preview",
                        groupIdHex: "group",
                        runtime: FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
                    ),
                    groupName: "Book club",
                    onForgotten: {}
                )
            }
        }
        .formStyle(.grouped)
    }
#endif
