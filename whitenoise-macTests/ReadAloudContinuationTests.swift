//
//  ReadAloudContinuationTests.swift
//  whitenoise-macTests
//
//  Read Aloud beyond one message in one open chat: the queue behind the passage, Auto-Read, when
//  speech may start by itself, what ends a session, and the desktop's media controls. The system
//  synthesizer, voices and media controls never run in the test host.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
private final class FakeReadAloudFeed: ReadAloudFeeding {
    let groupIdHex: String
    let target: ReadAloudFeedTarget
    private let onEvent: @MainActor (ReadAloudFeedEvent) -> Void
    private(set) var isStopped = false

    init(
        groupIdHex: String, target: ReadAloudFeedTarget, onEvent: @escaping @MainActor (ReadAloudFeedEvent) -> Void
    ) {
        self.groupIdHex = groupIdHex
        self.target = target
        self.onEvent = onEvent
    }

    func stop() { isStopped = true }

    func send(_ event: ReadAloudFeedEvent) {
        guard !isStopped else { return }
        onEvent(event)
    }
}

@MainActor
private final class FakeMediaControls: ReadAloudMediaControlling {
    var onCommand: ((ReadAloudMediaCommand) -> Void)?
    private(set) var state: ReadAloudMediaState?

    func update(_ state: ReadAloudMediaState?) { self.state = state }
}

/// Everything around one `ReadAloudViewModel`, each part settable by the test.
@MainActor
private final class Listening {
    let speaker = FakeReadAloudSpeaker()
    let controls = FakeMediaControls()
    let focus = MessagePlaybackFocus()
    var feeds: [FakeReadAloudFeed] = []
    var visible: Set<String> = []
    var blocked: Set<String>? = []
    var hidden: Set<String> = []
    var saved: Set<String>?
    var saveFails = false
    var isMicrophoneBusy = false
    var now = testNow
    var voices = [ReadAloudVoice(identifier: "en.voice", language: "en-US")]
    private(set) var model: ReadAloudViewModel!

    private struct SaveFailed: Error {}

    init(autoRead: Set<String> = []) {
        model = ReadAloudViewModel(
            source: { _ in nil },
            playbackFocus: focus,
            voices: { [unowned self] in voices },
            preferredLanguages: { ["en-US"] },
            makeSpeaker: { [speaker] in speaker },
            now: { [unowned self] in Date(timeIntervalSince1970: TimeInterval(now)) },
            isMicrophoneBusy: { [unowned self] in isMicrophoneBusy },
            continuation: ReadAloudContinuation(
                makeFeed: { [unowned self] groupIdHex, target, onEvent in
                    let feed = FakeReadAloudFeed(groupIdHex: groupIdHex, target: target, onEvent: onEvent)
                    feeds.append(feed)
                    return feed
                },
                isChatVisible: { [unowned self] in visible.contains($0) },
                blockedAccountIDs: { [unowned self] in blocked },
                isHidden: { [unowned self] _, messageId in hidden.contains(messageId) },
                autoReadGroupIds: autoRead,
                saveAutoRead: { [unowned self] isOn, groupIdHex in
                    if saveFails { throw SaveFailed() }
                    var groupIds = saved ?? autoRead
                    if isOn { groupIds.insert(groupIdHex) } else { groupIds.remove(groupIdHex) }
                    saved = groupIds
                    return groupIds
                },
                makeMediaControls: { [controls] in controls }
            )
        )
    }

    /// Opens a chat on screen, as the shell does.
    func open(_ groupIdHex: String, firstUnread: String? = nil) {
        if let previous = model.openGroupIdHex { model.conversationDidClose(groupIdHex: previous) }
        visible = [groupIdHex]
        model.conversationDidOpen(groupIdHex: groupIdHex, firstUnreadMessageId: firstUnread)
    }

    var tail: FakeReadAloudFeed? { feeds.last { $0.target == .tail && !$0.isStopped } }

    func feed(following messageId: String) -> FakeReadAloudFeed? {
        feeds.last { $0.target == .message(messageId) && !$0.isStopped }
    }

    func show(_ ids: [String], firstUnread: String? = nil) {
        tail?.send(.window(window(ids, firstUnread: firstUnread)))
    }

    /// What the passage's own feed shows around it.
    func surround(_ ids: [String], group: String = "a", hasMoreAfter: Bool = false) {
        var shown = window(ids, group: group)
        shown.hasMoreAfter = hasMoreAfter
        surround(shown)
    }

    func surround(_ window: ReadAloudWindow) {
        feeds.last { $0.target != .tail && !$0.isStopped }?.send(.window(window))
    }

    var spoken: [String] { speaker.spoken.map(\.text) }
}

private func request(_ id: String, group: String = "a", text: String? = nil) -> ReadAloudRequest {
    let text = text ?? "Message \(id)."
    return ReadAloudRequest(
        groupIdHex: group, messageId: id, text: text, sourceDigest: MessageTranslationSource.digest(of: text),
        language: "en", senderAccountIdHex: "alice")
}

/// The time it is in these tests; everything arrives then unless a test says otherwise.
private let testNow: UInt64 = 1_800_000_000

private func row(
    _ id: String, group: String = "a", text: String? = nil, isDeleted: Bool = false, isReadable: Bool = true,
    receivedAt: UInt64 = testNow
) -> ReadAloudWindow.Row {
    ReadAloudWindow.Row(
        messageId: id, senderAccountIdHex: "alice",
        source: MessageTranslationSource(plaintext: text ?? "Message \(id).", isDeleted: isDeleted),
        receivedAt: receivedAt,
        request: isDeleted || !isReadable ? nil : request(id, group: group, text: text))
}

