import SwiftUI

/// Starts dictation from inside the composer field, after Emoji and Voice Message. The waveform:
/// Voice Message uses the microphone, since it records audio, so the two stay apart — this one
/// sends no audio, only the words it hears.
///
/// While dictation listens it keeps the same waveform and stays where it is, held in the controls'
/// circular active wash, which is enough to show it is on; a click there finishes it (M-194): the
/// words are already in the field.
struct ComposerDictationButton: View {
    var isDictating = false
    let isDisabled: Bool
    let action: () -> Void
    var onCancel: (() -> Void)? = nil

    var body: some View {
        // The secondary action sits outside the primary button, which is disabled while the
        // final words settle. Keep the same button mounted when its actions change.
        ZStack {
            ComposerInlineIconButton(
                title: isDictating ? L10n.string("Finish dictation") : L10n.string("Dictate"),
                systemImage: "waveform",
                isActive: isDictating,
                isDisabled: isDisabled,
                accessibilityIdentifier: "composer.dictation.start",
                action: action
            )
        }
        .contentShape(.rect)
        .contextMenu {
            if let onCancel { Button(L10n.string("Cancel dictation"), action: onCancel) }
        }
        .accessibilityActions {
            if let onCancel { Button(L10n.string("Cancel dictation"), action: onCancel) }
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
