//
//  DirectChatAddMembersSection.swift
//  whitenoise-mac
//
//  A direct chat's Add Members row, in a section of its own under Contact. A direct chat shows
//  no roster to hold it, and it is not a setting of the chat.
//

import SwiftUI

struct DirectChatAddMembersSection: View {
    let onAddMembers: () -> Void

    var body: some View {
        Section {
            Button(action: onAddMembers) {
                Label(L10n.string("Add Members…"), systemImage: "person.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

#Preview {
    Form {
        DirectChatAddMembersSection(onAddMembers: {})
    }
    .formStyle(.grouped)
    .frame(width: 320, height: 160)
}
