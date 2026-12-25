import AVFoundation
import SwiftUI

/// The composer while the mic is hot (M-185), laid out as Signal's: the field's capsule holds the
/// softly blinking red microphone, the elapsed time and the take, which grows across the field,
/// then two text buttons inside the field's trailing end, 4 pt from its edge like the Send disc:
/// **Cancel** (throws the take away), a flat gray capsule, and **Send** (sends it as it is), the
/// black one (M-193). Escape stops the take into the voice-draft bar, where it can be played
/// back before sending, unless the in-chat search strip's field binds Escape
/// or a reply above the bar takes it first (the reply ends before the take, as in the field's
/// Escape order).
struct VoiceRecordingComposerView: View {
    /// The visible tail of the recording, oldest first.
    let samples: [CGFloat]
    let durationSeconds: Double
    var claimsEscape = true
    /// Stops the take into the voice-draft bar (Escape).
    var onStop: () -> Void = {}
    let onCancel: () -> Void
    let onSend: () -> Void

    var body: some View {
        HStack(spacing: ComposerFieldLayout.columnSpacing) {
            HStack(spacing: VoiceComposerFieldMetrics.timerSpacing) {
                VoiceRecordingMicIndicator()
                    .accessibilityAction(named: Text(L10n.string("Finish recording")), onStop)
                VoiceComposerDurationLabel(seconds: durationSeconds)
                VoiceRecordingWaveformView(
                    levels: samples,
                    window: .liveTail,
                    // Primary content rather than destructive red: the take is the composer doing
                    // what it was asked to; the red is the microphone's alone.
                    barColor: WNColor.textPrimary
                )
                .frame(maxWidth: .infinity)
                .frame(height: VoiceComposerFieldMetrics.waveformHeight)
            }
            .padding(.leading, ComposerFieldLayout.textColumn - ComposerFieldLayout.edgeInset)
            .padding(.trailing, VoiceComposerFieldMetrics.timerSpacing)

            Button(action: onCancel) {
                Text(L10n.string("Cancel"))
                    .font(.body)
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: MessagesLayout.composerInlineControlSize)
                    .background(Color(nsColor: .secondarySystemFill), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer.voiceRecording.cancel")

            Button(action: onSend) {
                Text(L10n.string("Send"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: MessagesLayout.composerInlineControlSize)
                    .background(WNColor.fillPrimary, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer.voiceRecording.send")
        }
        .modifier(VoiceComposerFieldSurface())
        .background {
            // The composer footer lives in the transcript's bottom accessory `NSHostingView` on
            // macOS 26+, where a hidden `.keyboardShortcut(.cancelAction)` button does not reliably
            // reach the main window's key-equivalent loop. Monitor bare Escape on this window.
            WindowEscapeKeyMonitor(isActive: claimsEscape, onEscape: onStop)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The recording's microphone: red, blinking softly on its own clock, still under Reduce Motion.
private struct VoiceRecordingMicIndicator: View {
    @State private var isDimmed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "mic.fill")
            .font(.body)
            .foregroundStyle(Color(nsColor: .systemRed))
            .opacity(isDimmed ? 0.35 : 1)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true),
                value: isDimmed
            )
            .onAppear { isDimmed = true }
            .frame(width: 20, height: MessagesLayout.composerInlineControlSize)
            .accessibilityLabel(L10n.string("Recording"))
    }
}

/// The text field's one-line geometry and surface, for the bars that take its place while a voice
/// message is recorded or staged, so the field keeps its glass, hairline and height throughout.
struct VoiceComposerFieldSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, ComposerFieldLayout.edgeInset)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: MessagesLayout.composerControlSize)
            .background {
                MessagesComposerFieldBackground()
            }
    }
}

enum VoiceComposerFieldMetrics {
    /// The staged take's width beside its timer in the voice-draft bar, so the time stays next to
    /// the bars instead of waiting at the far end of an empty strip.
    static let waveformMaxWidth: CGFloat = 240
    static let waveformHeight: CGFloat = 20
    static let timerSpacing: CGFloat = 8
    /// Fits "0:00" through "59:59" in monospaced digits.
    static let timerMinWidth: CGFloat = 34
}

/// The take's elapsed or remaining time beside its waveform.
private struct VoiceComposerDurationLabel: View {
    let seconds: Double

    var body: some View {
        Text(MediaDurationLabel.string(for: seconds))
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: VoiceComposerFieldMetrics.timerMinWidth, alignment: .leading)
    }
}

