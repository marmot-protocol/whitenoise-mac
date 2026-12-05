//
//  ChatInfoActionMorph.swift
//  whitenoise-mac
//
//  Chat Info's quick actions as glass icon pills: clear for an action, filled for a setting
//  that is on. Mute and Disappearing messages open native menus from theirs (`ChatInfoGlassMenu`).
//

import SwiftUI

enum ChatInfoActionMorphMetrics {
    /// The symbol's square inside a pill. With the large control's padding it makes the pill as
    /// tall as the toolbar's glass ✕ over the pane (36 pt on macOS 26); at 22 pt the circles they
    /// replaced measured 2 pt smaller than the ✕ beside them.
    static let glyphSize: CGFloat = 24
    /// A pill's height: what the large glass button draws around `glyphSize`, for the pills that
    /// draw their own glass (a menu's label, which `.buttonStyle(.glass)` leaves flat).
    static let pillHeight: CGFloat = 36
    /// A pill is never narrower than twice its height; it fills its column beyond that (M-174).
    static let pillMinimumWidth: CGFloat = 72
    /// Between neighbouring quick actions' pills (M-174).
    static let actionSpacing: CGFloat = 8
    /// Between a pill and its caption (M-159).
    static let captionSpacing: CGFloat = 4
    /// How far a caption shrinks before it truncates, as iOS's quick actions.
    static let captionMinimumScaleFactor: CGFloat = 0.8
    /// Between a quick action's caption and the panel that drops from it (Custom…).
    static let panelGap: CGFloat = 4
    /// The dropped panel's corners, as the system's menus on macOS 26.
    static let panelCornerRadius: CGFloat = 16
}

/// A quick action: a clear glass pill (bordered before macOS 26) holding one symbol in its centre,
/// as wide as its column (M-174). Filled, it is a solid pill in the text colour with the symbol cut
/// out in the window's background colour, for an action whose setting is on (Unmute while muted,
/// Disappearing messages with a timer set); it inverts with the appearance and keeps the clear
/// pill's size.
struct ChatInfoGlassIconButton: View {
    let symbol: String
    let help: String
    var isFilled = false
    let action: () -> Void

    var body: some View {
        if isFilled {
            Button(action: action) {
                ChatInfoGlassIconGlyph(symbol: symbol, isFilled: true)
                    .chatInfoFilledPill()
            }
            .buttonStyle(ChatInfoFilledPillButtonStyle())
            .help(help)
            .accessibilityLabel(help)
        } else if #available(macOS 26.0, *) {
            // The same self-drawn glass as the menu pills: `.buttonStyle(.glass)` pads outside the
            // column, so its pills measured wider than the menus' beside them.
            Button(action: action) {
                ChatInfoGlassIconGlyph(symbol: symbol)
                    .chatInfoPillFrame()
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
        } else {
            Button(action: action) {
                ChatInfoGlassIconGlyph(symbol: symbol)
                    .chatInfoPillWidth()
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .buttonStyle(.bordered)
            .help(help)
            .accessibilityLabel(help)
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
    /// A pill's width: twice its height at least, otherwise all its column offers, with the symbol
    /// in the centre (M-174).
    func chatInfoPillWidth() -> some View {
        frame(minWidth: ChatInfoActionMorphMetrics.pillMinimumWidth, maxWidth: .infinity)
    }

    /// A pill that draws its own shape: as tall as the glass buttons' and as wide as its column.
    func chatInfoPillFrame() -> some View {
        chatInfoPillWidth()
            .frame(height: ChatInfoActionMorphMetrics.pillHeight)
            .contentShape(Capsule())
    }

    /// The filled quick-action pill: solid in the text colour, as large as the clear ones.
    func chatInfoFilledPill() -> some View {
        chatInfoPillFrame()
            .background(Capsule().fill(WNColor.fillPrimary))
    }
}

/// The filled pill's press and disabled states, which a plain button leaves out.
private struct ChatInfoFilledPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}


#Preview("Glass icon button") {
    HStack(spacing: ChatInfoActionMorphMetrics.actionSpacing) {
        ChatInfoGlassIconButton(symbol: "archivebox", help: "Archive Chat…", action: {})
        ChatInfoGlassIconButton(symbol: "timer", help: "Disappearing messages: 1 week", isFilled: true, action: {})
    }
    .padding()
}
