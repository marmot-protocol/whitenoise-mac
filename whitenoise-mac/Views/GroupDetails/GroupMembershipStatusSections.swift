//
//  GroupMembershipStatusSections.swift
//  whitenoise-mac
//
//  Where the reader stands in the group when that is not simply "a member": a membership that has
//  ended. A pending invitation is answered in the conversation, which already says who sent it, so
//  Chat Info does not repeat it.
//

import SwiftUI

struct GroupMembershipStatusSections: View {
    let snapshot: GroupDetailsSnapshot

    var body: some View {
        if let endedDescription = snapshot.selfMembership.endedDescription {
            Section(L10n.string("Membership")) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(endedDescription)
                            .font(.callout.weight(.semibold))

                        Text(ChatSelfMembership.endedHistoryExplanation)
                            .font(.callout)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: snapshot.selfMembership.endedSymbolName ?? "")
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            }
        }
    }
}
