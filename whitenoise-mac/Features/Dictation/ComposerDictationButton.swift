import SwiftUI

/// Starts dictation from inside the composer field, beside Emoji. The microphone, as in macOS's
/// own dictation key: voice messages moved into the `+` menu under the waveform symbol, so the two
/// stay apart — this one sends no audio, only the words it hears.
struct ComposerDictationButton: View {
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(L10n.string("Dictate"), systemImage: "mic")
                .labelStyle(.iconOnly)
                .composerInlineControlLabel()
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(L10n.string("Dictate"))
        .accessibilityLabel(L10n.string("Dictate"))
        .accessibilityIdentifier("composer.dictation.start")
    }
}

#Preview("Dictation button") {
    HStack {
        ComposerDictationButton(isDisabled: false, action: {})
        ComposerDictationButton(isDisabled: true, action: {})
    }
    .padding()
}
