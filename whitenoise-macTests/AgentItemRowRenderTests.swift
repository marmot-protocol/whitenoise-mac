import AppKit
import MarmotKit
import SwiftUI
import Testing
import Vision

@testable import whitenoise_mac

/// Agent rows, the activity bar and a thread's bar hosted in a real window: each kind of item
/// draws its title and the body its type calls for, and a waiting approval offers its choices.
@Suite(.serialized) @MainActor struct AgentItemRowRenderTests {
    private typealias F = AgentPreviewFixtures
    private static let size = CGSize(width: 640, height: 520)

    private static func host(_ view: some View, size: CGSize = size) -> HostedViewWindow {
        HostedViewWindow(
            view.frame(width: size.width, height: size.height, alignment: .top), size: size)
    }

    /// The fixture's row for `n` (`AgentPreviewFixtures.eventId`), as the transcript decorates it.
    private static func row(_ n: Int) throws -> MessageItem {
        try #require(F.transcript.mainItems.first { $0.id == F.eventId(n) }?.message)
    }

    private static func draws(_ message: MessageItem, _ phrases: [String]) async throws {
        let item = try #require(message.agent?.item)
        let window = host(AgentItemRow(message: message, item: item, timeLabel: "14:02", actions: .inert))
        defer { window.close() }
        #expect(
            await window.settleDrawing { rep in phrases.allSatisfy { DrawnText.contains($0, in: rep) } } != nil,
            "\(item.type) row did not draw \(phrases)")
    }

    @Test func aWaitingApprovalDrawsItsCommandAndEveryChoice() async throws {
        try await Self.draws(
            Self.row(5), ["Allow this command?", "rm -rf build", "Allow once", "Deny and stop"])
    }

    @Test func aFinishedCommandDrawsItsTitleAndCommand() async throws {
        try await Self.draws(Self.row(4), ["Ran a command", "python3 greet.py"])
    }

    @Test func aPlanDrawsItsSteps() async throws {
        try await Self.draws(Self.row(7), ["Read greet.py", "Fix the greeting", "Run the tests"])
    }

    @Test func aQuestionDrawsItsQuestionAndOptions() async throws {
        try await Self.draws(Self.row(9), ["Which greeting should greet.py use?", "Hello"])
    }

    @Test func aSubagentTaskOffersItsThread() async throws {
        try await Self.draws(Self.row(10), ["Check other callers", "Open Thread"])
    }

    @Test func aRefusedNoticeAndAnErrorSayWhatHappened() async throws {
        try await Self.draws(Self.row(12), ["Only the owner may approve in this chat."])
        try await Self.draws(Self.row(13), ["The model gpt-9 does not exist."])
    }

    @Test func theSessionDrawsItsSettingsWithoutRunningBadge() async throws {
        let message = try #require(F.messages.first { $0.id == F.eventId(1) })
        let item = try #require(message.agent?.item)
        let window = Self.host(AgentItemRow(message: message, item: item, timeLabel: "14:02", actions: .inert))
        defer { window.close() }
        let drawing = try #require(
            await window.settleDrawing { rep in
                DrawnText.contains("Model", in: rep) && DrawnText.contains("gpt-6.1-sol", in: rep)
            })
        #expect(!DrawnText.contains(L10n.string("Running"), in: drawing))
    }

    @Test func theActivityBarOffersStopForTheRunningTurn() async throws {
        let transcript = F.transcript
        var sent: [AgentRequest] = []
        var actions = AgentRowActions.inert
        actions.send = { sent.append($0) }
        let window = Self.host(
            AgentActivityBar(
                transcript: transcript, failure: nil, actions: actions, onDismissFailure: {}
            ))
        defer { window.close() }
        let drawing = try #require(await window.settleDrawing { DrawnText.contains("Working", in: $0) })
        // Icon-only circular Stop button: no "Stop" label text drawn, clicking beside "Working" interrupts.
        #expect(!DrawnText.contains(L10n.string("Stop"), in: drawing))
        let workingBox = try #require(Self.boundsOfText("Working", in: drawing))
        window.click(at: CGPoint(x: workingBox.maxX + 18, y: workingBox.midY))
        #expect(await window.settle { sent.first?.action == .interrupt })
    }

    @Test func aThreadBarNamesItsSubagentAndOffersBack() async throws {
        let window = Self.host(
            AgentThreadBar(task: try Self.row(10), isEmpty: true, actions: .inert, onBack: {}))
        defer { window.close() }
        let drawing = try #require(
            await window.settleDrawing { DrawnText.contains("Check other callers", in: $0) })
        #expect(DrawnText.contains(L10n.string("Back"), in: drawing))
        #expect(DrawnText.contains(L10n.string("Nothing in this thread yet."), in: drawing))
    }

    @Test func toolOutputDisclosureCopyCopiesFullUntruncatedOutput() async throws {
        let longOutput = String(repeating: "line-of-output\n", count: 2_000)
        #expect(longOutput.count > AgentItemPresentation.maxDisplayedCharacters)
        let record = F.record(
            id: F.eventId(40),
            event: [
                "harness": "codex",
                "session": "s1",
                "turn": "t1",
                "item": "exec-long",
                "seq": 2,
                "type": "tool",
                "state": "done",
                "title": "Ran a command",
                "text": "python3 dump.py",
                "body": [
                    "kind": "command",
                    "name": "shell",
                    "command": "python3 dump.py",
                    "exit_code": 0,
                    "output": longOutput,
                ],
            ]
        )
        let message = try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: F.person
            ).first
        )
        let item = try #require(message.agent?.item)
        var copied: [String] = []
        var actions = AgentRowActions.inert
        actions.copyText = { copied.append($0) }

        let window = Self.host(AgentItemRow(message: message, item: item, timeLabel: "14:02", actions: actions))
        defer { window.close() }

        let drawn = try #require(
            await window.settleDrawing {
                DrawnText.contains(L10n.string("Output"), in: $0)
                    && DrawnText.contains(L10n.string("Copy"), in: $0)
            }
        )
        let copyPoint = try #require(Self.centerOfText(L10n.string("Copy"), in: drawn))
        window.click(at: copyPoint)

        #expect(await window.settle { copied == [longOutput] })
        #expect(copied.first?.count == longOutput.count)
        #expect(copied.first != AgentItemPresentation.bounded(longOutput))
        #expect(copied.first != item.text)
        let afterCopy = try #require(
            await window.settleDrawing { DrawnText.contains(L10n.string("Copied"), in: $0) }
        )
        #expect(!DrawnText.contains("line-of-output", in: afterCopy))
    }

    @Test func editDiffDisclosureCopyCopiesFullUntruncatedDiff() async throws {
        let longPatch =
            "@@ -1 +1 @@\n+" + String(repeating: "x", count: AgentItemPresentation.maxDisplayedCharacters + 500)
        let record = F.record(
            id: F.eventId(41),
            event: [
                "harness": "codex",
                "session": "s1",
                "turn": "t1",
                "item": "edit-long",
                "seq": 2,
                "type": "tool",
                "state": "done",
                "title": "Edited file",
                "text": "Edited greet.py",
                "body": [
                    "kind": "edit",
                    "changes": [
                        ["path": "/work/demo/greet.py", "change": "modify", "diff": longPatch]
                    ],
                ],
            ]
        )
        let message = try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: F.person
            ).first
        )
        let item = try #require(message.agent?.item)
        guard case .tool(let tool) = item.body else {
            Issue.record("expected tool body")
            return
        }
        let expectedDiff = try #require(AgentItemPresentation.diff(tool))
        #expect(expectedDiff.count > AgentItemPresentation.maxDisplayedCharacters)

        var copied: [String] = []
        var actions = AgentRowActions.inert
        actions.copyText = { copied.append($0) }

        let window = Self.host(AgentItemRow(message: message, item: item, timeLabel: "14:02", actions: actions))
        defer { window.close() }

        let drawn = try #require(
            await window.settleDrawing {
                DrawnText.contains(L10n.string("Diff"), in: $0)
                    && DrawnText.contains(L10n.string("Copy"), in: $0)
            }
        )
        let copyPoint = try #require(Self.centerOfText(L10n.string("Copy"), in: drawn))
        window.click(at: copyPoint)

        #expect(await window.settle { copied == [expectedDiff] })
        #expect(copied.first?.count == expectedDiff.count)
        #expect(copied.first != AgentItemPresentation.bounded(expectedDiff))
        #expect(await window.settleDrawing { DrawnText.contains(L10n.string("Copied"), in: $0) } != nil)
    }

    @Test func activityBarDrawsContextMeterSubagentsAndModelName() async throws {
        let transcript = F.transcript
        let window = Self.host(
            AgentActivityBar(
                transcript: transcript,
                failure: nil,
                actions: .inert,
                onDismissFailure: {}
            ))
        defer { window.close() }
        let drawing = try #require(
            await window.settleDrawing { rep in
                DrawnText.contains("Working", in: rep)
                    && DrawnText.contains("42%", in: rep)
                    && DrawnText.contains("gpt-6.1-sol", in: rep)
                    && DrawnText.contains(L10n.string("1 subagent running"), in: rep)
            })
        #expect(DrawnText.contains("42%", in: drawing))
        #expect(!DrawnText.contains(L10n.string("Stop"), in: drawing))
    }

    @Test func activityBarHidesStopWhenInterruptUnsupportedAndShowsMidTurnHint() async throws {
        let records = [
            F.record(
                id: F.eventId(1),
                event: [
                    "type": "session", "state": "running", "title": "Session",
                    "body": [
                        "capabilities": ["interrupt": false, "mid_turn": "restart", "files_in": "none"],
                        "settings": [["id": "model", "label": "Model", "value": "claude-opus"]],
                    ],
                ]),
            F.record(
                id: F.eventId(2),
                event: [
                    "type": "turn", "state": "running", "title": "Working", "turn": "t1",
                    "body": ["started_by": "user"],
                ]),
        ]
        let messages = MessageItem.timeline(
            from: TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            activeAccountIdHex: F.person
        )
        let transcript = AgentTranscript.build(
            displayItems: TimelineMessageDisplayItem.make(from: messages),
            localAccountIdHex: F.person,
            sends: { _ in [] },
            requestSender: { _ in nil }
        )
        var sent: [AgentRequest] = []
        var actions = AgentRowActions.inert
        actions.send = { sent.append($0) }
        let window = Self.host(
            AgentActivityBar(transcript: transcript, failure: nil, actions: actions, onDismissFailure: {}))
        defer { window.close() }
        let drawing = try #require(
            await window.settleDrawing { rep in
                DrawnText.contains("Working", in: rep)
                    && DrawnText.contains(L10n.string("Sending a message restarts this turn"), in: rep)
            })
        // Mid-turn hint sits inline on the same single line as "Working", with no Stop button.
        let workingBox = try #require(Self.boundsOfText("Working", in: drawing))
        let hintPoint = try #require(
            Self.centerOfText(L10n.string("Sending a message restarts this turn"), in: drawing))
        #expect(abs(workingBox.midY - hintPoint.y) < 10)
        window.click(at: CGPoint(x: workingBox.maxX + 18, y: workingBox.midY))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(sent.isEmpty)
    }

    @Test func activityBarShowsLivenessStatusWhenIdle() async throws {
        let nowSecs = UInt64(Date().timeIntervalSince1970)
        let onlineRecord = F.record(
            id: F.eventId(1),
            event: [
                "type": "notice", "state": "done", "title": "Agent status", "text": "Running",
                "body": [
                    "kind": "status",
                    "liveness": ["status": "running", "updated_at": nowSecs, "heartbeat_secs": 900],
                ],
            ]
        )
        let onlineMessages = MessageItem.timeline(
            from: TimelinePageFfi(messages: [onlineRecord], hasMoreBefore: false, hasMoreAfter: false),
            activeAccountIdHex: F.person
        )
        let onlineTranscript = AgentTranscript.build(
            displayItems: TimelineMessageDisplayItem.make(from: onlineMessages),
            localAccountIdHex: F.person,
            sends: { _ in [] },
            requestSender: { _ in nil }
        )
        let window = Self.host(
            AgentActivityBar(transcript: onlineTranscript, failure: nil, actions: .inert, onDismissFailure: {}))
        defer { window.close() }
        #expect(await window.settleDrawing { DrawnText.contains(L10n.string("Online"), in: $0) } != nil)
    }

    @Test func sessionRowDrawsPermissionsSectionForGroupOverrides() async throws {
        let record = F.record(
            id: F.eventId(50),
            event: [
                "type": "session", "state": "running", "title": "Session",
                "body": [
                    "harness_version": "0.170.0",
                    "rights": ["prompt": "everyone", "approve": [F.person]],
                    "settings": [
                        ["id": "model", "label": "Model", "value": "gpt-6.1-sol", "options": ["gpt-6.1-sol"]],
                        [
                            "id": "prompt", "label": "Who may prompt", "value": "everyone",
                            "options": ["default", "owner", "everyone"], "approve": true,
                        ],
                        [
                            "id": "approve", "label": "Who may approve", "value": "owner",
                            "options": ["default", "owner", "everyone"], "approve": true,
                        ],
                    ],
                ],
            ]
        )
        let message = try #require(
            MessageItem.timeline(
                from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                activeAccountIdHex: F.person
            ).first
        )
        try await Self.draws(
            message,
            [
                L10n.string("Permissions"),
                "Who may prompt",
                L10n.string("Everyone"),
                "Who may approve",
                L10n.string("Owner"),
            ])
    }

    @Test func turnRowDrawsStartedByQuoteAndGroupAuthor() async throws {
        let promptId = F.eventId(60)
        let turnId = F.eventId(61)
        let records = [
            timelineMessage(
                id: promptId, groupIdHex: F.groupIdHex, sender: F.person, plaintext: "Ship the release",
                recordedAt: 1),
            F.record(
                id: turnId,
                event: [
                    "type": "turn", "state": "failed", "title": "Failed", "turn": "t1",
                    "body": ["started_by": "user"],
                ],
                at: 2,
                startedByMessageIdHex: promptId),
        ]
        let messages = MessageItem.timeline(
            from: TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            activeAccountIdHex: F.person
        )
        let transcript = AgentTranscript.build(
            displayItems: TimelineMessageDisplayItem.make(from: messages),
            localAccountIdHex: F.person,
            sends: { _ in [] },
            requestSender: { _ in nil }
        )
        let turnMessage = try #require(transcript.mainItems.first { $0.id == turnId }?.message)
        let turnItem = try #require(turnMessage.agent?.item)
        var groupActions = AgentRowActions.inert
        groupActions.isDirectChat = false
        let window = Self.host(
            AgentItemRow(message: turnMessage, item: turnItem, timeLabel: "14:02", actions: groupActions))
        defer { window.close() }
        let drawing = try #require(
            await window.settleDrawing { rep in
                DrawnText.contains("Ship the release", in: rep)
                    && DrawnText.contains(turnMessage.senderName, in: rep)
            })
        #expect(DrawnText.contains("Ship the release", in: drawing))
    }

    @Test func slashCommandPickerSelectsClickedCommands() async throws {
        let candidates = [
            AgentSlashCommandCandidate(
                id: "review",
                command: AgentCommand(name: "review", description: "Review local changes", hint: "[path]"),
                agentName: nil
            ),
            AgentSlashCommandCandidate(
                id: "compact",
                command: AgentCommand(name: "compact", description: "Summarize context", hint: ""),
                agentName: nil
            ),
        ]
        var selected: [String] = []
        let size = CGSize(width: 380, height: 96)
        let window = HostedViewWindow(
            ComposerSlashCommandPicker(
                candidates: candidates,
                highlightedIndex: 0,
                onHighlight: { _ in },
                onSelect: { selected.append($0.command.name) }
            ),
            size: size
        )
        defer { window.close() }
        // HostedViewWindow.click uses top-down coordinates: row 0 sits at y ≈ 26, row 1 at y ≈ 70.
        window.click(at: CGPoint(x: 90, y: 26))
        #expect(await window.settle { selected == ["review"] })
        window.click(at: CGPoint(x: 90, y: 70))
        #expect(await window.settle { selected == ["review", "compact"] })
    }

    @Test func activityBarKeepsAgentSwitcherWhenRunningAgentsHaveNoLoadedSession() async throws {
        let agentA = String(repeating: "a1", count: 32)
        let agentB = String(repeating: "b2", count: 32)
        let records = [
            F.record(
                id: F.eventId(1),
                event: ["type": "turn", "state": "running", "title": "Working A", "turn": "t1", "body": [:]],
                sender: agentA,
                at: 10
            ),
            F.record(
                id: F.eventId(2),
                event: ["type": "turn", "state": "running", "title": "Working B", "turn": "t2", "body": [:]],
                sender: agentB,
                at: 20
            ),
        ]
        let messages = MessageItem.timeline(
            from: TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            activeAccountIdHex: F.person,
            senderProfiles: [
                agentA: ChatPeerProfile(accountIdHex: agentA, publishedName: "Codex", pictureURL: nil),
                agentB: ChatPeerProfile(accountIdHex: agentB, publishedName: "Claude", pictureURL: nil),
            ]
        )
        let transcript = AgentTranscript.build(
            displayItems: TimelineMessageDisplayItem.make(from: messages),
            localAccountIdHex: F.person,
            sends: { _ in [] },
            requestSender: { _ in nil }
        )
        #expect(transcript.agents.count == 2)
        #expect(transcript.agents.allSatisfy { $0.session == nil })
        let window = Self.host(
            AgentActivityBar(
                transcript: transcript,
                failure: nil,
                actions: .inert,
                onDismissFailure: {}
            ))
        defer { window.close() }
        let drawing = try #require(
            await window.settleDrawing { rep in
                DrawnText.contains("Working B", in: rep) && DrawnText.contains("Claude", in: rep)
            })
        #expect(DrawnText.contains("Claude", in: drawing))
    }

    /// What an agent's row offers depends on the chat as well as on the row, so a change there has to
    /// reach the rows already on screen: Stop goes when the agent takes no interrupts, and the field
    /// for a secret once a third person reads the chat.
    @Test func whatTheRowsOnScreenOfferFollowsTheChat() async throws {
        func snapshot(sequence: UInt64, takesInterrupts: Bool, memberCount: UInt64) -> ConversationWindowSnapshotFfi {
            let session = F.record(
                id: F.eventId(1),
                event: [
                    "type": "session", "state": "running", "title": "Session",
                    "body": ["capabilities": ["interrupt": takesInterrupts]],
                ],
                version: sequence)
            let rows = F.records.filter { [F.eventId(9), F.eventId(10)].contains($0.messageIdHex) }
            return Self.snapshot(sequence: sequence, records: [session] + rows, memberCount: memberCount)
        }
        try await HostedConversation.with(
            Self.agentChat, showing: snapshot(sequence: 1, takesInterrupts: true, memberCount: 2)
        ) { chat in
            let host = chat.host
            let content = try #require(host.window.contentView)
            let takesASecret = { !Self.descendants(of: content, as: NSSecureTextField.self).isEmpty }
            let offersBoth = await host.settleDrawing { takesASecret() && Self.drawsStop(in: $0) == true } != nil
            #expect(offersBoth)

            await chat.show(snapshot(sequence: 2, takesInterrupts: false, memberCount: 2))
            let offersNoStop = await host.settleDrawing { takesASecret() && Self.drawsStop(in: $0) == false } != nil
            #expect(offersNoStop)

            await chat.show(snapshot(sequence: 3, takesInterrupts: false, memberCount: 3))
            let asksForNoSecret = await host.settle { !takesASecret() }
            #expect(asksForNoSecret)
        }
    }

    /// An answer is for the question as it was asked. Once the agent edits the question, nothing half
    /// given may go out: a secret would reach the whole chat, and text typed into a field that is gone
    /// would be sent unseen. A new version that asks the same leaves the answer alone.
    @Test func aHalfGivenAnswerIsOnlyForTheQuestionAsItWasAsked() async throws {
        let secret: [String: Any] = ["allow_text": true, "secret": true]
        let open: [String: Any] = ["allow_text": true]
        func reply(_ option: String, _ text: String?) -> AgentRequest.Action {
            .questions([AgentQuestionReply(question: "q1", options: [option], text: text)])
        }

        let unedited = try await Self.answer(open, thenAsked: open)
        #expect(unedited.shown == ["hunter2"])
        #expect(unedited.sent == [reply("staging", "hunter2"), reply("production", "hunter2")])

        let opened = try await Self.answer(secret, thenAsked: open)
        #expect(opened.shown == [""])
        #expect(opened.sent == [reply("production", nil)])

        let withoutAField = try await Self.answer(open, thenAsked: [:])
        #expect(withoutAField.shown == [])
        #expect(withoutAField.sent == [reply("production", nil)])
    }

    /// Types and picks an answer to `question`, shows the row's next version, which asks `next`, and
    /// presses Send Answer; then picks another option and presses it again. Returns what the answer
    /// fields showed in the next version, and every answer sent.
    private static func answer(
        _ question: [String: Any], thenAsked next: [String: Any]
    ) async throws -> (shown: [String], sent: [AgentRequest.Action]) {
        func asking(_ fields: [String: Any], title: String) throws -> MessageItem {
            let options = [["id": "staging", "label": "Staging"], ["id": "production", "label": "Production"]]
            let asked = fields.merging(["id": "q1", "text": "Which token?", "options": options]) { $1 }
            let record = F.record(
                id: F.eventId(1),
                event: [
                    "type": "question", "state": "waiting", "title": title, "text": "Which token?",
                    "body": ["answer_via": "request", "questions": [asked]],
                ])
            return try #require(
                MessageItem.timeline(
                    from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                    activeAccountIdHex: F.person
                ).first)
        }
        var sent: [AgentRequest.Action] = []
        var actions = AgentRowActions.inert
        actions.send = { sent.append($0.action) }
        let row = VersionedRowModel(try asking(question, title: "Question"))
        // The row alone, not in a transcript: there, on macOS 26, a click that no control takes goes on
        // to the table, which waits for a mouse-up that a sent event never brings.
        let window = host(VersionedRow(row: row, actions: actions), size: CGSize(width: 360, height: 180))
        defer { window.close() }
        let content = try #require(window.window.contentView)
        let fields = { descendants(of: content, as: NSTextField.self).filter(\.isEditable) }
        _ = await window.steadyDrawing()
        let field = try #require(fields().first)
        window.window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("hunter2", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await window.settle { fields().map(\.stringValue) == ["hunter2"] })
        #expect(await window.clickLabel("Staging"))
        _ = await window.steadyDrawing()

        row.message = try asking(next, title: "Question, once more")
        #expect(await window.settle { row.versionsShown == 2 })
        _ = await window.steadyDrawing()
        let shown = fields().map(\.stringValue)
        #expect(await window.clickLabel(L10n.string("Send Answer")))
        #expect(await window.clickLabel("Production"))
        _ = await window.steadyDrawing()
        let sentBefore = sent.count
        #expect(await window.clickLabel(L10n.string("Send Answer")))
        #expect(await window.settle { sent.count > sentBefore })
        return (shown, sent)
    }

    /// The transcript makes a row anew each time it scrolls back into view. What someone typed must be
    /// in it again, except a secret, which nothing keeps once its field is gone.
    @Test func aHalfGivenAnswerIsThereWhenItsRowComesBack() async throws {
        let question = F.record(
            id: F.eventId(1),
            event: [
                "type": "question", "state": "waiting", "title": "Question", "text": "Where to?",
                "body": [
                    "answer_via": "request",
                    "questions": [
                        ["id": "q1", "text": "Which server?"],
                        ["id": "q2", "text": "Its password?", "secret": true],
                    ],
                ],
            ])
        let later = (1...40).map { number in
            timelineMessage(
                id: "later-\(number)", groupIdHex: F.groupIdHex, sender: F.agent, plaintext: "Message \(number)",
                recordedAt: 1_800_000_000 + UInt64(number))
        }
        try await HostedConversation.with(
            Self.agentChat, showing: Self.snapshot(sequence: 1, records: [question] + later)
        ) { chat in
            _ = await chat.host.steadyDrawing()
            let content = try #require(chat.host.window.contentView)
            let transcript = try #require(
                Self.descendants(of: content, as: NSTableView.self).max { $0.numberOfRows < $1.numberOfRows })
            let fields = {
                Self.descendants(of: transcript, as: NSTextField.self).filter(\.isEditable)
                    .sorted { !($0 is NSSecureTextField) && $1 is NSSecureTextField }
            }

            transcript.scrollRowToVisible(0)
            #expect(await chat.host.settle { fields().count == 2 })
            for (field, text) in zip(fields(), ["staging", "hunter2"]) {
                chat.host.window.makeFirstResponder(field)
                let editor = try #require(field.currentEditor() as? NSTextView)
                editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            #expect(await chat.host.settle { fields().map(\.stringValue) == ["staging", "hunter2"] })

            // The table holds on to the row that has the keyboard. A click elsewhere, to copy from
            // another message, takes it away.
            chat.host.window.makeFirstResponder(nil)
            transcript.scrollRowToVisible(transcript.numberOfRows - 1)
            #expect(await chat.host.settle { fields().isEmpty })
            transcript.scrollRowToVisible(0)
            #expect(await chat.host.settle { fields().count == 2 })
            _ = await chat.host.steadyDrawing()
            #expect(fields().map(\.stringValue) == ["staging", ""])
        }
    }

    @Test func activityBarAndSessionControlsUseOptionLabelsAndParameterSubtitles() async throws {
        let rawGrok = "grok-4.7[context=256k,reasoning_effort=high,fast=true]"
        let rawAuto = "default[]"
        let records = [
            F.record(
                id: F.eventId(1),
                event: [
                    "type": "session", "state": "running", "title": "Cursor",
                    "body": [
                        "settings": [
                            [
                                "id": "model",
                                "label": "Model",
                                "value": rawGrok,
                                "options": [rawAuto, rawGrok],
                                "option_labels": [
                                    rawAuto: "Auto",
                                    rawGrok: "grok-4.7",
                                ],
                                "approve": false,
                            ]
                        ]
                    ],
                ])
        ]
        let messages = MessageItem.timeline(
            from: TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            activeAccountIdHex: F.person
        )
        let transcript = AgentTranscript.build(
            displayItems: TimelineMessageDisplayItem.make(from: messages),
            localAccountIdHex: F.person,
            sends: { _ in [] },
            requestSender: { _ in nil }
        )

        // Bottom bar shows the clean display label (`grok-4.7`), never the raw bracketed suffix.
        let barWindow = Self.host(
            AgentActivityBar(
                transcript: transcript,
                failure: nil,
                actions: .inert,
                onDismissFailure: {}
            ))
        defer { barWindow.close() }
        let barDrawing = try #require(
            await barWindow.settleDrawing { rep in
                DrawnText.contains("grok-4.7", in: rep)
            })
        #expect(!DrawnText.contains("reasoning_effort", in: barDrawing))

        // Session controls show `Model: grok-4.7` on the chip and the parameters as a secondary subtitle.
        let sessionItem = try #require(transcript.session)
        guard case .session(let sessionBody) = sessionItem.body else {
            Issue.record("expected session body")
            return
        }
        let controlsWindow = Self.host(
            AgentSessionControls(item: sessionItem, session: sessionBody, actions: .inert)
                .padding()
                .frame(width: 380, alignment: .leading)
        )
        defer { controlsWindow.close() }
        let controlsDrawing = try #require(
            await controlsWindow.settleDrawing { rep in
                DrawnText.contains("Model: grok-4.7", in: rep)
                    && DrawnText.contains("context=256k", in: rep)
            })
        #expect(DrawnText.contains("Model: grok-4.7", in: controlsDrawing))
        #expect(DrawnText.contains("context=256k", in: controlsDrawing))
        #expect(!DrawnText.contains("[context=", in: controlsDrawing))
    }

    private static var agentChat: ChatListRowFfi {
        var row = chatListRow(groupIdHex: F.groupIdHex, title: "Codex", preview: "", sender: F.agent, timelineAt: 1)
        row.conversationKind = .direct
        return row
    }

    private static func snapshot(
        sequence: UInt64, records: [TimelineMessageRecordFfi], memberCount: UInt64 = 2
    ) -> ConversationWindowSnapshotFfi {
        var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: sequence, title: "Codex")
        snapshot.header.memberCount = memberCount
        snapshot.messages = records.map { ProjectionMigrationTests.conversationMessage($0) }
        return snapshot
    }

    /// Whether the round Stop button is drawn beside a task row's Open Thread, nil without that row.
    private static func drawsStop(in rep: NSBitmapImageRep) -> Bool? {
        guard let openThread = boundsOfText(L10n.string("Open Thread"), in: rep) else { return nil }
        let scale = HostedViewWindow.scale
        let y = Int(openThread.midY * scale)
        return (Int((openThread.maxX + 14) * scale)..<Int((openThread.maxX + 45) * scale)).contains { x in
            (rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 1) < 0.3
        }
    }

    private static func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(of: $0, as: type) }
    }

    private static func boundsOfText(_ phrase: String, in rep: NSBitmapImageRep) -> CGRect? {
        for level in [VNRequestTextRecognitionLevel.accurate, .fast] {
            for observation in DrawnText.observations(in: rep, level: level) {
                guard let candidate = observation.topCandidates(1).first,
                    let range = candidate.string.range(of: phrase, options: .caseInsensitive)
                else { continue }
                let box = (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
                let width = CGFloat(rep.pixelsWide) / HostedViewWindow.scale
                let height = CGFloat(rep.pixelsHigh) / HostedViewWindow.scale
                return CGRect(
                    x: box.minX * width,
                    y: (1 - box.maxY) * height,
                    width: box.width * width,
                    height: box.height * height
                )
            }
        }
        return nil
    }

    private static func centerOfText(_ phrase: String, in rep: NSBitmapImageRep) -> CGPoint? {
        for level in [VNRequestTextRecognitionLevel.accurate, .fast] {
            for observation in DrawnText.observations(in: rep, level: level) {
                guard let candidate = observation.topCandidates(1).first,
                    let range = candidate.string.range(of: phrase, options: .caseInsensitive)
                else { continue }
                let box = (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
                return CGPoint(
                    x: box.midX * CGFloat(rep.pixelsWide) / HostedViewWindow.scale,
                    y: (1 - box.midY) * CGFloat(rep.pixelsHigh) / HostedViewWindow.scale
                )
            }
        }
        return nil
    }
}

/// An item's row that can be given the item's next version while it is on screen.
@MainActor @Observable private final class VersionedRowModel {
    var message: MessageItem
    @ObservationIgnored var versionsShown = 0

    init(_ message: MessageItem) { self.message = message }
}

private struct VersionedRow: View {
    let row: VersionedRowModel
    let actions: AgentRowActions

    var body: some View {
        if let item = row.message.agent?.item {
            AgentItemRow(message: row.message, item: item, timeLabel: "14:02", actions: actions)
                .onChange(of: row.message, initial: true) { row.versionsShown += 1 }
        }
    }
}
