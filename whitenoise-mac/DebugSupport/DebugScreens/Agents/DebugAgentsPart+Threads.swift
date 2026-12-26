// coverage:ignore-file
//
//  DebugAgentsPart+Threads.swift
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugAgentsPart {
        static let usage = ["input_tokens": 3210, "output_tokens": 846]

        static func task(_ title: String, _ description: String, _ minutes: Double, _ state: AgentItemState = .running)
            -> DebugMessage
        {
            item("task", title, minutes, state, body: ["kind": "subagent", "description": description, "usage": usage])
                .called(title)
        }

        static let work = [
            prompt, task("Footbridge", "Check the latest closure notices.", 5),
            running.inThread(under: "Footbridge"),
            task("Route map", "Save a copy for the walking group.", 3),
            approval().inThread(under: "Route map"),
        ]

        static let tasks = DebugSection(
            "Agent Tasks",
            [
                whole(
                    "finished and stopped", "The assistant found a crossing before you stopped the second search.",
                    [
                        prompt, task("Footbridge", "Check the footbridge by the mill.", 5, .done),
                        item("message", "Bridge open", 4, text: "Repairs finished on Friday.").inThread(
                            under: "Footbridge"),
                        task("Alternative crossing", "Find a detour.", 3, .cancelled),
                        item("turn", "Detour", 2, .cancelled).inThread(under: "Alternative crossing"),
                    ]),
                whole(
                    "one needs you",
                    "One assistant is checking the bridge and another needs permission to share a map.", work),
                DebugScreen(
                    "running tasks", "You’ve opened the list of assistants at work.",
                    chat(work).then { app in
                        await app.press(AgentItemPresentation.subagentsRunningLabel(count: 2))
                    }
                ).shows {
                    $0.showsText("Check the latest closure notices.")
                        && $0.showsText("Save a copy for the walking group.")
                },
                whole(
                    "failed task", "The assistant couldn’t check the footbridge.",
                    [
                        prompt, task("Footbridge", "Check the latest closure notices.", 5, .failed),
                        failure.inThread(under: "Footbridge"),
                    ]),
            ])

        static func thread(
            _ title: String, _ note: String, _ state: AgentItemState, _ rows: [DebugMessage], find: String? = nil
        )
            -> DebugScreen
        {
            let name = "Bridge survey"
            let messages =
                [
                    DebugMessage(.me, "Check the bridges along the river.", 60),
                    task(name, "Look up recent closures.", 55, state),
                ] + rows.map { $0.inThread(under: name) }
            return DebugScreen(
                title, note,
                chat(messages).then { app in
                    guard let model = await app.openConversation(),
                        let id = model.snapshot?.messages.first(where: { $0.timeline.agentItem?.itemType == "task" })?
                            .timeline.messageIdHex
                    else { return }
                    model.agents.openThread(id)
                    if let find { model.search.activate(withQuery: find) }
                }
            ).shows { app in
                guard app.shows(rows.isEmpty ? L10n.string("Nothing in this thread yet.") : L10n.string("Subagent"))
                else { return false }
                guard let find else { return true }
                let search = app.session.accountScope?.selectedConversationModel?.search
                return search?.isActive == true && search?.query == find
            }
        }

        static let threads = DebugSection(
            "Subagent Threads",
            [
                thread(
                    "finished", "The assistant finished checking the crossings.", .done,
                    [
                        item("turn", "Check ferry timetable", 40, .declined, body: ["duration_ms": 1700]),
                        item("turn", "Look up the ford", 34, .cancelled, body: ["duration_ms": 9200, "usage": usage]),
                        item("turn", "Read closure notices", 21, body: ["duration_ms": 42100, "usage": usage]),
                        item("message", "Crossing found", 20, text: "The footbridge at the mill is open."),
                    ]),
                thread(
                    "connection history", "The assistant went quiet, stopped and came back online.", .running,
                    [status(49), status(23, stopped: true), status(2)]),
                thread(
                    "find in a thread", "The reader is looking for a crossing by the mill.",
                    .running,
                    [
                        item("message", "Crossing found", 20, text: "The footbridge at the mill is open."),
                        item("message", "Alternative route", 15, text: "The ferry is closed for the winter."),
                    ], find: "mill"),
                thread("empty", "The assistant hasn’t posted in this thread yet.", .running, []),
                thread(
                    "working", "You’re following the bridge survey as it happens.", .running,
                    [
                        item("message", "Walk request", 9, text: "Check the old mill first."),
                        running.changed { row in row.agentItem?.startedByMessageIdHex = row.replyToMessageIdHex },
                    ]),
            ])

        static let failure = item(
            "error", "Couldn’t read the map", 2, .failed, text: "The map service took too long to reply.",
            body: ["request": "Load map", "code": 504, "will_retry": true])

        static let notices = DebugSection(
            "Agent Messages",
            [
                whole(
                    "updates", "The assistant shares its progress and a result from a newer version.",
                    [
                        prompt, remark,
                        item(
                            "notice", "Shorter history", 3,
                            text: "Earlier messages were summarised to make room for the rest of the walk.",
                            body: ["kind": "compaction"]),
                        item("message", "Footbridge open", 2, text: "The path is clear on both banks."),
                        item("elevation", "Climb", 1, text: "The route climbs 85 metres from the river to the mill."),
                    ]),
                whole(
                    "earlier work", "A reply came from a thread outside the visible history.",
                    [
                        DebugMessage(.carol, "Is the river path still open?", 16).called("path"),
                        item("message", "Path check", 4, text: "The towpath is open as far as the lock.").answering(
                            "path"
                        ).changed { row in
                            row.agentItemFirstEventMissing = true
                            row.agentItem?.startedByMessageIdHex = row.replyToMessageIdHex
                            let missing = AgentPreviewFixtures.eventId(912)
                            row.thread = TimelineThreadRefFfi(rootMessageIdHex: missing, parentMessageIdHex: missing)
                        },
                    ], group: true),
                whole(
                    "requests refused", "The assistant explains why it didn’t act on several requests.",
                    [DebugMessage(.me, "Can we record Sunday’s walk and save the route?", 15)]
                        + [
                            ("Change permissions", "not_allowed"), ("Start another search", "busy"),
                            ("Record a walk", "not_supported"), ("Stop recording", "no_effect"),
                            ("Save route", "unknown"),
                        ].enumerated().map { index, entry in
                            item(
                                "notice", entry.0, Double(12 - 2 * index), .declined,
                                body: ["kind": "refused", "reason": entry.1])
                        }),
                whole(
                    "failed search", "The map service didn’t respond in time.",
                    [
                        prompt, failure,
                        item("turn", "Check route", 1, .failed, body: ["duration_ms": 62000, "usage": usage]),
                    ]),
            ])
    }
#endif