private func window(
    _ ids: [String], group: String = "a", firstUnread: String? = nil, hasMoreBefore: Bool = false
) -> ReadAloudWindow {
    ReadAloudWindow(
        rows: ids.map { row($0, group: group) }, firstUnreadMessageId: firstUnread, hasMoreBefore: hasMoreBefore)
}

struct ReadAloudQueueTests {
    private func ids(_ queue: ReadAloudQueue) -> [String] { queue.requests.map(\.messageId) }

    @Test func arrivalsAreTakenOnceAndInOrder() {
        var queue = ReadAloudQueue()
        queue.absorb(window(["1", "2"]))
        #expect(queue.isEmpty)
        queue.absorb(window(["1", "2", "3", "4"]))
        queue.absorb(window(["1", "2", "3", "4"]))
        queue.absorb(window(["2", "3", "4", "5"]))
        #expect(ids(queue) == ["3", "4", "5"])
        #expect(queue.popFirst()?.messageId == "3")
        queue.absorb(window(["2", "3", "4", "5"]))
        #expect(ids(queue) == ["4", "5"])
    }

    @Test func historyAboveTheKnownRowsIsNotAnArrival() {
        var queue = ReadAloudQueue()
        queue.absorb(window(["5", "6"]))
        queue.absorb(window(["3", "4", "5", "6", "7"]))
        #expect(ids(queue) == ["7"])
    }

    @Test func aWindowEmptyForAMomentDoesNotReadTheWholeChat() {
        var queue = ReadAloudQueue()
        queue.absorb(window(["1", "2"]))
        queue.absorb(window([]))
        queue.absorb(window(["1", "2"]))
        #expect(queue.isEmpty)
    }

    @Test func theFirstMessageOfAnEmptyChatIsAnArrival() {
        var queue = ReadAloudQueue()
        queue.absorb(window([]))
        queue.absorb(window(["1"]))
        #expect(ids(queue) == ["1"])
    }

    /// Unblocking a sender puts their messages back among the others.
    @Test func oldMessagesThatComeBackAreNotArrivals() {
        let old = { row($0, receivedAt: testNow - 1) }
        var queue = ReadAloudQueue(since: testNow)
        queue.absorb(ReadAloudWindow(rows: ["1", "4"].map(old)))
        queue.absorb(ReadAloudWindow(rows: ["1", "2", "3", "4"].map(old)))
        #expect(queue.isEmpty)

        var empty = ReadAloudQueue(since: testNow)
        empty.absorb(window([]))
        empty.absorb(ReadAloudWindow(rows: ["1", "2"].map(old) + [row("3")]))
        #expect(ids(empty) == ["3"])
    }

    @Test func unreadMessagesStartWhereTheyBeganAndAfterTheMessageBeingRead() {
        var opened = ReadAloudQueue()
        opened.absorb(window(["1", "2", "3"]), baseline: .unread(from: "2"))
        #expect(ids(opened) == ["2", "3"])

        var after = ReadAloudQueue()
        after.absorb(window(["1", "2", "3", "4"], firstUnread: "2"), baseline: .stillUnread, after: "3")
        #expect(ids(after) == ["4"])

        var longer = ReadAloudQueue()
        longer.absorb(window(["8", "9"], hasMoreBefore: true), baseline: .unread(from: "2"), heard: ["8"])
        #expect(ids(longer) == ["9"])
    }

    @Test func whatWaitsIsBoundedToTheNewest() {
        var queue = ReadAloudQueue()
        queue.absorb(window(["0"]))
        let many = (0...(ReadAloudQueue.limit + 20)).map(String.init)
        queue.absorb(window(many))
        #expect(ids(queue) == many.suffix(ReadAloudQueue.limit))
    }

    @Test func anEditIsReadAsEditedAndADeletedMessageGoes() {
        var queue = ReadAloudQueue()
        queue.absorb(window(["1"]))
        queue.absorb(window(["1", "2", "3"]))
        queue.absorb(
            ReadAloudWindow(rows: [row("1"), row("2", text: "Edited words."), row("3", isDeleted: true)]))
        #expect(queue.requests.map(\.text) == ["Edited words."])
    }
}

/// Locks each record once it is written, so that marking it afterwards fails.
private nonisolated final class RecordLockingFileManager: FileManager {
    override func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws {
        try super.setAttributes(path.hasSuffix(".json") ? [.immutable: true] : attributes, ofItemAtPath: path)
    }
}

@MainActor
struct ReadAloudContinuationTests {
    // MARK: Leaving the chat

    @Test func openingAnotherChatKeepsThePassageAndItsPlace() {
        let listening = Listening()
        let model = listening.model!
        listening.open("a")
        model.start(request("1", text: "First one. Second one. Third one."))
        listening.speaker.finishLast()
        #expect(!model.isReadingAnotherChat)

        listening.open("b")
        #expect(model.isPlaying)
        #expect(model.sentenceIndex == 1)
        #expect(model.isReadingAnotherChat)
        #expect(listening.speaker.stopCount == 0)

        listening.speaker.finishLast()
        #expect(listening.spoken.last == "Third one.")
        model.stop()
        #expect(!model.isActive)
        #expect(listening.speaker.stopCount == 1)
    }

