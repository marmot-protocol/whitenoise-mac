// coverage:ignore-file
//
//  DebugComposerPart+Footers.swift
//
//  When the chat can be read but the message field is gone.
//

#if DEBUG
    import Foundation
    import MarmotKit

    extension DebugComposerPart {
        private static func invitation(known: Bool = true, admin: Bool = false) -> DebugScenario {
            .chat("Sunday Walks", known ? [DebugMessage(.carol, "Welcome! Our next walk starts at the mill.", 7)] : [])
            {
                $0.isInvitation = true
                $0.isMine = admin
                $0.admins = [.carol]
                if !known { $0.changeGroup = { $0.welcomerAccountIdHex = nil } }
            }
        }

        private static func blocked(invited: Bool) -> DebugScenario {
            .chat("", with: [.carol], [DebugMessage(.carol, "Are you coming on Sunday?", 18)]) {
                $0.isInvitation = invited
            }.preparing { app in
                app.runtime.blockedUsers = [
                    BlockedUserFfi(
                        publicKey: DebugChats.Person.carol.id, isPrivate: true,
                        createdAtMs: Int64(Date.now.addingTimeInterval(-300).timeIntervalSince1970 * 1000))
                ]
                app.runtime.groupManagementStateById[DebugFixtures.groupIdHex]?.requiresSelfDemoteBeforeLeave = false
            }
        }

        private static func answer(_ title: String, _ note: String, accepting: Bool, blockedPeer: Bool = false)
            -> DebugScreen
        {
            let chat = blockedPeer ? blocked(invited: true) : invitation()
            return DebugScreen(
                title, note,
                chat.preparing { $0.runtime.groupInviteGateEnabled = true }.then { app in
                    if blockedPeer { await app.wait { app.shows("composer.blockedPendingInvite") } }
                    await app.press(accepting ? "invite.accept" : "invite.decline")
                }
            ).shows {
                $0.runtime.didReachGroupInviteGate
                    && (accepting ? $0.workspace.isAcceptingGroupInvite : $0.workspace.isDecliningGroupInvite)
            }
        }

        static let invites = DebugSection(
            "Chat Invitations",
            [
                DebugScreen("from a member", "Carol has invited you to join a group.", invitation())
                    .shows { $0.shows("composer.pendingGroupInvite.inviter") }.council("comp-pending-invite"),
                DebugScreen(
                    "from someone blocked", "You’ve blocked the person who invited you to chat.", blocked(invited: true)
                )
                .shows { $0.shows("composer.blockedPendingInvite") },
                DebugScreen(
                    "step down first", "Declining this invitation means giving up your admin role.",
                    invitation(admin: true).then {
                        await $0.press("invite.decline")
                    }
                ).shows(in: .sheet) { $0.shows(AdminInviteDecline.confirmAction) },
                DebugScreen("unknown sender", "The invitation doesn’t say who sent it.", invitation(known: false))
                    .shows {
                        $0.shows(
                            String(
                                format: L10n.string("%@ invited you to a secure chat."),
                                PeerDisplayText.templateFragment(L10n.string("Someone"))))
                    },
                answer("accepting", "You’ve chosen to join the group.", accepting: true),
                answer("declining", "You’ve chosen to decline the invitation.", accepting: false),
                answer(
                    "declining after blocking", "You’re declining an invitation from someone you blocked.",
                    accepting: false, blockedPeer: true),
                DebugScreen(
                    "changed security key", "You need to confirm a changed key before accepting.",
                    invitation().preparing {
                        $0.runtime.peerPqKeyAlertsList = [
                            PeerPqKeyAlertFfi(
                                accountIdHex: DebugChats.Person.carol.id,
                                observedPqKeyHashHex: String(repeating: "ab", count: 32),
                                pinnedPqKeyHashHex: String(repeating: "cd", count: 32),
                                groupIdHex: DebugFixtures.groupIdHex,
                                leafIndex: 1, source: .welcome,
                                firstSeenAt: UInt64(Date.now.timeIntervalSince1970 - 420))
                        ]
                    }
                ).shows {
                    $0.shows("Accepting this invitation is blocked until you confirm the changed security key above.")
                },
            ])

        private static func history(_ title: String, _ note: String, _ membership: SelfMembershipFfi) -> DebugScreen {
            DebugScreen(title, note, .chat(DebugChats.all[0].messages) { $0.membership = membership })
                .shows { $0.hasLoadedChat && $0.shows("composer.membershipEnded") }
        }

        private static func closed(_ state: GroupLifecycle, missing: Bool = false) -> DebugScenario {
            walk.preparing { app in
                app.changeOpenChat {
                    $0.disbanding = state == .ending
                    $0.disbanded = state == .ended
                    $0.reinitialized = state == .reinitialized
                    if missing { $0.successorStatus = .notReceived }
                }
                app.changeOpenConversation {
                    $0.header.disbanding = state == .ending
                    $0.header.capabilities.canSend = false
                    if state == .ended { $0.header.lifecycle = .disbanded }
                    if state == .reinitialized { $0.header.lifecycle = .reinitialized }
                }
            }
        }

        static let readOnly = DebugSection(
            "Read-only Conversations",
            [
                history("left", "You’ve left the group and can still read its messages.", .left).council("comp-ended"),
                history("removed", "An admin removed you from the group.", .removed),
                history("device removed", "This Mac is no longer in the chat.", .deviceRemoved),
                DebugScreen("blocked", "You’ve blocked the other person in this chat.", blocked(invited: false))
                    .shows { $0.shows("composer.blockedPeer") },
                DebugScreen("ending", "An admin has started closing the group.", closed(.ending))
                    .shows { $0.workspace.selectedChat?.lifecycle == .ending && $0.shows("composer.groupLifecycle") },
                DebugScreen("ended", "The group has closed for everyone.", closed(.ended))
                    .shows { $0.workspace.selectedChat?.lifecycle == .ended && $0.shows("composer.groupLifecycle") },
                DebugScreen("upgraded", "The old chat stays here after an encryption upgrade.", closed(.reinitialized))
                    .shows {
                        $0.workspace.selectedChat?.lifecycle == .reinitialized && $0.shows("composer.groupLifecycle")
                    },
                DebugScreen(
                    "dismissing a missing upgrade", "You’re dismissing the notice about a chat that never arrived.",
                    closed(.reinitialized, missing: true).preparing { $0.runtime.composerActionGate.isEnabled = true }
                        .then { app in
                            guard let model = await app.openConversation() else { return }
                            await app.wait { model.reinitSuccessorStatus == .notReceived }
                            await model.dismissReinitSuccessorNotice()
                        }
                ).shows {
                    $0.runtime.composerActionGate.didReach
                        && $0.session.accountScope?.selectedConversationModel?.isDismissingReinitNotice == true
                },
            ])

        private static func leaving(canCancel: Bool) -> DebugScenario {
            .chat(DebugChats.all[0].messages) {
                $0.changeRow = {
                    $0.leaveRequestPending = true
                    $0.leaveBlocked = true
                }
                $0.changeWindow = {
                    $0.header.capabilities.canCancelLeave = canCancel
                    $0.header.capabilities.canSend = false
                }
            }
        }

        private static func leavePending(_ app: DebugApp) -> Bool {
            guard let chat = app.workspace.selectedChat else { return false }
            return chat.leaveRequestPending && chat.leaveBlocked && app.hasLoadedChat
        }

        static let leave = DebugSection(
            "Leaving as Last Admin",
            [
                DebugScreen("can cancel", "You can withdraw your request to leave the group.", leaving(canCancel: true))
                    .shows {
                        leavePending($0)
                            && $0.session.accountScope?.selectedConversationModel?.canCancelBlockedLeave == true
                    },
                DebugScreen("can’t cancel", "This Mac can’t withdraw the request to leave.", leaving(canCancel: false))
                    .shows {
                        leavePending($0)
                            && $0.session.accountScope?.selectedConversationModel?.canCancelBlockedLeave == false
                    },
                DebugScreen(
                    "cancelling", "You’re withdrawing your request to leave.",
                    leaving(canCancel: true).preparing {
                        $0.runtime.composerActionGate.isEnabled = true
                    }.then { app in await app.openConversation()?.cancelBlockedLeave() }
                )
                .shows {
                    $0.runtime.composerActionGate.didReach
                        && $0.session.accountScope?.selectedConversationModel?.isCancellingLeave == true
                },
                DebugScreen(
                    "couldn’t cancel", "Your request to leave couldn’t be withdrawn.",
                    leaving(canCancel: true).preparing {
                        $0.runtime.cancelLeaveError = MarmotKitError.TransportClosed
                    }.then { app in await app.openConversation()?.cancelBlockedLeave() }
                )
                .shows {
                    $0.session.accountScope?.selectedConversationModel?.cancelLeaveFailure != nil
                        && leavePending($0)
                },
            ])
    }
#endif
