//
//  ContactNicknameViews.swift
//  whitenoise-mac
//
//  Set / Edit / Remove a private nickname for one contact: the Nickname row of a direct chat's
//  Chat Info and of a person's profile page, and the sheet it opens (`ContactNicknameEditorSheet`).
//

import SwiftUI

/// The Nickname row of a direct chat's Chat Info and of a profile page, as iOS draws it: the name,
/// the nickname in force (or None) and a chevron, the whole row opening the editor. Removing it and
/// the promise about who sees it live in the editor, so the row stays one line.
struct ContactNicknameRow: View {
    @Environment(WorkspaceState.self) private var workspace

    let accountIdHex: String
    /// The contact's published name, offered as the editor's placeholder while no nickname is set
    /// and restated there while one is. Nil only when no published name has resolved yet.
    let publishedName: String?

    @State private var isEditingNickname = false

    var body: some View {
        // Absent for one of this device's own accounts: a local account's own label wins, so
        // there is no override to offer rather than a dead control.
        if workspace.canSetContactNickname(forContactAccountIdHex: accountIdHex) {
            DetailsDisclosureRow(
                title: L10n.string("Nickname"),
                systemImage: nil,
                value: workspace.contactNickname(forContactAccountIdHex: accountIdHex) ?? L10n.string("None")
            ) {
                isEditingNickname = true
            }
            .contactNicknameEditor(
                isPresented: $isEditingNickname, accountIdHex: accountIdHex, publishedName: publishedName
            )
            .onChange(of: accountIdHex) { _, _ in isEditingNickname = false }
            .onChange(of: workspace.activeAccountId) { _, _ in isEditingNickname = false }
        }
    }
}

extension View {
    /// The Set / Edit Nickname sheet, seeded with the nickname in force when it opens.
    func contactNicknameEditor(
        isPresented: Binding<Bool>,
        accountIdHex: String,
        publishedName: String?
    ) -> some View {
        modifier(
            ContactNicknameEditor(
                isPresented: isPresented, accountIdHex: accountIdHex, publishedName: publishedName))
    }
}

private struct ContactNicknameEditor: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    @Binding var isPresented: Bool
    let accountIdHex: String
    let publishedName: String?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            ContactNicknameEditorSheet(
                currentNickname: workspace.contactNickname(forContactAccountIdHex: accountIdHex),
                publishedName: publishedName
            ) { nickname in
                workspace.setContactNickname(nickname, forContactAccountIdHex: accountIdHex)
            }
            // Sheets are hosted outside this view's hierarchy and inherit nothing from it, so
            // the app-language locale has to be handed over again.
            .environment(\.locale, workspace.preferredLocale)
        }
    }
}

#Preview("Nickname row") {
    Form {
        Section {
            ContactNicknameRow(accountIdHex: "peer", publishedName: "Ivo Linden")
        }
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .frame(width: 320, height: 120)
}
