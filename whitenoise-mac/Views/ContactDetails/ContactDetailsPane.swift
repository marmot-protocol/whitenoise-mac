import SwiftUI

struct ContactDetailsPane: View {
    let contact: NewChatRecipient
    let blockedUsersModel: BlockedUsersViewModel
    let returnsToGroupInfo: Bool

    var body: some View {
        ContactDetailsView(
            contact: contact,
            blockedUsersModel: blockedUsersModel,
            returnsToGroupInfo: returnsToGroupInfo
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("contact.details.pane")
    }
}
