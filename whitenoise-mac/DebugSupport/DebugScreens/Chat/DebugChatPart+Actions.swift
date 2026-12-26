// coverage:ignore-file
//
//  DebugChatPart+Actions.swift
//
//  Actions on one message or a selection.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        static let actions = DebugSection(
            "Message Actions",
            [
                DebugScreen(
                    "message info", "Someone checks the details of a message.",
                    .chat(club).then { app in
                        if let message = await app.lastMessage() { app.workspace.showMessageInfo(message) }
                    }
                ).shows(in: .sheet) { $0.workspace.messageInfoTarget != nil },
                info(
                    "edited message info", "The details show that Carol corrected the time.",
                    DebugMessage(.carol, "The train leaves at ten.", 20).edited(), check: { $0.isEdited }),
                info(
                    "expiring message info", "The details show when this message disappears.",
                    DebugMessage(.dan, "The code for the gate is 4527.", 15).disappearing(after: 86_400),
                    check: { $0.hasFiniteRetentionExpiry }),
                info(
                    "photo info", "The photo has no caption.",
                    DebugMessage(.dan, "", 10).carrying(.photo(.sea)),
                    check: { $0.trimmedBody.isEmpty && !$0.mediaAttachments.isEmpty }),
                DebugScreen(
                    "read more", "The reader has expanded a long message.",
                    .chat([DebugMessage(.carol, readingList, 12)]).then { app in
                        guard let message = await app.lastMessage() else { return }
                        app.chatModel?.expandBody(messageIdHex: message.id)
                    }
                ).shows { $0.chatModel?.expandedBodies.messageIds.count == 1 },
                DebugScreen(
                    "event data", "The reader opened a message the app doesn’t recognise.",
                    .chat([DebugMessage(.carol, "Meet at the quay", 18).ofKind(3456)]).then { app in
                        await app.pressInMessage("Show Event Data")
                    }
                ).shows { $0.messageControl(named: "Hide Event Data") != nil },
                event(
                    "event with a title", "The app names what it doesn’t recognise, and shows the start of its text.",
                    from: .carol),
                event("own event", "The reader sent it from another app.", from: .me),
                singleDelete(mine: false), singleDelete(mine: true),
                blocking(reports: true), blocking(reports: false),
                DebugScreen(
                    "couldn’t react", "A reaction couldn’t be sent to the group.",
                    .chat(club).preparing { $0.runtime.messageActionError = MarmotKitError.NoUsableRelay }
                        .then { app in
                            guard let message = await app.lastMessage() else { return }
                            await app.chatModel?.attempt { await app.workspace.react(to: message, emoji: "❤️") }
                        }
                ).shows { $0.chatModel?.actionFailure != nil },
            ])

        private static func info(
            _ title: String, _ note: String, _ message: DebugMessage, check: @escaping (MessageItem) -> Bool
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                .chat([message]).then { app in
                    if let item = await app.lastMessage() { app.workspace.showMessageInfo(item) }
                }
            ).shows(in: .sheet) { $0.workspace.messageInfoTarget.map(check) == true }
        }

        private static func event(_ title: String, _ note: String, from person: DebugChats.Person) -> DebugScreen {
            let summary = """
                We meet at the quay at nine and walk around the lake, with a stop for lunch at the mill. Bring good \
                shoes, something warm and a bottle of water. If it rains we go to the museum instead and walk the \
                week after. Tell Dan if you need a ride home.
                """
            return DebugScreen(
                title, note,
                .chat([
                    DebugMessage(person, "", 18).ofKind(
                        3456, tags: [["title", "Walk Around the Lake"], ["alt", summary]])
                ])
            ).shows { $0.hasLoadedChat && $0.messageShows("Walk Around the Lake") }
        }

        private static func blocking(reports: Bool) -> DebugScreen {
            DebugScreen(
                reports ? "block and report" : "block only",
                reports ? "The reader can also report the sender." : "Reporting isn’t available for this account.",
                .chat([DebugMessage(.dan, "Are you there?", 11)]).preparing { app in
                    app.runtime.isModerationReportingAvailable = reports
                }.then { app in
                    guard await app.lastMessage() != nil, let reporter = app.session.accountScope?.moderationReporter,
                        let cell = app.lastChatCell
                    else { return }
                    let target = MessageBlockTarget(accountIdHex: DebugChats.Person.dan.id, reporter: reporter)
                    cell.host.rootView = AnyView(cell.host.rootView.environment(\.initialBlockTarget, target))
                }
            ).shows(in: .sheet) { app in
                app.shows("Block User") && app.shows("Block and Report") == reports
            }
        }

        private static let readingList = """
            Here’s the order we agreed on for the summer. Bring a copy if you have one.
            1. A Walk Through the Orchard
            2. Summer on the Jetty
            3. The Second Lighthouse
            4. Rooms Above the Bakery
            5. A Glass of Rain
            6. The Last Night Train
            7. Where the Swallows Sleep
            8. A Map of the Lake
            9. Islands in Winter
            10. The Empty Ferry
            11. A Year of Thursdays
            12. The Clock on the Pier
            13. The House of Red Doors
            14. Notes From the Towpath
            I’ll ask the library about the last two tomorrow.
            """

        private static func singleDelete(mine: Bool) -> DebugScreen {
            let message = DebugMessage(mine ? .me : .dan, "I’ll bring the books.", 4)
            return DebugScreen(
                mine ? "delete for everyone" : "delete on this mac",
                mine ? "The sender can delete the message for everyone." : "Only a copy on this Mac can be removed.",
                .chat(club + [message]) {
                    $0.isMine = false
                    $0.admins = [.carol]
                }.then { app in
                    guard let item = await app.lastMessage() else { return }
                    app.workspace.messagePendingDeletion = app.workspace.messageDeletionTarget(for: item)
                }
            ).shows(in: .sheet) { $0.workspace.messagePendingDeletion != nil }
        }

        static let selecting = DebugSection(
            "Selecting Messages",
            [
                selection(
                    "two selected", "Notices and deleted messages sit between selectable messages.",
                    [
                        DebugMessage(.carol, "I found a spare copy.", 32),
                        .notice("member_added", 31, by: .carol, about: .erin),
                        DebugMessage(.dan, "", 27).deleted(),
                        DebugMessage(.me, "Could you bring it on Thursday?", 25),
                        DebugMessage(.erin, "I’ll take it if nobody else needs it.", 12),
                    ], indices: [0, 3]),
                DebugScreen(
                    "removed while selected", "An admin removed the selected message.",
                    .chat(club).then { app in
                        guard let item = await app.lastMessage() else { return }
                        app.workspace.beginMessageSelection(item)
                        app.removeLastMessage()
                    }
                ).shows { app in
                    app.workspace.isTimelineSelectionMode && app.workspace.transcript.messages.last?.isDeleted == true
                },
                selection(
                    "can’t forward", "A message still on its way can’t be forwarded.",
                    [DebugMessage(.me, "Can you save me a seat?", 0).sending], indices: [0]),
                selection(
                    "delete on this mac", "A member wants to hide two other people’s messages.",
                    club, indices: [7, 8], delete: true),
                selection(
                    "delete for everyone", "The sender wants to remove two messages.",
                    club, indices: [2, 5], delete: true),
                selection(
                    "deleting for everyone", "The two messages are being removed from the group.",
                    club, indices: [2, 5], delete: true, confirm: true),
                selection(
                    "delete sent and unsent", "Only one of the two messages reached the group.",
                    [DebugMessage(.me, "I’ll be late.", 10), DebugMessage(.me, "Start without me.", 8).failed],
                    indices: [0, 1], delete: true),
                selection(
                    "remove unsent", "Neither message reached the group.",
                    [DebugMessage(.me, "I’ll be late.", 10).failed, DebugMessage(.me, "Start without me.", 8).failed],
                    indices: [0, 1], delete: true),
            ])

        private static func selection(
            _ title: String, _ note: String, _ messages: [DebugMessage],
            indices: [Int], delete: Bool = false, confirm: Bool = false
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                .chat(messages) {
                    $0.isMine = false
                    $0.admins = [.carol]
                }.preparing { if confirm { $0.hold($0.runtime.messageActionGate) } }.then { app in
                    guard await app.lastMessage() != nil else { return }
                    let rows = app.workspace.transcript.messages
                    for index in indices where rows.indices.contains(index) {
                        app.workspace.toggleMessageSelection(rows[index])
                    }
                    if delete { await app.press("conversation.selection.delete") }
                    if confirm { await app.press("Delete for Everyone") }
                }
            ).shows(in: delete && !confirm ? .sheet : .window) {
                $0.workspace.selectedTimelineMessageIds.count == indices.count
                    && $0.runtime.messageActionGate.didReach == confirm
            }
        }

        static let forwarding = DebugSection(
            "Forwarding Messages",
            [
                forward("choose a chat", "One message is ready to forward."),
                forward("some skipped", "A message that didn’t send is left out.", skipped: true),
                DebugScreen(
                    "no other chats", "The reader has only an unanswered invitation.",
                    DebugScenario(
                        start: .noChats,
                        prepare: { app in
                            app.add(
                                DebugChat(
                                    0, "Book Club", [.carol, .dan], [DebugMessage(.carol, "We meet on Thursdays.", 23)]
                                ).with {
                                    $0.isInvitation = true
                                    $0.isMine = false
                                    $0.admins = [.carol]
                                })
                        }, arrange: { await $0.selectChat() },
                        act: { app in
                            if let item = await app.lastMessage() { app.workspace.startForwarding([item]) }
                        })
                ).shows(in: .sheet) { $0.shows("No chats") },
                DebugScreen(
                    "no matching chats", "The name entered doesn’t match any chat.",
                    .chat(club).then { app in
                        guard let item = await app.lastMessage() else { return }
                        app.workspace.startForwarding([item])
                        await app.wait { app.window?.attachedSheet != nil && app.shows("Forward To") }
                        await app.click("Search chats")
                        if !(app.window?.attachedSheet?.firstResponder is NSTextView) {
                            app.window?.attachedSheet?.selectNextKeyView(nil)
                        }
                        await app.wait { app.window?.attachedSheet?.firstResponder is NSTextView }
                        app.type("Woodcraft")
                    }
                ).shows(in: .sheet) { $0.shows("No matching chats") },
                DebugScreen(
                    "all skipped", "The only message was deleted while the picker was open.",
                    .chat(club).then { app in
                        guard let item = await app.lastMessage() else { return }
                        app.workspace.startForwarding([item])
                        await app.wait { app.window?.attachedSheet != nil }
                        app.removeLastMessage()
                    }
                ).shows(in: .sheet) { $0.shows("Skipped") && $0.shows("Message deleted") },
                DebugScreen(
                    "fetching files", "A file is downloading before it can be forwarded.",
                    .chat([DebugMessage(.dan, "", 18).carrying(.pdf())]).preparing { $0.holdDownload() }.then { app in
                        guard let item = await app.lastMessage() else { return }
                        app.workspace.startForwarding([item])
                        await app.chooseForwardDestination()
                    }
                ).shows(in: .sheet) { $0.runtime.didReachMediaDownloadGate && $0.shows("Forward To") },
                missingFiles(some: true), missingFiles(some: false),
                DebugScreen(
                    "partly sent", "The photo went through but the note didn’t.",
                    .chat([DebugMessage(.dan, "", 20).carrying(.photo(.sea)), DebugMessage(.dan, "By the pier", 18)])
                        .preparing { $0.runtime.sendTextError = MarmotKitError.NoUsableRelay }.then { app in
                            guard await app.lastMessage() != nil else { return }
                            app.workspace.startForwarding(app.workspace.transcript.messages)
                            await app.chooseForwardDestination()
                        }
                ).shows(in: .sheet) { $0.shows("Not Everything Was Sent") },
                forward("sending", "The selected chat is waiting for the message.", sending: true),
            ])

        private static func missingFiles(some: Bool) -> DebugScreen {
            DebugScreen(
                some ? "one file missing" : "all files missing",
                some ? "Only the note can be forwarded." : "There’s nothing left to forward.",
                .chat([DebugMessage(.dan, some ? "Here’s the list." : "", 7).carrying(.pdf().unavailable)]).then {
                    app in
                    guard let message = await app.lastMessage() else { return }
                    app.workspace.startForwarding([message])
                    await app.chooseForwardDestination()
                }
            ).shows(in: .sheet) { $0.shows("Files unavailable") }
        }

        private static func forward(_ title: String, _ note: String, skipped: Bool = false, sending: Bool = false)
            -> DebugScreen
        {
            let messages =
                skipped
                ? [DebugMessage(.me, "I’ll bring tea.", 14).failed, DebugMessage(.dan, "I’ll bring cake.", 4)]
                : [DebugMessage(.dan, "I’ll bring cake.", 4)]
            return DebugScreen(
                title, note,
                .chat(messages).preparing { app in
                    if sending { app.holdSend() }
                }.then { app in
                    guard await app.lastMessage() != nil else { return }
                    app.workspace.startForwarding(app.workspace.transcript.messages)
                    if sending { await app.chooseForwardDestination() }
                }
            ).shows(in: .sheet) { app in
                app.workspace.isForwardPickerPresented && (!skipped || app.shows("Skipped"))
                    && (!sending || app.runtime.didReachMessageActionGate)
            }
        }
    }

    extension DebugApp {
        func removeLastMessage() {
            guard var snapshot = chatModel?.snapshot, var last = snapshot.messages.popLast() else { return }
            last.timeline.deleted = true
            last.timeline.deletionSource = .admin
            last.timeline.plaintext = ""
            snapshot.messages.append(last)
            snapshot.revision.sequence += 1
            runtime.timelinePagesByGroupId[DebugFixtures.groupIdHex]?.messages = snapshot.messages.map(\.timeline)
            runtime.openedConversationWindows[DebugFixtures.groupIdHex]?.push(snapshot)
        }

        func chooseForwardDestination() async {
            // The same chat is also in the sidebar behind the picker.
            await wait { self.window?.attachedSheet != nil && self.shows("Forward To") }
            await press("Climbing")
        }

        func holdSend() {
            runtime.messageActionGateEnabled = true
            hold(runtime.messageActionGate)
        }
    }
#endif
