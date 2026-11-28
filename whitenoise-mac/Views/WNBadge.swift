//
//  WNBadge.swift
//  whitenoise-mac
//
//  The one count-or-state marker for rows (owner decision M-24): the Mac twin of iOS's `WNBadge`.
//

import SwiftUI

/// The app's small capsule marker beside a row's title or at its trailing edge: a bold count or
/// glyph on the filled monochrome ink, or a muted word naming the row's state. Shared so unread
/// counts, the mention and invite marks, and status words keep one shape wherever a row needs one
/// (M-24). Plain numbers in Settings and chat info are not badges: they are trailing secondary text.
struct WNBadge: View {
    /// `prominent` is a count or mark that should pull the eye; `neutral` is a state word that
    /// should not compete with the row's own text.
    nonisolated enum Emphasis: Equatable, Sendable {
        case prominent
        case neutral
    }

    nonisolated enum Content: Equatable, Sendable {
        case text(String)
        case symbol(String)
        /// A bare disc with nothing to count: a chat marked unread by hand.
        case dot
    }

    nonisolated enum Metrics {
        static let verticalPadding: CGFloat = 2
        /// Around a word or a count; a glyph sits centered in the minimum footprint instead.
        static let horizontalPadding: CGFloat = 6
        /// A single digit and a glyph both render as a circle of this diameter.
        static let minimumHeight: CGFloat = 20
        static let dotDiameter: CGFloat = 8
        /// The hairline that keeps a neutral capsule visible on the light sidebar.
        static let neutralBorderWidth: CGFloat = 1

        /// A count capped at "99+", so the capsule keeps a small width however many are unread.
        static func countLabel(_ count: Int) -> String {
            count > 99 ? "99+" : "\(count)"
        }
    }

    @ScaledMetric(relativeTo: .caption2) private var minimumHeight = Metrics.minimumHeight

    let content: Content
    var emphasis = Emphasis.prominent
    /// On the open chat's ink selection (`ChatRowSelectionAppearance.isOnInk`) a prominent badge's
    /// fill and content trade places, and a neutral one turns into a quiet wash of the row's inverted
    /// content color, so both stay readable and keep their difference in weight (M-22).
    var isOnInk = false

    init(text: String, emphasis: Emphasis = .prominent, isOnInk: Bool = false) {
        self.init(content: .text(text), emphasis: emphasis, isOnInk: isOnInk)
    }

    init(symbol: String, emphasis: Emphasis = .prominent, isOnInk: Bool = false) {
        self.init(content: .symbol(symbol), emphasis: emphasis, isOnInk: isOnInk)
    }

    /// A count, capped at "99+".
    init(count: Int, isOnInk: Bool = false) {
        self.init(content: .text(Metrics.countLabel(count)), emphasis: .prominent, isOnInk: isOnInk)
    }

    init(content: Content, emphasis: Emphasis = .prominent, isOnInk: Bool = false) {
        self.content = content
        self.emphasis = emphasis
        self.isOnInk = isOnInk
    }

    var body: some View {
        switch content {
        case .dot:
            Circle()
                .fill(fill)
                .frame(width: Metrics.dotDiameter, height: Metrics.dotDiameter)
        case .text, .symbol:
            label
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(foreground)
                .padding(.horizontal, isSymbol ? 0 : Metrics.horizontalPadding)
                .padding(.vertical, Metrics.verticalPadding)
                // Counts and glyphs are at least a circle; a neutral word keeps its padded height so a
                // status beside a row title does not make that row taller than its neighbours (M-21).
                .frame(minWidth: circleDiameter, minHeight: circleDiameter)
                .background(fill, in: Capsule())
                .overlay {
                    if showsBorder {
                        Capsule().strokeBorder(WNColor.borderTertiary, lineWidth: Metrics.neutralBorderWidth)
                    }
                }
        }
    }

    private var isSymbol: Bool {
        if case .symbol = content { true } else { false }
    }

    private var circleDiameter: CGFloat? { emphasis == .prominent ? minimumHeight : nil }

    private var showsBorder: Bool { emphasis == .neutral && !isOnInk }

    /// The glyph or words, in the caption style; a count's digits are monospaced so the capsule
    /// does not change width as the number ticks.
    private var label: Text {
        let glyph: Text =
            switch content {
            case .text(let value): Text(verbatim: value)
            case .symbol(let name): Text(Image(systemName: name))
            case .dot: Text(verbatim: "")
            }
        let styled = glyph.font(.caption2.weight(emphasis == .prominent ? .bold : .semibold))
        return emphasis == .prominent ? styled.monospacedDigit() : styled
    }

    private var fill: AnyShapeStyle {
        switch (emphasis, isOnInk) {
        case (.prominent, false): AnyShapeStyle(WNColor.fillPrimary)
        case (.prominent, true): AnyShapeStyle(WNColor.fillContentPrimary)
        case (.neutral, false): AnyShapeStyle(WNColor.fillSecondary)
        case (.neutral, true): AnyShapeStyle(WNColor.fillContentPrimary.quaternary)
        }
    }

    private var foreground: AnyShapeStyle {
        switch (emphasis, isOnInk) {
        case (.prominent, false): AnyShapeStyle(WNColor.fillContentPrimary)
        case (.prominent, true): AnyShapeStyle(WNColor.fillPrimary)
        case (.neutral, false): AnyShapeStyle(WNColor.fillContentTertiary)
        case (.neutral, true): AnyShapeStyle(WNColor.fillContentPrimary)
        }
    }
}

/// Every badge, once on the sidebar and once on the open chat's ink selection.
private struct WNBadgePreviewGallery: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WNBadgePreviewRow(isOnInk: false)
            WNBadgePreviewRow(isOnInk: true)
                .padding(MessagesLayout.chatRowSelectionPadding)
                .background {
                    ChatRowSelectionBackground(appearance: .emphasized)
                }
        }
        .padding()
    }
}

private struct WNBadgePreviewRow: View {
    let isOnInk: Bool

    var body: some View {
        HStack(spacing: 8) {
            WNBadge(count: 1, isOnInk: isOnInk)
            WNBadge(count: 12, isOnInk: isOnInk)
            WNBadge(count: 120, isOnInk: isOnInk)
            WNBadge(symbol: "at", isOnInk: isOnInk)
            WNBadge(symbol: "plus", isOnInk: isOnInk)
            WNBadge(content: .dot, isOnInk: isOnInk)
            WNBadge(text: "Leaving", emphasis: .neutral, isOnInk: isOnInk)
            WNBadge(text: "Ending", emphasis: .neutral, isOnInk: isOnInk)
            WNBadge(text: "This Mac", emphasis: .neutral, isOnInk: isOnInk)
        }
    }
}

#Preview("WNBadge — Light") {
    WNBadgePreviewGallery()
        .preferredColorScheme(.light)
}

#Preview("WNBadge — Dark") {
    WNBadgePreviewGallery()
        .preferredColorScheme(.dark)
}
