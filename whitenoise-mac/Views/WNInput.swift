//
//  WNInput.swift
//  whitenoise-mac
//
//  The app's labelled text input — the other clients' `WnInput`. One control for
//  every form that lays out its own fields, in one shape.
//

import SwiftUI

/// A labelled text input: the label above the box, never beside it.
///
/// This is the merge of two controls that were drawing the same thing twice — `OnboardingFormField`
/// on the sign-up pane and `SettingsLabeledField` on Settings → Profile. They differed only in
/// their ground and their label ramp, and the difference was not a decision anyone had made: the
/// settings one was written first as a form row, the onboarding one was written second because a
/// form row read as borrowed on a bare pane. Once Settings → Profile became the sign-up form with
/// an Edit button on it, there was one look left, and two files drawing it.
///
/// **The shape is read, not named.** `\.wnButtonShape` at `.large` — the same lookup
/// `OnboardingKeyField` does, and for the same reason: the field has to match the button that
/// submits it, so both ask the same source rather than each naming a radius. The default capsule and an
/// explicit `.rounded` field use the same metrics as their corresponding buttons.
///
/// The multi-line variant is where the shape stops being literal. A capsule around a three-line box
/// is a lozenge, so `lineLimit` > 1 keeps the *radius* the capsule would have at
/// `WNInputMetrics.singleLineHeight` and applies it to a rounded rectangle: the two fields end up
/// with the same corner, which is the part of the shape that reads as a family.
///
/// `OnboardingKeyField` is deliberately not built on this. It carries no label, its accessory owns
/// two behaviours rather than being decoration, and it states its own `clipShape` to contain an
/// AppKit secure field's editor — three things that would each be a flag here for one caller.
struct WNInput<Accessory: View>: View {
    let label: String
    /// A word after the label, in parentheses, lighter than it ("Name (Required)").
    var labelNote: String?
    /// What the field shows when it is empty.
    let prompt: String
    @Binding var text: String
    /// `1` for a single-line field; more for a text area that many lines tall.
    var lineLimit = 1
    /// Whether the field accepts input at all. A busy form turns this off; the field stays a field.
    var isEnabled = true
    /// For address- and identifier-shaped values, where the corrector only ever gets it wrong.
    var disablesAutocorrection = false
    /// Spoken after the value — verification state, a unit, a count. The visual accessory is
    /// usually the same fact drawn, and is expected to be `.accessibilityHidden(true)`.
    var accessibilityValue: String?
    /// A complaint about what is currently typed, under the box. Present means invalid.
    var validationMessage: String?
    /// Take keyboard focus when the field appears, for a sheet whose only job is this field — the
    /// way `AddRelaySheet` focuses its own, so typing starts without a click first.
    var focusOnAppear = false
    /// Drawn inside the box, at its trailing edge.
    @ViewBuilder var accessory: Accessory

    @Environment(\.wnButtonShape) private var buttonShape
    @Environment(\.wnInputLabelsAlignToText) private var labelsAlignToText
    @FocusState private var isFocused: Bool
    /// Whether AppKit has reported the field being edited yet. Until it has, a "not editing" report
    /// is the bridge's first look, not focus leaving, and must not undo the arrival focus.
    @State private var hasAppKitEdited = false

