import Foundation
import Observation

/// What the transport says about a passage that could not be read as asked.
nonisolated enum ReadAloudNotice: Equatable, Sendable {
    /// No voice is installed at all; nothing plays.
    case noVoice
    /// No voice for the passage's language is installed; another voice is reading it.
    case fallbackVoice
    /// The message being read was edited or deleted; reading stopped.
    case sourceUnavailable
    /// The chat could no longer be followed, so an edit or a deletion would go unnoticed; reading
    /// stopped.
    case feedFailed
    /// The Auto-Read choice could not be saved, and stays as it was.
    case autoReadNotSaved

    var message: String {
        switch self {
        case .noVoice:
            L10n.string("No voice is installed for reading aloud. Add one in System Settings.")
        case .fallbackVoice:
            L10n.string("No voice for this message’s language is installed. Add one in System Settings.")
        case .sourceUnavailable:
            L10n.string("The spoken message is no longer available.")
        case .feedFailed:
            L10n.string("Reading stopped because the chat couldn’t be updated.")
        case .autoReadNotSaved:
            L10n.string("Couldn’t change Auto-Read. Try again.")
        }
    }

    /// Whether the notice offers System Settings, where voices are added.
    var opensVoiceSettings: Bool { self == .noVoice || self == .fallbackVoice }
}

/// Read Aloud for one account: the passage being read, where in it, whether it is playing, and what
/// waits behind it. `AccountScope` owns the one its chats share, so leaving a chat, opening another
/// or minimizing the window leaves the passage where it is, and switching accounts ends it.
///
/// A session is attached to one chat, the passage's, from its first message until it runs out, the
/// listener stops it, or its source is gone. Two feeds of its own watch that chat (`ReadAloudFeed`):
/// - the passage's message, when the listener chose where to start or the other feed does not show
///   it, for an edit or a deletion and for the messages after it;
/// - the chat's newest messages, while it is opted into Auto-Read, for the queue.
///
/// **A message the listener starts** is read, and then every one after it to the end of the chat,
/// read before or not, whatever the chat's Auto-Read choice. Their own messages are passed over.
///
/// **Auto-Read** is chosen per chat. Its unread messages are read when it is opened or opted in, and
/// arrivals are appended while something in it is being read, also after the listener has left it.
/// With nothing being read, an arrival starts speech only in the open chat, on screen, in the active
/// app (`ReadAloudContinuation.isChatVisible`); one that comes at any other time is passed over.
/// Stop also stops that, until a chat is opened or the listener starts reading again.
///
/// Speech is on device (`ReadAloudSpeaking`). An edit or a deletion stops the passage, and a voice
/// message started meanwhile pauses it through the account's `MessagePlaybackFocus`.
/// While the microphone records a voice message or dictates, nothing starts or resumes, so the
/// voice never lands in the take or the transcript; Stop still works.
/// A disappearing message that has already expired is never started, but a passage already playing
/// when its message expires plays on: cutting a sentence off is more confusing than finishing it.
@MainActor
@Observable
final class ReadAloudViewModel {
    nonisolated enum Phase: Equatable, Sendable {
        case playing
        case paused
    }

    private(set) var passage: ReadAloudPassage?
    private(set) var sentenceIndex = 0
    private(set) var phase: Phase = .paused
    private(set) var notice: ReadAloudNotice?
    /// What is read after the passage, all from its chat.
    private(set) var queue = ReadAloudQueue()
    /// The chats opted into Auto-Read.
    private(set) var autoReadGroupIds: Set<String>
    /// The chat open in the window, whether or not the passage is from it.
    private(set) var openGroupIdHex: String?

