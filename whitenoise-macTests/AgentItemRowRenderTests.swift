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

    private static func host(_ view: some View) -> HostedViewWindow {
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

    @Test func theSessionDrawsItsSettings() async throws {
        try await Self.draws(Self.row(1), ["Model", "gpt-6.1-sol"])
    }

    @Test func theActivityBarOffersStopForTheRunningTurn() async throws {
        let transcript = F.transcript
        let window = Self.host(
            AgentActivityBar(
                runningTurn: transcript.runningTurn, session: transcript.session,
                waitingCount: transcript.waiting.count, failure: nil, actions: .inert, onDismissFailure: {}
            ))
        defer { window.close() }
        #expect(await window.settleDrawing { DrawnText.contains(L10n.string("Stop"), in: $0) } != nil)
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

    private static func centerOfText(_ phrase: String, in rep: NSBitmapImageRep) -> CGPoint? {
        guard let image = rep.cgImage else { return nil }
        for level in [VNRequestTextRecognitionLevel.accurate, .fast] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first,
                    let range = candidate.string.range(of: phrase, options: .caseInsensitive)
                else { continue }
                let box = (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
                return CGPoint(
                    x: box.midX * CGFloat(image.width) / HostedViewWindow.scale,
                    y: (1 - box.midY) * CGFloat(image.height) / HostedViewWindow.scale
                )
            }
        }
        return nil
    }
}
