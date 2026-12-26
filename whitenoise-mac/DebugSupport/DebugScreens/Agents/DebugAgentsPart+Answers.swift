// coverage:ignore-file
//
//  DebugAgentsPart+Answers.swift
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugAgentsPart {
        static let answerID = AgentPreviewFixtures.eventId(805)

        static func approval(
            _ state: AgentItemState = .waiting, _ minutes: Double = 2,
            _ summary: String = "cp route.gpx shared/sunday.gpx"
        ) -> DebugMessage {
            item(
                "approval", state == .waiting ? "Share the route?" : "Share a file", minutes, state, text: summary,
                body: [
                    "choices": [
                        ["id": "once", "label": "Allow once", "effect": "allow"],
                        ["id": "always", "label": "Always allow for this folder", "effect": "allow"],
                        ["id": "deny", "label": "Deny", "effect": "deny"],
                    ]
                ], settles: state == .done ? [answerID] : [])
        }

        static func question(
            _ state: AgentItemState = .waiting, _ minutes: Double = 2, _ summary: String = "", secret: Bool = false,
            byMessage: Bool = false
        ) -> DebugMessage {
            let route: [String: Any] = [
                "id": "route", "text": "Which path should we take?",
                "options": [
                    ["id": "river", "label": "Riverside"], ["id": "hill", "label": "Hilltop"],
                ],
            ]
            let stops: [String: Any] = [
                "id": "stops", "text": "Where should we stop?", "multiple": true, "allow_text": true,
                "options": [
                    ["id": "mill", "label": "Mill"], ["id": "pond", "label": "Pond"],
                    ["id": "orchard", "label": "Orchard"],
                ],
            ]
            let code: [String: Any] = ["id": "code", "text": "What’s the code for the route archive?", "secret": true]
            let questions = secret ? [code] : byMessage || state != .waiting ? [route] : [route, stops]
            return item(
                "question", secret ? "Open the archive" : "Sunday’s route", minutes, state, text: summary,
                body: [
                    "answer_via": byMessage ? "message" : "request", "questions": questions,
                ], settles: state == .done ? [answerID] : [])
        }

        static func answered(_ title: String, _ note: String, _ rows: [DebugMessage], answer: String) -> DebugScreen {
            let scenario = chat([DebugMessage(.carol, "Let’s get the walk sorted.", 30)] + rows, group: true).then {
                app in
                let model = await app.openConversation()
                let time = DebugFixtures.minutesAgo(3)
                model?.agents.ledger?.observe(
                    .messageReceived(
                        received: RuntimeMessageReceivedFfi(
                            accountIdHex: app.owner.accountIdHex, accountLabel: app.owner.label,
                            message: ReceivedMessageFfi(
                                messageIdHex: answerID, groupIdHex: DebugFixtures.groupIdHex,
                                sender: DebugChats.Person.carol.id, senderDisplayName: nil,
                                plaintext: answer, contentTokens: emptyMarkdownDocument(), kind: AgentItem.requestKind,
                                tags: [], sticker: nil, sourceEpoch: 1, retentionSeconds: nil, retentionExpiresAt: nil,
                                recordedAt: time, receivedAt: time))))
            }
            return DebugScreen(title, note, scenario).shows {
                $0.session.accountScope?.selectedConversationModel?.agents.ledger?.sender(ofRequest: answerID)
                    == DebugChats.Person.carol.id
            }
        }

        static let approvals = DebugSection(
            "Agent Approvals",
            [
                whole("your permission", "The assistant wants to share the route.", [prompt, approval()]),
                whole(
                    "group permission", "Carol can approve requests for this group.",
                    [session(owner: false), DebugMessage(.carol, "Please share the route.", 5), approval()], group: true
                ),
                answered(
                    "approved and declined", "Carol agreed to share only the route.",
                    [
                        approval(.declined, 9, "Sharing the notes was declined."),
                        approval(.done, 4, "Carol allowed the route to be shared once."),
                    ], answer: "Allow once"),
                DebugScreen(
                    "waiting for confirmation", "You agreed to share the route once.",
                    chat([prompt, approval()]).then { await $0.pressInMessage("Allow once") }
                ).shows { !$0.runtime.sentCustomEvents.isEmpty },
                whole(
                    "cancelled and failed", "One request expired and another failed.",
                    [
                        prompt, approval(.cancelled, 5, "The request to share the notes expired."),
                        approval(.failed, 1, "The shared folder couldn’t be opened."),
                    ]),
            ])

        static func filled(send: Bool) -> DebugScreen {
            let scenario = chat([prompt, question()]).then { app in
                for label in ["Riverside", "Mill", "Pond"] { await app.pressInMessage(label) }
                if send { await app.pressInMessage(L10n.string("Send Answer")) }
            }
            return DebugScreen(
                send ? "answer sent" : "choices made",
                send ? "The assistant hasn’t confirmed your answer yet." : "You’ve picked a path and two stops.",
                scenario
            ).shows { app in
                if send { return !app.runtime.sentCustomEvents.isEmpty }
                return app.messageControl(named: L10n.string("Send Answer"))?.isAccessibilityEnabled?() == true
            }
        }

        static let questions = DebugSection(
            "Agent Questions",
            [
                whole("pick a route", "Choose a path and add as many stops as you like.", [prompt, question()]),
                filled(send: false),
                whole(
                    "reply in chat", "The assistant takes your next message as the answer.",
                    [prompt, question(byMessage: true)]),
                whole(
                    "reply in a group", "Mention the assistant in your reply so it hears you.",
                    [prompt, question(byMessage: true)], group: true),
                whole(
                    "private answer", "You can enter the archive code in this direct chat.",
                    [DebugMessage(.me, "Open last year’s routes.", 5), question(secret: true)]),
                whole(
                    "private answer in a group", "The assistant asks for a code that others mustn’t see.",
                    [DebugMessage(.carol, "Open last year’s routes.", 5), question(secret: true)], group: true),
                answered(
                    "answered and cancelled", "Carol picked a path after the first question expired.",
                    [question(.cancelled, 12, "This question expired."), question(.done, 4, "Riverside")],
                    answer: "Answered"),
                filled(send: true),
                whole(
                    "couldn’t answer", "The assistant couldn’t record your choice.",
                    [prompt, question(.failed, 2, "The route was already closed.")]),
            ])
    }
#endif
