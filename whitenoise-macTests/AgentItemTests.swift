import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// Agent items (marmot-agents kinds 1201 and 1202): reading MDK's latest version of each item,
/// building answers and controls exactly as `marmot-agent-chat` sends them, and the transcript's
/// threads, pending presses and settles.
@MainActor
struct AgentItemTests {
    private typealias F = AgentPreviewFixtures

    /// Recorded Codex events (`fixtures/recordings/codex/expected/approval_allowed.jsonl` in
    /// marmot-agents), with their native payloads left out.
    private static let approvalAllowed = [
        #"{"harness":"codex","session":"s1","turn":"t1","item":"exec-1","seq":5,"type":"tool","state":"running","title":"Running a command","text":"/usr/bin/zsh -lc 'python3 greet.py'","body":{"kind":"command","name":"shell","command":"/usr/bin/zsh -lc 'python3 greet.py'","cwd":"/work/demo"}}"#,
        #"{"harness":"codex","session":"s1","turn":"t1","item":"approval:t1:0","seq":6,"type":"approval","state":"waiting","title":"Allow this command?","text":"/usr/bin/zsh -lc 'python3 greet.py'","body":{"subject":"exec-1","choices":[{"id":"c0","label":"Allow once","effect":"allow"},{"id":"c1","label":"Allow, and don't ask again for this command","effect":"allow"},{"id":"c2","label":"Deny and stop","effect":"deny"},{"id":"c3","label":"Deny","effect":"deny"}]}}"#,
        #"{"harness":"codex","session":"s1","turn":"t1","item":"approval:t1:0","seq":7,"type":"approval","state":"done","title":"Allow this command?","text":"Answered: Allow once","body":{"subject":"exec-1","choices":[{"id":"c0","label":"Allow once","effect":"allow"}],"answer":{"choice":"c0"}}}"#,
        #"{"harness":"codex","session":"s1","turn":"t1","item":"exec-1","seq":8,"type":"tool","state":"done","title":"Ran a command","text":"/usr/bin/zsh -lc 'python3 greet.py'","body":{"kind":"command","name":"shell","command":"/usr/bin/zsh -lc 'python3 greet.py'","cwd":"/work/demo","exit_code":0,"duration_ms":0,"output":"Hello, world\n"}}"#,
        #"{"harness":"codex","session":"s1","turn":"t1","item":"turn:t1","seq":10,"type":"turn","state":"done","title":"Finished","text":"","body":{"started_by":"user","duration_ms":9341,"usage":{"input_tokens":31085,"output_tokens":71}}}"#,
    ]

    private static func event(_ line: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
    }

    private static func items(_ records: [TimelineMessageRecordFfi]) -> [MessageItem] {
        MessageItem.timeline(
            from: TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            activeAccountIdHex: F.person
        )
    }

    private static func transcript(
        _ records: [TimelineMessageRecordFfi],
        sends: [AgentSentRequest] = [],
        senders: [String: String] = [:]
    ) -> AgentTranscript {
        AgentTranscript.build(
            displayItems: TimelineMessageDisplayItem.make(from: items(records)),
            localAccountIdHex: F.person,
            sends: { target in sends.filter { $0.targetEventIdHex == target } },
            requestSender: { id in
                sends.contains { $0.idHex == id } ? F.person : senders[id]
            }
        )
    }

    // MARK: Reading items

    /// A tool row goes from running to done in place: one row, at the first event, showing the
    /// latest version's output.
    @Test func aToolRowShowsItsLatestVersionInPlace() throws {
        let id = F.eventId(1)
        let running = Self.items([F.record(id: id, event: Self.event(Self.approvalAllowed[0]))])
        let done = Self.items([F.record(id: id, event: Self.event(Self.approvalAllowed[3]), version: 2)])

        let before = try #require(running.first?.agent?.item)
        let after = try #require(done.first?.agent?.item)
        #expect(before.state == .running)
        #expect(after.state == .done)
        #expect(after.firstEventIdHex == id)
        guard case .tool(let tool) = after.body else {
            Issue.record("not a tool")
            return
        }
        #expect(tool.kind == "command")
        #expect(tool.command == "/usr/bin/zsh -lc 'python3 greet.py'")
        #expect(tool.output == "Hello, world\n")
        #expect(tool.exit_code == 0)
        #expect(running.first != done.first, "a new version is a changed row")
    }

    @Test func eachTypeReadsItsBody() throws {
        let messages = F.messages
        func body(_ n: Int) -> AgentItemBody? { messages.first { $0.id == F.eventId(n) }?.agent?.item?.body }

        guard case .session(let session) = body(1) else { throw Failure("session") }
        #expect(session.settings?.map(\.id) == ["model", "approval_policy"])
        #expect(session.settings?.first?.options == ["gpt-6.1-sol", "gpt-6.2-sol"])
        #expect(session.settings?.last?.approve == true)
        #expect(session.actions?.map(\.id) == ["compact"])
        guard case .approval(let approval) = body(5) else { throw Failure("approval") }
        #expect(approval.choices.map(\.id) == ["c0", "c1", "c2", "c3"])
        #expect(approval.choices.map(\.effect) == ["allow", "allow", "deny", "deny"])
        guard case .tool(let edit) = body(6) else { throw Failure("edit") }
        #expect(edit.changes?.first?.path == "/work/demo/greet.py")
        guard case .plan(let plan) = body(7) else { throw Failure("plan") }
        #expect(plan.entries?.map(\.state) == ["done", "running", "pending"])
        guard case .question(let question) = body(9) else { throw Failure("question") }
        #expect(question.asksSecret)
        #expect(question.questions.first?.offered.map(\.id) == ["o0", "o1"])
        #expect(question.questions.last?.takesText == true)
        guard case .task(let task) = body(10) else { throw Failure("task") }
        #expect(task.kind == "subagent")
        guard case .notice(let notice) = body(12) else { throw Failure("notice") }
        #expect(notice.kind == "refused")
        guard case .error(let error) = body(13) else { throw Failure("error") }
        #expect(error.code == 400)
    }

    /// An unknown type or a body this app cannot read falls back to the title and plain text.
    @Test func anUnknownTypeFallsBackToTitleAndText() throws {
        let unknown = Self.items([
            F.record(id: F.eventId(1), event: ["type": "hologram", "title": "Projecting", "text": "Beep"]),
            F.record(id: F.eventId(2), event: ["type": "tool", "title": "Odd tool", "text": "x", "body": ["kind": 3]]),
        ])
        let first = try #require(unknown.first?.agent?.item)
        #expect(first.body == .unknown)
        #expect(first.title == "Projecting")
        #expect(first.text == "Beep")
        #expect(unknown.last?.agent?.item?.body == .unknown)
    }

    /// Today's Hermes plugin sends kind 1201 in an older shape MDK no longer reads as an item:
    /// the row stays, as a simple row with its plain content.
    @Test func anOldShapeItemStillShowsItsPlainContent() throws {
        let rows = Self.items([
            timelineMessage(
                id: F.eventId(1), groupIdHex: F.groupIdHex, sender: F.agent, plaintext: "Tool: terminal",
                kind: AgentItem.itemKind, recordedAt: 1)
        ])
        let row = try #require(rows.first)
        #expect(row.agent?.item == nil)
        #expect(row.agent?.isUnreadableItem == true)
        #expect(row.presentation == .agentActivity)
        #expect(row.body == "Tool: terminal")
        let transcript = Self.transcript([
            timelineMessage(
                id: F.eventId(1), groupIdHex: F.groupIdHex, sender: F.agent, plaintext: "Tool: terminal",
                kind: AgentItem.itemKind, recordedAt: 1)
        ])
        #expect(transcript.mainItems.map(\.id) == [F.eventId(1)])
    }

    /// In a group with several agents, the name is what tells their rows apart.
    @Test func anAgentsRowIsUnderItsOwnName() throws {
        func row(_ profile: ChatPeerProfile?) throws -> MessageItem {
            let record = F.record(id: F.eventId(1), event: ["type": "turn", "title": "Working"])
            return try #require(
                MessageItem.timeline(
                    from: TimelinePageFfi(messages: [record], hasMoreBefore: false, hasMoreAfter: false),
                    activeAccountIdHex: F.person, senderProfiles: profile.map { [F.agent: $0] } ?? [:]
                ).first)
        }
        let codex = ChatPeerProfile(accountIdHex: F.agent, publishedName: "Codex", pictureURL: nil)
        let renamed = ChatPeerProfile(
            accountIdHex: F.agent, publishedName: "Codex", nickname: "Release bot", pictureURL: nil)