    @ObservationIgnored private let continuation: ReadAloudContinuation
    /// The listener pressed Stop: nothing starts by itself until a chat is opened or they start
    /// reading again.
    @ObservationIgnored private var startsAreSuppressed = false
    /// What was read aloud, so opening the chat again does not read it as unread once more:
    /// listening to a message does not mark it read.
    @ObservationIgnored private var heardMessageIds: Set<String> = []
    @ObservationIgnored private var tailFeed: (groupIdHex: String, feed: (any ReadAloudFeeding)?)?
    /// What of the tail feed's first window is read.
    @ObservationIgnored private var baseline = ReadAloudQueue.Baseline.arrivalsOnly
    /// The tail feed's window held back until the block list is known.
    @ObservationIgnored private var heldWindow: ReadAloudWindow?
    @ObservationIgnored private var messageFeed: (messageId: String, feed: (any ReadAloudFeeding)?)?
    @ObservationIgnored private var passageSender: String?
    /// The listener chose where to start, so reading goes on from each message to the one after it,
    /// anywhere in the chat's history, until the chat's last one.
    private var readsOn = false
    /// The message feed's last window, where the message after the passage is found.
    private var surroundings: ReadAloudWindow?
    /// The passage has been read and the message after it is not known yet.
    @ObservationIgnored private var awaitsNext = false
    /// Where to look for the next message when none in the passage's own window can be read.
    @ObservationIgnored private var searchedUpTo: String?
    /// The passage waited outside the window of newest messages, where an edit or a deletion goes
    /// unseen. Nothing of it is said until its own feed has reported how it is now.
    @ObservationIgnored private var awaitsSource = false
    @ObservationIgnored private var mediaControls: (any ReadAloudMediaControlling)?

    @ObservationIgnored private let makeSpeaker: @MainActor () -> any ReadAloudSpeaking
    @ObservationIgnored private var speakerInstance: (any ReadAloudSpeaking)?
    @ObservationIgnored private let voices: @MainActor () -> [ReadAloudVoice]
    @ObservationIgnored private let preferredLanguages: @MainActor () -> [String]
    @ObservationIgnored private let source: @MainActor (_ messageId: String) -> MessageTranslationSource?
    @ObservationIgnored private let playbackFocus: MessagePlaybackFocus?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let microphoneBusy: @MainActor () -> Bool
    @ObservationIgnored private var focusID: UUID?
    @ObservationIgnored private var voiceIdentifier: String?
    /// The token of the utterance the speaker is playing or holds paused, nil when none is. A
    /// cancelled task cannot fence this: the synthesizer reports a finish from its own delegate,
    /// possibly after the utterance was stopped and another started, so each utterance carries the
    /// token it was spoken with and only the current one may advance the passage.
    @ObservationIgnored private var currentUtterance: Int?
    @ObservationIgnored private var lastUtterance = 0

    /// `source` reads a message's current revision from the conversation's window (nil when the
    /// window no longer holds it). The speaker is made on the first passage, so a chat nobody
    /// listens in never creates a synthesizer.
    init(
        source: @escaping @MainActor (_ messageId: String) -> MessageTranslationSource?,
        playbackFocus: MessagePlaybackFocus? = nil,
        voices: @escaping @MainActor () -> [ReadAloudVoice] = { ReadAloudVoice.installed() },
        preferredLanguages: @escaping @MainActor () -> [String] = {
            [AppLanguage.currentLocale.identifier] + Locale.preferredLanguages
        },
        makeSpeaker: @escaping @MainActor () -> any ReadAloudSpeaking = { SystemReadAloudSpeaker() },
        now: @escaping @MainActor () -> Date = Date.init,
        isMicrophoneBusy: @escaping @MainActor () -> Bool = { false },
        continuation: ReadAloudContinuation = ReadAloudContinuation()
    ) {
        self.source = source
        self.playbackFocus = playbackFocus
        self.voices = voices
        self.preferredLanguages = preferredLanguages
        self.makeSpeaker = makeSpeaker
        self.now = now
        self.microphoneBusy = isMicrophoneBusy
        self.continuation = continuation
        self.autoReadGroupIds = continuation.autoReadGroupIds
    }

    var isActive: Bool { passage != nil }
    /// Whether a voice recording or dictation has the microphone. Read live from their observable
    /// state, so a view that reads it updates, and the block lifts, as soon as capture ends —
    /// stopped, failed or cancelled.
    var isMicrophoneBusy: Bool { microphoneBusy() }
    /// Whether Resume would play: a paused passage, with the microphone free.
    var canResume: Bool { passage != nil && phase == .paused && !isMicrophoneBusy }
    var isPlaying: Bool { passage != nil && phase == .playing }
    var canGoToPreviousSentence: Bool { passage != nil && sentenceIndex > 0 }
    var canGoToNextSentence: Bool {
        guard let passage else { return false }
        return sentenceIndex + 1 < passage.sentences.count || !queue.isEmpty || hasMessageToReadOn
    }
    /// Whether the passage is from a chat other than the one open in the window.
    var isReadingAnotherChat: Bool {
        guard let passage else { return false }
        return passage.groupIdHex != openGroupIdHex
    }

