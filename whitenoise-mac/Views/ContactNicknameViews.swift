//
//  ContactNicknameViews.swift
//  whitenoise-mac
//
//  Set / Edit / Remove a private nickname for one contact: a disclosure row for a direct chat's
//  Chat Info, header controls for a contact's profile, and the one sheet both open
//  (`ContactNicknameEditorSheet`).
//

import SwiftUI

/// A direct chat's Nickname row, as iOS draws it: the name, the nickname in force (or None) and a
/// chevron, the whole row opening the editor. Removing it and the promise about who sees it live
/// in the editor, so the row stays one line.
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

/// Set / Edit / Remove beside a contact's name, for the profile header: a pencil, and — while a
/// nickname is in force — a way back to the name they published.
///
/// Icon-only because they sit beside a title and must not read as part of it; each still
/// carries its title for VoiceOver and as a tooltip.
struct ContactNicknameHeaderActions: View {
    @Environment(WorkspaceState.self) private var workspace

    let accountIdHex: String
    /// The contact's published name, restated in the editor while a nickname hides it.
    var publishedName: String?

    @State private var isEditingNickname = false

    private var nickname: String? {
        workspace.contactNickname(forContactAccountIdHex: accountIdHex)
    }

    var body: some View {
        if workspace.canSetContactNickname(forContactAccountIdHex: accountIdHex) {
            let editTitle = L10n.string(nickname == nil ? "Set Nickname" : "Edit Nickname")
            HStack(spacing: 2) {
                Button {
                    isEditingNickname = true
                } label: {
                    NicknameHeaderActionLabel(title: editTitle, systemImage: "pencil")
                }
                .help(editTitle)

                if nickname != nil {
                    Button {
                        workspace.setContactNickname(nil, forContactAccountIdHex: accountIdHex)
                    } label: {
                        NicknameHeaderActionLabel(title: L10n.string("Remove Nickname"), systemImage: "xmark.circle")
                    }
                    .help(L10n.string("Remove Nickname"))
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .contactNicknameEditor(
                isPresented: $isEditingNickname, accountIdHex: accountIdHex, publishedName: publishedName
            )
            .onChange(of: accountIdHex) { _, _ in isEditingNickname = false }
            .onChange(of: workspace.activeAccountId) { _, _ in isEditingNickname = false }
        }
    }
}

/// One icon of the profile header's nickname actions, with a 24 pt square target.
private struct NicknameHeaderActionLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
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

#Preview("Nickname header action") {
    NicknameHeaderActionLabel(title: "Edit Nickname", systemImage: "pencil")
        .labelStyle(.iconOnly)
        .padding()
}
