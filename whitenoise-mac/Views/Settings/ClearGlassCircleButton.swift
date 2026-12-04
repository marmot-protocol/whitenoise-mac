//
//  ClearGlassCircleButton.swift
//  whitenoise-mac
//
//  The ✕ that closes a small Settings card (Sign Out, Delete Profile, the profile QR): a clear
//  glass circle, the secondary control onboarding's card closes with (S08), never an ink disc
//  (M-136). Escape presses it. Bordered before macOS 26.
//

import SwiftUI

struct ClearGlassCircleButton: View {
    var symbol = "xmark"
    var helpKey = "Close"
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(WNColor.textPrimary)
                .frame(width: 22, height: 22)
        }
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .keyboardShortcut(.cancelAction)
        .help(L10n.string(helpKey))
        .accessibilityLabel(L10n.string(helpKey))

        if #available(macOS 26.0, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

/// A small card's header row: the clear ✕ leading and the card's name centred over the row.
struct ClearGlassCardHeader: View {
    let title: String
    var isCloseDisabled = false
    let onClose: () -> Void

    var body: some View {
        HStack {
            ClearGlassCircleButton(action: onClose)
                .disabled(isCloseDisabled)
            Spacer(minLength: 0)
        }
        .overlay {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

#Preview("Clear glass card header") {
    ClearGlassCardHeader(title: "Sign Out", onClose: {})
        .frame(width: 340)
        .padding(20)
}
