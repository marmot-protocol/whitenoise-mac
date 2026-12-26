// coverage:ignore-file
//
//  DebugAgentsPart.swift
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    enum DebugAgentsPart {
        static let part = DebugPart(
            title: "Agents",
            sections: [activity, sessions, notices, plans, tools, approvals, questions, tasks, threads])
        static let guide = DebugChats.Person(id: DebugChat.id(161), name: "Trail Guide")
        static let scout = DebugChats.Person(id: DebugChat.id(162), name: "River Scout")

        static func chat(_ messages: [DebugMessage], group: Bool = false, pair: Bool = false) -> DebugScenario {
            .chat(
                pair || group ? "Sunday Walks" : "",
                with: pair ? [.carol, guide, scout] : group ? [.carol, guide] : [guide], messages)
        }

        static func whole(_ title: String, _ note: String, _ messages: [DebugMessage], group: Bool = false)
            -> DebugScreen
        {
            DebugScreen(title, note, chat(messages, group: group)).shows { $0.hasLoadedChat }
        }

        static func item(
            _ type: String, _ title: String, _ minutes: Double, _ state: AgentItemState = .done,
            text: String = "", body: @autoclosure @escaping () -> [String: Any] = [:],
            from person: DebugChats.Person = guide,
            tags: [[String]] = [], settles: [String] = []
        ) -> DebugMessage {
            DebugMessage(person, text, minutes).ofKind(AgentItem.itemKind, tags: tags).changed { row in
                // inThread sets the ordinary reply kind. Agent cards keep their own kind in a thread.
                row.kind = AgentItem.itemKind
                row.agentItem =
                    AgentPreviewFixtures.record(
                        id: row.messageIdHex,
                        event: [
                            "type": type, "title": title, "harness": "trail", "state": state.rawValue, "body": body(),
                        ],
                        version: settles.isEmpty ? 1 : 2, sender: person.id, settles: settles
                    ).agentItem
            }
        }

        static func session(
            owner: Bool = true, interrupt: Bool = true, high: Bool = false, from person: DebugChats.Person = guide
        ) -> DebugMessage {
            let model = person == guide ? "Summit" : "Brook"
            let settings: [[String: Any]] = [
                [
                    "id": "model", "label": "Model", "value": model + "[pace=steady]",
                    "options": [model + "[pace=steady]", model + "[pace=fast]"],
                ],
                ["id": "region", "label": "Region"],
                ["id": "prompt", "label": "Ask", "value": "Everyone", "options": ["Everyone", "Owner"]],
                ["id": "approve", "label": "Approve", "value": "Owner", "options": ["Everyone", "Owner"]],
            ]
            let ownerID = owner ? DebugFixtures.accountIdHex : DebugChats.Person.carol.id
            return item(
                "session", "Session", 42, .running, text: "Walking routes along the river",
                body: [
                    "title": person == guide ? "Sunday’s walk" : "River crossings", "owner": ownerID, "label": "laptop",
                    "harness_version": "2.1", "context": ["used": high ? 91000 : 32000, "size": 100000],
                    "capabilities": [
                        "interrupt": interrupt, "mid_turn": interrupt ? "restart" : "queue", "files_in": "images",
                    ] as [String: Any],
                    "rights": ["prompt": "everyone", "approve": [ownerID]] as [String: Any], "settings": settings,
                    "actions": [["id": "compact", "label": "Summarise"]],
                    "commands": [
                        ["name": "map", "hint": "<place>", "description": "Draw a walking map"],
                        ["name": "distance", "description": "Measure the route"],
                    ],
                ], from: person)
        }

        static let prompt = DebugMessage(.me, "Can you check the route to the old mill?", 6)
        static let running = item("turn", "Checking the path", 5, .running, body: ["started_by": "user"])
        static let remark = DebugMessage(guide, "I’ll check whether the footbridge is open.", 4).ofKind(
            9, tags: [["phase", "commentary"], ["turn", "walk"]])

        static func status(_ minutes: Double, stopped: Bool = false) -> DebugMessage {
            item(
                "notice", "Connection", minutes,
                body: [
                    "kind": "status",
                    "liveness": [
                        "status": stopped ? "stopped" : "running", "updated_at": DebugFixtures.minutesAgo(minutes),
                        "heartbeat_secs": 900,
                    ] as [String: Any],
                ])
        }

        static let idle = [
            session(), DebugMessage(.me, "How far is the old mill?", 32),
            DebugMessage(guide, "Just under four miles by the river.", 31),
        ]
        static let activity = DebugSection(
            "Agent Activity",
            [
                whole("online", "Your assistant checked in a minute ago.", idle + [status(1)]),
                whole("session title", "The assistant has named the session but hasn’t reported its status.", idle),
                whole("offline", "Your assistant has shut down.", idle + [status(3, stopped: true)]),
                whole(
                    "working", "You can stop the assistant while it checks the route.",
                    [session(), prompt, running, remark]),
                whole(
                    "messages wait", "The assistant finishes this job before reading your next message.",
                    [session(interrupt: false, high: true), prompt, running, remark]),
                DebugScreen(
                    "stopping", "You’ve asked the assistant to stop.",
                    chat([session(), prompt, running, remark]).then { await $0.press(L10n.string("Stop")) }
                ).shows { !$0.runtime.sentCustomEvents.isEmpty },
                whole("not responding", "The assistant missed its last check-in.", idle + [status(25)]),
                DebugScreen(
                    "couldn’t stop", "Your request to stop didn’t go through.",
                    chat([session(), prompt, running, remark]).preparing {
                        $0.runtime.sendCustomEventError = MarmotKitError.NoUsableRelay
                    }.then { await $0.press(L10n.string("Stop")) }
                ).shows { $0.session.accountScope?.selectedConversationModel?.agents.failure != nil },
            ])

        static func panel(
            _ title: String, _ note: String, _ messages: [DebugMessage], group: Bool = false, pair: Bool = false,
            button: String = "Summit", press: @autoclosure @escaping @MainActor () -> String? = nil,
            check: @autoclosure @escaping @MainActor () -> String = "New Session"
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                chat(messages, group: group, pair: pair).then { app in
                    await app.press(button)
                    if let press = press() { await app.press(press) }
                }
            ).shows { $0.showsText(check()) }
        }

        static let sessions = DebugSection(
            "Agent Session",
            [
                panel("your session", "You own the session and can change who can use it.", idle + [status(1)]),
                panel(
                    "someone else’s session", "Only Carol can change permissions in this group.",
                    [session(owner: false, high: true), DebugMessage(.carol, "Let’s try the riverside path.", 4)],
                    group: true, check: "Only the owner can change chat permissions."),
                panel(
                    "two assistants", "You can switch between two assistants in this group.",
                    [session(from: scout), session(), prompt], pair: true),
                panel(
                    "no session details", "The active assistant has shared only what it’s doing.",
                    [session(from: scout), prompt, running, remark], pair: true, button: guide.name, check: "Running"),
                panel(
                    "change region", "You can type the area to search.", idle, press: "Region: —",
                    check: L10n.string("Set")),
                panel(
                    "available commands", "Choose a command to put it in your message.", idle,
                    press: String(format: L10n.string("Slash commands: %@"), "2"), check: "/map"),
                panel(
                    "starting again", "You’ve asked for a new session and are waiting for a reply.", idle,
                    press: L10n.string("New Session"),
                    check: String(
                        format: L10n.string("You sent “%@”. Waiting for the agent…"), L10n.string("New session"))),
            ])
    }
#endif
