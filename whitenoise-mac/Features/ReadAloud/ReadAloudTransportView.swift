import AppKit
import SwiftUI

/// The transport for the passage being read, above the composer of whichever chat is open: previous
/// sentence, pause or resume, next sentence, and stop. Every control is a button with its own label,
/// so it is reached with Tab (Full Keyboard Access) and named by VoiceOver; the Conversation menu
/// offers the same commands with shortcuts (`ReadAloudMenuItems`).
struct ReadAloudTransportView: View {
    let model: ReadAloudViewModel
    @Environment(\.locale) private var locale

    var body: some View {
        if let passage = model.passage {
            HStack(alignment: .center, spacing: ComposerFieldLayout.columnSpacing) {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .frame(width: MessagesLayout.composerInlineControlSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(
                        L10n.string(
                            model.isReadingAnotherChat ? "Reading Aloud from Another Chat" : "Reading Aloud")
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    Text(verbatim: progressLabel(passage))
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                ReadAloudTransportButton(
                    systemImage: "backward.end.fill", title: L10n.string("Previous Sentence"),
                    action: model.previousSentence
                )
                .disabled(!model.canGoToPreviousSentence)
                ReadAloudTransportButton(
                    systemImage: model.isPlaying ? "pause.fill" : "play.fill",
                    title: L10n.string(model.isPlaying ? "Pause Reading" : "Resume Reading"),
                    action: model.togglePause
                )
                // The microphone would take the voice into a recording or a dictated draft.
                .disabled(!model.isPlaying && !model.canResume)
                ReadAloudTransportButton(
                    systemImage: "forward.end.fill", title: L10n.string("Next Sentence"),
                    action: model.nextSentence
                )
                .disabled(!model.canGoToNextSentence)
                ReadAloudTransportButton(
                    systemImage: "stop.fill", title: L10n.string("Stop Reading"), action: model.stop)
            }
            .padding(.horizontal, ComposerFieldLayout.edgeInset)
            .padding(.vertical, 4)
            .background(
                .regularMaterial,
                in: RoundedRectangle(cornerRadius: MessagesLayout.composerFieldCornerRadius, style: .continuous)
            )
            .padding(.vertical, 2)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Read Aloud"))
        }
    }

    private func progressLabel(_ passage: ReadAloudPassage) -> String {
        String(
            format: L10n.string("Sentence %lld of %lld"), locale: locale,
            Int64(model.sentenceIndex + 1), Int64(passage.sentences.count))
    }
}

private struct ReadAloudTransportButton: View {
    let systemImage: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .composerInlineControlLabel()
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Read Aloud's part of the conversation footer: its notice, then the transport. Each is its own
/// footer row (nothing at all when neither shows), above the composer, the notice that replaces it,
/// or the selection bar alike.
struct ReadAloudFooterItems: View {
    let model: ReadAloudViewModel

    var body: some View {
        if let notice = model.notice {
            ReadAloudNoticeView(notice: notice, onDismiss: model.dismissNotice)
        }
        ReadAloudTransportView(model: model)
    }
}

/// The same at the foot of the empty pane, when no chat is open. It takes no room while there is
/// nothing to show, so the pane's own message stays centered.
struct ReadAloudEmptyPaneFooter: View {
    let model: ReadAloudViewModel

    var body: some View {
        if model.isActive || model.notice != nil {
            VStack { ReadAloudFooterItems(model: model) }
                .scenePadding()
        }
    }
}

/// What Read Aloud has to say: no voice installed, a fallback voice, or a passage that went away.
struct ReadAloudNoticeView: View {
    let notice: ReadAloudNotice
    let onDismiss: () -> Void

    var body: some View {
        ComposerNotice(
            message: notice.message,
            action: notice.opensVoiceSettings ? openSettingsAction : nil,
            onDismiss: onDismiss
        )
    }

    private var openSettingsAction: ComposerNotice.Action {
        ComposerNotice.Action(title: L10n.string("Open System Settings")) {
            guard let url = ReadAloudSettings.spokenContentURL else { return }
            NSWorkspace.shared.open(url)
        }
    }
}

/// Read Aloud's commands for the Conversation menu, while a passage is open: the transport's
/// controls with keyboard shortcuts, so the passage can be driven without reaching the bar.
struct ReadAloudMenuItems: View {
    let model: ReadAloudViewModel
    let locale: Locale

    var body: some View {
        if model.isActive {
            Divider()
            Button(L10n.string(model.isPlaying ? "Pause Reading" : "Resume Reading", locale: locale)) {
                model.togglePause()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(!model.isPlaying && !model.canResume)
            Button(L10n.string("Previous Sentence", locale: locale)) { model.previousSentence() }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(!model.canGoToPreviousSentence)
            Button(L10n.string("Next Sentence", locale: locale)) { model.nextSentence() }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(!model.canGoToNextSentence)
            Button(L10n.string("Stop Reading", locale: locale)) { model.stop() }
                .keyboardShortcut(".", modifiers: [.command, .option])
        }
    }
}

@MainActor
private final class PreviewReadAloudSpeaker: ReadAloudSpeaking {
    var onUtteranceFinished: ((Int) -> Void)?
    func speak(_ text: String, voiceIdentifier: String?, token: Int) {}
    func pause() {}
    func resume() {}
    func stop() {}
}

#Preview("Read Aloud transport") {
    let model = ReadAloudViewModel(
        source: { _ in nil },
        voices: { [ReadAloudVoice(identifier: "preview", language: "en-US")] },
        preferredLanguages: { ["en-US"] },
        makeSpeaker: { PreviewReadAloudSpeaker() }
    )
    model.conversationDidOpen(groupIdHex: "", firstUnreadMessageId: nil)
    model.start(
        ReadAloudRequest(
            messageId: "m1",
            text: "The relay is back up. Messages from this morning should arrive soon. Thanks for waiting.",
            sourceDigest: "preview", language: "en"))
    return VStack(spacing: 12) {
        ReadAloudTransportView(model: model)
        ReadAloudNoticeView(notice: .fallbackVoice, onDismiss: {})
        ReadAloudNoticeView(notice: .sourceUnavailable, onDismiss: {})
    }
    .padding()
    .frame(width: 520)
}

#Preview("Read Aloud footer items") {
    let model = ReadAloudViewModel(
        source: { _ in nil },
        voices: { [ReadAloudVoice(identifier: "preview", language: "de-DE")] },
        preferredLanguages: { ["en-US"] },
        makeSpeaker: { PreviewReadAloudSpeaker() }
    )
    model.start(
        ReadAloudRequest(
            messageId: "m1", text: "The relay is back up. Thanks for waiting.", sourceDigest: "preview",
            language: "en"))
    return VStack(spacing: 8) {
        ReadAloudFooterItems(model: model)
        ReadAloudEmptyPaneFooter(model: model)
    }
    .padding()
    .frame(width: 520)
}

#Preview("Read Aloud menu items") {
    let model = ReadAloudViewModel(
        source: { _ in nil },
        voices: { [ReadAloudVoice(identifier: "preview", language: "en-US")] },
        preferredLanguages: { ["en-US"] },
        makeSpeaker: { PreviewReadAloudSpeaker() }
    )
    model.start(
        ReadAloudRequest(
            messageId: "m1", text: "The relay is back up. Thanks for waiting.", sourceDigest: "preview",
            language: "en"))
    return VStack(alignment: .leading) {
        Menu {
            ReadAloudMenuItems(model: model, locale: Locale(identifier: "en"))
        } label: {
            Text(verbatim: "Conversation")
        }
        ReadAloudMenuItems(model: model, locale: Locale(identifier: "en"))
    }
    .padding()
    .frame(width: 320)
}
