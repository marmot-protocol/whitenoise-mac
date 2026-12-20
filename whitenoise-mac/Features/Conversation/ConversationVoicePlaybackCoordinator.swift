import AVFoundation
import Foundation
import Observation

/// Resolved audio bytes ready for playback preparation.
nonisolated struct VoicePlaybackPayload: Equatable, Sendable {
    let payloadID: String
    let data: Data
}

/// Minimal playback seam over `AVAudioPlayer` so consecutive voice-note playback tests can drive
/// natural completion, interruption, speed updates, and late callbacks deterministically.
@MainActor
protocol AudioPlaybackControlling: AnyObject {
    var currentTime: TimeInterval { get set }
    var duration: TimeInterval { get }
    var rate: Float { get set }
    var onDidFinishPlaying: ((Bool) -> Void)? { get set }
    @discardableResult func play() -> Bool
    func stop()
}

@MainActor
final class AVAudioPlayerController: NSObject, AudioPlaybackControlling, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    var onDidFinishPlaying: ((Bool) -> Void)?

    init(player: AVAudioPlayer) {
        self.player = player
        super.init()
        self.player.delegate = self
    }

    var currentTime: TimeInterval {
        get { player.currentTime }
        set { player.currentTime = newValue }
    }

    var duration: TimeInterval {
        player.duration
    }

    var rate: Float {
        get { player.rate }
        set { player.rate = newValue }
    }

    @discardableResult
    func play() -> Bool {
        player.play()
    }

    func stop() {
        player.stop()
        player.currentTime = 0
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        player.currentTime = 0
        onDidFinishPlaying?(flag)
    }
}

/// Resolves the audio payload for the next voice note in a consecutive playback run.
///
/// Joins an in-flight download when the row is already `.loading`. If that row scrolls offscreen
/// and its viewport-owned task cancels the download back to `.idle`, this helper starts an
/// autoplay-owned download when automatic download policy allows it, rather than treating viewport
/// cancellation as an unavailable note.
@MainActor
enum VoiceNoteAutoplayPayloadLoader {
    static func resolve(
        stateStore: MediaDownloadStateStore,
        allowsAutomaticDownload: Bool,
        isStillValid: () -> Bool,
        startDownload: () async -> Void
    ) async -> VoicePlaybackPayload? {
        var startedOwnDownload = false
        for _ in 0..<4 {
            guard !Task.isCancelled, isStillValid() else { return nil }
            switch stateStore.state {
            case .loaded(let download):
                return VoicePlaybackPayload(payloadID: download.payload.id, data: download.payload.data)
            case .failed:
                return nil
            case .loading:
                await stateStore.waitUntilSettled()
            case .idle:
                guard !startedOwnDownload, allowsAutomaticDownload else { return nil }
                startedOwnDownload = true
                await startDownload()
            }
        }
        guard !Task.isCancelled, isStillValid(), case .loaded(let download) = stateStore.state else {
            return nil
        }
        return VoicePlaybackPayload(payloadID: download.payload.id, data: download.payload.data)
    }
}

/// Single active voice-note playback owner for one conversation (`ConversationViewModel`).
///
/// Advances chronologically to the next eligible voice note only after natural playback completion,
/// preserves playback speed across consecutive notes, and stops cleanly on manual stop, intervening
/// content, unavailable sources, recording/dictation, fullscreen media, or chat/account teardown.
@MainActor
@Observable
final class ConversationVoicePlaybackCoordinator {
    private(set) var activeItemID: VoicePlaybackItemID?
    private(set) var activePayloadID: String?
    private(set) var isPlaying = false
    private(set) var isPreparing = false
    private(set) var playbackProgress: CGFloat = 0
    private(set) var speed = AudioPlaybackSpeed.initial