    /// Whether `messageId` is the message being read.
    func isReading(messageId: String) -> Bool {
        passage?.messageId == messageId
    }

    // MARK: Transport

    /// Starts reading a message from its first sentence, replacing whatever was being read. A
    /// request built from a revision the window no longer holds (edited or deleted while the menu
    /// was open), or for a disappearing message that has expired since, reads nothing. While the
    /// microphone is busy it does nothing at all, and whatever was being read stays as it was.
    ///
    /// The messages after it follow, to the end of the chat. In a chat opted into Auto-Read, what
    /// already waited there is kept.
    func start(_ request: ReadAloudRequest) {
        guard !isMicrophoneBusy else { return }
        let waiting = passage?.groupIdHex == request.groupIdHex
        // Releases the focus too, so a request that reads nothing leaves no holder behind.
        clearPassage()
        if !waiting { queue.discardWaiting() }
        notice = nil
        startsAreSuppressed = false
        queue.remove(messageId: request.messageId)
        if let current = source(request.messageId),
            current.isDeleted || current.digest != request.sourceDigest
        {
            notice = .sourceUnavailable
        } else if isExpired(request) {
            notice = .sourceUnavailable
        } else {
            readsOn = begin(request, as: .playing)
        }
        if passage == nil {
            queue.discardWaiting()
        } else if !waiting, tailFeed?.groupIdHex == request.groupIdHex {
            // Followed until now only for what arrives; what is unread after the message follows it too.
            if baseline == .arrivalsOnly { baseline = .stillUnread }
            queue.appendUnread(after: request.messageId, heard: heardMessageIds)
        }
        sessionDidChange(baseline: .stillUnread)
    }

    func togglePause() {
        isPlaying ? pause() : resume()
    }

    func pause() {
        guard passage != nil, phase == .playing else { return }
        phase = .paused
        if currentUtterance != nil { speaker.pause() }
        updateMediaControls()
    }

    func resume() {
        guard canResume else { return }
        phase = .playing
        claimFocus()
        if currentUtterance != nil {
            speaker.resume()
        } else {
            speakCurrentSentence()
        }
        updateMediaControls()
    }

    /// The next sentence, or after the passage's last one the next message waiting.
    func nextSentence() {
        guard canGoToNextSentence, let passage else { return }
        if sentenceIndex + 1 < passage.sentences.count {
            move(to: sentenceIndex + 1)
        } else {
            advance()
        }
    }

    func previousSentence() {
        guard canGoToPreviousSentence else { return }
        move(to: sentenceIndex - 1)
    }

    /// The listener's Stop, wherever they pressed it: ends the session and drops what waits. The
    /// transport goes away, and with it the fallback-voice notice, which was about the passage.
    func stop() {
        startsAreSuppressed = true
        endSession()
    }

    func dismissNotice() {
        notice = nil
    }

    // MARK: Source

    /// Stops reading when the open chat's window says the passage is stale: its message was deleted,
    /// or edited since the passage was built. A message the window no longer holds (scrolled out of
    /// it) is still the same message, and keeps playing.
    func reconcile() {
        guard let passage, let current = source(passage.messageId) else { return }
        checkPassage(against: current)
    }

    /// Something the feeds do not carry changed: the block list, or what is deleted from this
    /// device.
    func recheckSources() {
        if let window = heldWindow { tailWindowDidChange(window) }
        guard let passage else { return }
        if isWithheld(sender: passageSender, messageId: passage.messageId, in: passage.groupIdHex) {
            endSession(notice: .sourceUnavailable)
        } else if awaitsNext {
            advance()
        }
    }

    /// The account or the conversation that owns this is going away: nothing is read afterwards.
    func end() {
        openGroupIdHex = nil
        endSession()
        notice = nil
    }