    var body: some View {
        VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                if let labelNote {
                    Text(verbatim: "(\(labelNote))")
                        .font(.subheadline)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            }
            .padding(.leading, textInset)

            HStack(spacing: WNInputMetrics.accessorySpacing) {
                content
                accessory
            }
            .padding(.horizontal, WNInputMetrics.horizontalPadding)
            .padding(.vertical, WNInputMetrics.verticalPadding)
            // A multi-line field fills from its first line; a single line sits in the middle of
            // the pinned height, as the key field's text does.
            .frame(
                minHeight: WNInputMetrics.height(forLineLimit: lineLimit),
                alignment: lineLimit > 1 ? .topLeading : .leading
            )
            .background { shape.fill(WNColor.fillSecondary) }
            // The field owns its own edge rather than trusting the one AppKit happens to give a
            // focused field editor. See the long note on `OnboardingKeyField`, which is the case
            // that proved it.
            .clipShape(shape)
            .wnInputFocusIndicator(shape, isFocused: isFocused)

            if let validationMessage {
                Text(validationMessage)
                    .font(.caption)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, textInset)
            }
        }
    }

    /// Where the label and the message start: at the box's edge, or over the typed text.
    private var textInset: CGFloat {
        labelsAlignToText ? WNInputMetrics.horizontalPadding : 0
    }

    private var content: some View {
        field
            .textFieldStyle(.plain)
            .font(.body)
            .focused($isFocused)
            // Setting focus as the field appears is too early on a pane that crossfades in: the
            // AppKit field is not in the window yet, and the request is dropped. The bridge makes
            // it first responder once it is attached, and the focus cue follows AppKit's focus.
            .background {
                if focusOnAppear {
                    SearchFieldFirstResponderBridge(
                        wantsInitialFocus: true,
                        onEditingChanged: { editing in
                            if editing {
                                isFocused = true
                                hasAppKitEdited = true
                            } else if hasAppKitEdited {
                                // AppKit moved first responder elsewhere (the toolbar, a sheet,
                                // the window itself): drop SwiftUI's focus too, so the halo cannot
                                // stay lit on a field nobody is typing in.
                                isFocused = false
                            }
                        }
                    )
                }
            }
            .autocorrectionDisabled(disablesAutocorrection)
            .accessibilityValue(Text(accessibilityValue ?? text))
            .disabled(!isEnabled)
    }

    @ViewBuilder
    private var field: some View {
        if lineLimit > 1 {
            TextField(text: $text, prompt: Text(prompt), axis: .vertical) { Text(label) }
                .labelsHidden()
                .lineLimit(lineLimit, reservesSpace: true)
        } else {
            TextField(text: $text, prompt: Text(prompt)) { Text(label) }
                .labelsHidden()
                .lineLimit(1)
        }
    }

    /// Read through the shared table at `.large` — the size a form sets on the button that submits
    /// its fields — so a column cannot end up with two different corners.
    private var shape: AnyShape {
        guard lineLimit > 1 else {
            return WNButtonMetrics.backgroundShape(buttonShape, for: .large)
        }
        return AnyShape(
            RoundedRectangle(
                cornerRadius: WNInputMetrics.multilineCornerRadius,
                style: .continuous
            )
        )
    }
}

extension WNInput where Accessory == EmptyView {
    /// The common case: a field with nothing in its trailing edge.
    init(
        label: String,
        labelNote: String? = nil,
        prompt: String,
        text: Binding<String>,
        lineLimit: Int = 1,
        isEnabled: Bool = true,
        disablesAutocorrection: Bool = false,
        accessibilityValue: String? = nil,
        validationMessage: String? = nil,
        focusOnAppear: Bool = false
    ) {
        self.init(
            label: label,
            labelNote: labelNote,
            prompt: prompt,
            text: text,
            lineLimit: lineLimit,
            isEnabled: isEnabled,
            disablesAutocorrection: disablesAutocorrection,
            accessibilityValue: accessibilityValue,
            validationMessage: validationMessage,
            focusOnAppear: focusOnAppear
        ) {
            EmptyView()
        }
    }
}

extension View {
    /// The edge every typed-into box draws: `borderTertiary` at rest, `borderPrimary` while focused.
    ///
    /// The fill alone is not an edge. In Light, `fillSecondary` is `neutral100` — the same value a
    /// grouped settings card and a sheet's glass resolve to — so a filled field on Settings →
    /// Delete Profile, or in a sheet, drew as nothing at all: a label over blank card with a
    /// prompt floating in it. The outline is what makes it read as a field there, and it is the
    /// same hairline the compose sheet's group-name field already draws.
    ///
    /// `AnyShape` is not insettable, so the stroke is drawn at twice the width and clipped to the
    /// shape: the half that lands inside is the outline, and the field's size never changes.
    func wnInputOutline(_ shape: AnyShape, isFocused: Bool) -> some View {
        overlay {
            shape
                .stroke(
                    isFocused ? WNColor.borderPrimary : WNColor.borderTertiary,
                    lineWidth: WNInputMetrics.outlineWidth * 2
                )
                .clipShape(shape)
                .allowsHitTesting(false)
        }
    }
}

