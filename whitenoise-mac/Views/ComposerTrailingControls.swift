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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isSending: Bool
    /// Holds Emoji's highlight while its panel is showing (M-181).
    let isEmojiPickerOpen: Bool
    /// An empty field that can record: a recording goes out on its own.
    let showsVoiceMessage: Bool
    let isVoiceMessageEnabled: Bool
    /// Dictation is offered where the system supports it and Preferences has it on.
    let showsDictation: Bool
    let isDictationEnabled: Bool
    /// Dictation is listening: its button stops it.
    var isDictating = false
    let showsSend: Bool
    let isEditing: Bool
    let canSend: Bool
    /// Overrides the system Reduce Motion preference when set (production leaves this `nil`).
    var reducesMotion: Bool? = nil
    var emojiAnchor: ComposerControlAnchor? = nil
    let onEmoji: () -> Void
    let onVoiceMessage: () -> Void
    let onDictate: () -> Void
    let onSend: () -> Void
    var onCancelDictation: (() -> Void)? = nil
    /// Ends an edit from the field (M-189): the edit card has no ✕ of its own.
    var onCancelEdit: (() -> Void)? = nil

    var body: some View {
        let effectiveReduceMotion = reducesMotion ?? reduceMotion
        let transition: AnyTransition =
            effectiveReduceMotion ? .identity : .scale(scale: 0.6).combined(with: .opacity)
        let sendTransition: AnyTransition =
            effectiveReduceMotion ? .identity : .asymmetric(insertion: transition, removal: .opacity)
        let showsSendButton = showsSend && (!isEditing || canSend || isSending)
        HStack(alignment: .bottom, spacing: ComposerFieldLayout.columnSpacing) {
            ComposerInlineIconButton(
                title: L10n.string("Emoji"),
                systemImage: "face.smiling",
                isActive: isEmojiPickerOpen,
                isDisabled: isSending,
                accessibilityIdentifier: "composer.emoji",
                action: onEmoji
            )
            .background {
                if let emojiAnchor { ComposerControlAnchorView(anchor: emojiAnchor) }
            }

            if showsVoiceMessage, !isEditing {
                // The microphone, matching the recording indicator; the waveform is Dictate's.
                ComposerInlineIconButton(
                    title: L10n.string("Voice Message"),
                    systemImage: "mic",
                    isDisabled: !isVoiceMessageEnabled,
                    accessibilityIdentifier: "composer.voiceMessage",
                    action: onVoiceMessage
                )
                .transition(transition)
            }

            if showsDictation {
                // Stays with text in the field: what is dictated goes in at the caret, so the next
                // part of a message can be spoken where it belongs.
                ComposerDictationButton(
                    isDictating: isDictating, isDisabled: !isDictationEnabled,
                    action: onDictate, onCancel: onCancelDictation
                )
            }

            if isEditing, let onCancelEdit {
                // An unchanged edit has nothing to save, so its trailing control is the way out;
                // once the text changes Save joins it and the ✕ stays, secondary (M-189).
                ComposerCancelEditButton(isDisabled: isSending, action: onCancelEdit)
            }

            if showsSendButton {
                ComposerInlineSendButton(
                    title: isEditing ? L10n.string("Save edit") : L10n.string("Send"),
                    systemImage: isEditing ? "checkmark" : "arrow.up",
                    isSending: isSending,
                    canSend: canSend,
                    action: onSend
                )
                // Voice and Send trade places rather than jump; Send fades out without scaling
                // so a live ProgressView is not shrunk below its minimum size during removal.
                .transition(sendTransition)
            }
        }
        .animation(effectiveReduceMotion ? nil : .snappy, value: showsSendButton)
        .animation(effectiveReduceMotion ? nil : .snappy, value: showsVoiceMessage)
    }
}

/// The edit's way out in the field's trailing column (M-189): a flat gray disc, the secondary
/// counterpart of Save's black one, never glass on the field's glass.
private struct ComposerCancelEditButton: View {
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        let title = L10n.string("Cancel edit")
        Button(action: action) {
            Label(title, systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(
                    width: MessagesLayout.composerInlineControlSize, height: MessagesLayout.composerInlineControlSize
                )
                .background(Color(nsColor: .secondarySystemFill), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("composer.cancelEdit")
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
            onEmoji: {}, onVoiceMessage: {}, onDictate: {}, onSend: {}, onCancelEdit: {})
        ComposerTrailingControls(
            isSending: false, isEmojiPickerOpen: false, showsVoiceMessage: false, isVoiceMessageEnabled: true,
            showsDictation: true, isDictationEnabled: true, showsSend: true, isEditing: true, canSend: true,
            onEmoji: {}, onVoiceMessage: {}, onDictate: {}, onSend: {}, onCancelEdit: {})
    }
    .padding()
}