    /// White Noise was locked: what was being read ends, and nothing of it is said on the lock screen.
    /// The open chat stays open behind it, so its arrivals can start speech again once unlocked;
    /// until then no chat is visible (`ReadAloudContinuation.isChatVisible`).
    func appDidLock() {
        endSession()
        notice = nil
    }

    private func checkPassage(against current: MessageTranslationSource) {
        guard let passage else { return }
        if current.isDeleted || current.digest != passage.sourceDigest {
            endSession(notice: .sourceUnavailable)
        }
    }

    private func isExpired(_ request: ReadAloudRequest) -> Bool {
        guard let expiresAt = request.expiresAt else { return false }
        return expiresAt <= now()
    }

    /// Whether the message is one the app no longer shows: from someone blocked, or deleted from
    /// this device. An unread block list does not say anyone is blocked here; what starts by itself
    /// waits for it in `tailWindowDidChange`.
    private func isWithheld(sender: String?, messageId: String, in groupIdHex: String) -> Bool {
        if let sender, continuation.blockedAccountIDs()?.contains(sender.lowercased()) == true { return true }
        return continuation.isHidden(groupIdHex, messageId)
    }

    // MARK: Chats

    /// A chat was opened. `firstUnreadMessageId` is where its unread messages began then, before
    /// showing it marked them read. They are read if it is opted into Auto-Read and nothing else
    /// is being read.
    func conversationDidOpen(groupIdHex: String, firstUnreadMessageId: String?) {
        openGroupIdHex = groupIdHex
        startsAreSuppressed = false
        updateFeeds(baseline: firstUnreadMessageId.map { .unread(from: $0) } ?? .arrivalsOnly)
    }

    /// The chat is no longer open. A session attached to it goes on.
    func conversationDidClose(groupIdHex: String) {
        guard openGroupIdHex == groupIdHex else { return }
        openGroupIdHex = nil
        updateFeeds()
    }

    /// The chat is being deleted from this Mac. That can fail and leave the chat open, so it is still
    /// followed until it is gone.
    func conversationIsUnavailable(groupIdHex: String) {
        if passage?.groupIdHex == groupIdHex { endSession(notice: .sourceUnavailable) }
    }

    /// The chat was deleted from this Mac (`DeletedChat`), and its stored choice with it. What is held
    /// here goes too, so the next save does not write it back.
    func conversationWasDeleted(groupIdHex: String) {
        conversationIsUnavailable(groupIdHex: groupIdHex)
        conversationDidClose(groupIdHex: groupIdHex)
        autoReadGroupIds.remove(groupIdHex)
    }

    /// MarmotKit replaced the chat with another that has its messages (`ChatReplacement`), and the
    /// stored choice has moved to it. What is held here follows, and reading goes on.
    func conversationWasReplaced(groupIdHex oldGroupIdHex: String, by newGroupIdHex: String) {
        guard oldGroupIdHex != newGroupIdHex else { return }
        if autoReadGroupIds.remove(oldGroupIdHex) != nil { autoReadGroupIds.insert(newGroupIdHex) }
        if openGroupIdHex == oldGroupIdHex { openGroupIdHex = newGroupIdHex }
        if passage?.groupIdHex == oldGroupIdHex {
            passage?.groupIdHex = newGroupIdHex
            messageFeed?.feed?.stop()
            messageFeed = nil
        }
        if tailFeed?.groupIdHex == oldGroupIdHex {
            // The queue stays: what was seen in the old chat is no arrival in the new one.
            queue.move(to: newGroupIdHex)
            followTail(of: newGroupIdHex)
        }
        updateFeeds()
    }

    // MARK: Auto-Read

    func isAutoReadOn(groupIdHex: String) -> Bool {
        autoReadGroupIds.contains(groupIdHex)
    }

    /// Opts a chat in or out. Opted in, what is still unread in it is read, after the passage when
    /// that is from the same chat. Opted out, what waits is dropped and the passage finishes.
    func setAutoRead(_ isOn: Bool, groupIdHex: String) {
        guard isOn != isAutoReadOn(groupIdHex: groupIdHex) else { return }
        let groupIds: Set<String>
        do {
            groupIds = try continuation.saveAutoRead(isOn, groupIdHex)
        } catch {
            notice = .autoReadNotSaved
            return
        }
        if notice == .autoReadNotSaved { notice = nil }
        autoReadGroupIds = groupIds
        if isOn { startsAreSuppressed = false }
        sessionDidChange(baseline: .stillUnread)
    }

