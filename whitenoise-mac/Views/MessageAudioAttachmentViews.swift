import AVFoundation
import SwiftUI

private extension View {
    /// The circular well behind an audio row's control. Shared by the placeholder's spinner and
    /// retry icon and by the player's play/stop icon, so a finished download swaps the glyph
    /// without moving anything around it.
    func audioRowControlChrome(isOutgoing: Bool) -> some View {
        frame(width: 30, height: 30)
            .background {
                Circle()
                    .fill(AttachmentRowPalette.controlFill(isOutgoing: isOutgoing))
            }
            .contentShape(Circle())
    }

    /// The 34 × 22 pt pill behind an audio row's playback-speed label, a capsule counterpart to
    /// `audioRowControlChrome`. Its width is fixed rather than hugging the label because the three
    /// labels are not the same width, so a self-sizing pill would shove the waveform sideways on
    /// every click of the badge.
    func audioRowSpeedChrome(isOutgoing: Bool) -> some View {
        frame(width: 34, height: 22)
            .background {
                Capsule()
                    .fill(AttachmentRowPalette.controlFill(isOutgoing: isOutgoing))
            }
    }
}

/// The geometry every audio attachment row shares, whatever its download state: the Mac's compact
/// player — a 30 pt circular control, then the 24 pt waveform with the duration beneath it, and the
/// speed capsule — 10 pt in from the shell's sides and 8 pt from its top and bottom.
///
/// The placeholder and the loaded player both render through this so the row cannot reflow as a
/// download finishes — only the control's glyph changes. Nothing here shows the file name; an
/// audio attachment is almost always a voice recording whose name the sender never chose.
struct MessageAudioRow<Control: View, SpeedControl: View>: View {
    static var waveformHeight: CGFloat { 24 }
    /// The player's content width inside the 6 pt shell: a 260 pt bubble for a voice note alone.
    static var shellContentWidth: CGFloat { 260 - 2 * MessageReplyMediaLayout.outerInset }

    let bars: [ComposerAudioWaveformBar]
    let progress: CGFloat
    let durationLabel: String
    let isOutgoing: Bool
    @ViewBuilder let control: Control
    @ViewBuilder let speedControl: SpeedControl

    var body: some View {
        // Aligned on the waveform's own midline rather than on the row box. The duration label
        // hangs below the bars, so the box's centre sits lower than they do; only the middle column
        // states its guide, and the control and the badge meet the bars at their own centres.
        HStack(alignment: .audioRowWaveformCenter, spacing: 10) {
            control

            VStack(alignment: .leading, spacing: 5) {
                ComposerAudioWaveformView(
                    bars: bars,
                    progress: progress,
                    barColor: AttachmentRowPalette.waveformBar(isOutgoing: isOutgoing),
                    playedColor: AttachmentRowPalette.waveformPlayedBar(isOutgoing: isOutgoing)
                )
                .frame(height: Self.waveformHeight)

                Text(durationLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.audioRowWaveformCenter) { _ in Self.waveformHeight / 2 }

            speedControl
        }
        .padding(.horizontal, 10 - MessageReplyMediaLayout.outerInset)
        .padding(.vertical, 8 - MessageReplyMediaLayout.outerInset)
        .foregroundStyle(AttachmentRowPalette.content(isOutgoing: isOutgoing))
        .frame(minWidth: Self.shellContentWidth, maxWidth: .infinity, alignment: .leading)
    }
}

/// `nonisolated` because `AlignmentID.defaultValue` is: the module defaults to MainActor
/// isolation, which would otherwise isolate the conformance and the alignment constant with it.
nonisolated extension VerticalAlignment {
    /// The midline of an audio row's waveform, so the play control and the speed badge sit level
    /// with the bars instead of with the box the bars and their duration label share.
    private enum AudioRowWaveformCenter: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    static let audioRowWaveformCenter = VerticalAlignment(AudioRowWaveformCenter.self)
}

/// The `1x` / `1.5x` / `2x` pill at the trailing edge of an audio row.
///
/// Rendered by `MessageAudioAttachmentPlayer` as a button's label and by
/// `MessageAudioAttachmentPlaceholder` as inert text, so a finished download turns the badge live
/// without moving anything around it — the same reason both rows share `MessageAudioRow` itself.
struct MessageAudioSpeedBadge: View {
    let speed: AudioPlaybackSpeed
    let isOutgoing: Bool
    // Read here rather than passed in so the badge re-renders on a language switch: the decimal
    // separator in `1.5x` is language-specific, and the environment locale is the only form of the
    // preference SwiftUI tracks as a dependency.
    @Environment(\.locale) private var locale