    @Test func aMessageDeletedAfterLeavingItsChatStopsReading() throws {
        let listening = Listening()
        listening.open("a")
        listening.model.start(request("1"))
        listening.open("b")
        let feed = try #require(listening.feed(following: "1"))
        feed.send(.window(ReadAloudWindow(rows: [row("1")])))
        #expect(listening.model.isPlaying)
        feed.send(.window(ReadAloudWindow(rows: [row("1", isDeleted: true)])))
        #expect(!listening.model.isActive)
        #expect(listening.model.notice == .sourceUnavailable)
        #expect(feed.isStopped)
    }

    @Test(arguments: [(true, ReadAloudNotice.sourceUnavailable), (false, .feedFailed)])
    func aFailedFeedStopsReading(sourceGone: Bool, notice: ReadAloudNotice) {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.model.start(request("1"))
        listening.tail?.send(.failed(sourceGone: sourceGone))
        #expect(!listening.model.isActive)
        #expect(listening.model.notice == notice)
        #expect(listening.tail == nil)
    }

    @Test func aFailingFeedWithNothingBeingReadDoesNotEndAutoRead() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.tail?.send(.failed(sourceGone: false))
        #expect(listening.model.notice == nil)
        listening.show(["1", "2"])
        #expect(listening.spoken == ["Message 2."])
    }

    @Test func deletingTheChatStopsReadingAndForgetsItsChoice() {
        let listening = Listening(autoRead: ["a", "b"])
        listening.open("b")
        listening.model.start(request("1", group: "a"))
        listening.model.conversationWasDeleted(groupIdHex: "a")
        #expect(!listening.model.isActive)
        #expect(listening.model.autoReadGroupIds == ["b"])
    }

    @Test func aFailedDeletionLeavesTheOpenChatFollowed() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.model.start(request("1"))
        listening.model.conversationIsUnavailable(groupIdHex: "a")
        #expect(!listening.model.isActive)

        listening.show(["1", "2"])
        #expect(listening.spoken == ["Message 1.", "Message 2."])

        listening.model.conversationWasDeleted(groupIdHex: "a")
        #expect(!listening.model.isActive)
        #expect(listening.model.openGroupIdHex == nil)
        #expect(listening.tail == nil)
    }

    @Test func aReplacedChatKeepsItsChoiceAndGoesOnReading() {
        let listening = Listening(autoRead: ["a"])
        let model = listening.model!
        listening.open("a")
        listening.show(["1"])
        model.start(request("1"))
        listening.show(["1", "2"])

        model.conversationWasReplaced(groupIdHex: "a", by: "b")
        #expect(model.isAutoReadOn(groupIdHex: "b"))
        #expect(!model.isAutoReadOn(groupIdHex: "a"))
        #expect(model.isPlaying)
        #expect(!model.isReadingAnotherChat)
        #expect(model.queue.requests.map(\.groupIdHex) == ["b"])
        #expect(listening.feeds.filter { !$0.isStopped }.allSatisfy { $0.groupIdHex == "b" })
        #expect(listening.feed(following: "1") != nil)

        listening.tail?.send(.window(window(["1", "2", "3"], group: "b")))
        listening.surround(["1"], group: "b")
        listening.speaker.finishLast()
        listening.speaker.finishLast()
        #expect(listening.spoken == ["Message 1.", "Message 2.", "Message 3."])
    }

    /// The new chat's messages have not come in yet when the listener starts one.
    @Test func whatIsUnreadInAReplacedChatIsReadInTheNewOne() {
        let listening = Listening(autoRead: ["a"])
        let model = listening.model!
        listening.open("a")
        listening.show(["1", "2", "3"], firstUnread: "1")
        #expect(!model.isActive)

        model.conversationWasReplaced(groupIdHex: "a", by: "b")
        model.start(request("1", group: "b"))
        #expect(model.queue.requests.map(\.groupIdHex) == ["b", "b"])
        listening.surround(["1"], group: "b")
        listening.speaker.finishLast()
        #expect(!model.isReadingAnotherChat)
        listening.speaker.finishLast()
        #expect(listening.spoken == ["Message 1.", "Message 2.", "Message 3."])
    }

    @Test func blockingTheSenderOrHidingTheMessageStopsReading() {
        for withhold in [{ (l: Listening) in l.blocked = ["alice"] }, { l in l.hidden = ["1"] }] {
            let listening = Listening()
            listening.model.start(request("1"))
            listening.model.recheckSources()
            #expect(listening.model.isActive)
            withhold(listening)
            listening.model.recheckSources()
            #expect(!listening.model.isActive)
        }
    }

    // MARK: Queue continuation

    @Test func arrivalsFollowThePassageAlsoFromAnotherChat() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.model.start(request("1"))
        listening.open("b")
        listening.show(["1", "2"])
        listening.show(["1", "2", "3"])
        #expect(listening.spoken == ["Message 1."])
        listening.surround(["1"])
        listening.speaker.finishLast()
        listening.speaker.finishLast()
        #expect(listening.spoken == ["Message 1.", "Message 2.", "Message 3."])
        listening.speaker.finishLast()
        // The session ran out while another chat is open, so its chat is no longer followed.
        #expect(!listening.model.isActive)
        #expect(listening.tail == nil)
    }

    @Test(arguments: [
        (ReadAloudFeedEvent.window(ReadAloudWindow(rows: [row("2")])), "Message 2."),
        (.window(ReadAloudWindow(rows: [row("2", text: "Edited words.")])), "Edited words."),
        (.window(ReadAloudWindow(rows: [row("2", isDeleted: true)])), "Message 3."),
        (.failed(sourceGone: true), "Message 3."),
    ])
    func aMessageThatWaitedOutsideTheWindowIsReadAsItIsNow(event: ReadAloudFeedEvent, next: String) throws {
        let listening = Listening(autoRead: ["a"])
        listening.open("a", firstUnread: "1")
        listening.show(["1", "2", "3"])
        listening.show(["3", "4"])
        listening.speaker.finishLast()
        #expect(listening.model.isReading(messageId: "2"))
        #expect(listening.spoken == ["Message 1."])

        try #require(listening.feed(following: "2")).send(event)
        #expect(listening.spoken == ["Message 1.", next])
        #expect(listening.model.isPlaying)
    }

    @Test func aMessageThatExpiresWhileItIsLookedUpIsPassedOver() throws {
        let listening = Listening(autoRead: ["a"])
        var expiring = row("2")
        expiring.request?.expiresAt = Date(timeIntervalSince1970: TimeInterval(testNow + 10))
        listening.open("a", firstUnread: "1")
        listening.tail?.send(.window(ReadAloudWindow(rows: [row("1"), expiring, row("3")])))
        listening.show(["3", "4"])
        listening.speaker.finishLast()
        #expect(listening.model.isReading(messageId: "2"))

        listening.now += 10
        try #require(listening.feed(following: "2")).send(.window(ReadAloudWindow(rows: [expiring])))
        #expect(listening.spoken == ["Message 1.", "Message 3."])
        #expect(listening.model.isPlaying)
    }

    @Test func aPassageThatLeavesTheWindowIsStillWatched() throws {
        let listening = Listening(autoRead: ["a"])
        listening.open("a", firstUnread: "1")
        listening.show(["1", "2"])
        #expect(listening.feed(following: "1") == nil)
        listening.show(["2", "3"])
        #expect(listening.model.isPlaying)
        let feed = try #require(listening.feed(following: "1"))
        feed.send(.window(ReadAloudWindow(rows: [row("1", isDeleted: true)])))
        #expect(!listening.model.isActive)
    }

    // MARK: Reading on from a chosen message

    @Test func aChosenMessageIsFollowedByEveryOneAfterItWithoutAutoRead() {
        let listening = Listening()
        listening.open("a")
        listening.model.start(request("2"))
        #expect(listening.tail == nil)
        #expect(!listening.model.canGoToNextSentence)
        listening.surround(["1", "2", "3", "4"])
        #expect(listening.model.canGoToNextSentence)
        listening.speaker.finishLast()
        listening.surround(["1", "2", "3", "4"])
        listening.open("b")
        listening.speaker.finishLast()
        // One that arrives meanwhile is after them too.
        listening.surround(["1", "2", "3", "4", "5"])
        listening.speaker.finishLast()
        listening.surround(["1", "2", "3", "4", "5"])
        #expect(!listening.model.canGoToNextSentence)
        listening.speaker.finishLast()
        #expect(listening.spoken == ["Message 2.", "Message 3.", "Message 4.", "Message 5."])
        #expect(!listening.model.isActive)
        #expect(listening.feeds.allSatisfy { $0.isStopped })
    }

    @Test func readingOnWaitsForTheChatToBeRead() {
        let listening = Listening()
        listening.open("a")
        listening.model.start(request("1"))
        listening.speaker.finishLast()
        #expect(listening.model.isReading(messageId: "1"))
        listening.model.pause()
        listening.model.resume()
        #expect(listening.spoken == ["Message 1."])
        listening.surround(["1", "2"])
        #expect(listening.spoken == ["Message 1.", "Message 2."])

        listening.surround(["1", "2", "3"])
        listening.model.stop()
        #expect(!listening.model.isActive)
        #expect(listening.spoken.count == 2)
    }

    @Test func readingOnPassesOverWhatIsNotToBeRead() {
        let listening = Listening()
        listening.open("a")
        listening.hidden = ["4"]
        var blocked = row("5")
        blocked = ReadAloudWindow.Row(
            messageId: "5", senderAccountIdHex: "mallory", source: blocked.source, receivedAt: testNow,
            request: blocked.request)
        listening.blocked = ["mallory"]
        listening.model.start(request("1"))
        listening.surround(
            ReadAloudWindow(rows: [
                row("1"), row("2", isReadable: false), row("3", isDeleted: true), row("4"), blocked, row("6"),
            ]))
        listening.speaker.finishLast()
        #expect(listening.spoken == ["Message 1.", "Message 6."])
    }

    @Test func readingOnLooksPastALongRunWithNothingToRead() {
        let listening = Listening()
        listening.open("a")
        listening.model.start(request("1"))
        listening.surround(
            ReadAloudWindow(
                rows: [row("1"), row("2", isReadable: false), row("3", isReadable: false)], hasMoreAfter: true))
        listening.speaker.finishLast()
        #expect(listening.feed(following: "3") != nil)
        listening.surround(["2", "3", "4"])
        #expect(listening.spoken == ["Message 1.", "Message 4."])

        // The same with nothing further on ends the session.
        listening.surround(ReadAloudWindow(rows: [row("4"), row("5", isReadable: false)], hasMoreAfter: true))
        listening.speaker.finishLast()
        listening.surround(ReadAloudWindow(rows: [row("4"), row("5", isReadable: false)]))
        #expect(!listening.model.isActive)
    }

    @Test func readingOnWaitsForTheBlockList() {
        let listening = Listening()
        listening.blocked = nil
        listening.open("a")
        listening.model.start(request("1"))
        listening.surround(["1", "2"])
        listening.speaker.finishLast()
        #expect(listening.spoken == ["Message 1."])
        listening.blocked = []
        listening.model.recheckSources()
        #expect(listening.spoken == ["Message 1.", "Message 2."])
    }

    @Test func readingOnAndAutoReadSayEachMessageOnce() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1", "2", "3"])
        listening.model.start(request("1"))
        listening.show(["1", "2", "3", "4"])
        listening.surround(["1", "2", "3", "4"])
        for _ in 0..<4 {
            listening.speaker.finishLast()
            listening.surround(["1", "2", "3", "4"])
        }
        #expect(listening.spoken == ["Message 1.", "Message 2.", "Message 3.", "Message 4."])
        #expect(!listening.model.isActive)
    }

    @Test func arrivalsWhilePausedAwaitResume() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.model.start(request("1"))
        listening.model.pause()
        listening.show(["1", "2"])
        #expect(listening.spoken == ["Message 1."])
        listening.surround(["1"])
        listening.model.nextSentence()
        #expect(listening.model.isReading(messageId: "2"))
        #expect(listening.spoken == ["Message 1."])
        listening.model.resume()
        #expect(listening.spoken == ["Message 1.", "Message 2."])
    }

    @Test func optingOutDropsTheQueueAndFinishesThePassage() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.model.start(request("1"))
        listening.show(["1", "2"])
        listening.model.setAutoRead(false, groupIdHex: "a")
        #expect(listening.saved == [])
        #expect(listening.model.queue.isEmpty)
        #expect(listening.model.isPlaying)
        listening.surround(["1"])
        listening.speaker.finishLast()
        #expect(!listening.model.isActive)
        #expect(listening.spoken == ["Message 1."])
    }

    @Test func aPassageAutoReadStartedIsStillWatchedAfterOptingOut() throws {
        let listening = Listening(autoRead: ["a"])
        listening.open("a", firstUnread: "1")
        listening.show(["1", "2"])
        #expect(listening.feed(following: "1") == nil)
        listening.model.setAutoRead(false, groupIdHex: "a")
        #expect(listening.model.queue.isEmpty)
        listening.open("b")
        #expect(listening.model.isPlaying)

        let feed = try #require(listening.feed(following: "1"))
        feed.send(.window(ReadAloudWindow(rows: [row("1", isDeleted: true)])))
        #expect(!listening.model.isActive)
        #expect(listening.model.notice == .sourceUnavailable)
    }

    @Test func optingInReadsWhatIsStillUnread() {
        let listening = Listening()
        listening.open("a")
        listening.model.setAutoRead(true, groupIdHex: "a")
        listening.show(["1", "2", "3"], firstUnread: "2")
        #expect(listening.spoken == ["Message 2."])
        #expect(listening.model.queue.requests.map(\.messageId) == ["3"])
    }

    @Test func aChoiceThatCannotBeSavedStaysAsItWas() {
        let listening = Listening()
        listening.saveFails = true
        listening.model.setAutoRead(true, groupIdHex: "a")
        #expect(!listening.model.isAutoReadOn(groupIdHex: "a"))
        #expect(listening.model.notice == .autoReadNotSaved)
    }

    @Test func aBlockedSenderIsPassedOverAndAnUnknownBlockListWaits() {
        let listening = Listening(autoRead: ["a"])
        listening.blocked = nil
        listening.open("a", firstUnread: "1")
        listening.show(["1"])
        #expect(listening.spoken.isEmpty)
        listening.blocked = []
        listening.model.recheckSources()
        #expect(listening.spoken == ["Message 1."])

        listening.show(["1", "2"])
        listening.blocked = ["alice"]
        listening.speaker.finishLast()
        #expect(listening.spoken == ["Message 1."])
        #expect(!listening.model.isActive)
    }

    @Test func aNewPassageClearsTheNoticeOfAnEarlierOne() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.show(["1", "2"])
        listening.tail?.send(.window(ReadAloudWindow(rows: [row("1"), row("2", isDeleted: true)])))
        #expect(listening.model.notice == .sourceUnavailable)
        listening.show(["1", "2", "3"])
        #expect(listening.spoken == ["Message 2.", "Message 3."])
        #expect(listening.model.notice == nil)

        listening.speaker.finishLast()
        listening.saveFails = true
        listening.model.setAutoRead(true, groupIdHex: "b")
        listening.show(["1", "2", "3", "4"])
        #expect(listening.model.isPlaying)
        #expect(listening.model.notice == .autoReadNotSaved)
    }

    // MARK: Idle start

    @Test func openingAChatReadsItsUnreadMessagesOnce() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a", firstUnread: "2")
        listening.show(["1", "2"])
        #expect(listening.spoken == ["Message 2."])
        listening.speaker.finishLast()
        #expect(!listening.model.isActive)

        // Heard, but still unread as far as MarmotKit knows.
        listening.open("a", firstUnread: "2")
        listening.show(["1", "2"])
        #expect(listening.spoken == ["Message 2."])
    }

    @Test func aMessageThatOnlyWaitedPausedIsReadWhenTheChatIsReopened() {
        let listening = Listening(autoRead: ["a"])
        listening.isMicrophoneBusy = true
        listening.open("a", firstUnread: "1")
        listening.show(["1"])
        #expect(listening.model.phase == .paused)
        listening.model.stop()

        listening.isMicrophoneBusy = false
        listening.open("a", firstUnread: "1")
        listening.show(["1"])
        #expect(listening.spoken == ["Message 1."])
    }

    @Test func anArrivalStartsOnlyInTheVisibleOpenChat() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.visible = []
        listening.show(["1", "2"])
        #expect(listening.spoken.isEmpty)
        #expect(listening.model.queue.isEmpty)

        listening.visible = ["a"]
        listening.show(["1", "2", "3"])
        #expect(listening.spoken == ["Message 3."])
    }

    @Test func stopHoldsArrivalsBackUntilTheChatIsReopened() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.show(["1"])
        listening.show(["1", "2"])
        listening.model.stop()
        #expect(listening.tail == nil)

        listening.open("a")
        listening.show(["1", "2", "3"])
        #expect(listening.spoken == ["Message 2."])
        listening.show(["1", "2", "3", "4"])
        #expect(listening.spoken == ["Message 2.", "Message 4."])
    }

    @Test func lockingEndsReadingFromAnyChatAndArrivalsStartAgainOnceUnlocked() {
        let listening = Listening(autoRead: ["b"])
        listening.open("a")
        listening.model.start(request("1"))
        listening.open("b")
        #expect(listening.model.isPlaying)

        listening.visible = []
        listening.model.appDidLock()
        #expect(!listening.model.isActive)
        #expect(listening.controls.state == nil)
        #expect(listening.model.openGroupIdHex == "b")
        listening.tail?.send(.window(window(["1"], group: "b")))
        listening.tail?.send(.window(window(["1", "2"], group: "b")))
        #expect(listening.spoken == ["Message 1."])

        listening.visible = ["b"]
        listening.tail?.send(.window(window(["1", "2", "3"], group: "b")))
        #expect(listening.spoken == ["Message 1.", "Message 3."])
    }

    @Test func startingAgainAfterStopLetsArrivalsStart() {
        let listening = Listening(autoRead: ["a"])
        listening.open("a")
        listening.model.stop()
        #expect(listening.tail == nil)
        listening.model.start(request("1"))
        listening.show(["1"])
        listening.surround(["1"])
        listening.speaker.finishLast()
        listening.show(["1", "2"])
        #expect(listening.spoken == ["Message 1.", "Message 2."])
    }

    @Test func aSessionElsewhereIsNotTakenOverByTheOpenChat() {
        let listening = Listening(autoRead: ["b"])
        listening.open("a")
        listening.model.start(request("1"))
        listening.open("b", firstUnread: "9")
        #expect(listening.tail == nil)
        listening.surround(["1"])
        listening.speaker.finishLast()
        // From here on the open chat is followed, for what arrives and not for what was there.
        #expect(listening.tail?.groupIdHex == "b")
        listening.tail?.send(.window(window(["9"], group: "b", firstUnread: "9")))
        #expect(listening.spoken == ["Message 1."])
    }

    @Test func startingInAChatAlreadyFollowedReadsWhatIsStillUnreadAfterIt() {
        let listening = Listening(autoRead: ["b"])
        listening.open("a")
        listening.model.start(request("1"))
        listening.open("b", firstUnread: "7")
        listening.surround(["1"])
        listening.speaker.finishLast()
        let unread = window(["6", "7", "8", "9"], group: "b", firstUnread: "7")
        listening.tail?.send(.window(unread))
        #expect(!listening.model.isActive)

        let feed = listening.tail
        listening.model.start(request("7", group: "b"))
        #expect(listening.spoken == ["Message 1.", "Message 7."])
        #expect(listening.model.queue.requests.map(\.messageId) == ["8", "9"])

        // Starting again in the chat being read keeps what waits.
        listening.model.start(request("6", group: "b"))
        #expect(listening.tail === feed)
        #expect(listening.model.queue.requests.map(\.messageId) == ["8", "9"])
    }

    @Test func theWindowThatEndsASessionElsewhereIsNotTakenForTheOpenChats() {
        let listening = Listening(autoRead: ["a", "b"])
        listening.open("a", firstUnread: "1")
        listening.show(["1"])
        listening.open("b")
        listening.tail?.send(.window(ReadAloudWindow(rows: [row("1", isDeleted: true)])))
        #expect(!listening.model.isActive)
        #expect(listening.tail?.groupIdHex == "b")

        listening.tail?.send(.window(window(["8", "9"], group: "b")))
        #expect(listening.spoken == ["Message 1."])
        #expect(!listening.model.isActive)
    }

    @Test func anArrivalWaitsPausedForTheMicrophoneOrAVoiceMessage() {
        let recording = Listening(autoRead: ["a"])
        recording.isMicrophoneBusy = true
        let playing = Listening(autoRead: ["a"])
        var voiceMessageStops = 0
        playing.focus.claim { voiceMessageStops += 1 }
        for listening in [recording, playing] {
            listening.open("a")
            listening.show(["1"])
            listening.show(["1", "2"])
            #expect(listening.model.isActive)
            #expect(listening.model.phase == .paused)
            #expect(listening.spoken.isEmpty)
        }
        #expect(voiceMessageStops == 0)
        recording.isMicrophoneBusy = false
        recording.model.resume()
        #expect(recording.spoken == ["Message 2."])
    }

    // MARK: Desktop controls

    @Test func mediaControlsFollowTheSession() {
        let listening = Listening()
        #expect(listening.controls.state == nil)
        listening.model.start(request("1", text: "First one. Second one."))
        #expect(
            listening.controls.state
                == ReadAloudMediaState(isPlaying: true, canGoToPrevious: false, canGoToNext: true))
        listening.controls.onCommand?(.togglePause)
        #expect(listening.controls.state?.isPlaying == false)
        listening.controls.onCommand?(.next)
        #expect(listening.model.sentenceIndex == 1)
        listening.controls.onCommand?(.stop)
        #expect(listening.controls.state == nil)
        #expect(!listening.model.isActive)
    }

    // MARK: Account scope

    private func makeScope(
        runtime: FakeMarmotRuntime, speaker: FakeReadAloudSpeaker, visible: String? = nil
    ) -> AccountScope {
        AccountScope(
            account: AccountItem.samples[0], runtime: runtime,
            isConversationVisible: { $0 == visible },
            readAloudSystem: ReadAloudSystem(
                makeSpeaker: { speaker },
                voices: { [ReadAloudVoice(identifier: "en.voice", language: "en-US")] },
                makeMediaControls: { nil }))
    }

    private func snapshot(
        _ messages: [(id: String, text: String)], sequence: UInt64 = 1, firstUnread: String? = nil,
        importedId: String? = nil
    ) -> ConversationWindowSnapshotFfi {
        var snapshot = ProjectionMigrationTests.conversationSnapshot(
            sequence: sequence, title: "Group", unreadCount: firstUnread == nil ? 0 : 1,
            firstUnreadMessageIdHex: firstUnread)
        snapshot.messages = messages.enumerated().map { index, message in
            var record = timelineMessage(
                id: message.id, groupIdHex: "a", sender: "alice", plaintext: message.text,
                recordedAt: 1_700_000_000 + UInt64(index))
            record.receivedAt = UInt64(Date.now.timeIntervalSince1970) + 1
            if message.id == importedId { record.historyImportProvenance = .device(deviceSlotIdHex: "slot") }
            return ProjectionMigrationTests.conversationMessage(record)
        }
        return snapshot
    }

    @Test func theAccountsReadingOutlivesTheChatAndEndsWithTheAccount() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["a"] = snapshot([("1", "Hello there.")])
        runtime.conversationWindowInitialSnapshots["b"] = snapshot([])
        let speaker = FakeReadAloudSpeaker()
        let scope = makeScope(runtime: runtime, speaker: speaker)
        let first = scope.selectConversation(groupIdHex: "a")
        first.readAloud.start(request("1", text: "Hello there."))
        let second = scope.selectConversation(groupIdHex: "b")
        #expect(first.readAloud === second.readAloud)
        #expect(scope.readAloud.isPlaying)
        scope.releaseSelectedConversation()
        #expect(scope.readAloud.isPlaying)

        await scope.cancelAll()
        #expect(!scope.readAloud.isActive)
        #expect(speaker.stopCount == 1)
    }

    @Test func autoReadFollowsTheChatsOwnWindow() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.conversationWindowInitialSnapshots["a"] = snapshot(
            [("1", "Already read."), ("2", "Hello there.")], firstUnread: "2")
        try ReadAloudAutoReadFileStore(storageRootPath: runtime.storageRootPath)
            .write(["a"], forAccountId: AccountItem.samples[0].id)
        let speaker = FakeReadAloudSpeaker()
        let scope = makeScope(runtime: runtime, speaker: speaker, visible: "a")
        #expect(scope.readAloud.isAutoReadOn(groupIdHex: "a"))
        await scope.blockedUsers.setBlocked(false, accountID: "nobody")
        scope.blockedUsers.start()
        #expect(await waitFor { scope.blockedUsers.isKnown })
        scope.selectConversation(groupIdHex: "a")
        #expect(await waitFor { speaker.spoken.count == 1 })
        #expect(speaker.lastText == "Hello there.")

        // The feed's window is the last one opened.
        let window = try #require(runtime.openedConversationWindows["a"])
        window.push(
            snapshot(
                [
                    ("1", "Already read."), ("2", "Hello there."), ("imported", "From another device."),
                    ("3", "One more."),
                ],
                sequence: 2, importedId: "imported"))
        #expect(await waitFor { scope.readAloud.queue.requests.count == 1 })
        speaker.finishLast()
        #expect(speaker.lastText == "One more.")
        await scope.cancelAll()
    }

    @Test func theNewestMessagesAreTriedAgainAfterFailing() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let initial = snapshot([("1", "Hello there.")])
        let failures = ReadAloudFeed.maximumFailures
        runtime.openConversationWindowHandler = { attempt, _, _, _ in
            guard attempt > failures else { throw MarmotKitError.ConversationWindowClosed }
            return FakeConversationWindowSubscription(initial: initial, updates: [])
        }
        var events: [ReadAloudFeedEvent] = []
        let feed = ReadAloudFeed(
            account: AccountItem.samples[0], groupIdHex: "a", target: .tail, runtime: runtime
        ) { events.append($0) }
        #expect(await waitFor(attempts: 1_000) { events.count == 2 })
        #expect(events.first == .failed(sourceGone: false))
        if case .window(let window) = events.last {
            #expect(window.rows.map(\.messageId) == ["1"])
        } else {
            Issue.record("The feed gave up")
        }
        feed.stop()
    }

    @Test func aChatThatIsGoneEndsItsReading() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.openConversationWindowHandler = { _, groupIdHex, _, _ in
            throw MarmotKitError.UnknownGroup(groupIdHex: groupIdHex)
        }
        let scope = makeScope(runtime: runtime, speaker: FakeReadAloudSpeaker())
        scope.readAloud.start(request("1"))
        #expect(await waitFor { !scope.readAloud.isActive })
        #expect(scope.readAloud.notice == .sourceUnavailable)
        await scope.cancelAll()
    }

    /// With the chat's account open, and with the upgrade come in before this launch, when only the
    /// file still names the old chat.
    @Test(arguments: [true, false])
    func anUpgradedChatKeepsItsChoice(isOpen: Bool) async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroup(messageGroup())
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let account = try #require(workspace.activeAccount)
        let store = ReadAloudAutoReadFileStore(storageRootPath: runtime.storageRootPath)
        try store.write(["group"], forAccountId: account.id)
        let scope = AccountScope(account: account, runtime: runtime)

        // From here on MDK lists "new" in place of "group", and answers for the old id with it.
        var successor = messageGroup()
        successor.groupIdHex = "new"
        runtime.groups = [successor]
        runtime.reinitSuccessorIds = ["group": "new"]
        if isOpen {
            await workspace.reloadChats(forceFreshSnapshot: true)
            #expect(scope.readAloud.autoReadGroupIds == ["new"])
        } else {
            await WorkspaceState(clientFactory: { runtime }).bootstrap()
        }

        #expect(try store.load(forAccountId: account.id) == ["new"])
        await scope.cancelAll()
    }

    @Test func aChoiceThatWasWrittenIsNotReportedAsUnsaved() throws {
        let root = FakeMarmotRuntime(accounts: []).storageRootPath
        let store = ReadAloudAutoReadFileStore(fileManager: RecordLockingFileManager(), storageRootPath: root)
        defer {
            let directory = URL(fileURLWithPath: root).appending(path: "Read Aloud")
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
                try? FileManager.default.setAttributes(
                    [.immutable: false], ofItemAtPath: directory.appending(path: name).path)
            }
        }
        try store.write(["a"], forAccountId: "one")
        #expect(try store.load(forAccountId: "one") == ["a"])
        // The locked record cannot be replaced: that choice is not saved, and the old one stands.
        #expect(throws: (any Error).self) { try store.write(["a", "b"], forAccountId: "one") }
        #expect(try store.load(forAccountId: "one") == ["a"])
    }

    @Test func choicesThatCannotBeReadForAMomentAreNotWrittenOver() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let accountId = AccountItem.samples[0].id
        let store = ReadAloudAutoReadFileStore(storageRootPath: runtime.storageRootPath)
        try store.write(["a", "b"], forAccountId: accountId)
        let directory = URL(fileURLWithPath: runtime.storageRootPath).appending(path: "Read Aloud")
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: directory.path).first)
        let record = directory.appending(path: name).path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: record)
        #expect(throws: (any Error).self) { try store.load(forAccountId: accountId) }

        let scope = makeScope(runtime: runtime, speaker: FakeReadAloudSpeaker())
        scope.readAloud.setAutoRead(true, groupIdHex: "c")
        #expect(scope.readAloud.notice == .autoReadNotSaved)
        #expect(scope.readAloud.autoReadGroupIds.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record)
        #expect(try store.load(forAccountId: accountId) == ["a", "b"])
        scope.readAloud.setAutoRead(true, groupIdHex: "c")
        #expect(scope.readAloud.notice == nil)
        #expect(scope.readAloud.autoReadGroupIds == ["a", "b", "c"])
        #expect(try store.load(forAccountId: accountId) == ["a", "b", "c"])
        await scope.cancelAll()
    }

    /// It will not be readable later either, and must not keep the listener from choosing again.
    @Test func aDamagedRecordCanBeReplaced() throws {
        let root = FakeMarmotRuntime(accounts: []).storageRootPath
        let store = ReadAloudAutoReadFileStore(storageRootPath: root)
        try store.write(["a"], forAccountId: "one")
        let directory = URL(fileURLWithPath: root).appending(path: "Read Aloud")
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: directory.path).first)
        try Data("{".utf8).write(to: directory.appending(path: name))

        #expect(try store.load(forAccountId: "one").isEmpty)
        #expect(try store.setAutoRead(true, groupIdHex: "b", forAccountId: "one") == ["b"])
        #expect(try store.load(forAccountId: "one") == ["b"])
    }

    @Test func choicesAreKeptPerAccountUntilItIsRemoved() throws {
        let root = FakeMarmotRuntime(accounts: []).storageRootPath
        let store = ReadAloudAutoReadFileStore(storageRootPath: root)
        try store.write(["a", "b"], forAccountId: "one")
        try store.write(["c"], forAccountId: "two")
        #expect(try store.load(forAccountId: "one") == ["a", "b"])
        ReadAloudAutoReadFileStore.purge(accountId: "one", storageRootPath: root)
        #expect(try store.load(forAccountId: "one").isEmpty)
        #expect(try store.load(forAccountId: "two") == ["c"])
    }
}
