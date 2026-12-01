import AppKit
import SwiftUI

/// Sizes for the pill text fields and the fixed-radius text box (C15, M-80).
///
/// One height per control size, so a field and the push buttons beside it line up. The text box
/// takes the radius a single-line field of the same size has, and keeps it as it grows: a tall box
/// with the same round corners, never a stretched lozenge (as `WNInputMetrics.multilineCornerRadius`).
enum WNPillFieldMetrics {
    static let horizontalPadding: CGFloat = 12
    /// A text box's inset above and below its lines.
    static let boxVerticalPadding: CGFloat = 8
    /// The soft focus halo (M-42): the values `capsuleFocusHalo` uses on the sidebar search, kept
    /// here so the pill family does not depend on that branch. Converge on one when both land.
    static let focusHaloWidth: CGFloat = 2.5
    static let focusHaloOpacity: Double = 0.18

    static func height(for controlSize: ControlSize) -> CGFloat {
        switch controlSize {
        case .mini, .small: 24
        case .large: 36
        case .extraLarge: WNInputMetrics.singleLineHeight
        default: 28
        }
    }

    static func boxCornerRadius(for controlSize: ControlSize) -> CGFloat {
        height(for: controlSize) / 2
    }
}

/// How a pill field is drawn.
enum WNPillFieldRendering {
    /// The system's capsule field on macOS 27 (`.bordered` + `.textInputBorderShape(.capsule)`),
    /// the drawn pill below it.
    case automatic
    /// Always the drawn pill: a filled capsule with the soft focus halo (M-42).
    case drawn
}

extension View {
    /// Draws a single-line `TextField` or `SecureField` as a pill (C15).
    ///
    /// The drawn rendering owns the field's focus state for its halo, so attach any `focused(_:)`
    /// of the caller's own outside this modifier.
    func wnPillField(_ rendering: WNPillFieldRendering = .automatic) -> some View {
        modifier(WNPillFieldChrome(rendering: rendering))
    }

    /// Draws a vertical-axis `TextField` as a text box with the fixed radius of a single-line field
    /// of the same control size (C15). Never a pill: the radius does not grow with the box.
    func wnTextBox() -> some View {
        modifier(WNTextBoxChrome())
    }

    /// The pill family's soft focus halo for a field that draws its own ground (M-42): outside the
    /// edge, never a black ring. `cornerRadius: nil` follows a capsule.
    func wnFocusHalo(_ isFocused: Bool, cornerRadius: CGFloat? = nil) -> some View {
        overlay {
            if isFocused { WNPillFocusHalo(cornerRadius: cornerRadius) }
        }
    }
}

private struct WNPillFieldChrome: ViewModifier {
    let rendering: WNPillFieldRendering
    @Environment(\.controlSize) private var controlSize
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        if rendering == .automatic, #available(macOS 27.0, *) {
            content
                .textFieldStyle(.bordered)
                .textInputBorderShape(.capsule)
        } else {
            content
                .textFieldStyle(.plain)
                .focused($isFocused)
                .padding(.horizontal, WNPillFieldMetrics.horizontalPadding)
                .frame(minHeight: WNPillFieldMetrics.height(for: controlSize))
                .background { MessagesSearchFieldBackground() }
                .contentShape(Capsule(style: .continuous))
                .overlay {
                    if isFocused { WNPillFocusHalo(cornerRadius: nil) }
                }
        }
    }
}

private struct WNTextBoxChrome: ViewModifier {
    @Environment(\.controlSize) private var controlSize
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        let radius = WNPillFieldMetrics.boxCornerRadius(for: controlSize)
        content
            .textFieldStyle(.plain)
            .focused($isFocused)
            .padding(.horizontal, WNPillFieldMetrics.horizontalPadding)
            .padding(.vertical, WNPillFieldMetrics.boxVerticalPadding)
            .frame(minHeight: WNPillFieldMetrics.height(for: controlSize), alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(nsColor: .quaternarySystemFill))
            }
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                if isFocused { WNPillFocusHalo(cornerRadius: radius) }
            }
    }
}

/// The soft focus halo, just outside the field and concentric with it: half the halo's width
/// outside the edge, with the radius grown by the same amount. `nil` is a capsule.
private struct WNPillFocusHalo: View {
    let cornerRadius: CGFloat?

    var body: some View {
        let inset = WNPillFieldMetrics.focusHaloWidth / 2
        let ink = Color.primary.opacity(WNPillFieldMetrics.focusHaloOpacity)
        Group {
            if let cornerRadius {
                RoundedRectangle(cornerRadius: cornerRadius + inset, style: .continuous)
                    .stroke(ink, lineWidth: WNPillFieldMetrics.focusHaloWidth)
            } else {
                Capsule(style: .continuous)
                    .stroke(ink, lineWidth: WNPillFieldMetrics.focusHaloWidth)
            }
        }
        .padding(-inset)
        .allowsHitTesting(false)
    }
}

/// A read-only value with its actions as one pill (C15): a key with Copy, QR or Reveal.
///
/// The value is selectable text; the actions are the caller's borderless glyph buttons, which keep
/// their own help and accessibility labels.
struct WNPillValueRow<Actions: View>: View {
    let value: String
    var monospaced = true
    @ViewBuilder let actions: Actions

    @Environment(\.controlSize) private var controlSize

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: value)
                .font(monospaced ? .body.monospaced() : .body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
                .buttonStyle(.borderless)
        }
        .padding(.leading, WNPillFieldMetrics.horizontalPadding)
        .padding(.trailing, 8)
        .frame(minHeight: WNPillFieldMetrics.height(for: controlSize))
        .background { MessagesSearchFieldBackground() }
    }
}

#Preview("Pill value row") {
    WNPillValueRow(value: "npub1qy88wumn8ghj7mn0wvhxcmmv9uq3zamnwvaz7tmwdaehgu3wd3skuep0") {
        Button {
        } label: {
            Image(systemName: "doc.on.doc")
        }
        Button {
        } label: {
            Image(systemName: "qrcode")
        }
    }
    .padding()
}
