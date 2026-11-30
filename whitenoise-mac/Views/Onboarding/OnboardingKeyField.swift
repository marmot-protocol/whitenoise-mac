//
//  OnboardingKeyField.swift
//  whitenoise-mac
//
//  The sign-in pane's one input: a private key, and the two things you ever do
//  to it.
//

import AppKit
import SwiftUI

/// The private-key field: reveal, and paste-or-clear, inside its trailing edge.
///
/// The trailing edge carries the show/hide-key toggle, once there is a key to show, and one plain
/// secondary symbol that pastes while the field is empty and clears it once it is not — the
/// capsule search fields' Paste and Clear (M-42). Both live inside the box, so the field fills the
/// column and lines up with the button under it. (iOS scans a QR code where this pastes; a Mac
/// pastes.)
///
/// The mac differences:
///
/// * **The ground is `fillSecondary`**, the same as `WNInput`'s, so the key field and a name
///   field are one family.
/// * **The shape is whatever the pane asked its buttons for**, read from `\.wnButtonShape` rather
///   than named here. The rule this field actually obeys is "match the button directly below me",
///   because a capsule above a rounded rectangle is two shapes in one column — so the way to keep
///   obeying it is to read the same value that button reads. Onboarding sets `.capsule`, which is
///   what the prototype draws (`Color(uiColor: .secondarySystemFill), in: .capsule`); this field
///   spent one revision as a 12pt rounded rectangle only because the buttons under it were.
/// * **Paste reads `NSPasteboard`.** The prototype fills in a canned key because it has no
///   clipboard to read. Nothing is validated on the way in — a bad paste should show the field's
///   own complaint, not silently do nothing.
/// * **Revealing swaps the field.** AppKit has no secure-entry toggle on a live field the way
///   UIKit does, so a revealed key is a plain `TextField` in the `SecureField`'s place, focus
///   carried across. Emptying the field hides the key again, as iOS does, so the next key pasted
///   in starts out hidden; so does starting a sign-in.
/// * **Focus comes back after a failed attempt.** The field is turned off while a sign-in runs and
///   emptied when it fails, so when it is turned on again empty it takes focus, and the next key
///   can be pasted without a click.
struct OnboardingKeyField: View {
    @Binding var text: String
    var isEnabled = true
    /// Take keyboard focus when the field appears, on a pane the user opened to type into it.
    var focusOnAppear = false
    let onSubmit: () -> Void

    @Environment(\.wnButtonShape) private var buttonShape
    @FocusState private var isFocused: Bool
    @State private var isRevealed = false
    /// A pending request to put the caret back in the field, after a failed attempt emptied it.
    @State private var focusRequest: UUID?
    /// Whether AppKit has reported the field being edited yet. Until it has, a "not editing" report
    /// is the bridge's first look, not focus leaving, and must not undo the arrival focus.
    @State private var hasAppKitEdited = false
    /// Set while the reveal toggle swaps one field for the other: the old field stops being edited
    /// on the way, and that is focus moving across, not leaving.
    @State private var isSwappingField = false