    // MARK: Feeds

    /// Follows what the session, or with none the open chat, needs followed, and nothing else.
    /// `baseline` is for a chat's newest messages followed from here on; one already followed is
    /// past its first window.
    private func updateFeeds(baseline: ReadAloudQueue.Baseline = .arrivalsOnly) {
        let tailGroup = followedTailGroup
        if tailFeed?.groupIdHex != tailGroup {
            queue = ReadAloudQueue(since: UInt64(max(0, now().timeIntervalSince1970)))
            self.baseline = baseline
            followTail(of: tailGroup)
        }
        let messageId = followedMessageId
        if messageFeed?.messageId != messageId {
            messageFeed?.feed?.stop()
            messageFeed = nil
            surroundings = nil
            if let messageId, let passage {
                let feed = continuation.makeFeed(passage.groupIdHex, .message(messageId)) { [weak self] event in
                    self?.messageFeedDidReport(event)
                }
                messageFeed = (messageId, feed)
            }
        }
    }

    private func followTail(of groupIdHex: String?) {
        tailFeed?.feed?.stop()
        tailFeed = nil
        heldWindow = nil
        guard let groupIdHex else { return }
        let feed = continuation.makeFeed(groupIdHex, .tail) { [weak self] event in
            self?.tailFeedDidReport(event)
        }
        tailFeed = (groupIdHex, feed)
    }

    private var followedTailGroup: String? {
        if let passage { return isAutoReadOn(groupIdHex: passage.groupIdHex) ? passage.groupIdHex : nil }
        guard let openGroupIdHex, !startsAreSuppressed, isAutoReadOn(groupIdHex: openGroupIdHex) else { return nil }
        return openGroupIdHex
    }

    private var followedMessageId: String? {
        guard let passage else { return nil }
        if let searchedUpTo { return searchedUpTo }
        let needsOwnFeed = readsOn || awaitsSource || !queue.isInLastWindow(messageId: passage.messageId)
        return needsOwnFeed ? passage.messageId : nil
    }

    private func messageFeedDidReport(_ event: ReadAloudFeedEvent) {
        switch event {
        case .window(let window):
            surroundings = window
            if awaitsSource {
                confirmPassage(in: window)
            } else if awaitsNext {
                advance()
            } else {
                checkPassage(in: window)
                updateMediaControls()
            }
        case .failed(sourceGone: true) where awaitsSource:
            advance()
        case .failed(let sourceGone):
            endSession(notice: sourceGone ? .sourceUnavailable : .feedFailed)
        }
    }

    /// Reads the passage as its message is now, or goes on to the next one when it is gone, or expired
    /// while it was looked up.
    private func confirmPassage(in window: ReadAloudWindow) {
        guard let request = window.rows.first(where: { isReading(messageId: $0.messageId) })?.request,
            !isExpired(request), begin(request, as: phase)
        else {
            advance()
            return
        }
        updateMediaControls()
    }

    private func tailFeedDidReport(_ event: ReadAloudFeedEvent) {
        switch event {
        case .window(let window):
            let groupIdHex = tailFeed?.groupIdHex
            checkPassage(in: window)
            // Ending the session can move on to the open chat, whose queue this window is not for.
            guard tailFeed?.groupIdHex == groupIdHex else { return }
            tailWindowDidChange(window)
        case .failed(let sourceGone):
            // With nothing being read nothing is lost yet: the feed goes on trying.
            guard sourceGone || passage != nil else { return }
            // Not followed again until the chat is opened again or the listener starts reading.
            startsAreSuppressed = true
            endSession(notice: passage == nil ? nil : sourceGone ? .sourceUnavailable : .feedFailed)
        }
    }

    private func checkPassage(in window: ReadAloudWindow) {
        guard let passage, let row = window.rows.first(where: { $0.messageId == passage.messageId }) else { return }
        checkPassage(against: row.source)
    }

