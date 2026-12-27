import SwiftUI

/// Send (or Save, while editing) at the trailing end of the composer field. It appears once
/// there is something to send, as on iOS: a filled monochrome disc when the message can go, and a
/// quiet disc with a secondary glyph while it can't (an unchanged edit) or while the send runs, so
/// the control keeps one shape and a bare checkmark never reads as "sent". Return still sends from
/// the field; this is the pointer route.
struct ComposerInlineSendButton: View {
    /// iOS's dimming for a submit button that can't act yet.
    static let disabledOpacity: Double = 0.45

    let title: String
    let systemImage: String
    let isSending: Bool
    let canSend: Bool
    /// The voice bars reuse this disc for Stop and for sending a recording, under their own names.
    var accessibilityIdentifier = "composer.send"
    var keyboardShortcut: KeyboardShortcut?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label(title, systemImage: systemImage)
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                }
            }
            // Send and Save are the same black disc (M-183); one that can't act yet (an edit not
            // changed, a send going out) keeps it, dimmed, as iOS dims its submit button.
            .foregroundStyle(WNColor.fillContentPrimary)
            .tint(WNColor.fillContentPrimary)
            .frame(width: MessagesLayout.composerInlineControlSize, height: MessagesLayout.composerInlineControlSize)
            .background {
                Circle().fill(WNColor.fillPrimary)
            }
            .opacity(canSend || isSending ? 1 : ComposerInlineSendButton.disabledOpacity)
            .contentShape(Circle())
        }
        .buttonStyle(ComposerSendDiscButtonStyle())
        .keyboardShortcut(keyboardShortcut)
        .disabled(!canSend)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Plain, except that it leaves a disabled disc as drawn: the button already dims its own off
/// state, and the system's extra dimming on top would fade it away.
private struct ComposerSendDiscButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

#Preview("Composer send button") {
    HStack {
        ComposerInlineSendButton(title: "Send", systemImage: "arrow.up", isSending: false, canSend: true) {}
        ComposerInlineSendButton(title: "Save edit", systemImage: "checkmark", isSending: false, canSend: false) {}
        ComposerInlineSendButton(title: "Send", systemImage: "arrow.up", isSending: true, canSend: false) {}
    }
    .padding()
}