        #expect(try row(nil).senderName == L10n.string("Agent"))
        #expect(try row(codex).senderName == "Codex")
        #expect(try row(renamed).senderName == "Release bot")
        // The contact card opens with the name the agent publishes.
        #expect(try row(renamed).publishedSenderName == "Codex")
    }

    @Test func anItemWhoseFirstEventIsMissingSaysSo() throws {
        let rows = Self.items([
            F.record(id: F.eventId(1), event: Self.event(Self.approvalAllowed[3]), version: 3, firstEventMissing: true)
        ])
        #expect(rows.first?.agent?.item?.firstEventMissing == true)
    }

    @Test func outputCutToFitIsNoted() throws {
        let rows = Self.items([
            F.record(
                id: F.eventId(1), event: Self.event(Self.approvalAllowed[3]),
                extraTags: [["cut", "output", "250000"]])
        ])
        let item = try #require(rows.first?.agent?.item)
        guard case .tool(let tool) = item.body else { throw Failure("tool") }
        #expect(item.cuts["output"] == 250_000)
        #expect(AgentItemPresentation.outputCutNote(item, tool) != nil)
    }

    /// The agent's words are ordinary chat; a remark made while it works is marked as one.
    @Test func theAgentsWordsAreChatAndCommentaryIsMarked() {
        let rows = Self.items([
            F.words(id: F.eventId(1), text: "Working on it", commentary: true),
            F.words(id: F.eventId(2), text: "Done: it printed Hello"),
            timelineMessage(
                id: F.eventId(3), groupIdHex: F.groupIdHex, sender: F.person, plaintext: "hi", recordedAt: 1),
        ])
        #expect(rows.map(\.presentation) == [.chat, .chat, .chat])
        #expect(rows[0].agent?.isCommentary == true)
        #expect(rows[1].agent?.isCommentary == false)
        #expect(rows[1].agent?.wordsTurn == "t1")
        #expect(rows[2].agent == nil, "an older agent's answers and people's messages are untouched")
    }

    // MARK: Answers and controls

    private static func details(_ request: AgentRequest) -> NSDictionary? {
        guard let json = request.tags.first(where: { $0.first == "details" })?.last else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? NSDictionary
    }

    @Test func anApprovalAnswerNamesTheAgentTheItemAndTheChoice() {
        let request = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: F.eventId(5), action: .choice("c0"), content: "Allow once")
        #expect(request.tags.first == ["p", F.agent])
        #expect(request.tags.contains(["e", F.eventId(5)]))
        #expect(request.tags.count == 3)
        #expect(Self.details(request) == ["action": "choice", "choice": "c0"])
        #expect(request.content == "Allow once")
    }

    @Test func eachControlCarriesItsDetails() {
        func make(_ action: AgentRequest.Action, target: String? = nil) -> AgentRequest {
            AgentRequest(agentAccountIdHex: F.agent, targetEventIdHex: target, action: action, content: "x")
        }
        #expect(Self.details(make(.interrupt, target: F.eventId(2))) == ["action": "interrupt"])
        #expect(make(.interrupt, target: F.eventId(2)).tags.contains(["e", F.eventId(2)]))
        #expect(Self.details(make(.newSession)) == ["action": "new_session"])
        #expect(!make(.newSession).tags.contains { $0.first == "e" })
        #expect(
            Self.details(make(.set(setting: "model", value: "gpt-6.2-sol")))
                == ["action": "set", "setting": "model", "value": "gpt-6.2-sol"])
        #expect(Self.details(make(.own("compact"))) == ["action": "own", "id": "compact"])
        #expect(
            Self.details(
                make(
                    .questions([
                        AgentQuestionReply(question: "q0", options: ["o1"], text: nil),
                        AgentQuestionReply(question: "q1", options: [], text: "hunter2"),
                    ])))
                == [
                    "action": "questions",
                    "questions": [
                        ["question": "q0", "options": ["o1"]],
                        ["question": "q1", "options": [], "text": "hunter2"],
                    ],
                ])
    }

    /// Opening another chat, say to look something up, closes this one. The answer half given here has
    /// to be there when it opens again.
    @Test func aHalfGivenAnswerSurvivesOpeningAnotherChat() async throws {
        let record = F.record(
            id: F.eventId(1),
            event: [
                "type": "question", "state": "waiting",
                "body": ["answer_via": "request", "questions": [["id": "q1", "text": "Which one?"]]],
            ])
        let item = try #require(Self.items([record]).first?.agent?.item)
        guard case .question(let question) = item.body else {
            Issue.record("expected a question")
            return
        }
        let scope = AccountScope(account: AccountItem.samples[0], runtime: FakeMarmotRuntime(accounts: []))
        let answers = {
            scope.selectConversation(groupIdHex: F.groupIdHex).agents
                .actions(memberCount: 2, isDirect: true, copyText: { _ in }).answerDrafts
        }
        answers()[item, question]["q1"] = AgentAnswerDraft(typed: "The staging one")

        scope.selectConversation(groupIdHex: "another")

        #expect(answers()[item, question]["q1"]?.typed == "The staging one")
        await scope.cancelAll()
    }

    @Test func aPressIsSentAsKind1202AndRemembered() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: runtime)
        let request = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: F.eventId(5), action: .choice("c3"), content: "Deny")

        let sent = try #require(await ledger.send(request, groupIdHex: F.groupIdHex))

        let wire = try #require(runtime.sentCustomEvents.first)
        #expect(wire.kind == 1202)
        #expect(wire.groupIdHex == F.groupIdHex)
        #expect(wire.tags == request.tags)
        #expect(wire.content == "Deny")
        #expect(!wire.clientToken.isEmpty)
        #expect(ledger.sender(ofRequest: sent.idHex) == F.person)
        #expect(ledger.sends(groupIdHex: F.groupIdHex, targetEventIdHex: F.eventId(5)) == [sent])
        #expect(ledger.failures[F.groupIdHex] == nil)
    }

    @Test func aFailedPressSaysWhy() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendCustomEventError = MarmotKitError.StorageClosed(details: "closed")
        let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: runtime)
        let request = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: nil, action: .newSession, content: "New session")

        let sent = await ledger.send(request, groupIdHex: F.groupIdHex)

        #expect(sent == nil)
        #expect(ledger.failures[F.groupIdHex] != nil)
        #expect(ledger.sent.isEmpty)
    }

    /// The await can fail after MDK durably admitted the send. The press is asked after by its
    /// token and stays pending, so pressing again never sends a second control.
    @Test func aPressAdmittedBeforeItsAwaitFailedStaysPending() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendCustomEventError = MarmotKitError.StorageClosed(details: "closed")
        runtime.localSendStatuses["token-1"] = .queued(messageIdHex: "ADMITTED")
        let ledger = AgentRequestLedger(
            accountRef: "me", accountIdHex: F.person, runtime: runtime, makeClientToken: { "token-1" })
        let request = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: nil, action: .newSession, content: "New session")

        let sent = try #require(await ledger.send(request, groupIdHex: F.groupIdHex))

        #expect(sent.idHex == "admitted")
        #expect(ledger.sends(groupIdHex: F.groupIdHex, targetEventIdHex: nil) == [sent])
        #expect(ledger.failures[F.groupIdHex] == nil)
    }

    @Test func anotherMembersPressIsAttributedOnceSeen() {
        let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: nil)
        let alice = String(repeating: "cc", count: 32)
        ledger.observe(
            .messageReceived(
                received: RuntimeMessageReceivedFfi(
                    accountIdHex: F.person, accountLabel: "me",
                    message: ReceivedMessageFfi(
                        messageIdHex: "REQ", groupIdHex: F.groupIdHex, sender: alice, senderDisplayName: nil,
                        plaintext: "Allow once", contentTokens: emptyMarkdownDocument(), kind: 1202, tags: [],
                        sticker: nil, sourceEpoch: 1, retentionSeconds: nil, retentionExpiresAt: nil,
                        recordedAt: 1, receivedAt: 1))))
        #expect(ledger.sender(ofRequest: "req") == alice)
    }

    // MARK: The transcript

    /// After a press the answer is pending until a later version of some item lists it in
    /// `settles`; then it is settled, and says who answered.
    @Test func aPressIsPendingUntilAnItemSettlesIt() throws {
        let approvalId = F.eventId(5)
        let press = AgentSentRequest(
            idHex: "f1", groupIdHex: F.groupIdHex, targetEventIdHex: approvalId, agentAccountIdHex: F.agent,
            label: "Allow once", sentAt: Date())
        let waiting = Self.transcript(
            [F.record(id: approvalId, event: Self.event(Self.approvalAllowed[1]))], sends: [press])
        let pendingRow = try #require(waiting.mainItems.first?.message.agent)
        #expect(pendingRow.requests == [AgentRequestStatus(idHex: "f1", label: "Allow once", isSettled: false)])
        #expect(waiting.waiting.map(\.firstEventIdHex) == [approvalId])

        let answered = Self.transcript(
            [F.record(id: approvalId, event: Self.event(Self.approvalAllowed[2]), version: 2, settles: ["F1"])],
            sends: [press])
        let settledRow = try #require(answered.mainItems.first?.message.agent)
        #expect(settledRow.requests.map(\.isSettled) == [true])
        #expect(settledRow.answeredBy == L10n.string("You"))
        #expect(answered.waiting.isEmpty)
    }

    @Test func anAnswerFromSomeoneElseNamesThem() {
        let alice = String(repeating: "cc", count: 32)
        let records = [
            timelineMessage(id: F.eventId(1), groupIdHex: F.groupIdHex, sender: alice, plaintext: "go", recordedAt: 1),
            F.record(id: F.eventId(5), event: Self.event(Self.approvalAllowed[2]), version: 2, settles: ["a1"]),
        ]
        let transcript = Self.transcript(records, senders: ["a1": alice])
        let name = Self.items(records).first?.senderName
        #expect(transcript.mainItems.last?.message.agent?.answeredBy == name)
    }

    /// Stop settles on the turn it stopped, which shows the press settled but names nobody as
    /// having "answered" it: only approvals and questions are answered.
    @Test func aSettledControlOnATurnNamesNoAnswerer() throws {
        let stop = AgentSentRequest(
            idHex: "s1", groupIdHex: F.groupIdHex, targetEventIdHex: F.eventId(2), agentAccountIdHex: F.agent,
            label: "Stop", sentAt: Date())
        let transcript = Self.transcript(
            [
                F.record(
                    id: F.eventId(2),
                    event: [
                        "type": "turn", "state": "failed", "title": "Failed", "turn": "t1",
                        "body": ["started_by": "user"],
                    ],
                    version: 2, settles: ["s1"])
            ],
            sends: [stop])
        let turn = try #require(transcript.mainItems.first?.message.agent)
        #expect(turn.requests.map(\.isSettled) == [true])
        #expect(turn.answeredBy == nil)
    }

    /// Running and finished turns live in the bottom activity bar rather than cluttering the
    /// transcript as bubbles, carrying day dividers forward; failed turns stay visible because
    /// they require attention.
    @Test func nonFailedTurnsStayOutOfMainChatWhileFailedTurnsRemainVisible() {
        let running = F.record(
            id: F.eventId(1),
            event: [
                "type": "turn", "state": "running", "title": "Working", "turn": "t1", "body": ["started_by": "user"],
            ],
            at: 1)
        let done = F.record(
            id: F.eventId(2),
            event: [
                "type": "turn", "state": "done", "title": "Finished", "turn": "t2", "body": ["started_by": "user"],
            ],
            at: 2)
        let failed = F.record(
            id: F.eventId(3),
            event: [
                "type": "turn", "state": "failed", "title": "Failed", "turn": "t3", "body": ["started_by": "user"],
            ],
            at: 3)
        let words = F.words(id: F.eventId(4), text: "Here is the answer", turn: "t2", at: 4)
        let rows = [
            TimelineMessageDisplayItem(message: Self.items([running])[0], dayLabel: "Yesterday"),
            TimelineMessageDisplayItem(message: Self.items([done])[0], dayLabel: nil),
            TimelineMessageDisplayItem(message: Self.items([words])[0], dayLabel: nil),
            TimelineMessageDisplayItem(message: Self.items([failed])[0], dayLabel: "Today"),
        ]
        let transcript = AgentTranscript.build(
            displayItems: rows, localAccountIdHex: F.person, sends: { _ in [] }, requestSender: { _ in nil })
        #expect(transcript.mainItems.map(\.id) == [F.eventId(4), F.eventId(3)])
        #expect(transcript.mainItems.map(\.dayLabel) == ["Yesterday", "Today"])
    }

    /// Join-time and active `session` items live in the bottom activity bar rather than cluttering
    /// the transcript as duplicate bubbles, while still carrying day dividers forward and tracking
    /// the latest session per agent.
    @Test func sessionItemsStayOutOfMainChatAndTrackLatestSession() {
        let joinSession = F.record(
            id: F.eventId(1),
            event: [
                "type": "session", "state": "done", "title": "Session",
                "body": ["harness_version": "0.175.0"],
            ],
            at: 1)
        let activeSession = F.record(
            id: F.eventId(2),
            event: [
                "type": "session", "state": "running", "title": "Session", "session": "s1",
                "body": [
                    "harness_version": "0.175.0",
                    "settings": [["id": "model", "label": "Model", "value": "gpt-6.1-sol"]],
                ],
            ],
            at: 2)
        let words = F.words(id: F.eventId(3), text: "Morning!", at: 3)
        let rows = [
            TimelineMessageDisplayItem(message: Self.items([joinSession])[0], dayLabel: "Today"),
            TimelineMessageDisplayItem(message: Self.items([activeSession])[0], dayLabel: nil),
            TimelineMessageDisplayItem(message: Self.items([words])[0], dayLabel: nil),
        ]
        let transcript = AgentTranscript.build(
            displayItems: rows, localAccountIdHex: F.person, sends: { _ in [] }, requestSender: { _ in nil })
        #expect(transcript.mainItems.map(\.id) == [F.eventId(3)])
        #expect(transcript.mainItems.map(\.dayLabel) == ["Today"])
        #expect(transcript.session?.firstEventIdHex == F.eventId(2))
        #expect(transcript.agents.first?.session?.firstEventIdHex == F.eventId(2))
        #expect(transcript.agents.first?.sessionBody?.modelValue == "gpt-6.1-sol")
    }

    /// A day's divider rides on its first row; when that row moves into a subagent's thread, the
    /// next row the main chat keeps carries it.
    @Test func aDayDividerSurvivesItsRowMovingIntoAThread() {
        let task = F.eventId(1)
        let threadRow = TimelineMessageDisplayItem(
            message: Self.items([
                F.record(
                    id: F.eventId(2), event: Self.event(Self.approvalAllowed[1]),
                    thread: TimelineThreadRefFfi(rootMessageIdHex: task, parentMessageIdHex: task))
            ])[0],
            dayLabel: "Today")
        let rows = [
            TimelineMessageDisplayItem(
                message: Self.items([
                    F.record(
                        id: task,
                        event: ["type": "task", "state": "running", "title": "Subagent", "body": ["kind": "subagent"]])
                ])[0],
                dayLabel: "Yesterday"),
            threadRow,
            TimelineMessageDisplayItem(
                message: Self.items([F.words(id: F.eventId(3), text: "done")])[0], dayLabel: nil),
        ]
        let transcript = AgentTranscript.build(
            displayItems: rows, localAccountIdHex: F.person, sends: { _ in [] }, requestSender: { _ in nil })
        #expect(transcript.mainItems.map(\.dayLabel) == ["Yesterday", "Today"])
    }

    @Test func theRunningTurnAndTheSessionAreFound() {
        let transcript = F.transcript
        #expect(transcript.runningTurn?.firstEventIdHex == F.eventId(2))
        #expect(transcript.session?.firstEventIdHex == F.eventId(1))
        #expect(transcript.hasAgentActivity)
    }

    /// A subagent's items go to its thread under its `task` row; a waiting approval in the thread
    /// is lifted onto the row so it can be answered from the main chat.
    @Test func aSubagentsItemsGoToItsThreadAndItsWaitingApprovalShowsOnTheRow() throws {
        let transcript = F.transcript
        let taskId = F.eventId(10)
        let threadApproval = F.eventId(11)
        #expect(!transcript.mainItems.contains { $0.id == threadApproval })
        #expect(transcript.threads[taskId]?.map(\.id) == [threadApproval])
        let task = try #require(transcript.mainItems.first { $0.id == taskId }?.message.agent)
        #expect(task.threadSummary?.rowCount == 1)
        #expect(task.threadSummary?.waiting.map(\.id) == [threadApproval])
        #expect(transcript.waiting.map(\.firstEventIdHex).contains(threadApproval))
    }

    /// Nothing whose `task` row is not loaded disappears: it shows in the main chat, marked.
    @Test func aThreadItemWhoseTaskIsNotLoadedStaysInTheMainChat() throws {
        let transcript = Self.transcript([
            F.record(
                id: F.eventId(11), event: Self.event(Self.approvalAllowed[1]),
                thread: TimelineThreadRefFfi(rootMessageIdHex: F.eventId(99), parentMessageIdHex: F.eventId(99)))
        ])
        let row = try #require(transcript.mainItems.first?.message.agent)
        #expect(row.isOutsideItsThread)
    }

    @Test func aNestedSubagentHasItsOwnThread() {
        let root = F.eventId(1)
        let nested = F.eventId(2)
        let task: [String: Any] = [
            "type": "task", "state": "running", "title": "Subagent", "body": ["kind": "subagent"],
        ]
        let transcript = Self.transcript([
            F.record(id: root, event: task),
            F.record(
                id: nested, event: task,
                thread: TimelineThreadRefFfi(rootMessageIdHex: root, parentMessageIdHex: root)),
            F.record(
                id: F.eventId(3), event: Self.event(Self.approvalAllowed[1]),
                thread: TimelineThreadRefFfi(rootMessageIdHex: root, parentMessageIdHex: nested)),
        ])
        #expect(transcript.mainItems.map(\.id) == [root])
        #expect(transcript.threads[root]?.map(\.id) == [nested])
        #expect(transcript.threads[nested]?.map(\.id) == [F.eventId(3)])
        let rootSummary = transcript.mainItems.first?.message.agent?.threadSummary
        #expect(rootSummary?.rowCount == 2)
        #expect(rootSummary?.waiting.map(\.id) == [F.eventId(3)])
    }

    /// Only a `task` row opens a thread, so a reply to a tool inside a subagent's thread goes to
    /// that subagent's thread (its root), not to a thread of the tool nobody can open.
    @Test func aReplyToAToolInAThreadStaysInTheSubagentsThread() {
        let task = F.eventId(1)
        let tool = F.eventId(2)
        let reply = F.eventId(3)
        let records = [
            F.record(
                id: task,
                event: ["type": "task", "state": "running", "title": "Subagent", "body": ["kind": "subagent"]]),
            F.record(
                id: tool, event: Self.event(Self.approvalAllowed[3]),
                thread: TimelineThreadRefFfi(rootMessageIdHex: task, parentMessageIdHex: task)),
            timelineMessage(
                id: reply, groupIdHex: F.groupIdHex, sender: F.person, plaintext: "why that file?", kind: 1111,
                recordedAt: 2, thread: TimelineThreadRefFfi(rootMessageIdHex: task, parentMessageIdHex: tool)),
        ]
        let transcript = Self.transcript(records)
        #expect(transcript.mainItems.map(\.id) == [task])
        #expect(transcript.threads[task]?.map(\.id) == [tool, reply])
        #expect(transcript.threads[tool] == nil)
    }

    /// A person's reply in a subagent's thread is a full transcript row there, attachments and
    /// all, even with no text: the thread draws it with the main chat's cell.
    @Test func anAttachmentOnlyReplyInAThreadKeepsItsAttachment() throws {
        let task = F.eventId(1)
        let reply = F.eventId(2)
        let transcript = Self.transcript([
            F.record(
                id: task,
                event: ["type": "task", "state": "running", "title": "Subagent", "body": ["kind": "subagent"]]),
            timelineMessage(
                id: reply, groupIdHex: F.groupIdHex, sender: F.person, plaintext: "", kind: 1111, recordedAt: 2,
                media: [mediaAttachmentReference(mediaType: "image/png", fileName: "screen.png")],
                thread: TimelineThreadRefFfi(rootMessageIdHex: task, parentMessageIdHex: task)),
        ])
        let rows = TranscriptRow.threadRows(
            transcript.threads[task] ?? [], searchMatchMessageId: nil, searchHighlight: nil,
            context: TranscriptRowContext(
                canVoteInPolls: true, showsDebugMetadata: false, isSelectionMode: false, localeIdentifier: "en",
                referenceDay: 0, isDirect: false))
        let messages = rows.compactMap { row -> MessageItem? in
            guard case .message(let item, _, _, _, _, _, _) = row else { return nil }
            return item.message
        }
        #expect(messages.map(\.id) == [reply])
        #expect(try #require(messages.first).mediaAttachments.count == 1)
    }

    /// Search and reply previews reveal a message in a thread by opening every thread around it,
    /// outermost first; a message in the main chat needs none.
    @Test func revealingAThreadMessageOpensTheThreadsAroundIt() {
        let root = F.eventId(1)
        let nested = F.eventId(2)
        let deep = F.eventId(3)
        let task: [String: Any] = [
            "type": "task", "state": "running", "title": "Subagent", "body": ["kind": "subagent"],
        ]
        let transcript = Self.transcript([
            F.record(id: root, event: task),
            F.record(
                id: nested, event: task, thread: TimelineThreadRefFfi(rootMessageIdHex: root, parentMessageIdHex: root)),
            timelineMessage(
                id: deep, groupIdHex: F.groupIdHex, sender: F.person, plaintext: "look here", kind: 1111,
                recordedAt: 3, thread: TimelineThreadRefFfi(rootMessageIdHex: root, parentMessageIdHex: nested)),
        ])
        #expect(transcript.threadPath(to: deep) == [root, nested])
        #expect(transcript.threadPath(to: nested) == [root])
        #expect(transcript.threadPath(to: root) == nil)
        // A first unread message deep in a thread draws its divider on the task row the main
        // chat shows, so opening the chat lands there instead of at the window's top.
        #expect(transcript.mainChatRow(for: deep) == root)
        #expect(transcript.mainChatRow(for: root) == root)
    }

    /// The main chat measures paging from the rows it shows. With a subagent's 39 thread rows
    /// after the last main-chat row, the reader at the main chat's foot is at the window's edge
    /// although 39 rows of the window lie past it; newer history still loads.
    @Test func paginationReachesTheEdgeAcrossHiddenThreadRows() {
        let task = F.eventId(11)
        let main = (1...10).map { F.words(id: F.eventId($0), text: "m\($0)") }
        let thread = (12...50).map {
            timelineMessage(
                id: F.eventId($0), groupIdHex: F.groupIdHex, sender: F.agent, plaintext: "t", kind: 1111,
                recordedAt: UInt64($0), thread: TimelineThreadRefFfi(rootMessageIdHex: task, parentMessageIdHex: task))
        }
        let transcript = Self.transcript(
            main + [F.record(id: task, event: ["type": "task", "state": "running", "body": ["kind": "subagent"]])]
                + thread)
        let atFoot: Set<String> = [F.eventId(9), F.eventId(10), task]

        var paging = TimelinePaginationEdgeState()
        let request = paging.nextRequest(
            visibleMessageIds: atFoot, messageIDs: transcript.mainMessageIds, hasMoreBefore: false, hasMoreAfter: true)
        #expect(request?.direction == .newer)
        #expect(transcript.mainMessageIds.count == 11)
    }

    /// With two agents in one chat, the same untargeted control sent to each is two presses: one
    /// in flight never holds back the other.
    @Test func theSameControlForTwoAgentsIsTwoPresses() {
        let other = String(repeating: "dd", count: 32)
        let toAgent = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: nil, action: .newSession, content: "New session")
        let toOther = AgentRequest(
            agentAccountIdHex: other, targetEventIdHex: nil, action: .newSession, content: "New session")
        #expect(
            AgentRequestLedger.pressKey(groupIdHex: F.groupIdHex, request: toAgent)
                != AgentRequestLedger.pressKey(groupIdHex: F.groupIdHex, request: toOther))
    }

    /// A setting sent to one agent shows on that agent's session only, not on another agent's
    /// newer session in the same chat.
    @Test func aSessionShowsOnlyItsOwnAgentsControls() {
        let other = String(repeating: "dd", count: 32)
        let session: [String: Any] = ["type": "session", "state": "running", "title": "Session", "body": [:]]
        let setting = AgentSentRequest(
            idHex: "c1", groupIdHex: F.groupIdHex, targetEventIdHex: nil, agentAccountIdHex: F.agent,
            label: "Model: gpt-6.2-sol", sentAt: Date())
        let transcript = Self.transcript(
            [
                F.record(id: F.eventId(1), event: session, sender: F.agent, at: 1),
                F.record(id: F.eventId(2), event: session, sender: other, at: 2),
            ],
            sends: [setting])
        #expect(transcript.session?.firstEventIdHex == F.eventId(2))
        #expect(transcript.mainItems.isEmpty)
        let firstAgent = transcript.agents.first { $0.agentAccountIdHex == F.agent.lowercased() }
        let otherAgent = transcript.agents.first { $0.agentAccountIdHex == other.lowercased() }
        #expect(firstAgent?.sessionRequests.map(\.idHex) == ["c1"])
        #expect(otherAgent?.sessionRequests.isEmpty == true)
    }

    /// While one answer to an approval is on its way, every other choice for it waits: a tap on
    /// Deny during an Allow never sends a conflicting second answer.
    @Test func aSecondChoiceForAnApprovalWaitsWhileTheFirstIsSending() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.customEventGateEnabled = true
        let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: runtime)
        let allow = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: F.eventId(5), action: .choice("c0"), content: "Allow once")
        let deny = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: F.eventId(5), action: .choice("c3"), content: "Deny")

        let first = Task { await ledger.send(allow, groupIdHex: F.groupIdHex) }
        await runtime.waitUntilCustomEventReached()
        #expect(ledger.isInFlight(groupIdHex: F.groupIdHex, request: deny))
        #expect(await ledger.send(deny, groupIdHex: F.groupIdHex) == nil)
        runtime.releaseCustomEventGate()
        _ = try #require(await first.value)

        #expect(runtime.sentCustomEvents.map(\.content) == ["Allow once"])
        #expect(!ledger.isInFlight(groupIdHex: F.groupIdHex, request: deny))
    }

    /// A failed send whose admission MDK can't confirm keeps its token, and the next press reuses
    /// it: if the first went out, MDK answers with that event instead of sending a second control.
    @Test func aPressWhoseAdmissionIsUnknownRetriesUnderItsToken() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendCustomEventError = MarmotKitError.StorageClosed(details: "closed")
        runtime.localSendStatusError = MarmotKitError.StorageClosed(details: "closed")
        var issued = 0
        let ledger = AgentRequestLedger(
            accountRef: "me", accountIdHex: F.person, runtime: runtime,
            makeClientToken: {
                issued += 1
                return "token-\(issued)"
            })
        let request = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: nil, action: .newSession, content: "New session")

        #expect(await ledger.send(request, groupIdHex: F.groupIdHex) == nil)
        #expect(ledger.failures[F.groupIdHex] != nil)

        runtime.sendCustomEventError = nil
        runtime.localSendStatusError = nil
        _ = try #require(await ledger.send(request, groupIdHex: F.groupIdHex))
        #expect(runtime.sentCustomEvents.map(\.clientToken) == ["token-1"])
    }

    /// An answer whose admission MDK can't confirm holds its item: a different choice waits, since
    /// the first may have gone out, and only the same answer retries, under its token.
    @Test func anUnconfirmedAnswerHoldsItsItemUntilItRetries() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendCustomEventError = MarmotKitError.StorageClosed(details: "closed")
        runtime.localSendStatusError = MarmotKitError.StorageClosed(details: "closed")
        var issued = 0
        let ledger = AgentRequestLedger(
            accountRef: "me", accountIdHex: F.person, runtime: runtime,
            makeClientToken: {
                issued += 1
                return "token-\(issued)"
            })
        let allow = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: F.eventId(5), action: .choice("c0"), content: "Allow once")
        let deny = AgentRequest(
            agentAccountIdHex: F.agent, targetEventIdHex: F.eventId(5), action: .choice("c3"), content: "Deny")

        #expect(await ledger.send(allow, groupIdHex: F.groupIdHex) == nil)
        runtime.sendCustomEventError = nil
        runtime.localSendStatusError = nil

        #expect(ledger.isInFlight(groupIdHex: F.groupIdHex, request: deny))
        #expect(!ledger.isInFlight(groupIdHex: F.groupIdHex, request: allow))
        #expect(await ledger.send(deny, groupIdHex: F.groupIdHex) == nil)
        _ = try #require(await ledger.send(allow, groupIdHex: F.groupIdHex))
        #expect(runtime.sentCustomEvents.map(\.clientToken) == ["token-1"])
        #expect(!ledger.isInFlight(groupIdHex: F.groupIdHex, request: deny))
    }

    /// A reply to a tool inside a nested subagent's thread stays in that nested thread, where the
    /// tool is, not in the outer subagent's.
    @Test func aReplyToAToolInANestedThreadStaysInIt() {
        let outer = F.eventId(1)
        let nested = F.eventId(2)
        let tool = F.eventId(3)
        let reply = F.eventId(4)
        let task: [String: Any] = [
            "type": "task", "state": "running", "title": "Subagent", "body": ["kind": "subagent"],
        ]
        let transcript = Self.transcript([
            F.record(id: outer, event: task),
            F.record(
                id: nested, event: task,
                thread: TimelineThreadRefFfi(rootMessageIdHex: outer, parentMessageIdHex: outer)),
            F.record(
                id: tool, event: Self.event(Self.approvalAllowed[3]),
                thread: TimelineThreadRefFfi(rootMessageIdHex: outer, parentMessageIdHex: nested)),
            timelineMessage(
                id: reply, groupIdHex: F.groupIdHex, sender: F.person, plaintext: "why?", kind: 1111, recordedAt: 4,
                thread: TimelineThreadRefFfi(rootMessageIdHex: outer, parentMessageIdHex: tool)),
        ])
        #expect(transcript.threads[nested]?.map(\.id) == [tool, reply])
        #expect(transcript.threads[outer]?.map(\.id) == [nested])
        #expect(transcript.threadPath(to: reply) == [outer, nested])
    }

    /// A day's first row that is dropped (a kind 1202) hands its divider to the next row shown.
    @Test func aDayDividerSurvivesADroppedRequestRow() {
        let rows = [
            TimelineMessageDisplayItem(
                message: Self.items([
                    timelineMessage(
                        id: F.eventId(1), groupIdHex: F.groupIdHex, sender: F.person, plaintext: "Stop",
                        kind: AgentItem.requestKind, recordedAt: 1)
                ])[0],
                dayLabel: "Today"),
            TimelineMessageDisplayItem(message: Self.items([F.words(id: F.eventId(2), text: "ok")])[0], dayLabel: nil),
        ]
        let transcript = AgentTranscript.build(
            displayItems: rows, localAccountIdHex: F.person, sends: { _ in [] }, requestSender: { _ in nil })
        #expect(transcript.mainItems.map(\.dayLabel) == ["Today"])
    }

    @Test func kind1202RowsAreNeverShown() {
        let transcript = Self.transcript([
            F.record(id: F.eventId(1), event: Self.event(Self.approvalAllowed[0])),
            timelineMessage(
                id: F.eventId(2), groupIdHex: F.groupIdHex, sender: F.person, plaintext: "Stop",
                kind: AgentItem.requestKind, recordedAt: 2),
        ])
        #expect(transcript.mainItems.map(\.id) == [F.eventId(1)])
    }

    @Test func aSecretIsAnsweredFromTheChatOnlyInATwoMemberDirectChat() {
        let model = AgentChatModel(groupIdHex: F.groupIdHex, ledger: nil)
        #expect(model.actions(memberCount: 2, isDirect: true, copyText: { _ in }).canAnswerSecret)
        // Two-member groups and unknown membership both fail closed.
        #expect(!model.actions(memberCount: 2, isDirect: false, copyText: { _ in }).canAnswerSecret)
        #expect(!model.actions(memberCount: nil, isDirect: true, copyText: { _ in }).canAnswerSecret)
        #expect(!model.actions(memberCount: nil, isDirect: false, copyText: { _ in }).canAnswerSecret)
        #expect(!model.actions(memberCount: 1, isDirect: true, copyText: { _ in }).canAnswerSecret)
        #expect(!model.actions(memberCount: 3, isDirect: false, copyText: { _ in }).canAnswerSecret)
        #expect(!model.actions(memberCount: 3, isDirect: true, copyText: { _ in }).canAnswerSecret)
    }

    private static func secretDetails(
        groupIdHex: String = F.groupIdHex,
        name: String = "",
        memberIds: [String]
    ) -> GroupDetailsFfi {
        var group = messageGroup()
        group.groupIdHex = groupIdHex
        group.name = name
        let members = memberIds.map { id in
            GroupMemberDetailsFfi(
                memberIdHex: id,
                account: nil,
                local: id.lowercased() == F.person.lowercased(),
                isAdmin: false,
                isSelf: id.lowercased() == F.person.lowercased(),
                npub: "npub1\(id.prefix(8))",
                displayName: nil
            )
        }
        return GroupDetailsFfi(group: group, members: members)
    }

    /// Secret answers verify the live roster before sending, bind MDK encryption to `[self, agent]`
    /// via `sendCustomEventToMembersWithClientToken`, and keep `containsSecret` local (never on the
    /// wire). Non-secret requests continue using the unrestricted custom-event API with no extra
    /// `groupDetails` read.
    @Test func secretAnswerSendsInDirectChatWithAskingAgentWithoutChangingWireFormat() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: runtime)
        let plain = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered"
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )
        #expect(secret.tags == plain.tags)
        #expect(secret.detailsJSON == plain.detailsJSON)

        let sent = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(sent.targetEventIdHex == F.eventId(5))
        #expect(runtime.groupDetailsCallCounts[F.groupIdHex] == 1)
        let secretWire = try #require(runtime.sentCustomEvents.first)
        #expect(runtime.sentCustomEvents.count == 1)
        #expect(secretWire.allowedMembers == [F.person, F.agent])
        #expect(ledger.failures[F.groupIdHex] == nil)

        // Non-secret requests do not pay for an extra group-details read or member restriction.
        let plainRuntime = FakeMarmotRuntime(accounts: [])
        let plainLedger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: plainRuntime)
        _ = try #require(await plainLedger.send(plain, groupIdHex: F.groupIdHex))
        #expect(plainRuntime.groupDetailsCallCounts[F.groupIdHex] == nil)
        #expect(plainRuntime.sentCustomEvents.first?.allowedMembers == nil)
    }

    /// Secret answers refuse to send if the asking agent was replaced by another peer (still two
    /// members), a third member joined, the chat is a named group, live membership cannot be
    /// verified, or the target agent identity is malformed.
    @Test func secretAnswerRefusesWrongAudienceOrUnknownMembership() async {
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )
        let bystander = String(repeating: "c", count: 64)
        let cases: [GroupDetailsFfi?] = [
            // Agent left and another person joined (count is still 2).
            Self.secretDetails(memberIds: [F.person, bystander]),
            // Agent left leaving only self (count is 1).
            Self.secretDetails(memberIds: [F.person]),
            // Third member joined between UI render and send.
            Self.secretDetails(memberIds: [F.person, F.agent, bystander]),
            // Named two-member group chat.
            Self.secretDetails(name: "Ops", memberIds: [F.person, F.agent]),
            // Unknown membership (groupDetails fails).
            nil,
        ]
        for details in cases {
            let runtime = FakeMarmotRuntime(accounts: [])
            if let details {
                runtime.installGroupDetails(details)
            } else {
                runtime.groupDetailsFailureGroupIds.insert(F.groupIdHex)
            }
            let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: runtime)

            let sent = await ledger.send(secret, groupIdHex: F.groupIdHex)

            #expect(sent == nil)
            #expect(runtime.sentCustomEvents.isEmpty)
            #expect(
                ledger.failures[F.groupIdHex]
                    == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))
        }

        // Malformed or self-targeted agent keys fail closed without touching MDK.
        for badAgent in ["not-hex", F.person] {
            let runtime = FakeMarmotRuntime(accounts: [])
            let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: runtime)
            let invalid = AgentRequest(
                agentAccountIdHex: badAgent,
                targetEventIdHex: F.eventId(5),
                action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
                content: "Answered",
                containsSecret: true
            )
            #expect(await ledger.send(invalid, groupIdHex: F.groupIdHex) == nil)
            #expect(runtime.groupDetailsCallCounts[F.groupIdHex] == nil)
            #expect(runtime.sentCustomEvents.isEmpty)
            #expect(
                ledger.failures[F.groupIdHex]
                    == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))
        }
    }

    /// Cancelling a secret send while the live membership check is in flight sends nothing and
    /// does not surface a spurious failure.
    @Test func cancellingSecretAnswerDuringAudienceCheckSendsNothingAndRecordsNoFailure() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        runtime.groupDetailsGateEnabled = true
        defer { runtime.releaseGroupDetailsGate() }
        let ledger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: runtime)
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        let task = Task { await ledger.send(secret, groupIdHex: F.groupIdHex) }
        #expect(await waitFor { runtime.didReachGroupDetailsGate })
        task.cancel()
        runtime.releaseGroupDetailsGate()

        #expect(await task.value == nil)
        #expect(runtime.sentCustomEvents.isEmpty)
        #expect(ledger.failures[F.groupIdHex] == nil)
    }

    /// When a third member joins or replaces the agent after `groupDetails` and MDK refuses the
    /// admitted secret answer at encryption time (`refusedNewMembers`), the ledger retracts the
    /// pending entry, surfaces the terminal-fallback message without widening the audience, blocks
    /// duplicate submissions while queued, and mints a fresh token only if membership recovers.
    @Test func secretAnswerDelayedRefusalRetractsPendingEntryAndMintsFreshTokenOnRecovery() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        runtime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-1")
        let gate = PollStepGate()
        defer { gate.releaseAll() }
        var issued = 0
        let ledger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: runtime,
            makeClientToken: {
                issued += 1
                return "token-\(issued)"
            },
            statusPollSleep: { try await gate.sleep($0) }
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        let sent = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(sent.idHex == "secret-1")
        #expect(runtime.sentCustomEvents.map(\.allowedMembers) == [[F.person, F.agent]])
        #expect(ledger.sent["secret-1"] == sent)
        // While queued in MDK, duplicate submissions for the same question are blocked.
        #expect(ledger.isInFlight(groupIdHex: F.groupIdHex, request: secret))
        #expect(await ledger.send(secret, groupIdHex: F.groupIdHex) == nil)
        #expect(runtime.sentCustomEvents.count == 1)

        #expect(await waitFor { gate.totalSleeps >= 1 })
        // MDK's engine sees an unlisted member right before encryption and refuses the send.
        runtime.localSendStatuses["token-1"] = .refusedNewMembers
        gate.releaseAll()

        #expect(await waitFor { ledger.sent["secret-1"] == nil })
        #expect(!ledger.isInFlight(groupIdHex: F.groupIdHex, request: secret))
        #expect(
            ledger.failures[F.groupIdHex]
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))
        // No automatic retry or widened member list.
        #expect(runtime.sentCustomEvents.count == 1)

        // If the extra member leaves and the user explicitly retries, a fresh token is minted.
        runtime.localSendStatuses["token-2"] = .completed(
            summary: SendSummaryFfi(published: 1, messageIds: ["secret-2"]))
        let retried = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(retried.idHex == "secret-2")
        #expect(runtime.sentCustomEvents.map(\.clientToken) == ["token-1", "token-2"])
        #expect(runtime.sentCustomEvents.map(\.allowedMembers) == [[F.person, F.agent], [F.person, F.agent]])
        #expect(ledger.failures[F.groupIdHex] == nil)
    }

    /// If the asking agent is replaced by another member between `groupDetails` and encryption,
    /// `sendCustomEventToMembersWithClientToken` restricts encryption to `[self, askingAgent]` so
    /// MDK refuses delivery (`.refusedNewMembers`), and any subsequent retry against the replaced
    /// two-member roster fails closed before admission without expanding the audience.
    @Test func secretAnswerAgentReplacementBetweenCheckAndEncryptionRefusesDeliveryAndRetry() async {
        let bystander = String(repeating: "c", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        // Simulate encryption-time refusal already settled right after admission.
        runtime.localSendStatuses["token-1"] = .refusedNewMembers
        let ledger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: runtime,
            makeClientToken: { "token-1" }
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        #expect(await ledger.send(secret, groupIdHex: F.groupIdHex) == nil)
        #expect(runtime.sentCustomEvents.map(\.allowedMembers) == [[F.person, F.agent]])
        #expect(ledger.sent.isEmpty)
        #expect(
            ledger.failures[F.groupIdHex]
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))

        // Roster now reflects the replacement peer (count still 2): retry fails closed pre-admission.
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, bystander]))
        #expect(await ledger.send(secret, groupIdHex: F.groupIdHex) == nil)
        #expect(runtime.sentCustomEvents.count == 1)
        #expect(
            ledger.failures[F.groupIdHex]
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))
    }

    /// A queued secret answer refused during convergence (`QueuedIntentRefused`) reconciles
    /// immediately on the runtime event without waiting for a poll tick, and cancels its watcher.
    @Test func secretAnswerQueuedIntentRefusalReconcilesImmediatelyOnEvent() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        runtime.localSendStatuses["token-1"] = .engineOwned(messageIdHex: "secret-1")
        let gate = PollStepGate()
        defer { gate.releaseAll() }
        let ledger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: runtime,
            makeClientToken: { "token-1" },
            statusPollSleep: { try await gate.sleep($0) }
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        let sent = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(sent.idHex == "secret-1")
        #expect(await waitFor { gate.totalSleeps >= 1 })

        // An event for a different account is ignored.
        let otherAccount = String(repeating: "dd", count: 32)
        runtime.localSendStatuses["token-1"] = .refusedNewMembers
        ledger.observe(
            .groupEvent(
                accountIdHex: otherAccount,
                accountLabel: "other",
                groupIdHex: F.groupIdHex,
                event: .queuedIntentRefused(
                    intentIdHex: "intent-1",
                    intentKind: "app_message",
                    reason: "app_message_new_members",
                    artifact: nil,
                    sizeClass: nil
                )
            )
        )
        #expect(ledger.sent["secret-1"] != nil)

        // The matching account's refusal event reconciles immediately and cancels the poll watcher.
        ledger.observe(
            .groupEvent(
                accountIdHex: F.person,
                accountLabel: "me",
                groupIdHex: F.groupIdHex,
                event: .queuedIntentRefused(
                    intentIdHex: "intent-1",
                    intentKind: "app_message",
                    reason: "app_message_new_members",
                    artifact: nil,
                    sizeClass: nil
                )
            )
        )
        #expect(ledger.sent["secret-1"] == nil)
        #expect(
            ledger.failures[F.groupIdHex]
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))
        #expect(await waitFor { gate.totalCancellations == 1 })
    }

    /// Three consecutive transient `StorageBusy` status reads pause the poll loop (keeping polling
    /// bounded with backoff) without discarding the tracked secret send, so duplicate submission
    /// prevention holds and a subsequent `queuedIntentRefused` or `groupStateUpdated` event still
    /// reconciles `.refusedNewMembers` (or resumes polling once the database recovers).
    @Test func secretAnswerRetainsTrackingAfterTransientStatusErrorsAndReconcilesOnEvent() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        runtime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-1")
        let gate = PollStepGate()
        defer { gate.releaseAll() }
        var issued = 0
        let ledger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: runtime,
            makeClientToken: {
                issued += 1
                return "token-\(issued)"
            },
            statusPollSleep: { try await gate.sleep($0) }
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        let sent = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(sent.idHex == "secret-1")
        runtime.localSendStatusError = MarmotKitError.StorageBusy(details: "busy")

        // Drive three consecutive transient StorageBusy status reads.
        for step in 1...3 {
            #expect(await waitFor { gate.totalSleeps >= step })
            gate.releaseAll()
        }
        // Let the task finish its 3rd iteration and exit without scheduling a 4th poll.
        await Task.yield()
        await Task.yield()
        #expect(gate.totalSleeps == 3)
        let durations = gate.recordedDurations
        #expect(durations.count == 3)
        #expect(durations[1] > durations[0])
        #expect(durations[2] >= durations[1])

        // Tracking is still retained: duplicate submission remains blocked and sent entry stays.
        #expect(ledger.sent["secret-1"] == sent)
        #expect(ledger.isInFlight(groupIdHex: F.groupIdHex, request: secret))
        #expect(await ledger.send(secret, groupIdHex: F.groupIdHex) == nil)
        #expect(runtime.sentCustomEvents.count == 1)

        // Once SQLite clears and MDK emits queuedIntentRefused, event-driven recovery reconciles it.
        runtime.localSendStatusError = nil
        runtime.localSendStatuses["token-1"] = .refusedNewMembers
        ledger.observe(
            .groupEvent(
                accountIdHex: F.person,
                accountLabel: "me",
                groupIdHex: F.groupIdHex,
                event: .queuedIntentRefused(
                    intentIdHex: "intent-busy-1",
                    intentKind: "app_message",
                    reason: "app_message_new_members",
                    artifact: nil,
                    sizeClass: nil
                )
            )
        )
        #expect(ledger.sent["secret-1"] == nil)
        #expect(!ledger.isInFlight(groupIdHex: F.groupIdHex, request: secret))
        #expect(
            ledger.failures[F.groupIdHex]
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))

        // If a later event sees `.engineOwned` after transient errors paused polling, polling resumes
        // and catches a subsequent no-event `.refusedNewMembers` transition.
        let gate2 = PollStepGate()
        defer { gate2.releaseAll() }
        let resumeRuntime = FakeMarmotRuntime(accounts: [])
        resumeRuntime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        resumeRuntime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-resume")
        let resumeLedger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: resumeRuntime,
            makeClientToken: { "token-1" },
            statusPollSleep: { try await gate2.sleep($0) }
        )
        _ = try #require(await resumeLedger.send(secret, groupIdHex: F.groupIdHex))
        resumeRuntime.localSendStatusError = MarmotKitError.StorageBusy(details: "busy")
        for step in 1...3 {
            #expect(await waitFor { gate2.totalSleeps >= step })
            gate2.releaseAll()
        }
        await Task.yield()
        await Task.yield()
        #expect(gate2.totalSleeps == 3)

        resumeRuntime.localSendStatusError = nil
        resumeRuntime.localSendStatuses["token-1"] = .engineOwned(messageIdHex: "secret-resume")
        resumeLedger.observe(
            .groupStateUpdated(accountIdHex: F.person, accountLabel: "me", groupIdHex: F.groupIdHex)
        )
        #expect(await waitFor { gate2.totalSleeps >= 4 })
        resumeRuntime.localSendStatuses["token-1"] = .refusedNewMembers
        gate2.releaseAll()

        #expect(await waitFor { resumeLedger.sent["secret-resume"] == nil })
        #expect(
            resumeLedger.failures[F.groupIdHex]
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))
    }

    /// Account teardown (`stop()`) clears secret-send tracking retained after transient status
    /// errors, and terminal status errors (such as `GroupRemoved`) stop both polling and tracking.
    @Test func secretAnswerTransientErrorTrackingClearsOnAccountStopAndTerminalErrors() async throws {
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        // 1. Account stop() clears retained tracking after polling paused on StorageBusy.
        let stopRuntime = FakeMarmotRuntime(accounts: [])
        stopRuntime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        stopRuntime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-stop")
        let stopGate = PollStepGate()
        defer { stopGate.releaseAll() }
        let stopLedger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: stopRuntime,
            makeClientToken: { "token-1" },
            statusPollSleep: { try await stopGate.sleep($0) }
        )
        _ = try #require(await stopLedger.send(secret, groupIdHex: F.groupIdHex))
        stopRuntime.localSendStatusError = MarmotKitError.StorageBusy(details: "busy")
        for step in 1...3 {
            #expect(await waitFor { stopGate.totalSleeps >= step })
            stopGate.releaseAll()
        }
        await Task.yield()
        await Task.yield()
        #expect(stopLedger.isInFlight(groupIdHex: F.groupIdHex, request: secret))

        stopLedger.stop()
        #expect(!stopLedger.isInFlight(groupIdHex: F.groupIdHex, request: secret))
        stopRuntime.localSendStatusError = nil
        stopRuntime.localSendStatuses["token-1"] = .refusedNewMembers
        stopLedger.observe(
            .groupEvent(
                accountIdHex: F.person,
                accountLabel: "me",
                groupIdHex: F.groupIdHex,
                event: .queuedIntentRefused(
                    intentIdHex: "intent-after-stop",
                    intentKind: "app_message",
                    reason: "app_message_new_members",
                    artifact: nil,
                    sizeClass: nil
                )
            )
        )
        #expect(stopLedger.failures[F.groupIdHex] == nil)

        // 2. Terminal GroupRemoved stops both polling and tracking immediately.
        let termRuntime = FakeMarmotRuntime(accounts: [])
        termRuntime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        termRuntime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-term")
        let termGate = PollStepGate()
        defer { termGate.releaseAll() }
        let termLedger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: termRuntime,
            makeClientToken: { "token-1" },
            statusPollSleep: { try await termGate.sleep($0) }
        )
        _ = try #require(await termLedger.send(secret, groupIdHex: F.groupIdHex))
        #expect(await waitFor { termGate.totalSleeps >= 1 })
        termRuntime.localSendStatusError = MarmotKitError.GroupRemoved(groupIdHex: F.groupIdHex)
        termGate.releaseAll()

        #expect(await waitFor { !termLedger.isInFlight(groupIdHex: F.groupIdHex, request: secret) })
        #expect(termGate.totalSleeps == 1)
    }

    /// A secret answer whose send call fails after MDK refused it for new members surfaces the
    /// audience-refusal copy, discards the dead token, and mints a fresh token on a later retry.
    @Test func secretAnswerErrorWithRefusedNewMembersStatusDiscardsTokenAndShowsAudienceCopy() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        runtime.sendCustomEventError = MarmotKitError.StorageClosed(details: "interrupted")
        runtime.localSendStatuses["token-1"] = .refusedNewMembers
        var issued = 0
        let ledger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: runtime,
            makeClientToken: {
                issued += 1
                return "token-\(issued)"
            }
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        #expect(await ledger.send(secret, groupIdHex: F.groupIdHex) == nil)
        #expect(ledger.sent.isEmpty)
        #expect(
            ledger.failures[F.groupIdHex]
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))

        // The refused token is final: a subsequent retry uses a new client token.
        runtime.sendCustomEventError = nil
        runtime.localSendStatuses["token-2"] = .completed(
            summary: SendSummaryFfi(published: 1, messageIds: ["secret-2"]))
        let sent = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(sent.idHex == "secret-2")
        #expect(runtime.sentCustomEvents.map(\.clientToken) == ["token-2"])
    }

    /// An unconfirmed secret send reuses its client token (and exact allowed members) when admission
    /// is still unknown, preventing duplicates, but mints a fresh token if the earlier token settled
    /// to `refusedNewMembers` before the retry.
    @Test func unconfirmedSecretAnswerPreservesTokenIdempotencyAndRotatesRefusedToken() async throws {
        // Case 1: admission stays unknown -> retry reuses token-1 with identical allowedMembers.
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        runtime.sendCustomEventError = MarmotKitError.StorageClosed(details: "interrupted")
        runtime.localSendStatusError = MarmotKitError.StorageClosed(details: "busy")
        var issued = 0
        let ledger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: runtime,
            makeClientToken: {
                issued += 1
                return "token-\(issued)"
            }
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        #expect(await ledger.send(secret, groupIdHex: F.groupIdHex) == nil)
        runtime.sendCustomEventError = nil
        runtime.localSendStatusError = nil
        _ = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(runtime.sentCustomEvents.map(\.clientToken) == ["token-1"])
        #expect(runtime.sentCustomEvents.map(\.allowedMembers) == [[F.person, F.agent]])

        // Case 2: unconfirmed token actually settled to refusedNewMembers -> retry mints token-2.
        let refusedRuntime = FakeMarmotRuntime(accounts: [])
        refusedRuntime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        refusedRuntime.sendCustomEventError = MarmotKitError.StorageClosed(details: "interrupted")
        refusedRuntime.localSendStatusError = MarmotKitError.StorageClosed(details: "busy")
        var issued2 = 0
        let refusedLedger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: refusedRuntime,
            makeClientToken: {
                issued2 += 1
                return "token-\(issued2)"
            }
        )
        #expect(await refusedLedger.send(secret, groupIdHex: F.groupIdHex) == nil)
        refusedRuntime.sendCustomEventError = nil
        refusedRuntime.localSendStatusError = nil
        refusedRuntime.localSendStatuses["token-1"] = .refusedNewMembers
        _ = try #require(await refusedLedger.send(secret, groupIdHex: F.groupIdHex))
        #expect(refusedRuntime.sentCustomEvents.map(\.clientToken) == ["token-2"])
    }

    /// Successful secret-answer delivery transitions cleanly from `.queued` to `.completed`, keeps
    /// the sent entry pending agent settlement, clears `isInFlight`, and stops polling.
    @Test func secretAnswerSuccessfulDeliveryKeepsSentEntryAndStopsWatching() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        runtime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-1")
        let gate = PollStepGate()
        defer { gate.releaseAll() }
        let ledger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: runtime,
            makeClientToken: { "token-1" },
            statusPollSleep: { try await gate.sleep($0) }
        )
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        let sent = try #require(await ledger.send(secret, groupIdHex: F.groupIdHex))
        #expect(ledger.isInFlight(groupIdHex: F.groupIdHex, request: secret))
        #expect(await waitFor { gate.totalSleeps >= 1 })

        runtime.localSendStatuses["token-1"] = .completed(
            summary: SendSummaryFfi(published: 1, messageIds: ["secret-1"]))
        gate.releaseAll()

        #expect(await waitFor { !ledger.isInFlight(groupIdHex: F.groupIdHex, request: secret) })
        #expect(ledger.sent["secret-1"] == sent)
        #expect(ledger.failures[F.groupIdHex] == nil)
        #expect(gate.totalSleeps == 1)
    }

    /// Stopping the ledger (account switch or sign-out) cancels both an in-flight UI-submitted
    /// secret send and any active status watcher, while switching conversations within the same
    /// account preserves refusal tracking isolated to the originating chat.
    @Test func secretAnswerLifecycleHandlesAccountStopAndConversationSwitch() async throws {
        // 1. Account switch / sign-out cancels an in-flight submit before it reaches MDK send.
        let stopRuntime = FakeMarmotRuntime(accounts: [])
        stopRuntime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        stopRuntime.groupDetailsGateEnabled = true
        defer { stopRuntime.releaseGroupDetailsGate() }
        let stopLedger = AgentRequestLedger(accountRef: "me", accountIdHex: F.person, runtime: stopRuntime)
        let chatModel = AgentChatModel(groupIdHex: F.groupIdHex, ledger: stopLedger)
        let actions = chatModel.actions(memberCount: 2, isDirect: true, copyText: { _ in })
        let secret = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: F.eventId(5),
            action: .questions([AgentQuestionReply(question: "q0", options: [], text: "top-secret")]),
            content: "Answered",
            containsSecret: true
        )

        actions.send(secret)
        #expect(await waitFor { stopRuntime.didReachGroupDetailsGate })
        stopLedger.stop()
        stopRuntime.releaseGroupDetailsGate()
        #expect(await waitFor { !stopLedger.isInFlight(groupIdHex: F.groupIdHex, request: secret) })
        #expect(stopRuntime.sentCustomEvents.isEmpty)
        #expect(stopLedger.failures[F.groupIdHex] == nil)

        // 2. Stopping the ledger while a secret send is queued cancels the status watcher cleanly.
        let watchRuntime = FakeMarmotRuntime(accounts: [])
        watchRuntime.installGroupDetails(Self.secretDetails(memberIds: [F.person, F.agent]))
        watchRuntime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-1")
        let watchGate = PollStepGate()
        defer { watchGate.releaseAll() }
        let watchLedger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: watchRuntime,
            makeClientToken: { "token-1" },
            statusPollSleep: { try await watchGate.sleep($0) }
        )
        _ = try #require(await watchLedger.send(secret, groupIdHex: F.groupIdHex))
        #expect(await waitFor { watchGate.totalSleeps >= 1 })
        watchLedger.stop()
        watchRuntime.localSendStatuses["token-1"] = .refusedNewMembers
        #expect(await waitFor { watchGate.totalCancellations == 1 })
        #expect(watchLedger.failures[F.groupIdHex] == nil)

        // 3. Switching conversations within the same account preserves refusal tracking for chat A
        //    without leaking failure state to chat B.
        let chatA = F.groupIdHex
        let chatB = String(repeating: "b2", count: 32)
        let convRuntime = FakeMarmotRuntime(accounts: [])
        convRuntime.installGroupDetails(Self.secretDetails(groupIdHex: chatA, memberIds: [F.person, F.agent]))
        convRuntime.localSendStatuses["token-1"] = .queued(messageIdHex: "secret-a")
        let convGate = PollStepGate()
        defer { convGate.releaseAll() }
        let convLedger = AgentRequestLedger(
            accountRef: "me",
            accountIdHex: F.person,
            runtime: convRuntime,
            makeClientToken: { "token-1" },
            statusPollSleep: { try await convGate.sleep($0) }
        )
        let modelA = AgentChatModel(groupIdHex: chatA, ledger: convLedger)
        let modelB = AgentChatModel(groupIdHex: chatB, ledger: convLedger)

        _ = try #require(await convLedger.send(secret, groupIdHex: chatA))
        #expect(await waitFor { convGate.totalSleeps >= 1 })
        modelA.leavePane()

        convRuntime.localSendStatuses["token-1"] = .refusedNewMembers
        convGate.releaseAll()

        #expect(await waitFor { convLedger.sent["secret-a"] == nil })
        #expect(
            modelA.failure
                == L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."))
        #expect(modelB.failure == nil)
    }

    /// The pane's view and its scroll request change together, so the table made for a new view
    /// never applies the last one's: a thread opens at its newest row, Back returns to the row it
    /// left from, and leaving the pane forgets both.
    @Test func threadsOpenAndCloseInOrderEachWithItsOwnScroll() {
        let model = AgentChatModel(groupIdHex: F.groupIdHex, ledger: nil)
        model.openThread("a")
        #expect(model.scrollRequest?.target == .bottom)
        model.openThread("b")
        #expect(model.threadPath == ["a", "b"])
        model.closeThread()
        #expect(model.threadPath == ["a"])
        #expect(model.scrollRequest?.target == .center(id: "b"))
        model.openThread("b")
        model.openThread("a")
        #expect(model.threadPath == ["a"])
        model.closeThread()
        #expect(model.threadPath.isEmpty)
        #expect(model.scrollRequest?.target == .center(id: "a"))
        model.scroll(TranscriptScrollRequest(target: .center(id: "m")), inThreads: ["a"])
        #expect(model.threadPath == ["a"])
        #expect(model.scrollRequest?.target == .center(id: "m"))
        model.leavePane()
        #expect(model.threadPath.isEmpty)
        #expect(model.scrollRequest == nil)
    }

    @Test func aFinishedTurnSaysHowItEndedAndWhatItUsed() throws {
        let rows = Self.items([F.record(id: F.eventId(1), event: Self.event(Self.approvalAllowed[4]))])
        let item = try #require(rows.first?.agent?.item)
        guard case .turn(let turn) = item.body else { throw Failure("turn") }
        let summary = try #require(AgentItemPresentation.turnSummary(item: item, turn: turn))
        #expect(summary.contains(L10n.string("Finished")))
        #expect(turn.usage?.input_tokens == 31085)
    }

    // MARK: v0.1.0-rc.1 additions and contract rules

    @Test func sessionBodyDecodesV010FieldsAndStaysResilientToUnknownValues() throws {
        let rich = Self.items([
            F.record(
                id: F.eventId(1),
                event: [
                    "type": "session", "state": "running", "title": "Session",
                    "body": [
                        "harness_version": "0.170.0",
                        "title": "Refactor parser",
                        "label": "studio-mac",
                        "owner": F.person,
                        "rights": ["prompt": "everyone", "approve": [F.person]],
                        "capabilities": ["interrupt": false, "mid_turn": "restart", "files_in": "any"],
                        "context": ["used": 120_000, "size": 200_000],
                        "settings": [
                            ["id": "model", "label": "Model", "value": "claude-opus", "options": ["claude-opus"]],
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
                ])
        ])
        guard case .session(let session) = try #require(rich.first?.agent?.item).body else {
            throw Failure("session")
        }
        #expect(session.title == "Refactor parser")
        #expect(session.label == "studio-mac")
        #expect(session.owner == F.person)
        #expect(session.rights?.prompt == .everyone)
        #expect(session.rights?.approve == .members([F.person]))
        #expect(session.capabilities?.interrupt == false)
        #expect(session.capabilities?.canInterrupt == false)
        #expect(session.capabilities?.mid_turn == "restart")
        #expect(session.capabilities?.files_in == "any")
        #expect(session.context?.used == 120_000)
        #expect(session.context?.size == 200_000)
        #expect(session.context?.fillPercent == 60)
        #expect(session.modelValue == "claude-opus")
        #expect(session.standardSettings.map(\.id) == ["model"])
        #expect(session.permissionSettings.map(\.id) == ["prompt", "approve"])

        // Unexpected shapes in optional v0.1.0 subfields must not degrade the whole session item.
        let tolerant = Self.items([
            F.record(
                id: F.eventId(2),
                event: [
                    "type": "session", "state": "done", "title": "Session",
                    "body": [
                        "harness_version": "1.0.0",
                        "rights": ["prompt": 42],
                        "context": "not-an-object",
                        "capabilities": ["mid_turn": "future_mode"],
                    ],
                ])
        ])
        guard case .session(let fallback) = try #require(tolerant.first?.agent?.item).body else {
            throw Failure("tolerant session")
        }
        #expect(fallback.harness_version == "1.0.0")
        #expect(fallback.rights?.prompt == .unknown)
        #expect(fallback.context == nil)
        #expect(fallback.capabilities?.canInterrupt == true)
    }

    @Test func livenessStatusNoticeComputesRunningStaleAndStoppedAndStaysOutOfMainChat() throws {
        let base: UInt64 = 1_800_000_000
        let running = AgentLiveness(status: "running", updated_at: base, heartbeat_secs: 900)
        #expect(running.effectiveState(at: Date(timeIntervalSince1970: TimeInterval(base + 600))) == .running)
        #expect(running.effectiveState(at: Date(timeIntervalSince1970: TimeInterval(base + 1_020))) == .running)
        #expect(running.effectiveState(at: Date(timeIntervalSince1970: TimeInterval(base + 1_021))) == .stale)

        let stopped = AgentLiveness(status: "stopped", updated_at: base, heartbeat_secs: 900)
        #expect(stopped.effectiveState(at: Date(timeIntervalSince1970: TimeInterval(base + 10))) == .stopped)

        let statusRecord = F.record(
            id: F.eventId(1),
            event: [
                "type": "notice", "state": "done", "title": "Agent status", "text": "Running",
                "body": [
                    "kind": "status",
                    "liveness": ["status": "running", "updated_at": base, "heartbeat_secs": 900],
                ],
            ],
            at: base
        )
        let rows = [
            TimelineMessageDisplayItem(message: Self.items([statusRecord])[0], dayLabel: "Today"),
            TimelineMessageDisplayItem(
                message: Self.items([F.words(id: F.eventId(2), text: "Ready")])[0], dayLabel: nil),
        ]
        let transcript = AgentTranscript.build(
            displayItems: rows, localAccountIdHex: F.person, sends: { _ in [] }, requestSender: { _ in nil })
        #expect(transcript.livenessNotice?.firstEventIdHex == F.eventId(1))
        #expect(transcript.agents.first?.liveness == running)
        #expect(transcript.mainItems.map(\.id) == [F.eventId(2)])
        #expect(transcript.mainItems.first?.dayLabel == "Today")
    }

    @Test func kind9WordsSettleRequestsAndRejectRepeatedSingleTags() throws {
        let press = AgentSentRequest(
            idHex: "req-words", groupIdHex: F.groupIdHex, targetEventIdHex: F.eventId(1),
            agentAccountIdHex: F.agent, label: "New session", sentAt: Date())
        let sessionRecord = F.record(
            id: F.eventId(1), event: ["type": "session", "state": "running", "title": "Session", "body": [:]])
        let wordsRecord = F.words(
            id: F.eventId(2), text: "Started a fresh session.", settles: ["REQ-WORDS"])
        let transcript = Self.transcript([sessionRecord, wordsRecord], sends: [press])
        #expect(transcript.mainItems.map(\.id) == [F.eventId(2)])
        #expect(transcript.agents.first?.sessionRequests.map(\.isSettled) == [true])
        #expect(transcript.agents.first?.hasPendingSessionRequests == false)

        // Spec §Common rules: repeated `turn` or `phase` on kind 9 ignores both copies.
        let repeated = Self.items([
            F.words(
                id: F.eventId(3),
                text: "Normal text",
                turn: "t1",
                commentary: true,
                extraTags: [["turn", "t2"], ["phase", "final"]]
            )
        ])
        let context = repeated.first?.agent
        #expect(context?.wordsTurn == nil)
        #expect(context?.isCommentary != true)
    }

    @Test func settlesOnlyAppliesWhenFromTheTargetAgent() throws {
        let otherAgent = String(repeating: "dd", count: 32)
        let approvalId = F.eventId(5)
        let press = AgentSentRequest(
            idHex: "req-1", groupIdHex: F.groupIdHex, targetEventIdHex: approvalId,
            agentAccountIdHex: F.agent, label: "Allow once", sentAt: Date())

        // A forged/unrelated `settles` from another member MUST NOT settle a request for `F.agent`.
        let forged = Self.transcript(
            [
                F.record(id: approvalId, event: Self.event(Self.approvalAllowed[1]), sender: F.agent),
                F.record(
                    id: F.eventId(6),
                    event: ["type": "notice", "state": "done", "title": "Notice", "body": ["kind": "warning"]],
                    sender: otherAgent,
                    settles: ["req-1"]),
            ],
            sends: [press]
        )
        let pendingRow = try #require(forged.mainItems.first?.message.agent)
        #expect(pendingRow.requests.map(\.isSettled) == [false])

        // Once `F.agent` itself names `req-1` in `settles`, it settles.
        let genuine = Self.transcript(
            [
                F.record(
                    id: approvalId, event: Self.event(Self.approvalAllowed[2]), version: 2,
                    sender: F.agent, settles: ["req-1"])
            ],
            sends: [press]
        )
        let settledRow = try #require(genuine.mainItems.first?.message.agent)
        #expect(settledRow.requests.map(\.isSettled) == [true])
    }

    @Test func finishedNewerTurnClearsEarlierStuckRunningTurn() {
        let transcript = Self.transcript([
            F.record(
                id: F.eventId(1),
                event: [
                    "type": "turn", "state": "running", "title": "Working", "turn": "t1",
                    "body": ["started_by": "user"],
                ],
                at: 1),
            F.record(
                id: F.eventId(2),
                event: [
                    "type": "turn", "state": "done", "title": "Finished", "turn": "t2", "body": ["started_by": "user"],
                ],
                at: 2),
        ])
        #expect(transcript.runningTurn == nil)
        #expect(transcript.agents.first?.runningTurn == nil)
    }

    @Test func multiAgentGroupTracksPerAgentSessionsTurnsAndCapabilities() throws {
        let other = String(repeating: "dd", count: 32)
        let transcript = Self.transcript([
            F.record(
                id: F.eventId(1),
                event: [
                    "type": "session", "state": "running", "title": "Codex",
                    "body": ["capabilities": ["interrupt": true, "mid_turn": "fold"]],
                ],
                sender: F.agent, at: 1),
            F.record(
                id: F.eventId(2),
                event: [
                    "type": "session", "state": "running", "title": "Hermes",
                    "body": ["capabilities": ["interrupt": false, "mid_turn": "restart"]],
                ],
                sender: other, at: 2),
            F.record(
                id: F.eventId(3),
                event: [
                    "type": "turn", "state": "running", "title": "Working", "turn": "t2",
                    "body": ["started_by": "user"],
                ],
                sender: other, at: 3),
        ])
        #expect(transcript.agents.count == 2)
        #expect(transcript.uninterruptibleAgents == [other])
        let otherParticipant = try #require(transcript.agents.first { $0.agentAccountIdHex == other })
        #expect(otherParticipant.runningTurn?.firstEventIdHex == F.eventId(3))
        #expect(otherParticipant.canInterrupt == false)
    }

    @Test func startedByAndTurnGroupingLinkMessagesAndRightsHintsInWindow() throws {
        let promptId = F.eventId(1)
        let sessionId = F.eventId(2)
        let turnId = F.eventId(3)
        let wordsId = F.eventId(4)
        let approvalId = F.eventId(5)
        let transcript = Self.transcript([
            timelineMessage(
                id: promptId, groupIdHex: F.groupIdHex, sender: F.person, plaintext: "Please fix greet.py",
                recordedAt: 1),
            F.record(
                id: sessionId,
                event: [
                    "type": "session", "state": "running", "title": "Session",
                    "body": ["rights": ["prompt": "everyone", "approve": [F.person]]],
                ],
                at: 2),
            F.record(
                id: turnId,
                event: [
                    "type": "turn", "state": "failed", "title": "Failed", "turn": "t1",
                    "body": ["started_by": "user"],
                ],
                at: 3,
                startedByMessageIdHex: promptId),
            F.words(id: wordsId, text: "Checking greet.py now.", turn: "t1", commentary: true, at: 4),
            F.record(
                id: approvalId,
                event: Self.event(Self.approvalAllowed[1]),
                at: 5),
        ])

        let turnRow = try #require(transcript.mainItems.first { $0.id == turnId }?.message.agent)
        #expect(turnRow.startedByPreview?.targetMessageId == promptId)
        #expect(turnRow.startedByPreview?.body == "Please fix greet.py")

        let wordsRow = try #require(transcript.mainItems.first { $0.id == wordsId }?.message.agent)
        #expect(wordsRow.wordsTurn == "t1")

        let approvalRow = try #require(transcript.mainItems.first { $0.id == approvalId }?.message.agent)
        #expect(approvalRow.waitingForText == String(format: L10n.string("Waiting for %@"), L10n.string("You")))
    }

    @Test func slashCommandQueryActivatesAtLeadingTokenAndRanksMatches() throws {
        // Active at "/" and while typing the command name before whitespace.
        let bare = try #require(AgentSlashCommandQuery.active(in: "/", upTo: "/".endIndex))
        #expect(bare.query == "")
        #expect(bare.followedByWhitespace == false)

        let partial = try #require(AgentSlashCommandQuery.active(in: "/rev", upTo: "/rev".endIndex))
        #expect(partial.query == "rev")
        #expect(String("/rev"[partial.tokenRange]) == "/rev")

        // Closes once a space starts command arguments, and never fires on non-leading "/".
        #expect(AgentSlashCommandQuery.active(in: "/review file.swift", upTo: "/review file.swift".endIndex) == nil)
        #expect(AgentSlashCommandQuery.active(in: "see /review", upTo: "see /review".endIndex) == nil)

        // Mid-token edit preserves following space without inserting a duplicate.
        let midDraft = "/rev src/app.swift"
        let midCaret = midDraft.index(midDraft.startIndex, offsetBy: 4)
        let midSession = try #require(AgentSlashCommandQuery.active(in: midDraft, upTo: midCaret))
        #expect(midSession.query == "rev")
        #expect(midSession.followedByWhitespace == true)

        let candidates = [
            AgentSlashCommandCandidate(
                id: "1", command: AgentCommand(name: "clear", description: "Clear history", hint: ""), agentName: nil),
            AgentSlashCommandCandidate(
                id: "2", command: AgentCommand(name: "compact", description: "Compact context", hint: ""),
                agentName: nil),
            AgentSlashCommandCandidate(
                id: "3", command: AgentCommand(name: "review", description: "Review local diff", hint: "[path]"),
                agentName: nil),
            AgentSlashCommandCandidate(
                id: "4", command: AgentCommand(name: "uncompact", description: "Expand context", hint: ""),
                agentName: nil),
        ]
        #expect(AgentSlashCommandQuery.filter(candidates, matching: "").count == 4)
        #expect(
            AgentSlashCommandQuery.filter(candidates, matching: "comp").map(\.command.name)
                == ["compact", "uncompact"])
        #expect(
            AgentSlashCommandQuery.filter(candidates, matching: "diff").map(\.command.name)
                == ["review"])
        #expect(
            candidates[2].insertion(isDirectChat: true, followedByWhitespace: false)
                == AgentSlashCommandInsertion(text: "/review ", mention: nil))
        #expect(
            candidates[2].insertion(isDirectChat: true, followedByWhitespace: true)
                == AgentSlashCommandInsertion(text: "/review", mention: nil))
    }

    /// Untargeted session controls (`set`, `new_session`, `own`) keep independent press slots in
    /// `AgentRequestLedger`: an unconfirmed setting never locks out New Session or another setting.
    @MainActor
    @Test func unconfirmedSessionControlDoesNotLockOutOtherSessionControls() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendCustomEventError = MarmotKitError.StorageClosed(details: "interrupted")
        runtime.localSendStatusError = MarmotKitError.StorageClosed(details: "db busy")
        let ledger = AgentRequestLedger(accountRef: "acc", accountIdHex: F.person, runtime: runtime)

        let modelSet = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: nil,
            action: .set(setting: "model", value: "gpt-6.2-sol"),
            content: "Model: gpt-6.2-sol"
        )
        let newSession = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: nil,
            action: .newSession,
            content: "New session"
        )
        let otherSet = AgentRequest(
            agentAccountIdHex: F.agent,
            targetEventIdHex: nil,
            action: .set(setting: "prompt", value: "everyone"),
            content: "Who may prompt: Everyone"
        )

        #expect(await ledger.send(modelSet, groupIdHex: F.groupIdHex) == nil)
        #expect(!ledger.isInFlight(groupIdHex: F.groupIdHex, request: newSession))
        #expect(!ledger.isInFlight(groupIdHex: F.groupIdHex, request: otherSet))

        // Once the network recovers, New Session sends independently without retrying the failed setting.
        runtime.sendCustomEventError = nil
        runtime.localSendStatusError = nil
        let sent = await ledger.send(newSession, groupIdHex: F.groupIdHex)
        #expect(sent != nil)
    }

    /// Selecting an idle agent in a multi-agent chat never falls back to another running agent's
    /// turn, session, or liveness.
    @Test func activityBarSelectionNeverMixesTwoAgents() throws {
        let agentA = F.agent
        let agentB = String(repeating: "dd", count: 32)
        let transcript = Self.transcript([
            F.record(
                id: F.eventId(1),
                event: [
                    "type": "session", "state": "running", "title": "Codex",
                    "body": ["settings": [["id": "model", "label": "Model", "value": "gpt-6.1-sol"]]],
                ],
                sender: agentA, at: 1),
            F.record(
                id: F.eventId(2),
                event: [
                    "type": "turn", "state": "running", "title": "Working", "turn": "t1",
                    "body": ["started_by": "user"],
                ],
                sender: agentA, at: 2),
            F.record(
                id: F.eventId(3),
                event: [
                    "type": "session", "state": "running", "title": "Claude",
                    "body": ["settings": [["id": "model", "label": "Model", "value": "claude-opus"]]],
                ],
                sender: agentB, at: 3),
            F.record(
                id: F.eventId(4),
                event: [
                    "type": "notice", "state": "running", "title": "Status",
                    "body": [
                        "kind": "status",
                        "liveness": ["status": "running", "updated_at": 1_800_000_000, "heartbeat_secs": 60],
                    ],
                ],
                sender: agentB, at: 4),
        ])

        // Default selection prefers the running agent A.
        let defaultSelection = AgentActivityBarSelection.resolve(agents: transcript.agents, selectedAgentId: nil)
        #expect(defaultSelection.participant?.agentAccountIdHex == agentA)
        #expect(defaultSelection.runningTurn?.firstEventIdHex == F.eventId(2))
        #expect(defaultSelection.liveness == nil)

        // Switching to idle agent B exposes only B's session and liveness, never A's running turn.
        let selectedB = AgentActivityBarSelection.resolve(agents: transcript.agents, selectedAgentId: agentB)
        #expect(selectedB.participant?.agentAccountIdHex == agentB)
        #expect(selectedB.runningTurn == nil)
        #expect(selectedB.session?.firstEventIdHex == F.eventId(3))
        #expect(selectedB.sessionBody?.modelValue == "claude-opus")
        #expect(selectedB.liveness?.status == "running")
    }

    /// In a group chat, selecting the same slash command from two different agents addresses each
    /// agent by its own mention npub so the wire message reaches only the chosen agent.
    @Test func groupSlashCommandPreservesTargetAgentIdentityAndCanonicalizesDistinctRecipients() throws {
        let agentA = F.agent
        let agentB = String(repeating: "dd", count: 32)
        let npubA = "npub1codexaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let npubB = "npub1claudebbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let transcript = Self.transcript([
            F.record(
                id: F.eventId(1),
                event: [
                    "type": "session", "state": "running", "title": "Codex",
                    "body": ["commands": [["name": "review", "description": "Review diff", "hint": ""]]],
                ],
                sender: agentA, at: 1),
            F.record(
                id: F.eventId(2),
                event: [
                    "type": "session", "state": "running", "title": "Claude",
                    "body": ["commands": [["name": "review", "description": "Review diff", "hint": ""]]],
                ],
                sender: agentB, at: 2),
        ])
        let candidates = AgentSlashCommandQuery.candidates(from: transcript.agents) { hex in
            hex == agentA ? npubA : (hex == agentB ? npubB : nil)
        }
        #expect(candidates.count == 2)
        let first = try #require(candidates.first { $0.agentAccountIdHex == agentA })
        let second = try #require(candidates.first { $0.agentAccountIdHex == agentB })

        let insertA = first.insertion(isDirectChat: false, followedByWhitespace: false)
        let insertB = second.insertion(isDirectChat: false, followedByWhitespace: false)
        let mentionA = try #require(insertA.mention)
        let mentionB = try #require(insertB.mention)
        #expect(mentionA.npub == npubA)
        #expect(mentionB.npub == npubB)

        let wireA = ComposerMentionCanonicalizer.canonicalize(insertA.text, selections: [mentionA], candidates: [])
        let wireB = ComposerMentionCanonicalizer.canonicalize(insertB.text, selections: [mentionB], candidates: [])
        #expect(wireA == "@\(npubA) /review ")
        #expect(wireB == "@\(npubB) /review ")
    }

    /// `Setting.option_labels` (`D-201`) maps raw wire option values to display labels, defaults
    /// to empty when omitted, parses Cursor-style `name[k=v,k2=v2]` parameter suffixes cleanly, and
    /// always sends the raw wire string in `kind 1202` `set` requests.
    @Test func sessionSettingOptionLabelsAndBracketedParameters() throws {
        let rawGrokHigh = "grok-4.7[context=256k,reasoning_effort=high,fast=true]"
        let rawGrokLow = "grok-4.7[context=128k,reasoning_effort=low,fast=false]"
        let rawAuto = "default[]"

        let withLabels = try #require(
            Self.items([
                F.record(
                    id: F.eventId(1),
                    event: [
                        "type": "session", "state": "running", "title": "Cursor",
                        "body": [
                            "settings": [
                                [
                                    "id": "model",
                                    "label": "Model",
                                    "value": rawGrokHigh,
                                    "options": [rawAuto, rawGrokHigh, rawGrokLow],
                                    "option_labels": [
                                        rawAuto: "Auto",
                                        rawGrokHigh: "grok-4.7",
                                        rawGrokLow: "grok-4.7",
                                    ],
                                    "approve": false,
                                ],
                                [
                                    "id": "mode",
                                    "label": "Mode",
                                    "value": "agent",
                                    "options": ["agent", "ask"],
                                ],
                            ]
                        ],
                    ])
            ]).first?.agent?.item)
        guard case .session(let session) = withLabels.body else {
            Issue.record("expected session body")
            return
        }
        let modelSetting = try #require(session.settings?.first { $0.id == "model" })
        let modeSetting = try #require(session.settings?.first { $0.id == "mode" })

        #expect(modelSetting.option_labels[rawAuto] == "Auto")
        #expect(modelSetting.option_labels[rawGrokHigh] == "grok-4.7")
        #expect(modeSetting.option_labels.isEmpty)

        // Session header model label uses the display label, with parameter suffix separated.
        #expect(session.modelValue == "grok-4.7")
        #expect(
            session.modelDisplay
                == AgentSettingOptionDisplay(
                    title: "grok-4.7",
                    parameterSubtitle: "context=256k · reasoning_effort=high · fast=true"
                ))

        // Option picker rows resolve `option_labels` and keep shared names distinguishable by subtitle.
        #expect(
            AgentItemPresentation.settingOptionDisplay(setting: modelSetting, value: rawAuto)
                == AgentSettingOptionDisplay(title: "Auto", parameterSubtitle: nil)
        )
        #expect(
            AgentItemPresentation.settingOptionDisplay(setting: modelSetting, value: rawGrokHigh)
                == AgentSettingOptionDisplay(
                    title: "grok-4.7",
                    parameterSubtitle: "context=256k · reasoning_effort=high · fast=true"
                )
        )
        #expect(
            AgentItemPresentation.settingOptionDisplay(setting: modelSetting, value: rawGrokLow)
                == AgentSettingOptionDisplay(
                    title: "grok-4.7",
                    parameterSubtitle: "context=128k · reasoning_effort=low · fast=false"
                )
        )

        // Sending `set` always transmits the raw wire string, never the display label.
        let setAuto = AgentItemPresentation.setSettingRequest(
            item: withLabels, setting: modelSetting, rawValue: rawAuto)
        #expect(setAuto.action == .set(setting: "model", value: rawAuto))
        #expect(setAuto.content == "Model: Auto")
        let autoJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(setAuto.detailsJSON.utf8)) as? [String: String])
        #expect(autoJSON == ["action": "set", "setting": "model", "value": rawAuto])

        let setGrok = AgentItemPresentation.setSettingRequest(
            item: withLabels, setting: modelSetting, rawValue: rawGrokHigh)
        #expect(setGrok.action == .set(setting: "model", value: rawGrokHigh))
        #expect(setGrok.content == "Model: grok-4.7")
        let grokJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(setGrok.detailsJSON.utf8)) as? [String: String])
        #expect(grokJSON == ["action": "set", "setting": "model", "value": rawGrokHigh])

        // When `option_labels` is omitted (e.g. trimmed under the 64 KB cap), fallback still splits
        // Cursor `name[k=v]` suffixes while leaving empty brackets and non-k=v strings intact.
        let trimmedSetting = AgentSetting(
            id: "model",
            label: "Model",
            value: rawGrokHigh,
            options: [rawAuto, rawGrokHigh, "model[beta]"]
        )
        #expect(trimmedSetting.option_labels.isEmpty)
        #expect(
            trimmedSetting.optionDisplay(for: rawGrokHigh)
                == AgentSettingOptionDisplay(
                    title: "grok-4.7",
                    parameterSubtitle: "context=256k · reasoning_effort=high · fast=true"
                )
        )
        #expect(
            trimmedSetting.optionDisplay(for: rawAuto)
                == AgentSettingOptionDisplay(title: rawAuto, parameterSubtitle: nil)
        )
        #expect(
            trimmedSetting.optionDisplay(for: "model[beta]")
                == AgentSettingOptionDisplay(title: "model[beta]", parameterSubtitle: nil)
        )
    }
}

private struct Failure: Error {
    let what: String
    init(_ what: String) { self.what = what }
}

private nonisolated final class PollStepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var sleepCount = 0
    private var cancelledCount = 0
    private var durations: [Duration] = []
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    var totalSleeps: Int { lock.withLock { sleepCount } }
    var totalCancellations: Int { lock.withLock { cancelledCount } }
    var recordedDurations: [Duration] { lock.withLock { durations } }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let alreadyCancelled = lock.withLock { () -> Bool in
                    if Task.isCancelled {
                        cancelledCount += 1
                        return true
                    }
                    sleepCount += 1
                    durations.append(duration)
                    waiters[id] = continuation
                    return false
                }
                if alreadyCancelled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                guard let cont = waiters.removeValue(forKey: id) else { return nil }
                cancelledCount += 1
                return cont
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func releaseAll() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            let values = Array(waiters.values)
            waiters.removeAll()
            return values
        }
        pending.forEach { $0.resume() }
    }
}
