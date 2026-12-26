// coverage:ignore-file
//
//  DebugRecovery+Chats.swift
//
//  What an open chat says when it is broken or behind: at its foot, before a group change, and when
//  a change was dropped.
//

#if DEBUG
    import AppKit
    import MarmotKit

    extension DebugRecovery {
        // MARK: - At the foot of the chat

        static let brokenChat: [DebugScreen] = [
            DebugScreen(
                "message not delivered", "All a failed message says, whatever went wrong.",
                DebugScenario(act: { failMessage(in: $0) })),
            failure(
                "needs to be rejoined", .GroupUnrecoverableRepairRequired(groupIdHex: DebugFixtures.groupIdHex),
                note: "After Retry, a reaction or an edit failed."),
            failure(
                "too far behind to send", .GroupSendQueueFull(groupIdHex: DebugFixtures.groupIdHex),
                note: "After Retry, a reaction or an edit failed while the chat is still catching up."),
            upgraded(
                "upgraded chat on its way", "The chat moved to a new one, which hasn’t arrived yet.", .awaiting),
            upgraded(
                "upgraded chat didn’t arrive", "The new chat never came. Dismiss leaves this one read-only.",
                .notReceived),
            upgraded("upgrade dismissed", "The old chat stays read-only after dismissing the notice.", .dismissed)
                .shows { $0.session.accountScope?.selectedConversationModel?.reinitSuccessorStatus == .dismissed },
            upgraded("couldn’t dismiss", "Dismiss was pressed and failed.", .notReceived, dismissFails: true),
        ]

        private static func failMessage(in app: DebugApp) {
            guard let chat = app.workspace.selectedComposerDraftKey else { return }
            app.workspace.pendingOutgoingTextMessagesByConversation[chat] = [
                PendingOutgoingTextMessage(text: "See you at seven?", state: .failed)
            ]
        }

        private static func failure(_ title: String, _ error: MarmotKitError, note: String) -> DebugScreen {
            DebugScreen(
                title, note,
                DebugScenario(act: { app in
                    let conversation = await app.openConversation()
                    failMessage(in: app)
                    conversation?.actionFailure = UserFacingError.message(for: error)
                }))
        }

        private static func upgraded(
            _ title: String, _ note: String, _ status: ReInitSuccessorStatusFfi, dismissFails: Bool = false
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                DebugScenario(
                    prepare: { app in
                        app.changeOpenChat {
                            $0.reinitialized = true
                            $0.successorStatus = status
                        }
                        app.changeOpenConversation { $0.header.lifecycle = .reinitialized }
                        app.runtime.dismissReinitSuccessorError = dismissFails ? MarmotKitError.TransportClosed : nil
                    },
                    arrange: { await $0.selectChat() },
                    act: { app in
                        guard dismissFails, let conversation = await app.openConversation() else { return }
                        await app.wait { conversation.reinitSuccessorStatus != nil }
                        await conversation.dismissReinitSuccessorNotice()
                    }
                ))
        }

        // MARK: - Changing the group

        static let groupChanges: [DebugScreen] = {
            let refused: [(String, kind: String, reason: String, artifact: OversizedArtifactFfi?)] = [
                ("not delivered", "update_group_data", "not_delivered", nil),
                ("refused by relays", "update_group_data", "refused", nil),
                ("group changed meanwhile", "app_message", "", nil),
                ("no longer an admin", "remove_members", "not_group_admin", nil),
                ("no longer a member", "leave", "not_a_member", nil),
                ("too large", "update_group_data", "event_too_large", .commit),
                ("invitation too large", "invite", "event_too_large", .welcome),
            ]
            let replaced: [(String, kind: String, outcome: String)] = [
                ("change replaced", "update_group_data", "already_satisfied"),
                ("change lost, not a member", "update_group_data", "not_member"),
                ("invitation replaced", "invite", "abandoned"),
                ("removal replaced", "remove_members", "abandoned"),
                ("update replaced", "update_group_data", "abandoned"),
            ]
            let asked: [DebugScreen] = [
                editingGroup,
                DebugScreen(
                    "chat may be out of date", "Asked before a change while the chat is catching up.",
                    asking(.catchingUp)
                ).shows(in: .sheet, when: advisoryVisible),
                DebugScreen(
                    "chat may be out of date, inviting", "The same, with a stronger warning.",
                    asking(.catchingUp, isInvite: true)
                ).shows(in: .sheet, when: advisoryVisible),
                DebugScreen(
                    "last change not delivered", "Asked before the next change.", asking(.commitUndelivered)
                ).shows(in: .sheet, when: advisoryVisible),
            ]
            let droppedChanges = refused.map { title, kind, reason, artifact in
                dropped(
                    "dropped, \(title)", title: RefusedIntentPresentation.title(intentKind: kind),
                    message: RefusedIntentPresentation.message(reason: reason, artifact: artifact))
            }
            let undoneChanges = replaced.map { title, kind, outcome in
                dropped(
                    "undone, \(title)", title: L10n.string("Review group changes"),
                    message: RefusedIntentPresentation.supersededMessage(changeKind: kind, outcome: outcome))
            }
            return asked + droppedChanges + undoneChanges
        }()

        private static var editingGroup: DebugScreen {
            let scene = DebugScenario.chat("Book Club", DebugChats.all[0].messages).then { app in
                await app.openChatInfo()
                guard let id = app.workspace.selectedChat?.id else { return }
                app.runtime.groupChangeAdvisoryRefusals[id] = .GroupCatchingUp(groupIdHex: id)
                await app.press("details.topbar.edit")
                await app.replaceField(prompt: "Group name", with: "Thursday Book Club")
                await app.wait { app.canPress("Save") }
                await app.press("Save")
            }
            return DebugScreen(
                "warning while editing", "The chat is catching up while a new group name is being saved.", scene
            )
            .shows(in: .sheet) { $0.shows("Continue anyway") && $0.window?.attachedSheet?.attachedSheet != nil }
        }

        private static func advisoryVisible(_ app: DebugApp) -> Bool {
            guard let prompt = app.session.accountScope?.groupChangeAdvisory.prompt else { return false }
            return app.showsText(prompt.title) && app.showsText(prompt.message)
        }

        private static func asking(_ advisory: GroupChangeAdvisory, isInvite: Bool = false) -> DebugScenario {
            DebugScenario(act: { app in
                _ = await app.session.accountScope?.groupChangeAdvisory.requestConsent(
                    for: advisory, isInvite: isInvite)
            })
        }

        /// The words follow the app's language, so they are read when the state is shown.
        private static func dropped(
            _ name: String, title: @autoclosure @escaping () -> String,
            message: @autoclosure @escaping () -> String
        ) -> DebugScreen {
            DebugScreen(
                name, "In the window’s corner for six seconds. Start Over shows it again.",
                DebugScenario(act: { app in
                    app.session.accountScope?.refusedIntents.announce(
                        intentIdHex: "debug-change", title: title(), message: message())
                }))
        }
    }
#endif
