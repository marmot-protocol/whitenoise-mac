import SwiftUI

/// Starts dictation from inside the composer field, after Emoji and Voice Message. The microphone,
/// as in macOS's own dictation key: Voice Message uses the waveform symbol, so the two stay apart —
/// this one sends no audio, only the words it hears.
struct ComposerDictationButton: View {
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        ComposerInlineIconButton(
            title: L10n.string("Dictate"),
            systemImage: "mic",
            isDisabled: isDisabled,
            accessibilityIdentifier: "composer.dictation.start",
            action: action
        )
    }
}

#Preview("Dictation button") {
    HStack {
        ComposerDictationButton(isDisabled: false, action: {})
        ComposerDictationButton(isDisabled: true, action: {})
    }
    .padding()
}
