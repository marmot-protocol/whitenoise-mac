// coverage:ignore-file
//
//  DebugAgentsPart+Tools.swift
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugAgentsPart {
        static func expanded(
            _ title: String, _ note: String, _ message: DebugMessage, _ control: String, _ content: String
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                chat([prompt, message]).then { app in
                    await app.pressInMessage(control)
                }
            ).shows { $0.messageControl(named: content) != nil }
        }

        static let thought =
            "The riverside path is shorter, but the lower gate closes at dusk. We can take the ridge on the way back."
        static let reasoning = item("reasoning", "Comparing paths", 4, text: thought)
        static let steps = [
            "Find the start", "Trace the towpath", "Check the bridge", "Add a lunch stop", "Find a way back",
            "Measure the climb", "Save the walk",
        ]
        static func plan(_ count: Int) -> DebugMessage {
            item(
                "plan", "Route plan", 2, .running,
                body: [
                    "entries": steps.prefix(count).enumerated().map { index, text in
                        ["text": text, "state": index == 0 ? "done" : index == 1 ? "running" : "pending"]
                    }
                ])
        }

        static let plans = DebugSection(
            "Agent Plans",
            [
                whole(
                    "short plan", "The assistant outlines the walk and starts a checklist.",
                    [
                        prompt,
                        item(
                            "plan", "Outline", 5, text: "Follow the river to the mill, then loop back along the ridge."),
                        reasoning, plan(4),
                    ]),
                expanded(
                    "reasoning", "You’ve opened the assistant’s explanation.", reasoning, L10n.string("Reasoning"),
                    thought),
                whole("long plan", "The assistant shows the first three steps of a longer plan.", [prompt, plan(7)]),
                expanded(
                    "all seven steps", "You’ve opened the rest of the plan.", plan(7),
                    String(format: L10n.string("Show %@ steps"), "4"), "Save the walk"),
            ])

        static func tool(
            _ kind: String, _ title: String, _ minutes: Double, _ data: [String: Any], text: String = "",
            tags: [[String]] = []
        ) -> DebugMessage {
            let body = data.merging(["kind": kind]) { _, value in value }
            return item(
                "tool", title, minutes, data["error"] == nil ? .done : .failed, text: text, body: body, tags: tags)
        }

        static let output = "Mill Bridge    open\nLower gate     closes at dusk\nRidge path     open"
        static func command(cut: Bool) -> DebugMessage {
            tool(
                "command", "Checked crossings", 4,
                [
                    "command": "python3 crossings.py sunday.gpx", "cwd": "/walks", "duration_ms": 1340, "exit_code": 0,
                    "output": output,
                ], tags: cut ? [["cut", "output", "89211"]] : [])
        }
        static let changes = [
            ["path": "stops.txt", "change": "add", "diff": "+Mill Bridge"],
            ["path": "route.txt", "change": "update", "diff": "-Ford\n+Bridge"],
            ["path": "detour.txt", "change": "delete", "diff": "-Station Road"],
        ]
        static func edit(cut: Bool) -> DebugMessage {
            tool("edit", "Updated the route", 3, ["changes": changes], tags: cut ? [["cut", "changes", "29"]] : [])
        }
        static let input = "Mill Bridge, north bank"
        static let search = tool(
            "search", "Looked for closures", 3,
            ["query": "footbridge closures", "input": input, "output": "No closures found."])
        static let tools = DebugSection(
            "Agent Tools",
            [
                whole(
                    "reading and searching", "The assistant checks the route file and looks for closures.",
                    [
                        prompt,
                        tool("read", "Opened the route", 5, ["path": "walks/sunday.gpx", "output": "Mill Bridge"]),
                        tool(
                            "read", "Read the notes", 4,
                            ["command": "cat notes.txt", "cwd": "/walks", "output": "Lunch by the mill."]), search,
                    ]),
                expanded(
                    "search details", "You’ve opened the location used in the search.", search, L10n.string("Input"),
                    input),
                whole(
                    "other tools", "The assistant uses several tools to put together a map.",
                    [
                        prompt,
                        tool(
                            "fetch", "Read the trail bulletin", 5,
                            ["name": "Trail news", "input": "River path", "output": "Path open"],
                            text: "Checked the riverside path."),
                        tool(
                            "mcp", "Measured the walk", 4,
                            ["name": "Route planner", "input": "sunday.gpx", "output": "6.2 km"],
                            text: "Calculated the full distance."),
                        tool(
                            "subagent", "Asked for a second check", 3,
                            ["name": "Bridge survey", "input": "Mill Bridge", "output": "Open"],
                            text: "Checked the crossing."),
                        tool(
                            "other", "Made a map", 2, ["name": "Print layout", "input": "A4", "output": "walk.pdf"],
                            text: "Saved a printable copy."),
                    ]),
                whole(
                    "command and edits", "The assistant checks the crossings and updates three files.",
                    [prompt, command(cut: false), edit(cut: false)]),
                expanded(
                    "command output", "You’ve opened the full list of crossings.", command(cut: false),
                    L10n.string("Output"), output
                ),
                expanded(
                    "shortened output", "Only the start of the long list came through.", command(cut: true),
                    L10n.string("Output"),
                    output),
                expanded(
                    "file changes", "You’ve opened the changes to three files.", edit(cut: false), L10n.string("Diff"),
                    diff),
                expanded(
                    "some files omitted", "Only some of the changed files came through.", edit(cut: true),
                    L10n.string("Diff"), diff),
                whole(
                    "command failed", "The assistant tried to read a missing file.",
                    [
                        prompt,
                        tool(
                            "command", "Couldn’t check the route", 3,
                            [
                                "command": "python3 crossings.py sunday.gpx", "exit_code": 1,
                                "error": "No such file: sunday.gpx",
                            ]),
                    ]),
            ])

        static let diff = changes.map { "--- \($0["path"] ?? "")\n\($0["diff"] ?? "")" }.joined(separator: "\n")
    }
#endif
