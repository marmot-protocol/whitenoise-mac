//
//  WNRoundedField.swift
//  whitenoise-mac
//
//  Apple's rounded-rect text field with White Noise's focus: the soft one-point halo the pill
//  fields draw (C15), in place of the system focus ring, which the monochrome accent turns into a
//  thick dark band. One look for every typed field in the app (owner, 2026-12-04, M-142).
//

import SwiftUI

extension View {
    /// A `TextField` or `SecureField` drawn as `.roundedBorder`, focused with the app's halo.
    func wnRoundedField() -> some View {
        modifier(WNRoundedFieldChrome())
    }
}

enum WNRoundedFieldMetrics {
    /// The rounded-rect field's own corner radius, which the halo follows outward.
    static let cornerRadius: CGFloat = 6
    /// The pill fields' halo (`WNPillFieldMetrics`): a hairline of the label colour, faint.
    static let haloWidth: CGFloat = 1
    static let haloOpacity: Double = 0.3
}

private struct WNRoundedFieldChrome: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.roundedBorder)
            .focused($isFocused)
            .focusEffectDisabled()
            .overlay {
                if isFocused {
                    let inset = WNRoundedFieldMetrics.haloWidth / 2
                    RoundedRectangle(cornerRadius: WNRoundedFieldMetrics.cornerRadius + inset, style: .continuous)
                        .stroke(
                            Color.primary.opacity(WNRoundedFieldMetrics.haloOpacity),
                            lineWidth: WNRoundedFieldMetrics.haloWidth
                        )
                        .padding(-inset)
                        .allowsHitTesting(false)
                }
            }
    }
}

#Preview("Rounded field, focused and not") {
    @Previewable @State var name = "Mara Vale"
    @Previewable @State var other = ""
    VStack(spacing: 12) {
        TextField("Name", text: $name).wnRoundedField()
        SecureField("Password", text: $other).wnRoundedField()
    }
    .padding(20)
    .frame(width: 320)
}
