import SwiftUI

/// Starts dictation from inside the composer field, after Emoji and Voice Message. The microphone,
/// as in macOS's own dictation key: Voice Message uses the waveform symbol, so the two stay apart —
/// this one sends no audio, only the words it hears.
///
/// While dictation listens it stays where it is, filled and held in the controls' active wash, and
/// stops it (M-194): the words are already in the field.
struct ComposerDictationButton: View {
    var isDictating = false
    let isDisabled: Bool
    let action: () -> Void
    var onCancel: (() -> Void)? = nil

    var body: some View {
        let microphone = ComposerInlineIconButton(
            title: isDictating ? L10n.string("Finish dictation") : L10n.string("Dictate"),
            systemImage: isDictating ? "mic.fill" : "mic",
            isActive: isDictating,
            isDisabled: isDisabled,
            accessibilityIdentifier: "composer.dictation.start",
            action: action
        )
        if let onCancel {
            // The secondary action lives outside the primary button, which is disabled while
            // the final words are settling. The user can still discard those words.
            ZStack { microphone }
                .contentShape(.rect)
                .contextMenu {
                    Button(L10n.string("Cancel dictation"), action: onCancel)
                }
                .accessibilityAction(named: Text(L10n.string("Cancel dictation")), onCancel)
        } else {
            microphone
        }
    }
}

#Preview("Dictation button") {
    HStack {
        ComposerDictationButton(isDisabled: false, action: {})
        ComposerDictationButton(isDictating: true, isDisabled: false, action: {})
        ComposerDictationButton(isDisabled: true, action: {})
    }
    .padding()
}