    var body: some View {
        Text(speed.label(locale: locale))
            .font(.caption2.weight(.bold))
            .lineLimit(1)
            .audioRowSpeedChrome(isOutgoing: isOutgoing)
    }
}

/// An audio attachment with no payload to play yet — one still downloading, or one still on its
/// way out.
///
/// It stands in for `MessageAudioAttachmentPlayer` at exactly the same size, which is the whole
/// point: the spinner sits in the well the play button lands in, so the row swaps a glyph rather
/// than reflowing when the payload arrives. A download defaults to flat fallback bars and a `--:--`
/// duration because neither the real waveform nor the real duration is known before it lands — the
/// mac's imeta reference carries only `dim` and `thumbhash`. A send passes both in: the sender
/// recorded the audio, so this client already knows them.
///
/// Audio deliberately does not fall back to `MessageAttachmentStatusRow`: that row leads with the
/// file name and the raw media type, which is the wrong thing to show for a voice message and
/// reflows the bubble once playback is ready.
struct MessageAudioAttachmentPlaceholder: View {
    let isOutgoing: Bool
    let accessibilityLabel: String
    var bars: [ComposerAudioWaveformBar] = ComposerAudioWaveformPresentation.fallbackPlaybackBars
    var durationLabel: String = MediaDurationLabel.placeholder
    /// `nil` while the payload is still in flight; set once it has failed and can be retried.
    var retryAction: (() -> Void)?
    /// What the retry control's tooltip says. A download is retried; a send that never left is not.
    var retryHelp: String = L10n.string("Retry download")
    var retrySystemImage = "arrow.clockwise"
    /// Shows an idle play glyph for failed sends and for audio covered by a shared progress indicator.
    var isSettled = false