    private var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        OnboardingKeyInput(
            text: $text,
            isEmpty: isEmpty,
            isRevealed: $isRevealed,
            isFocused: $isFocused,
            isSwappingField: $isSwappingField,
            isEnabled: isEnabled,
            shape: shape,
            onSubmit: onSubmit,
            onPasteOrClear: {
                if isEmpty {
                    pasteFromClipboard()
                } else {
                    // The caret goes back in, so the next key can be pasted straight away.
                    text = ""
                    focusRequest = UUID()
                }
            }
        )
        .onChange(of: isEmpty) { _, isEmpty in
            if isEmpty { isRevealed = false }
        }
        // The field is turned off while a sign-in runs, and its reveal toggle with it, so a key
        // left showing could not be hidden again until the attempt ended. Masking it the moment
        // the attempt starts covers Return and the Sign In button alike.
        .onChange(of: isEnabled) { _, isEnabled in
            if !isEnabled {
                isRevealed = false
            } else if isEmpty {
                // A failed attempt left the field empty: put the caret back so the next key can
                // be pasted without a click.
                focusRequest = UUID()
            }
        }
        .disabled(!isEnabled)
        // Focus set from SwiftUI as the pane appears is dropped: the pane crossfades in, and the
        // AppKit field is not in the window yet. The bridge makes the field first responder once
        // it is attached, and again for each request; the focus cue follows AppKit's real focus.
        .background {
            SearchFieldFirstResponderBridge(
                wantsInitialFocus: focusOnAppear && !hasAppKitEdited,
                focusRequest: focusRequest,
                onFocusRequestHandled: { handled in
                    if focusRequest == handled { focusRequest = nil }
                },
                onEditingChanged: { editing in
                    if editing {
                        isFocused = true
                        hasAppKitEdited = true
                    } else if hasAppKitEdited && !isSwappingField {
                        // AppKit moved first responder elsewhere (the toolbar, a sheet, the window
                        // itself): drop SwiftUI's focus too, so the halo cannot stay lit on a field
                        // nobody is typing in.
                        isFocused = false
                    }
                }
            )
            // Revealing swaps the AppKit field, and the bridge holds on to the one it found, so a
            // new bridge finds the replacement: otherwise a Clear while revealed focuses the field
            // being taken away, and editing the revealed key reads as not editing. Arrival focus
            // is not asked for again once the field has been edited.
            .id(isRevealed)
        }
    }

    private func pasteFromClipboard() {
        guard let key = Self.pastedKey(from: .general) else { return }
        text = key
    }

    /// What the paste button puts in the field: the pasteboard's text on one line, without the
    /// whitespace around it. `nil` — leave the field alone — when there is no text to paste.
    static func pastedKey(from pasteboard: NSPasteboard) -> String? {
        guard let pasted = pasteboard.string(forType: .string) else { return nil }
        return singleLine(pasted).trimmingCharacters(in: .whitespaces)
    }

    /// `text` with its line breaks taken out, and the whitespace either side of each one with
    /// them, so a key that arrives wrapped across lines — copied out of a note, a password
    /// manager's notes field, or a terminal at a narrow width — goes back together as one key on
    /// one line. A key never contains whitespace, so nothing that belongs to it is lost. Text with
    /// no line break comes back untouched, so a space typed mid-entry is not eaten under the caret.
    static func singleLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined()
    }

    /// Read through the shared table at `.large`, the size the pane sets on the button below this
    /// field, so the two cannot drift apart. A property on the view rather than a constant in
    /// `Metrics`, because that table is MainActor-isolated like the rest of the module and a
    /// `static let` cannot call into it.
    private var shape: AnyShape {
        WNButtonMetrics.backgroundShape(buttonShape, for: .large)
    }

    /// Where the key's first character sits, measured from the pill's leading edge: `WNInput`'s
    /// inset, so a key field and a name field line their text up.
    static let textInset: CGFloat = WNInputMetrics.horizontalPadding
}

