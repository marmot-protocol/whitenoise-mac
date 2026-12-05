//
//  ChatInfoActionMorph.swift
//  whitenoise-mac
//
//  Chat Info's quick actions as glass icon circles: clear for an action, filled for a setting
//  that is on. Mute and Disappearing messages open native menus from theirs (`ChatInfoGlassMenu`).
//

import SwiftUI

enum ChatInfoActionMorphMetrics {
    /// The symbol's square inside a circle. With the large control's padding it makes the circle
    /// as wide as the toolbar's glass ✕ over the pane (36 pt on macOS 26); at 22 pt the circles
    /// measured 2 pt smaller than the ✕ beside them.
    static let glyphSize: CGFloat = 24
    /// The whole circle: what the large glass button draws around `glyphSize`, for the one circle
    /// that has to draw its own glass (a menu's label, which `.buttonStyle(.glass)` leaves flat).
    static let circleDiameter: CGFloat = 36
    /// Between neighbouring quick actions' columns.
    static let actionSpacing: CGFloat = 12
    /// Between a circle and its caption (M-159).
    static let captionSpacing: CGFloat = 4
    /// How far a caption shrinks before it truncates, as iOS's quick actions.
    static let captionMinimumScaleFactor: CGFloat = 0.8
    /// Between a quick action's caption and the panel that drops from it (Custom…).
    static let panelGap: CGFloat = 4
    /// The dropped panel's corners, as the system's menus on macOS 26.
    static let panelCornerRadius: CGFloat = 16
    /// Room around the panel's surface for its shadow.
    static let panelShadowMargin: CGFloat = 24
}

/// A quick action: a clear glass circle (bordered before macOS 26) holding one symbol. Filled, it is
/// a solid disc in the text colour with the symbol cut out in the window's background colour, for an
/// action whose setting is on (Unmute while muted, Disappearing messages with a timer set); it inverts with the
/// appearance and keeps the clear circle's size.
struct ChatInfoGlassIconButton: View {
    let symbol: String
    let help: String
    var isFilled = false
    let action: () -> Void

    var body: some View {
        if isFilled {
            Button(action: action) {
                ChatInfoGlassIconGlyph(symbol: symbol, isFilled: true)
                    .chatInfoFilledCircle()
            }
            .buttonStyle(ChatInfoFilledCircleButtonStyle())
            .help(help)
            .accessibilityLabel(help)
        } else {
            let button = Button(action: action) {
                ChatInfoGlassIconGlyph(symbol: symbol)
            }
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .help(help)
            .accessibilityLabel(help)

            if #available(macOS 26.0, *) {
                button.buttonStyle(.glass)
            } else {
                button.buttonStyle(.bordered)
            }
        }
    }
}

struct ChatInfoGlassIconGlyph: View {
    let symbol: String
    /// Drawn on a filled disc: the symbol takes the window's background colour.
    var isFilled = false

    var body: some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(isFilled ? WNColor.fillContentPrimary : WNColor.textPrimary)
            .frame(width: ChatInfoActionMorphMetrics.glyphSize, height: ChatInfoActionMorphMetrics.glyphSize)
    }
}

extension View {
    /// The filled quick-action circle: a solid disc in the text colour, as large as the clear ones.
    func chatInfoFilledCircle() -> some View {
        frame(width: ChatInfoActionMorphMetrics.circleDiameter, height: ChatInfoActionMorphMetrics.circleDiameter)
            .background(Circle().fill(WNColor.fillPrimary))
            .contentShape(Circle())
    }
}

/// The filled circle's press and disabled states, which a plain button leaves out.
private struct ChatInfoFilledCircleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}


#Preview("Glass icon button") {
    HStack(spacing: 12) {
        ChatInfoGlassIconButton(symbol: "archivebox", help: "Archive Chat…", action: {})
        ChatInfoGlassIconButton(symbol: "timer", help: "Disappearing messages: 1 week", isFilled: true, action: {})
    }
    .padding()
}
