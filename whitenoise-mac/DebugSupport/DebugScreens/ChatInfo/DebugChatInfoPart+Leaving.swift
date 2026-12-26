// coverage:ignore-file
//
//  DebugChatInfoPart+Leaving.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    extension DebugChatInfoPart {
        static let sole = DebugChats.all[0]
        static let alone = group([])
        static func handoff(select: Bool = false, confirm: Bool = false) -> @MainActor (DebugApp) async -> Void {
            { app in
                await app.workspace.prepareSelectedChatLeave()
                if select {
                    await app.wait { app.shows("Make Admin & Leave") }
                    await app.pressDetailsButton(containing: "Carol")
                }
                if confirm { await app.press("Make Admin & Leave") }
            }
        }
        static func blockedLeave(cancel: Bool = true) -> @MainActor (DebugApp) -> Void {
            { app in
                app.runtime.groupManagementStateById[id]?.leaveRequestPending = true
                app.runtime.groupManagementStateById[id]?.leaveBlocked = true
                app.runtime.groupManagementStateById[id]?.canCancelLeave = cancel
            }
        }
        static func unpromotable(_ app: DebugApp) {
            guard var state = app.runtime.groupManagementStateById[id] else { return }
            for index in state.memberActions.indices { state.memberActions[index].canPromote = false }
            app.runtime.groupManagementStateById[id] = state
        }
        static func erase(_ app: DebugApp) async {
            await press("Delete Local Group…")(app)
            _ = await app.press("Delete Local Group")
        }
        static let roles = DebugSection(
            "Leaving as Admin",
            [
                info(
                    "last admin", "Choose a successor before leaving this group.", sole, bottom: true,
                    see: ["You're the only admin. You'll pick who takes over before you leave."]),
                info(
                    "step down", "Dan will still be an admin after you step down.", bottom: true,
                    act: press("Step Down as Admin…"), place: .sheet, check: showing("Step Down")),
                info(
                    "last person", "You can remove the group from this Mac.", alone, bottom: true,
                    see: [
                        "You're the only one left in this chat, so there's no one to hand admin to. Remove it from this device to close it out."
                    ]),
                info(
                    "nobody eligible", "None of the other members can become an admin.", sole, bottom: true,
                    prepare: { unpromotable($0) },
                    see: [
                        "You're the only admin, and there's no one here who can take over. Invite someone before you leave."
                    ]),
                info(
                    "can’t leave", "There’s nobody eligible to take over.", sole, bottom: true,
                    prepare: { unpromotable($0) }, act: { await $0.workspace.prepareSelectedChatLeave() },
                    place: .sheet, check: { $0.workspace.chatActionAlert != nil }),
                info(
                    "one candidate", "Only Carol can take over.", group([.carol]),
                    act: handoff(), place: .sheet,
                    check: { $0.workspace.chatPendingAdminHandoff != nil }),
                info(
                    "choose a successor", "You need to pick another admin before leaving.", sole,
                    act: handoff(), place: .sheet,
                    check: { $0.workspace.chatPendingAdminHandoff != nil }),
                info(
                    "successor selected", "You chose Carol to take over.", sole,
                    act: handoff(select: true), place: .sheet,
                    check: { $0.workspace.chatPendingAdminHandoff != nil && $0.canPress("Make Admin & Leave") }),
                info(
                    "long list", "There are more candidates than fit in the sheet.", crowd,
                    act: handoff(), place: .sheet,
                    check: { $0.workspace.chatPendingAdminHandoff != nil }),
                info(
                    "unnamed group", "This group has no name to show in the explanation.",
                    group([.carol, .dan], name: ""), act: handoff(), place: .sheet,
                    check: { $0.workspace.chatPendingAdminHandoff != nil }),
                info(
                    "handing over", "You’re waiting for Carol to become an admin.", sole, bottom: true,
                    prepare: { $0.hold($0.runtime.groupMutationGate) }, act: handoff(select: true, confirm: true),
                    see: ["Leave Group…"],
                    check: { $0.runtime.groupMutationGate.didReach && $0.workspace.handingOffAdminChatId == id }),
            ])
        static let leave = DebugSection(
            "Leaving a Group",
            [
                info(
                    "confirm leaving", "You chose to leave the book club.", bottom: true,
                    act: { await $0.workspace.prepareSelectedChatLeave() }, place: .sheet,
                    check: { $0.workspace.chatPendingLeave != nil }),
                info(
                    "decline as admin", "Leaving the invitation also gives up your admin role.",
                    club.with { $0.isInvitation = true }, act: press("Decline"), place: .sheet,
                    check: showing("Step Down and Decline")),
                info(
                    "cancel request", "Your request stalled when you became the last admin.", sole, bottom: true,
                    prepare: blockedLeave()),
                info(
                    "can’t cancel here", "This device can’t withdraw the request.", sole, bottom: true,
                    prepare: blockedLeave(cancel: false)),
                info(
                    "request sent", "The group hasn’t processed your request yet.", bottom: true,
                    prepare: { $0.runtime.groupManagementStateById[id]?.leaveRequestPending = true },
                    hide: ["Leave Group…"]),
                info(
                    "leaving", "Your request to leave is being sent.", bottom: true,
                    act: {
                        $0.workspace.leavingChatId = id
                        $0.workspace.isLeavingGroup = true
                    }, check: { $0.workspace.leavingChatId == id }),
                info(
                    "cancelling", "You chose to withdraw your request.", sole, bottom: true, prepare: blockedLeave(),
                    act: { app in
                        app.hold(app.runtime.composerActionGate)
                        await app.session.accountScope?.selectedConversationModel?.cancelBlockedLeave()
                    }, check: { $0.session.accountScope?.selectedConversationModel?.isCancellingLeave == true }),
                info(
                    "couldn’t cancel", "Your request is still blocked.", sole, bottom: true, prepare: blockedLeave(),
                    act: { app in
                        app.runtime.cancelLeaveError = MarmotKitError.TransportClosed
                        await app.session.accountScope?.selectedConversationModel?.cancelBlockedLeave()
                    }, check: { $0.session.accountScope?.selectedConversationModel?.cancelLeaveFailure != nil }),
            ])
        static let delete = DebugSection(
            "Removing a Group",
            [
                info(
                    "left", "You left the group.",
                    club.with {
                        $0.membership = .left
                        $0.isMine = false
                    }, see: ["You left this group"]),
                info(
                    "removed", "An admin removed you from this group.",
                    club.with {
                        $0.membership = .removed
                        $0.isMine = false
                    }, see: ["You were removed from this group"]),
                info(
                    "device removed", "This Mac no longer belongs to the group.",
                    club.with {
                        $0.membership = .deviceRemoved
                        $0.isMine = false
                    }, see: ["This device is no longer in this chat"]),
                info(
                    "remove from this mac", "You chose to remove a group you left.",
                    club.with {
                        $0.membership = .left
                        $0.isMine = false
                    }, bottom: true, act: { $0.workspace.requestSelectedChatLocalDelete() }, place: .sheet,
                    check: { $0.workspace.chatPendingLocalDelete != nil }),
                info(
                    "removing", "This Mac is removing the local history.", alone, bottom: true,
                    act: {
                        $0.workspace.deletingChatId = id
                        $0.workspace.isDeletingGroupLocally = true
                    }, check: { $0.workspace.deletingChatId == id }),
                info(
                    "delete local group", "An admin can erase this group on this Mac.", bottom: true,
                    act: press("Delete Local Group…"), place: .sheet, check: showing("Delete Local Group")),
                info(
                    "delete unnamed group", "The confirmation leaves out the group name.",
                    group([.dan, .carol], name: ""), bottom: true, act: press("Delete Local Group…"), place: .sheet,
                    check: showing("Delete Local Group")),
                info(
                    "deleting", "The group is being erased on this Mac.", bottom: true, prepare: { holdAction($0) },
                    act: erase, check: { waiting($0) }),
                info(
                    "couldn’t delete", "The group couldn’t be erased.", bottom: true,
                    prepare: { $0.runtime.forgetLocalError = MarmotKitError.TransportClosed }, act: erase,
                    check: { $0.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed)) }),
            ])
    }
#endif