/// How a typed-into box shows keyboard focus.
enum WNInputFocusStyle {
    /// The outline steps from `borderTertiary` to `borderPrimary`. Legacy; not the default.
    case outline
    /// The outline stays at rest and a soft halo is drawn just outside the box — the capsule
    /// search fields' focus cue (`capsuleFocusHalo`), following the box's own shape so a
    /// multi-line field gets it too. The app's default (C15, M-42): never a black ring.
    case halo
}

extension EnvironmentValues {
    /// How the `WNInput`s and key fields in this subtree show focus. Set once on a surface, the way
    /// `wnButtonShape` is.
    @Entry var wnInputFocusStyle = WNInputFocusStyle.halo
}

extension View {
    /// Sets how every typed-into box in this subtree shows keyboard focus.
    func wnInputFocusStyle(_ style: WNInputFocusStyle) -> some View {
        environment(\.wnInputFocusStyle, style)
    }

    /// The box's edge and focus cue, in the style the environment asks for.
    func wnInputFocusIndicator(_ shape: AnyShape, isFocused: Bool) -> some View {
        modifier(WNInputFocusIndicator(shape: shape, isFocused: isFocused))
    }
}

private struct WNInputFocusIndicator: ViewModifier {
    @Environment(\.wnInputFocusStyle) private var style
    let shape: AnyShape
    let isFocused: Bool

    func body(content: Content) -> some View {
        switch style {
        case .outline:
            content.wnInputOutline(shape, isFocused: isFocused)
        case .halo:
            content
                .wnInputOutline(shape, isFocused: false)
                .overlay {
                    if isFocused {
                        shape
                            .stroke(
                                Color.primary.opacity(MessagesLayout.focusHaloOpacity),
                                lineWidth: MessagesLayout.focusHaloWidth
                            )
                            // Centred on a path half its width outside the box, as
                            // `capsuleFocusHalo` draws it: the halo runs from the edge outward.
                            .padding(-MessagesLayout.focusHaloWidth / 2)
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

/// The numbers `WNInput` draws itself with.
///
/// Split out of the view so they can be asserted without standing one up, and so
/// `OnboardingLayout` — which has to reason about whether a whole pane fits a 620pt window — can
/// add a field's height to a sum without reaching into a `View`.
///
/// Not `nonisolated`: these are read alongside `ControlSize` and the rest of the module's
/// MainActor-isolated metrics, and asserting them still needs nothing but the main actor.
enum WNInputMetrics {
    /// Between a field's label and the box under it.
    static let labelSpacing: CGFloat = 6

    /// The box's inset. `OnboardingKeyField`'s, so a name field and a key field line their text up.
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 8

    /// The field's outline — drawn inside the box, so it never changes the field's size.
    static let outlineWidth: CGFloat = 1

    /// Between the field and whatever sits in its trailing edge.
    static let accessorySpacing: CGFloat = 6

    /// A single-line field's height, and `OnboardingKeyField`'s too.
    ///
    /// Pinned rather than computed: a field that submits the same form as the key field beside it
    /// has to be exactly as tall as that field, not approximately.
    static let singleLineHeight: CGFloat = 40

    /// One line of `medium14`, rounded up.
    static let multilineLineHeight: CGFloat = 18

    /// The corner a multi-line field takes: the radius a `singleLineHeight` capsule has, so two
    /// fields in one column share a corner without the taller one becoming a lozenge.
    static let multilineCornerRadius: CGFloat = singleLineHeight / 2

    /// How tall a field with `lineLimit` lines of `medium14` draws, chrome included.
    static func height(forLineLimit lineLimit: Int) -> CGFloat {
        guard lineLimit > 1 else { return singleLineHeight }
        return CGFloat(lineLimit) * multilineLineHeight + 2 * verticalPadding
    }
}

extension EnvironmentValues {
    /// Starts every `WNInput` label and message over the typed text rather than at the box's edge,
    /// as on the onboarding panes, where the sign-in key field's label already does (M-108).
    @Entry var wnInputLabelsAlignToText = false
}
