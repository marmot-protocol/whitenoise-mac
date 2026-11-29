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
        /// A neutral word's padding; a prominent count or glyph is sized by `circleDiameter` alone.
        static let verticalPadding: CGFloat = 2
        static let horizontalPadding: CGFloat = 6
        /// Around a count wider than one digit, so "12" and "99+" stay a short capsule.
        static let countHorizontalPadding: CGFloat = 4
        /// A single digit and a glyph both render as a circle of this diameter: small, as in
        /// Messages and Signal, so the mark sits under the row's time instead of competing with it.
        static let circleDiameter: CGFloat = 14
        static let dotDiameter: CGFloat = 8
        /// The hairline that keeps a neutral capsule visible on the light sidebar.
        static let neutralBorderWidth: CGFloat = 1

        /// A count capped at "99+", so the capsule keeps a small width however many are unread.
        static func countLabel(_ count: Int) -> String {
            count > 99 ? "99+" : "\(count)"
        }
    }

    @ScaledMetric(relativeTo: .caption2) private var circleDiameter = Metrics.circleDiameter

    let content: Content
    var emphasis = Emphasis.prominent

    init(text: String, emphasis: Emphasis = .prominent) {
        self.init(content: .text(text), emphasis: emphasis)
    }

    init(symbol: String, emphasis: Emphasis = .prominent) {
        self.init(content: .symbol(symbol), emphasis: emphasis)
    }

    /// A count, capped at "99+".
    init(count: Int) {
        self.init(content: .text(Metrics.countLabel(count)), emphasis: .prominent)
    }

    init(content: Content, emphasis: Emphasis = .prominent) {
        self.content = content
        self.emphasis = emphasis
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
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, emphasis == .prominent ? 0 : Metrics.verticalPadding)
                // Counts and glyphs are at least a circle; a neutral word keeps its padded height so a
                // status beside a row title does not make that row taller than its neighbours (M-21).
                .frame(minWidth: minimumDiameter, minHeight: minimumDiameter)
                .background(fill, in: Capsule())
                .overlay {
                    if emphasis == .neutral {
                        Capsule().strokeBorder(WNColor.borderTertiary, lineWidth: Metrics.neutralBorderWidth)
                    }
                }
        }
    }

    private var horizontalPadding: CGFloat {
        switch (emphasis, content) {
        case (.neutral, _): Metrics.horizontalPadding
        case (.prominent, .text): Metrics.countHorizontalPadding
        case (.prominent, _): 0
        }
    }

    private var minimumDiameter: CGFloat? { emphasis == .prominent ? circleDiameter : nil }

    /// The glyph or words, in the caption style; a count's digits are monospaced so the capsule
    /// does not change width as the number ticks.
    private var label: Text {
        let glyph: Text =
            switch content {
            case .text(let value): Text(verbatim: value)
            case .symbol(let name): Text(Image(systemName: name))
            case .dot: Text(verbatim: "")
            }
        switch emphasis {
        case .prominent:
            return glyph.font(.caption2.weight(.bold)).monospacedDigit()
        case .neutral:
            return glyph.font(.caption2.weight(.semibold))
        }
    }

    private var fill: AnyShapeStyle {
        switch emphasis {
        case .prominent: AnyShapeStyle(WNColor.fillPrimary)
        case .neutral: AnyShapeStyle(WNColor.fillSecondary)
        }
    }

    private var foreground: AnyShapeStyle {
        switch emphasis {
        case .prominent: AnyShapeStyle(WNColor.fillContentPrimary)
        case .neutral: AnyShapeStyle(WNColor.fillContentTertiary)
        }
    }
}

/// Every badge, on the sidebar and on the open chat's quiet selection fill.
private struct WNBadgePreviewGallery: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WNBadgePreviewRow()
            WNBadgePreviewRow()
                .padding(MessagesLayout.chatRowSelectionPadding)
                .background {
                    ChatRowSelectionBackground(appearance: .selected)
                }
        }
        .padding()
    }
}

private struct WNBadgePreviewRow: View {
    var body: some View {
        HStack(spacing: 8) {
            WNBadge(count: 1)
            WNBadge(count: 12)
            WNBadge(count: 120)
            WNBadge(symbol: "at")
            WNBadge(symbol: "plus")
            WNBadge(content: .dot)
            WNBadge(text: "Leaving", emphasis: .neutral)
            WNBadge(text: "Ending", emphasis: .neutral)
            WNBadge(text: "This Mac", emphasis: .neutral)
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