    private func tailWindowDidChange(_ window: ReadAloudWindow) {
        guard let groupIdHex = tailFeed?.groupIdHex else { return }
        // Until the block list has been read anyone may be blocked; the window waits for it.
        guard continuation.blockedAccountIDs() != nil else {
            heldWindow = window
            return
        }
        heldWindow = nil
        var shown = window
        for index in shown.rows.indices
        where isWithheld(
            sender: shown.rows[index].senderAccountIdHex, messageId: shown.rows[index].messageId, in: groupIdHex)
        {
            shown.rows[index].request = nil
        }
        queue.absorb(shown, baseline: baseline, after: passage?.messageId, heard: heardMessageIds)
        if passage != nil {
            // It may have left the window, or come back into it.
            sessionDidChange()
        } else if !queue.isEmpty {
            startWaiting(in: groupIdHex)
        }
    }

    /// Starts what arrived with nothing being read. With the microphone or a voice message in the
    /// way it waits, paused, for the listener to resume.
    private func startWaiting(in groupIdHex: String) {
        guard groupIdHex == openGroupIdHex, continuation.isChatVisible(groupIdHex) else {
            queue.discardWaiting()
            return
        }
        advance(as: isMicrophoneBusy || playbackFocus?.isHeld == true ? .paused : .playing)
    }

    // MARK: Speaking

    private var speaker: any ReadAloudSpeaking {
        if let speakerInstance { return speakerInstance }
        let speaker = makeSpeaker()
        speaker.onUtteranceFinished = { [weak self] token in self?.utteranceFinished(token) }
        speakerInstance = speaker
        return speaker
    }

    /// Takes up a request at its first sentence. False when it cannot be read: it has no sentence,
    /// or no voice is installed. One that is not known to be current waits for its own feed.
    @discardableResult
    private func begin(
        _ request: ReadAloudRequest, as phase: Phase, isCurrent: Bool = true
    ) -> Bool {
        guard
            let passage = ReadAloudPassage(
                groupIdHex: request.groupIdHex, messageId: request.messageId, text: request.text,
                sourceDigest: request.sourceDigest, language: request.language,
                languageSample: request.languageSample)
        else { return false }
        // What was said about an earlier passage; the Auto-Read choice still was not saved.
        if notice != .autoReadNotSaved { notice = nil }
        switch ReadAloudVoiceResolver.choose(
            for: passage.language, preferredLanguages: preferredLanguages(), voices: voices())
        {
        case .unavailable:
            notice = .noVoice
            return false
        case .matched(let identifier):
            voiceIdentifier = identifier
        case .fallback(let identifier):
            voiceIdentifier = identifier
            notice = .fallbackVoice
        }
        self.passage = passage
        passageSender = request.senderAccountIdHex
        awaitsSource = !isCurrent
        awaitsNext = false
        searchedUpTo = nil
        sentenceIndex = 0
        self.phase = phase
        if phase == .playing {
            claimFocus()
            speakCurrentSentence()
        }
        return true
    }

    /// Whether reading on finds, or may still find, a message after the passage.
    private var hasMessageToReadOn: Bool {
        guard readsOn, let surroundings else { return false }
        return surroundings.hasMoreAfter || rowsToReadOn(in: surroundings).contains { canRead($0) }
    }

    private func rowsToReadOn(in window: ReadAloudWindow) -> ArraySlice<ReadAloudWindow.Row> {
        let origin = searchedUpTo ?? passage?.messageId
        guard let index = window.rows.firstIndex(where: { $0.messageId == origin }) else { return [] }
        return window.rows[(index + 1)...]
    }

    private func canRead(_ row: ReadAloudWindow.Row) -> Bool {
        guard let passage, let request = row.request else { return false }
        return !isExpired(request)
            && !isWithheld(sender: row.senderAccountIdHex, messageId: row.messageId, in: passage.groupIdHex)
    }

    /// Goes on to the message after the passage in the chat, or waits for the feed that will tell
    /// which it is. False when there is none, and what waits in the queue is next.
    private func readOn(as phase: Phase) -> Bool {
        guard readsOn, messageFeed?.feed != nil else { return false }
        // Until the block list has been read anyone may be blocked; `recheckSources` comes back here.
        guard let window = surroundings, continuation.blockedAccountIDs() != nil else {
            awaitsNext = true
            return true
        }
        let rows = rowsToReadOn(in: window)
        for row in rows where canRead(row) {
            guard let request = row.request else { continue }
            queue.remove(messageId: row.messageId)
            if begin(request, as: phase) {
                sessionDidChange()
                return true
            }
            if notice == .noVoice { break }
        }
        if notice != .noVoice, window.hasMoreAfter, let last = rows.last {
            // Nothing here to read, such as a long run of the listener's own messages: look further.
            searchedUpTo = last.messageId
            awaitsNext = true
            updateFeeds()
            return true
        }
        // What waits in the queue is followed by the queue, not by the messages after it.
        readsOn = false
        return false
    }