    /// Ownership token fencing both detached audio-player preparation and `AVAudioPlayerDelegate`
    /// finish callbacks, neither of which can be cancelled synchronously once enqueued on AppKit's
    /// audio/main queue. Any stale completion or finish callback whose token does not match the
    /// current session is ignored so it can never mutate a replacement note or stopped chat.
    @ObservationIgnored private var activePlaybackToken: UUID?
    @ObservationIgnored private var activePlayer: (any AudioPlaybackControlling)?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private let playbackFocus: MessagePlaybackFocus?
    @ObservationIgnored private var playbackFocusID: UUID?

    @ObservationIgnored private var entriesProvider: @MainActor () -> [VoiceNoteTimelineEntry]
    @ObservationIgnored private var payloadLoader: @MainActor (VoicePlaybackItemID) async -> VoicePlaybackPayload?
    @ObservationIgnored private let preparePlayer: @Sendable (Data) async throws -> any AudioPlaybackControlling

    init(
        playbackFocus: MessagePlaybackFocus? = nil,
        entriesProvider: @escaping @MainActor () -> [VoiceNoteTimelineEntry] = { [] },
        payloadLoader: @escaping @MainActor (VoicePlaybackItemID) async -> VoicePlaybackPayload? = { _ in nil },
        preparePlayer: @escaping @Sendable (Data) async throws -> any AudioPlaybackControlling =
            ConversationVoicePlaybackCoordinator.defaultPreparePlayer
    ) {
        self.playbackFocus = playbackFocus
        self.entriesProvider = entriesProvider
        self.payloadLoader = payloadLoader
        self.preparePlayer = preparePlayer
    }

    func configure(
        entriesProvider: @escaping @MainActor () -> [VoiceNoteTimelineEntry],
        payloadLoader: @escaping @MainActor (VoicePlaybackItemID) async -> VoicePlaybackPayload?
    ) {
        self.entriesProvider = entriesProvider
        self.payloadLoader = payloadLoader
    }

    func isPlaying(_ itemID: VoicePlaybackItemID) -> Bool {
        activeItemID == itemID && isPlaying
    }

    func isPreparing(_ itemID: VoicePlaybackItemID) -> Bool {
        activeItemID == itemID && isPreparing
    }

    func isActive(_ itemID: VoicePlaybackItemID) -> Bool {
        activeItemID == itemID && (isPlaying || isPreparing)
    }

    func progress(for itemID: VoicePlaybackItemID) -> CGFloat {
        activeItemID == itemID ? playbackProgress : 0
    }

    func togglePlayback(itemID: VoicePlaybackItemID, payload: VoicePlaybackPayload) {
        if isActive(itemID) {
            stop()
        } else {
            play(itemID: itemID, payload: payload)
        }
    }

    func play(itemID: VoicePlaybackItemID, payload: VoicePlaybackPayload) {
        isStopped = false
        startSession(itemID: itemID, knownPayload: payload)
    }

    func cycleSpeed() {
        speed = speed.next
        applyPlaybackSpeed()
        guard isPlaying, let activePlayer else { return }
        // `AVAudioPlayer` can ignore a rate assignment while playing until `play()` is re-issued,
        // and `play()` can reset rate to 1x, so apply on both sides.
        activePlayer.play()
        applyPlaybackSpeed()
    }

    /// Stops playback if the active message was deleted or removed from the conversation snapshot.
    func reconcile(presentMessageIDs: Set<String>) {
        guard let activeItemID, !presentMessageIDs.contains(activeItemID.messageId) else { return }
        stop()
    }

    /// Stops playback if the active item's underlying payload bytes changed (e.g. replacement).
    func handlePayloadChange(itemID: VoicePlaybackItemID, newPayloadID: String) {
        guard activeItemID == itemID, let activePayloadID, activePayloadID != newPayloadID else { return }
        stop()
    }

    /// Ends the active playback session permanently until the next explicit `play(...)`.
    func stop() {
        isStopped = true
        resetActiveSession()
    }

    // MARK: - Private