    var body: some View {
        MessageAudioRow(
            bars: bars,
            progress: 0,
            durationLabel: durationLabel,
            isOutgoing: isOutgoing,
            control: {
                if let retryAction {
                    Button(action: retryAction) {
                        Image(systemName: retrySystemImage)
                            .font(.subheadline.weight(.bold))
                            .audioRowControlChrome(isOutgoing: isOutgoing)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(retryHelp)
                    .accessibilityLabel(retryHelp)
                } else if isSettled {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .opacity(0.4)
                        .audioRowControlChrome(isOutgoing: isOutgoing)
                        .accessibilityHidden(true)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AttachmentRowPalette.content(isOutgoing: isOutgoing))
                        .audioRowControlChrome(isOutgoing: isOutgoing)
                }
            },
            // Inert until the payload arrives: there is no player to set a rate on yet, and the
            // badge is here so the finished download does not reflow the row around it.
            speedControl: {
                MessageAudioSpeedBadge(speed: .initial, isOutgoing: isOutgoing)
            }
        )
        .accessibilityElement(children: retryAction == nil ? .combine : .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct PreparedMessageAudioPlayer: @unchecked Sendable {
    let player: AVAudioPlayer
}

@MainActor
final class MessageAudioPlayerDelegate: NSObject, AVAudioPlayerDelegate {
    var onDidFinishPlaying: (() -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        player.currentTime = 0
        onDidFinishPlaying?()
    }
}

struct MessageAudioAttachmentPlayer: View {
    let download: MessageMediaDownload
    let isOutgoing: Bool
    var coordinator: ConversationVoicePlaybackCoordinator? = nil
    var itemID: VoicePlaybackItemID? = nil
    @Environment(\.locale) private var locale
    /// The conversation's playback focus: playing this note pauses Read Aloud, and Read Aloud
    /// starting stops this note.
    @Environment(\.messagePlaybackFocus) private var playbackFocus
    @State private var playbackFocusID: UUID?
    @State private var player: AVAudioPlayer?
    @State private var isPlaying = false
    @State private var playbackPreparationID: UUID?
    @State private var playbackProgress: CGFloat = 0
    @State private var metadata: MediaWaveformAnalyzer.Metadata?
    @State private var metadataPayloadID: String?
    @State private var waveformBars = ComposerAudioWaveformPresentation.fallbackPlaybackBars
    @State private var playbackMonitor: Task<Void, Never>?
    @State private var audioPlayerDelegate = MessageAudioPlayerDelegate()
    /// Fallback per-row speed when rendered standalone without a conversation playback coordinator.
    @State private var speed = AudioPlaybackSpeed.initial

    private var activeIsPlaying: Bool {
        if let coordinator, let itemID {
            return coordinator.isPlaying(itemID)
        }
        return isPlaying
    }

    private var activeIsPreparing: Bool {
        if let coordinator, let itemID {
            return coordinator.isPreparing(itemID)
        }
        return playbackPreparationID != nil
    }

    private var activeProgress: CGFloat {
        if let coordinator, let itemID {
            return coordinator.progress(for: itemID)
        }
        return playbackProgress
    }

    private var activeSpeed: AudioPlaybackSpeed {
        coordinator?.speed ?? speed
    }

    var body: some View {
        MessageAudioRow(
            bars: visibleWaveformBars,
            progress: activeProgress,
            durationLabel: durationLabel,
            isOutgoing: isOutgoing,
            control: {
                Button {
                    Task { await togglePlayback() }
                } label: {
                    // Stop rather than iOS's pause: playback here starts over each time.
                    Image(systemName: activeIsPlaying || activeIsPreparing ? "stop.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .audioRowControlChrome(isOutgoing: isOutgoing)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(activeIsPlaying || activeIsPreparing ? L10n.string("Stop") : L10n.string("Play"))
                .accessibilityLabel(activeIsPlaying || activeIsPreparing ? L10n.string("Stop") : L10n.string("Play"))
            },
            speedControl: {
                Button(action: cycleSpeed) {
                    MessageAudioSpeedBadge(speed: activeSpeed, isOutgoing: isOutgoing)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(L10n.string("Playback speed"))
                .accessibilityLabel(L10n.string("Playback speed"))
                .accessibilityValue(activeSpeed.label(locale: locale))
            }
        )
        // Standalone rows own their own `AVAudioPlayer` and stop on offscreen scroll/disappear.
        // Conversation rows delegate ownership to `ConversationVoicePlaybackCoordinator`, so
        // `stopPlayback()` only tears down local standalone state and lets coordinated playback
        // continue across scroll or offscreen consecutive voice notes until stopped or chat exit.
        .onTranscriptVisibilityChange(threshold: 0.01) { isVisible in
            guard !isVisible else { return }
            stopPlayback()
        }
        .onDisappear {
            stopPlayback()
        }
        // The prepared `AVAudioPlayer` is built from a specific payload's bytes; if this
        // view's identity outlives a change of `download.payload.id` (e.g. an edited or
        // progressively updated attachment), drop the stale player so `startPlayback`
        // rebuilds it for the new payload instead of replaying the previous one. See #339.
        .onChange(of: download.payload.id) { _, newPayloadID in
            if let coordinator, let itemID {
                coordinator.handlePayloadChange(itemID: itemID, newPayloadID: newPayloadID)
            } else {
                stopPlayback()
                player = nil
            }
        }
        .task(id: download.payload.id) {
            let payloadID = download.payload.id
            if metadataPayloadID != payloadID {
                metadata = nil
                waveformBars = ComposerAudioWaveformPresentation.fallbackPlaybackBars
            }
            let loaded = await MessageAudioMetadataCache.shared.metadata(for: download)
            let loadedWaveformBars = ComposerAudioWaveformPresentation.bars(for: loaded.samples)
            guard !Task.isCancelled else { return }
            metadata = loaded
            metadataPayloadID = payloadID
            waveformBars = loadedWaveformBars
        }
    }

    private var visibleMetadata: MediaWaveformAnalyzer.Metadata? {
        metadataPayloadID == download.payload.id ? metadata : nil
    }

    private var visibleWaveformBars: [ComposerAudioWaveformBar] {
        ComposerAudioWaveformPresentation.visiblePlaybackBars(
            loadedBars: waveformBars,
            metadataPayloadID: metadataPayloadID,
            currentPayloadID: download.payload.id
        )
    }

    /// The time left to play, as iOS counts it down.
    private var durationLabel: String {
        if let durationSeconds = visibleMetadata?.durationSeconds {
            return MediaDurationLabel.string(for: durationSeconds * (1 - Double(activeProgress)))
        }
        return download.sizeLabel
    }

    private func togglePlayback() async {
        if let coordinator, let itemID {
            coordinator.togglePlayback(
                itemID: itemID,
                payload: VoicePlaybackPayload(payloadID: download.payload.id, data: download.payload.data)
            )
            return
        }
        if isPlaying || playbackPreparationID != nil {
            stopPlayback()
        } else {
            await startPlayback()
        }
    }

    private func startPlayback() async {
        var preparationID: UUID?
        do {
            if player == nil {
                let data = download.payload.data
                let nextPreparationID = UUID()
                preparationID = nextPreparationID
                playbackPreparationID = nextPreparationID
                let preparedPlayer = try await Task.detached(priority: .userInitiated) {
                    // Only the containers the app plays reach AudioToolbox's parser.
                    guard case .success = ReceivedMediaProcessor.shared.validateAudioVisualPayload(data) else {
                        throw MediaContentSniffer.UnsupportedContent()
                    }
                    let audioPlayer = try AVAudioPlayer(data: data)
                    // `rate` is only honoured when rate control is armed before the player
                    // prepares its buffers, so the speed badge has to be enabled here — doing it
                    // on the first click of the badge is too late and leaves playback at 1x.
                    audioPlayer.enableRate = true
                    audioPlayer.prepareToPlay()
                    return PreparedMessageAudioPlayer(player: audioPlayer)
                }.value.player
                guard playbackPreparationID == nextPreparationID else { return }
                playbackPreparationID = nil
                player = preparedPlayer
                preparedPlayer.delegate = audioPlayerDelegate
            }
            audioPlayerDelegate.onDidFinishPlaying = handlePlaybackFinished
            applyPlaybackSpeed()
            player?.play()
            applyPlaybackSpeed()
            isPlaying = true
            if !(playbackFocus?.holds(playbackFocusID) ?? true) {
                playbackFocusID = playbackFocus?.claim { stopPlayback() }
            }
            updatePlaybackProgress()
            monitorPlaybackProgress()
        } catch {
            if preparationID == nil || playbackPreparationID == preparationID {
                playbackPreparationID = nil
                isPlaying = false
            }
        }
    }

    /// Advance the badge one step, wrapping 2x back to 1x, and make the new rate audible at once.
    ///
    /// Nothing is loaded on the first click of a row that has never played, and that is fine: the
    /// selection is remembered in `speed` and `startPlayback` applies it to the player it prepares.
    private func cycleSpeed() {
        if let coordinator {
            coordinator.cycleSpeed()
            return
        }
        speed = speed.next
        applyPlaybackSpeed()
        guard isPlaying else { return }
        // A rate assigned to an already-playing `AVAudioPlayer` does not always take until the
        // player is told to play again, and `play()` in turn can reset the rate to 1 — so the new
        // speed is applied on both sides of the call. Without this the change is inaudible until
        // the listener stops and restarts the note.
        player?.play()
        applyPlaybackSpeed()
    }

    private func applyPlaybackSpeed() {
        player?.rate = speed.rate
    }

    private func stopPlayback() {
        playbackPreparationID = nil
        audioPlayerDelegate.onDidFinishPlaying = nil
        player?.stop()
        player?.currentTime = 0
        finishPlayback()
    }

    private func handlePlaybackFinished() {
        finishPlayback()
    }

    private func finishPlayback() {
        playbackMonitor?.cancel()
        playbackMonitor = nil
        playbackFocus?.release(playbackFocusID)
        playbackFocusID = nil
        isPlaying = false
        playbackProgress = 0
    }

    private func monitorPlaybackProgress() {
        playbackMonitor?.cancel()
        playbackMonitor = Task { @MainActor in
            while !Task.isCancelled, isPlaying {
                updatePlaybackProgress()
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func updatePlaybackProgress() {
        guard let player, player.duration > 0 else {
            playbackProgress = 0
            return
        }
        playbackProgress = min(1, max(0, CGFloat(player.currentTime / player.duration)))
    }
}
