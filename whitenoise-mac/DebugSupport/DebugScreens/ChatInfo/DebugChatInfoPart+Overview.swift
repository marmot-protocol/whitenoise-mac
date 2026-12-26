// coverage:ignore-file
//
//  DebugChatInfoPart+Overview.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    extension DebugChatInfoPart {
        static let directChats = DebugSection(
            "Direct Chat Info",
            [
                info("contact", "Carol shares a few groups with you.", direct()),
                info(
                    "bottom of the panel", "Scroll past the groups you share to the chat actions.", direct(),
                    bottom: true, check: { $0.showsEndOfChatInfo }),
                info("official account", "The person has a verified support key.", direct(), prepare: { official($0) }),
                info(
                    "private nickname", "Your own name for Carol appears above her published name.", direct(),
                    act: { $0.workspace.setContactNickname("Caz", forContactAccountIdHex: Person.carol.id) }),
                info("blocked", "You blocked this person earlier.", direct(), bottom: true, prepare: { block($0) }),
                info("another profile", "Bob also has a profile on this Mac.", direct(bob), local: true),
                info("initials", "Dan has published only a name.", direct(.dan)),
                info("no name", "Only the public key is available.", direct(.nameless)),
                info("two languages", "A long Arabic name sits above a bilingual introduction.", direct(poet)),
                info(
                    "loading", "The chat details are still arriving.",
                    act: {
                        $0.workspace.groupDetailsSnapshot = nil
                        $0.workspace.isLoadingGroupDetails = true
                    }, check: { $0.workspace.isLoadingGroupDetails }),
                info(
                    "unavailable", "The chat has no details to show.", act: { $0.workspace.groupDetailsSnapshot = nil },
                    check: { $0.workspace.groupDetailsSnapshot == nil && !$0.workspace.isLoadingGroupDetails }),
                info(
                    "couldn’t load", "The connection closed before the details arrived.",
                    act: {
                        $0.workspace.groupDetailsSnapshot = nil
                        $0.workspace.lastError = UserFacingError.message(for: MarmotKitError.TransportClosed)
                    }, check: { $0.workspace.lastError != nil && $0.workspace.groupDetailsSnapshot == nil }),
            ])
        static let groups = DebugSection(
            "Group Chat Info",
            [
                info("admin", "You and Dan look after the book club."),
                info(
                    "bottom of the panel", "Scroll down to find the group actions.", bottom: true,
                    check: { $0.showsEndOfChatInfo }),
                info(
                    "member", "Only the admins can invite people or change the timer.", club.with { $0.isMine = false }),
                info(
                    "members can invite", "Anyone in this group can add members.", club.with { $0.isMine = false },
                    prepare: { $0.runtime.groupManagementStateById[id]?.canInvite = true }),
                info("unnamed", "Nobody has given this group a name or picture.", group([.carol, .dan], name: "")),
                info(
                    "long name", "The group has a long Arabic name and a description in two languages.",
                    club.with {
                        $0.name = poet.name
                        $0.about = poet.about ?? ""
                    }),
                info("picture only", "The group has a photo and no description.", DebugChats.all[0]),
                info("description only", "The group has a description and no picture.", club.with { $0.picture = nil }),
                info("emoji name", "A stack of books stands in for a name.", group([.carol, .dan], name: "📚☕️")),
                info(
                    "invitation", "Pictures stay hidden until you choose to see them.",
                    club.with {
                        $0.isInvitation = true
                        $0.isMine = false
                    }),
                info(
                    "upgraded", "The conversation has moved to a newer group.",
                    club.with { $0.changeGroup = { $0.reinitialized = true } }),
                info(
                    "saving changes", "An admin change is still going through.",
                    act: { $0.workspace.isSavingGroupProfile = true }, check: { $0.workspace.hasInFlightGroupCommit }),
                info(
                    "couldn’t save", "A failed change leaves an error below the actions.", bottom: true,
                    act: {
                        $0.workspace.lastError = UserFacingError.message(for: MarmotKitError.TransportClosed)
                        await $0.scrollChatInfo(by: 120)
                    }, check: { $0.workspace.lastError != nil }),
            ])
    }
#endif
