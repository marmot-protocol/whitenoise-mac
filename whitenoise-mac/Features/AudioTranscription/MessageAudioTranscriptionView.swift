import SwiftUI

/// The line under a received recording's player: Transcribe, then the on-device transcript with
/// Show and Hide, or why there is none and what to do about it.
///
/// The player stays above it whatever happens here, so a recording that cannot be transcribed is
/// still one click from being heard. Its state lives in the conversation's
/// `AudioTranscriptionsViewModel`, not in the row: transcript cells are reused as the reader
/// scrolls, and a transcript belongs to its attachment, not to whichever cell shows it.
struct MessageAudioTranscriptionView: View {
    let model: AudioTranscriptionsViewModel
    let key: AudioTranscriptionKey
    let audio: DownloadedMediaPayload
    let isOutgoing: Bool
    /// Follows the bubble's hover-gated selection, as its text does: only the active bubble is
    /// backed by a selection view (whitenoise-mac#205).
    var isTextSelectable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch model.phase(for: key) {
            case nil:
                AudioTranscriptionActionButton(title: L10n.string("Transcribe"), isOutgoing: isOutgoing) {
                    model.transcribe(key, audio: audio.data)
                }
            case .working:
                AudioTranscriptionProgressLine(title: L10n.string("Transcribing…"), isOutgoing: isOutgoing) {
                    model.cancel(key)
                }
            case .downloadingModel:
                // Next to the player, "Downloading…" alone reads as the recording: say what it is.
                AudioTranscriptionProgressLine(
                    title: L10n.string("Downloading…"), detail: L10n.string("Download Speech Model"),
                    isOutgoing: isOutgoing
                ) {
                    model.cancel(key)
                }
            case .transcribed(let text, isShown: true):
                Text(text)
                    .font(MessageTypography.body)
                    .foregroundStyle(AttachmentRowPalette.content(isOutgoing: isOutgoing))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelectable(isTextSelectable)
                    // VoiceOver names what the words are: the recording's, read under its player.
                    .accessibilityLabel(L10n.string("Voice message"))
                    .accessibilityValue(text)
                    .accessibilityIdentifier("message.audioTranscript.text")
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // The words are the recognizer's, not the sender's.
                    Text(L10n.string("Transcribed on this Mac"))
                        .font(.caption)
                        .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                    Spacer(minLength: 8)
                    AudioTranscriptionActionButton(title: L10n.string("Hide Transcript"), isOutgoing: isOutgoing) {
                        model.setShown(false, for: key)
                    }
                }
            case .transcribed(_, isShown: false):
                AudioTranscriptionActionButton(title: L10n.string("Show Transcript"), isOutgoing: isOutgoing) {
                    model.setShown(true, for: key)
                }
            case .failed(let failure):
                Text(failure.message)
                    .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                    .fixedSize(horizontal: false, vertical: true)
                switch failure.recovery {
                case .downloadModel:
                    AudioTranscriptionActionButton(
                        title: L10n.string("Download Speech Model"), isOutgoing: isOutgoing
                    ) {
                        model.downloadModel(for: key, audio: audio.data)
                    }
                case .tryAgain:
                    AudioTranscriptionActionButton(title: L10n.string("Try Again"), isOutgoing: isOutgoing) {
                        model.cancel(key)
                        model.transcribe(key, audio: audio.data)
                    }
                case nil:
                    EmptyView()
                }
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        // On the player's content edge, so the line reads as part of the same row.
        .padding(.horizontal, 10 - MessageReplyMediaLayout.outerInset)
        .padding(.bottom, 8 - MessageReplyMediaLayout.outerInset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.audioTranscript")
        // A replaced attachment is a new key: whatever was running or shown for the old bytes is
        // cancelled and forgotten as soon as the row shows the new ones.
        .task(id: key) {
            model.adopt(key)
        }
    }
}

/// Work under way for the recording, with a way to stop it.
private struct AudioTranscriptionProgressLine: View {
    let title: String
    /// What the work is, for the pointer's tooltip and VoiceOver, when `title` alone is ambiguous.
    var detail: String? = nil
    let isOutgoing: Bool
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
                .tint(AttachmentRowPalette.content(isOutgoing: isOutgoing))
            Text(title)
                .foregroundStyle(AttachmentRowPalette.detailContent(isOutgoing: isOutgoing))
                .help(detail ?? "")
                .accessibilityLabel(detail ?? title)
            Spacer(minLength: 8)
            AudioTranscriptionActionButton(title: L10n.string("Cancel"), isOutgoing: isOutgoing, action: cancel)
        }
    }
}

/// A text action on the transcript line, styled as the bubble's other inline actions (Read more).
private struct AudioTranscriptionActionButton: View {
    let title: String
    let isOutgoing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AttachmentRowPalette.content(isOutgoing: isOutgoing))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
    }
}

#Preview("Audio transcription states") {
    VStack(alignment: .leading, spacing: 12) {
        AudioTranscriptionPreviewRow(scenario: nil)
        AudioTranscriptionPreviewRow(scenario: "working")
        AudioTranscriptionPreviewRow(scenario: "transcript")
        AudioTranscriptionPreviewRow(scenario: "model")
        AudioTranscriptionPreviewRow(scenario: "format")
    }
    .padding()
}

/// One received recording's transcript line in the state `scenario` names, reached through the
/// model's own API: the preview engine reads the scenario from the bytes it is handed.
private struct AudioTranscriptionPreviewRow: View {
    let scenario: String?
    @State private var model = AudioTranscriptionsViewModel(
        engine: AudioTranscriptionEngine(isAvailable: true) { audio, _ in
            switch String(decoding: audio, as: UTF8.self) {
            case "model": throw AudioTranscriptionFailure.modelNotInstalled
            case "format": throw AudioTranscriptionFailure.unsupportedFormat
            case "transcript": return "Running ten minutes late, save me a seat by the window."
            default:
                try await Task.sleep(for: .seconds(3_600))
                return ""
            }
        },
        localeIdentifiers: { [] },
        requestModelDownload: { _ in
            try? await Task.sleep(for: .seconds(3_600))
            return .downloading
        }
    )
    private let key = AudioTranscriptionKey(messageID: "preview", attachmentID: "audio", contentID: "sha")

    var body: some View {
        MessageAudioTranscriptionView(
            model: model,
            key: key,
            audio: DownloadedMediaPayload(data: Data((scenario ?? "").utf8)),
            isOutgoing: false
        )
        .padding(.top, 8)
        .frame(width: 248)
        .background(AttachmentRowPalette.fill(isOutgoing: false), in: .rect(cornerRadius: 12))
        .task {
            if let scenario { model.transcribe(key, audio: Data(scenario.utf8)) }
        }
    }
}
