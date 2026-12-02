import AppKit
import SwiftUI

/// Sizes for the pill search fields (C15, M-81).
///
/// One height per control size, so a field and the push buttons beside it line up. Only search
/// fields are pills; every other text field is Apple's own `.roundedBorder` field.
enum WNPillFieldMetrics {
    static let horizontalPadding: CGFloat = 12
    /// The focus cue (M-42, owner decision 2026-12-02): a 1 pt line just outside the field at 30%
    /// primary opacity, replacing the earlier 2.5 pt halo at 18%. The sidebar search's
    /// `MessagesLayout.focusHaloWidth` / `focusHaloOpacity` carry the same values; they are kept
    /// here so the pill family does not depend on that branch. Converge on one when both land.
    static let focusHaloWidth: CGFloat = 1
    static let focusHaloOpacity: Double = 0.3

    static func height(for controlSize: ControlSize) -> CGFloat {
        switch controlSize {
        case .mini, .small: 24
        case .large: 36
        case .extraLarge: WNInputMetrics.singleLineHeight
        default: 28
        }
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
    /// Draws a search `TextField` as a pill (C15, M-81). Other fields use `.textFieldStyle(.roundedBorder)`.
    ///
    /// The drawn rendering owns the field's focus state for its halo, so attach any `focused(_:)`
    /// of the caller's own outside this modifier.
    func wnPillField(_ rendering: WNPillFieldRendering = .automatic) -> some View {
        modifier(WNPillFieldChrome(rendering: rendering))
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

/// The focus line, just outside the field and concentric with it: the stroke's path runs half
/// its width outside the edge, with the radius grown by the same amount, so the whole line sits
/// outside the field. `nil` is a capsule.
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