    private func startSession(itemID: VoicePlaybackItemID, knownPayload: VoicePlaybackPayload?) {
        resetActiveSession()
        let token = UUID()
        activePlaybackToken = token
        activeItemID = itemID
        activePayloadID = knownPayload?.payloadID
        isPreparing = true
        isPlaying = false
        playbackProgress = 0
        playbackFocusID = playbackFocus?.claim { [weak self] in
            self?.stop()
        }

        let loadPayload = payloadLoader
        let prepare = preparePlayer
        preparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let resolvedPayload: VoicePlaybackPayload?
            if let knownPayload {
                resolvedPayload = knownPayload
            } else {
                resolvedPayload = await loadPayload(itemID)
            }
            guard !Task.isCancelled, self.ownsPlayback(token: token) else { return }
            guard let payload = resolvedPayload else {
                self.resetActiveSession()
                return
            }
            self.activePayloadID = payload.payloadID

            do {
                let controller = try await prepare(payload.data)
                guard !Task.isCancelled, self.ownsPlayback(token: token) else {
                    controller.stop()
                    return
                }
                self.beginPlaying(controller: controller, itemID: itemID, token: token)
            } catch {
                guard self.ownsPlayback(token: token) else { return }
                self.resetActiveSession()
            }
        }
    }

    private func beginPlaying(
        controller: any AudioPlaybackControlling,
        itemID: VoicePlaybackItemID,
        token: UUID
    ) {
        activePlayer = controller
        isPreparing = false
        controller.onDidFinishPlaying = { [weak self] successfully in
            self?.handlePlayerDidFinish(itemID: itemID, token: token, successfully: successfully)
        }
        applyPlaybackSpeed()
        let started = controller.play()
        guard started else {
            resetActiveSession()
            return
        }
        applyPlaybackSpeed()
        isPlaying = true
        updatePlaybackProgress()
        monitorPlaybackProgress(token: token)
    }

    private func handlePlayerDidFinish(itemID: VoicePlaybackItemID, token: UUID, successfully: Bool) {
        guard ownsPlayback(token: token) else { return }
        guard successfully else {
            resetActiveSession()
            return
        }
        let entries = entriesProvider()
        guard let nextItemID = VoiceNoteAutoplayPolicy.nextItem(after: itemID, in: entries) else {
            resetActiveSession()
            return
        }
        startSession(itemID: nextItemID, knownPayload: nil)
    }

    private func ownsPlayback(token: UUID) -> Bool {
        !isStopped && activePlaybackToken == token
    }

    private func applyPlaybackSpeed() {
        activePlayer?.rate = speed.rate
    }

    private func resetActiveSession() {
        activePlaybackToken = nil
        preparationTask?.cancel()
        preparationTask = nil
        progressTask?.cancel()
        progressTask = nil
        activePlayer?.onDidFinishPlaying = nil
        activePlayer?.stop()
        activePlayer = nil
        playbackFocus?.release(playbackFocusID)
        playbackFocusID = nil
        activeItemID = nil
        activePayloadID = nil
        isPreparing = false
        isPlaying = false
        playbackProgress = 0
    }

    private func monitorPlaybackProgress(token: UUID) {
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.ownsPlayback(token: token), self.isPlaying else { return }
                self.updatePlaybackProgress()
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func updatePlaybackProgress() {
        guard let activePlayer, activePlayer.duration > 0 else {
            playbackProgress = 0
            return
        }
        playbackProgress = min(1, max(0, CGFloat(activePlayer.currentTime / activePlayer.duration)))
    }

    private nonisolated static func defaultPreparePlayer(data: Data) async throws -> any AudioPlaybackControlling {
        let prepared = try await Task.detached(priority: .userInitiated) {
            guard MediaContentSniffer.audioVisualFormat(of: data) != nil else {
                throw MediaContentSniffer.UnsupportedContent()
            }
            let audioPlayer = try AVAudioPlayer(data: data)
            audioPlayer.enableRate = true
            audioPlayer.prepareToPlay()
            return PreparedMessageAudioPlayer(player: audioPlayer)
        }.value
        return await MainActor.run {
            AVAudioPlayerController(player: prepared.player)
        }
    }
}
