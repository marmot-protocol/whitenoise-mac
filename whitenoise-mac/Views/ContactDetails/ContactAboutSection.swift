//
//  ContactAboutSection.swift
//  whitenoise-mac
//
//  A person's About and private Nickname, under the identity header of a direct chat's Chat Info
//  and of their profile page alike (M-158).
//

import SwiftUI

/// About and Nickname in one "Contact" section. One row style throughout: body-weight titles,
/// values in secondary text, and no leading symbols. Without a bio and with no nickname to offer
/// (another profile on this Mac) there is nothing to head, so the section is left out.
struct ContactAboutSection: View {
    let accountIdHex: String
    /// The person's bio; nil or blank draws no About row.
    let about: String?
    /// Their published name, for the nickname editor's placeholder.
    let publishedName: String?
    /// Whether a nickname can be set for them at all (not for one of this device's own accounts).
    let canSetNickname: Bool

    var body: some View {
        let aboutText = about?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !aboutText.isEmpty || canSetNickname {
            Section(L10n.string("Contact")) {
                if !aboutText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("About"))
                        Text(aboutText)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ContactNicknameRow(accountIdHex: accountIdHex, publishedName: publishedName)
            }
        }
    }
}

#Preview {
    Form {
        ContactAboutSection(
            accountIdHex: "a1ce",
            about: "Designer. Writes about type, color, and very small cameras.",
            publishedName: "Alice",
            canSetNickname: true
        )
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 220)
    .environment(WorkspaceState.preview())
}
