//
//  ComposerTrailingControls.swift
//  whitenoise-mac
//
//  The controls at the composer field's trailing end (M-180): Emoji, then Voice Message while the
//  field is empty or Send once there is something to send, and Dictate. Editing shows Save in
//  Send's place and never Voice Message.
//

import SwiftUI

struct ComposerTrailingControls: View {
    let isSending: Bool
    /// Holds Emoji's highlight while its panel is showing (M-181).
    let isEmojiPickerOpen: Bool
    /// An empty field that can record: a recording goes out on its own.
    let showsVoiceMessage: Bool
    let isVoiceMessageEnabled: Bool
    /// Dictation is offered where the system supports it and Preferences has it on.
    let showsDictation: Bool
    let isDictationEnabled: Bool
    let showsSend: Bool
    let isEditing: Bool
    let canSend: Bool
    let onEmoji: () -> Void
    let onVoiceMessage: () -> Void
    let onDictate: () -> Void
    let onSend: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: ComposerFieldLayout.columnSpacing) {
            ComposerInlineIconButton(
                title: L10n.string("Emoji"),
                systemImage: "face.smiling",
                isActive: isEmojiPickerOpen,
                isDisabled: isSending,
                accessibilityIdentifier: "composer.emoji",
                action: onEmoji
            )

            if showsVoiceMessage, !isEditing {
                // The iOS composer's voice symbol; the microphone is Dictate's.
                ComposerInlineIconButton(
                    title: L10n.string("Voice Message"),
                    systemImage: "waveform",
                    isDisabled: !isVoiceMessageEnabled,
                    accessibilityIdentifier: "composer.voiceMessage",
                    action: onVoiceMessage
                )
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }

            if showsDictation {
                // Stays with text in the field: what is dictated goes in at the caret, so the next
                // part of a message can be spoken where it belongs.
                ComposerDictationButton(isDisabled: !isDictationEnabled, action: onDictate)
            }

            if showsSend {
                ComposerInlineSendButton(
                    title: isEditing ? L10n.string("Save edit") : L10n.string("Send"),
                    systemImage: isEditing ? "checkmark" : "arrow.up",
                    isSending: isSending,
                    canSend: canSend,
                    action: onSend
                )
                // Voice and Send trade places rather than jump.
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: showsSend)
        .animation(.snappy, value: showsVoiceMessage)
    }
}

/// A plain symbol inside the composer field (Emoji, Voice Message, Dictate) with the emoji picker
/// rail's circular wash under the pointer, held while what it opened is showing (M-181).
struct ComposerInlineIconButton: View {
    let title: String
    let systemImage: String
    var isActive = false
    var isDisabled = false
    var accessibilityIdentifier: String?
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .composerInlineControlLabel()
                .composerControlHighlight(isHovering: isHovering && !isDisabled, isActive: isActive)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityIdentifier ?? "")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

#Preview("Composer trailing controls") {
    VStack(alignment: .trailing, spacing: 12) {
        ComposerTrailingControls(
            isSending: false, isEmojiPickerOpen: false, showsVoiceMessage: true, isVoiceMessageEnabled: true,
            showsDictation: true, isDictationEnabled: true, showsSend: false, isEditing: false, canSend: false,
            onEmoji: {}, onVoiceMessage: {}, onDictate: {}, onSend: {})
        ComposerTrailingControls(
            isSending: false, isEmojiPickerOpen: true, showsVoiceMessage: false, isVoiceMessageEnabled: true,
            showsDictation: true, isDictationEnabled: true, showsSend: true, isEditing: false, canSend: true,
            onEmoji: {}, onVoiceMessage: {}, onDictate: {}, onSend: {})
        ComposerTrailingControls(
            isSending: false, isEmojiPickerOpen: false, showsVoiceMessage: false, isVoiceMessageEnabled: true,
            showsDictation: true, isDictationEnabled: true, showsSend: true, isEditing: true, canSend: false,
            onEmoji: {}, onVoiceMessage: {}, onDictate: {}, onSend: {})
    }
    .padding()
}