    /// Goes on to the next message that can still be read, or ends the session.
    private func advance(as phase: Phase? = nil) {
        let phase = phase ?? self.phase
        stopSpeaking()
        if readOn(as: phase) { return }
        while let next = queue.popFirst() {
            guard !isExpired(next),
                !isWithheld(sender: next.senderAccountIdHex, messageId: next.messageId, in: next.groupIdHex)
            else { continue }
            let isCurrent = queue.isInLastWindow(messageId: next.messageId)
            if begin(next, as: phase, isCurrent: isCurrent) {
                sessionDidChange()
                return
            }
            if notice == .noVoice {
                // Nor will there be one for the next arrival.
                startsAreSuppressed = true
                break
            }
        }
        endSession()
    }

    /// Ends the session: the passage, what waits, and the feeds that only it needed.
    private func endSession(notice: ReadAloudNotice? = nil) {
        clearPassage()
        queue.discardWaiting()
        if let notice { self.notice = notice }
        sessionDidChange()
    }

    private func clearPassage() {
        stopSpeaking()
        passage = nil
        passageSender = nil
        readsOn = false
        awaitsSource = false
        awaitsNext = false
        searchedUpTo = nil
        sentenceIndex = 0
        phase = .paused
        playbackFocus?.release(focusID)
        focusID = nil
        if notice == .fallbackVoice { notice = nil }
    }

    private func sessionDidChange(baseline: ReadAloudQueue.Baseline = .arrivalsOnly) {
        updateFeeds(baseline: baseline)
        updateMediaControls()
    }

    private func updateMediaControls() {
        guard isActive else {
            mediaControls?.update(nil)
            return
        }
        if mediaControls == nil {
            mediaControls = continuation.makeMediaControls()
            mediaControls?.onCommand = { [weak self] command in self?.perform(command) }
        }
        mediaControls?.update(
            ReadAloudMediaState(
                isPlaying: isPlaying, canGoToPrevious: canGoToPreviousSentence, canGoToNext: canGoToNextSentence))
    }

    private func perform(_ command: ReadAloudMediaCommand) {
        guard isActive else { return }
        switch command {
        case .play: resume()
        case .pause: pause()
        case .togglePause: togglePause()
        case .next: nextSentence()
        case .previous: previousSentence()
        case .stop: stop()
        }
    }

    private func move(to index: Int) {
        stopSpeaking()
        if awaitsNext {
            awaitsNext = false
            searchedUpTo = nil
            updateFeeds()
        }
        sentenceIndex = index
        if phase == .playing { speakCurrentSentence() }
        updateMediaControls()
    }

    private func speakCurrentSentence() {
        guard !awaitsSource, !awaitsNext, let passage, passage.sentences.indices.contains(sentenceIndex) else { return }
        heardMessageIds.insert(passage.messageId)
        lastUtterance += 1
        currentUtterance = lastUtterance
        speaker.speak(passage.sentences[sentenceIndex], voiceIdentifier: voiceIdentifier, token: lastUtterance)
    }

    private func utteranceFinished(_ token: Int) {
        guard token == currentUtterance, let passage else { return }
        currentUtterance = nil
        if sentenceIndex + 1 < passage.sentences.count {
            sentenceIndex += 1
            if phase == .playing { speakCurrentSentence() }
            updateMediaControls()
        } else {
            advance()
        }
    }

    private func stopSpeaking() {
        guard currentUtterance != nil else { return }
        currentUtterance = nil
        speaker.stop()
    }

    private func claimFocus() {
        guard let playbackFocus, !playbackFocus.holds(focusID) else { return }
        focusID = playbackFocus.claim { [weak self] in
            self?.focusID = nil
            self?.pause()
        }
    }
}
