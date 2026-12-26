import Foundation
import Testing

@testable import whitenoise_mac

struct ChatLineSenderPrefixTests {
    private let peer = String(repeating: "a", count: 64)
    private let formerMember = String(repeating: "b", count: 64)

    private func prefix(
        isDirect: Bool = true, peer: String?, sender: String?, isOutgoing: Bool = false
    ) -> ChatLineSenderPrefix {
        .resolve(
            isDirect: isDirect,
            directPeerAccountIdHex: peer,
            senderAccountIdHex: sender,
            isOutgoing: isOutgoing
        )
    }

    @Test func directLineByThePeerHasNoName() {
        #expect(prefix(peer: peer, sender: peer) == .none)
        #expect(prefix(peer: peer, sender: " \(peer.uppercased()) ") == .none)
    }

    /// An unnamed chat that dropped to two members is direct, but a line in it may be by someone
    /// who left.
    @Test func directLineByAThirdAccountKeepsTheName() {
        #expect(prefix(peer: peer, sender: formerMember) == .name)
    }

    @Test func directLineKeepsTheNameWhenPeerOrSenderIsUnknown() {
        #expect(prefix(peer: nil, sender: peer) == .name)
        #expect(prefix(peer: peer, sender: "") == .name)
        #expect(prefix(peer: nil, sender: nil) == .name)
    }

    @Test func outgoingDirectLineSaysYou() {
        #expect(prefix(peer: peer, sender: formerMember, isOutgoing: true) == .you)
        #expect(prefix(peer: nil, sender: formerMember, isOutgoing: true) == .you)
    }

    @MainActor
    @Test func aSearchMatchNamesAFormerMemberInADirectChat() {
        func shows(_ sender: String, isDirect: Bool = true, isOwn: Bool = false) -> Bool {
            let chat = ChatItem(
                id: "chat", title: "Alice", subtitle: "", preview: "", updatedAt: nil, avatarSeed: "seed",
                directPeerAccountIdHex: isDirect ? peer : nil, pictureURL: nil, unreadCount: 0,
                isDirect: isDirect, pendingConfirmation: false)
            let result = GlobalMessageSearchResult(
                messageId: "m", groupId: "chat", chatTitle: "Alice", senderName: "Name", timelineAt: 0,
                snippet: GlobalMessageSearchSnippet(leading: "", match: "hi", trailing: ""), senderId: sender)
            return SidebarGlobalSearchRow.showsSender(of: result, in: chat, isOwn: isOwn)
        }
        #expect(!shows(peer))
        #expect(shows(formerMember))
        #expect(!shows("me", isOwn: true))
        #expect(shows(peer, isDirect: false))
        #expect(shows("me", isDirect: false, isOwn: true))
    }

    @Test func groupLineAlwaysKeepsTheName() {
        #expect(prefix(isDirect: false, peer: nil, sender: peer) == .name)
        #expect(prefix(isDirect: false, peer: nil, sender: peer, isOutgoing: true) == .name)
    }
}