#Preview("Voice composer duration") {
    VoiceComposerDurationLabel(seconds: 8)
        .padding()
}

#Preview("Voice recording") {
    VoiceRecordingComposerView(
        samples: [0.2, 0.5, 0.85, 0.4, 0.7, 0.3, 0.9, 0.6, 0.45, 0.55],
        durationSeconds: 12.4,
        onCancel: {},
        onSend: {}
    )
    .padding()
    .frame(width: 480)
}

/// The composer once a recording has been stopped: trash it, listen back, or send it. It stands
/// in for the whole composer row — no text field, no emoji, no paperclip — because a recording is
/// sent as a message of its own rather than staged as one more attachment.
struct VoiceMessageDraftComposerView: View {
    let attachment: PendingMediaAttachment
    let isSending: Bool
    let canSend: Bool
    /// Worded by the shell exactly as it words it for the text composer.
    let sendHelp: String
    let onDiscard: () -> Void
    let onSend: () -> Void

    @State private var player: AVAudioPlayer?
    @State private var isPlaying = false
    /// Identifies the preparation currently allowed to install a player. A bare `Bool` cannot
    /// tell two overlapping preparations apart, so a take that finished late could pass the
    /// guard opened by a newer take and play the wrong recording. Matches the transcript row's
    /// player in `MessageAudioAttachmentViews`.
    @State private var playbackPreparationID: UUID?
    @State private var playbackProgress: CGFloat = 0
    @State private var elapsedSeconds: Double = 0
    @State private var playbackMonitor: Task<Void, Never>?
    @State private var playbackDelegate = MessageAudioPlayerDelegate()

    private var isPreparingPlayback: Bool {
        playbackPreparationID != nil
    }