/// The pill itself: the key, and the show/hide toggle and paste-or-clear in its trailing edge.
private struct OnboardingKeyInput: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var text: String
    let isEmpty: Bool
    @Binding var isRevealed: Bool
    var isFocused: FocusState<Bool>.Binding
    @Binding var isSwappingField: Bool
    /// Off while a sign-in runs: the masked key stays, its trailing controls go.
    let isEnabled: Bool
    let shape: AnyShape
    let onSubmit: () -> Void
    let onPasteOrClear: () -> Void

    /// The field never holds a line break, however it gets one: a ⌘V of several lines would
    /// otherwise draw the key on two or more lines inside a one-line pill.
    private var singleLineText: Binding<String> {
        Binding(
            get: { text },
            set: { text = OnboardingKeyField.singleLine($0) }
        )
    }

    private var revealTitle: String {
        L10n.string(isRevealed ? "Hide private key" : "Show private key")
    }

    private var pasteOrClearTitle: String {
        L10n.string(isEmpty ? "Paste" : "Clear")
    }

    var body: some View {
        HStack(spacing: WNInputMetrics.accessorySpacing) {
            Group {
                if isRevealed {
                    // A revealed key is an identifier to read character by character (M-60).
                    TextField(L10n.string("nsec1…"), text: singleLineText)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } else {
                    SecureField(L10n.string("nsec1…"), text: singleLineText)
                        .font(.body)
                }
            }
            .lineLimit(1)
            .textFieldStyle(.plain)
            .privacySensitive()
            // An ink caret rather than the system accent (M-22), matching the sign-up fields.
            .tint(WNColor.textPrimary)
            .focused(isFocused)
            .onSubmit(onSubmit)
            .accessibilityIdentifier("onboarding.key-field")
            // An unfocused field draws the key from its start and cuts it at its trailing edge,
            // which halves a dot right beside the eye. Fading the last few points ends a key
            // too long for the field softly instead. Not while focused: AppKit then scrolls the
            // text to keep the caret in view at that same edge.
            .mask { OnboardingKeyTrailingFade(isActive: !isFocused.wrappedValue) }

            Button(action: toggleReveal) {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .contentTransition(.symbolEffect(.replace))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .help(revealTitle)
            .accessibilityLabel(revealTitle)
            .accessibilityIdentifier("onboarding.key-field.reveal")
            // Hidden rather than removed while there is nothing to reveal, so the text area keeps
            // its width on the keystroke that fills the field.
            .opacity(isEmpty || !isEnabled ? 0 : 1)
            .disabled(isEmpty)
            .accessibilityHidden(isEmpty || !isEnabled)
            // Scoped to the toggle rather than applied to the whole row. The row contains a live
            // `NSSecureTextField`: an implicit animation up there wraps the *editor* in an
            // animated transaction on the very keystroke that inserts text, which is not something
            // an AppKit field editor is asked to survive.
            .animation(reduceMotion ? nil : .smooth(duration: 0.15), value: isEmpty)
            .animation(reduceMotion ? nil : .smooth(duration: 0.15), value: isRevealed)

            // Pastes while the field is empty, clears it once it is not: always there, so the
            // text area keeps one width from the first keystroke to the last.
            Button(action: onPasteOrClear) {
                Image(systemName: isEmpty ? "doc.on.clipboard" : "xmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .help(pasteOrClearTitle)
            .accessibilityLabel(pasteOrClearTitle)
            .accessibilityIdentifier("onboarding.key-field.accessory")
            // Hidden while a sign-in runs, for the same width-keeping reason as the toggle: a
            // dimmed Paste or Clear beside a key being signed in with offers an action the field
            // cannot take.
            .opacity(isEnabled ? 1 : 0)
            .accessibilityHidden(!isEnabled)
        }
        .padding(.leading, OnboardingKeyField.textInset)
        .padding(.trailing, 10)
        .frame(height: WNInputMetrics.singleLineHeight)
        .background { shape.fill(WNColor.fillSecondary) }
        // The field owns its own edge, rather than trusting the one AppKit happens to give it.
        //
        // A focused `SecureField` is drawn by a field editor — an `NSSecureTextView` that AppKit
        // sizes to the *whole* secret and then slides sideways to keep the insertion point in
        // view. Paste a 63-character nsec into this 314pt field and that editor is 523pt wide,
        // starting 205pt to the **left** of the pill: measured on this pane, the field sits at
        // x=433.5 w=318 while its editor sits at x=228 w=523.5. Nothing in this view clipped it.
        // It stayed inside only because AppKit interposes a private `_NSKeyboardFocusClipView`
        // sized to the field — a view neither SwiftUI nor this app asks for, sizes, or can count
        // on. Where that interposition does not happen, the secret's dots draw straight out of
        // the input and across the empty band under the mark — which is what a pasted key looked
        // like when this was reported. Disabling that private view's clipping reproduces it
        // exactly: ink from x=231.5 with the pill starting at x=421.5.
        //
        // So the containment is stated here. It costs nothing when AppKit already clips — the
        // editor's visible text is inside the pill either way — and it is the difference between
        // the input having an edge and the input borrowing one.
        .clipShape(shape)
        // `WNInput`'s edge and focus cue, so the key field and the name field stay one family.
        .wnInputFocusIndicator(shape, isFocused: isFocused.wrappedValue)
    }

    /// The swap replaces the field, and the new one does not inherit focus on its own; hand it
    /// back on the next turn, once the replacement exists to take it.
    ///
    /// Focus alone is not enough. An `NSTextField` that becomes first responder selects its whole
    /// contents, so the swapped-in field came up with the key highlighted and no caret — the
    /// insertion point is not drawn over a selection. So the caret is read off the field editor
    /// before the swap and put back once the replacement's editor is up.
    private func toggleReveal() {
        let wasFocused = isFocused.wrappedValue
        let caret = Self.focusedFieldEditor()?.selectedRange()
        isRevealed.toggle()
        guard wasFocused else { return }
        let revealed = isRevealed
        isSwappingField = true
        Task {
            defer { isSwappingField = false }
            isFocused.wrappedValue = true
            // The replacement field is created and focused on a later pass of the run loop, not
            // within this task, so wait for its editor rather than assume a number of turns.
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(10))
                guard let editor = Self.focusedFieldEditor(),
                    let field = editor.delegate as? NSTextField,
                    (field is NSSecureTextField) == !revealed
                else { continue }
                let length = (editor.string as NSString).length
                let location = min(caret?.location ?? length, length)
                let selectionLength = min(caret?.length ?? 0, length - location)
                editor.setSelectedRange(NSRange(location: location, length: selectionLength))
                return
            }
        }
    }

    /// The text view AppKit edits the focused field through, if a field is being edited.
    private static func focusedFieldEditor() -> NSTextView? {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor
        else { return nil }
        return editor
    }
}

/// The key text's mask: opaque, with a short fade to clear at its trailing edge while `isActive`.
private struct OnboardingKeyTrailingFade: View {
    let isActive: Bool

    var body: some View {
        HStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: isActive ? Self.width : 0)
        }
    }

    static let width: CGFloat = 16
}

#Preview("Trailing fade") {
    Text(String(repeating: "•", count: 60))
        .lineLimit(1)
        .frame(width: 200, alignment: .leading)
        .clipped()
        .mask { OnboardingKeyTrailingFade(isActive: true) }
        .padding()
}

#Preview("Empty") {
    OnboardingKeyField(text: .constant(""), onSubmit: {})
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
        .wnButtonShape(.capsule)
}

#Preview("Filled") {
    OnboardingKeyField(text: .constant("nsec1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq"), onSubmit: {})
        .frame(width: OnboardingLayout.contentWidth)
        .padding()
        .wnButtonShape(.capsule)
}