    var body: some View {
        HStack(spacing: ComposerFieldLayout.columnSpacing) {
            // In the + column, where the recording's pulse dot was: the same spot now plays it back.
            Button {
                Task { await togglePlayback() }
            } label: {
                Label(playbackActionLabel, systemImage: isPlaying || isPreparingPlayback ? "stop.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .composerInlineControlLabel()
            }
            .buttonStyle(.plain)
            .help(playbackActionLabel)
            // `help` becomes the tooltip, not the label: an icon-only button needs the action
            // spelled out or VoiceOver is left announcing the SF Symbol.
            .accessibilityLabel(playbackActionLabel)
            .accessibilityIdentifier("composer.voiceDraft.playback")

            HStack(spacing: VoiceComposerFieldMetrics.timerSpacing) {
                // The strip the mic was drawing a moment ago, standing still: the same view, the
                // same bar width and pitch, the same length the take had reached. The transcript's
                // playback waveform is drawn on other terms — a fixed bar count divided into
                // whatever width it is given — which across a composer-wide bar lands each bar
                // about as wide as a finger.
                //
                // Unplayed bars are de-emphasized, played bars are full-strength content — the same
                // reading the transcript's audio rows use, so progress is legible as one hue at two
                // weights rather than two competing colors.
                VoiceRecordingWaveformView(
                    levels: attachment.waveformSamples,
                    window: .stopped(recordedSeconds: attachment.durationSeconds),
                    barColor: Color(nsColor: .secondaryLabelColor),
                    playback: VoiceRecordingWaveformView.PlaybackTint(
                        progress: playbackProgress,
                        playedColor: WNColor.textPrimary
                    )
                )
                .frame(maxWidth: VoiceComposerFieldMetrics.waveformMaxWidth)
                .frame(height: VoiceComposerFieldMetrics.waveformHeight)

                // Send shows its own progress while the message goes out, so the length stays
                // readable meanwhile.
                VoiceComposerDurationLabel(
                    seconds: isPlaying ? elapsedSeconds : (attachment.durationSeconds ?? 0)
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Discard sits with Send rather than at the far left: the two decisions the bar asks
            // for — throw it away or send it — belong next to each other, past the recording.
            Button(role: .destructive, action: discard) {
                Label(L10n.string("Delete recording"), systemImage: "trash")
                    .labelStyle(.iconOnly)
                    // Secondary like the other inline controls: red here would read as an error.
                    .foregroundStyle(.secondary)
                    .composerInlineControlLabel()
            }
            .buttonStyle(.plain)
            .disabled(isSending)
            .help(L10n.string("Delete recording"))
            .accessibilityLabel(L10n.string("Delete recording"))
            .accessibilityIdentifier("composer.voiceDraft.delete")

            // The text composer's own Send: the same disc, arrow and place. Pointer only: with no
            // text field here, a window-wide Return would also fire from a field elsewhere in the
            // window (the sidebar's search, a New Chat pane) and send the recording.
            ComposerInlineSendButton(
                title: sendHelp,
                systemImage: "arrow.up",
                isSending: isSending,
                canSend: canSend,
                accessibilityIdentifier: "composer.voiceDraft.send",
                action: send
            )
        }
        .modifier(VoiceComposerFieldSurface())
        // The player is built from one recording's bytes: if this view's identity outlives a
        // re-recording, drop it so playback cannot replay the discarded take.
        .onChange(of: attachment.id) { _, _ in
            stopPlayback()
            player = nil
        }
        .onDisappear {
            stopPlayback()
        }
    }

    /// Tracks the icon: preparing counts as playing, because the tap that starts playback is
    /// already cancellable by a second tap.
    private var playbackActionLabel: String {
        isPlaying || isPreparingPlayback ? L10n.string("Stop") : L10n.string("Play")
    }

    private func discard() {
        stopPlayback()
        onDiscard()
    }

    private func send() {
        guard !isSending else { return }
        stopPlayback()
        onSend()
    }

    private func togglePlayback() async {
        if isPlaying || isPreparingPlayback {
            stopPlayback()
        } else {
            await startPlayback()
        }
    }

    private func startPlayback() async {
        var preparationID: UUID?
        do {
            if player == nil {
                let data = attachment.data
                let nextPreparationID = UUID()
                preparationID = nextPreparationID
                playbackPreparationID = nextPreparationID
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let audioPlayer = try AVAudioPlayer(data: data)
                    audioPlayer.prepareToPlay()
                    return PreparedMessageAudioPlayer(player: audioPlayer)
                }.value.player
                // A newer take, a Stop, or a discard has moved the token on: this player is for a
                // recording the bar is no longer showing, so drop it rather than install it.
                guard playbackPreparationID == nextPreparationID else { return }
                playbackPreparationID = nil
                player = prepared
                prepared.delegate = playbackDelegate
            }
            playbackDelegate.onDidFinishPlaying = finishPlayback
            player?.play()
            isPlaying = true
            updatePlaybackProgress()
            monitorPlaybackProgress()
        } catch {
            // Only the still-current preparation may reset playback state; a stale failure must
            // not clear the token a live preparation is waiting on.
            if preparationID == nil || playbackPreparationID == preparationID {
                playbackPreparationID = nil
                isPlaying = false
            }
        }
    }

    private func stopPlayback() {
        playbackPreparationID = nil
        playbackDelegate.onDidFinishPlaying = nil
        player?.stop()
        finishPlayback()
    }

    /// The one rewind path, reached both by `stopPlayback()` and by the delegate when the recording
    /// plays out. Winding `currentTime` back here is what the natural end needs: `stop()` leaves the
    /// playhead where it was, so a player left at the end would make the next Play finish instantly.
    private func finishPlayback() {
        playbackMonitor?.cancel()
        playbackMonitor = nil
        player?.currentTime = 0
        isPlaying = false
        playbackProgress = 0
        elapsedSeconds = 0
    }

    private func monitorPlaybackProgress() {
        playbackMonitor?.cancel()
        playbackMonitor = Task { @MainActor in
            while !Task.isCancelled, isPlaying {
                updatePlaybackProgress()
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func updatePlaybackProgress() {
        guard let player, player.duration > 0 else { return }
        elapsedSeconds = player.currentTime
        playbackProgress = CGFloat(min(1, max(0, player.currentTime / player.duration)))
    }
}

#Preview("Voice message draft") {
    let recording = PendingMediaAttachment(
        id: UUID(),
        fileName: "voice-message.m4a",
        mediaType: "audio/mp4",
        data: Data(repeating: 0, count: 2048),
        dim: nil,
        durationSeconds: 7.5,
        waveformSamples: [0.2, 0.5, 0.85, 0.4, 0.7, 0.3, 0.9, 0.6],
        isVoiceMessage: true
    )
    VoiceMessageDraftComposerView(
        attachment: recording,
        isSending: false,
        canSend: true,
        sendHelp: L10n.string("Send"),
        onDiscard: {},
        onSend: {}
    )
    .padding()
    .frame(width: 480)
}
