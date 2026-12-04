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
        /// A count with the prominent badge's shape on a mid-gray disc instead of the ink: a muted
        /// chat's unread count, quieted but still plainly a badge (M-24). The pale neutral fill it
        /// had before all but vanished on the sidebar, leaving a stray number. The digits are the
        /// window's primary content colour (near-black in Light, white in Dark), as the pin on the
        /// same gray is: white on that gray was only about 2.5:1 in Light (M-120).
        case quiet
    }

    nonisolated enum Content: Equatable, Sendable {
        case text(String)
        case symbol(String)
        /// A chat marked unread by hand, with nothing to count: the count circle with a centred
        /// asterisk, the same size as the counts and the `+` beside it (board round 2026-12-03d).
        case dot
    }

    nonisolated enum Metrics {
        /// A neutral word's padding; a prominent count or glyph is sized by `circleDiameter` alone.
        static let verticalPadding: CGFloat = 2
        static let horizontalPadding: CGFloat = 6
        /// Around a count wider than one digit, so "12" and "99+" stay a short capsule.
        static let countHorizontalPadding: CGFloat = 4
        /// A single digit and a glyph both render as a circle of this diameter: small, as in
        /// Messages and Signal, so the mark sits under the row's time instead of competing with it,
        /// with room around the digits and the `@` so neither presses on the edge.
        static let circleDiameter: CGFloat = 16
        /// The box a glyph (`@`, `+`, the hand-set unread asterisk) is fitted into, centred in the
        /// circle by its drawn shape rather than by its type metrics.
        static let symbolSize: CGFloat = 8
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

    /// A count, capped at "99+". `.quiet` keeps the count's circle in the neutral fill.
    init(count: Int, emphasis: Emphasis = .prominent) {
        self.init(content: .text(Metrics.countLabel(count)), emphasis: emphasis)
    }

    init(content: Content, emphasis: Emphasis = .prominent) {
        self.content = content
        self.emphasis = emphasis
    }

    var body: some View {
        switch content {
        case .dot:
            WNBadge(content: .symbol(Self.handSetUnreadSymbol), emphasis: emphasis)
        case .text, .symbol:
            WNBadgeGlyph(content: content)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(foreground)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, emphasis == .neutral ? Metrics.verticalPadding : 0)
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
        case (.quiet, .text(let value)) where value.count <= 1: 0
        case (.quiet, .text): Metrics.countHorizontalPadding
        case (.quiet, _): 0
        // A single digit is the same circle as the mention and invite glyphs beside it; padding
        // would make "2" 1 pt wider than "@". Two digits and "99+" widen into a capsule.
        case (.prominent, .text(let value)) where value.count <= 1: 0
        case (.prominent, .text): Metrics.countHorizontalPadding
        case (.prominent, _): 0
        }
    }

    private var minimumDiameter: CGFloat? { emphasis == .neutral ? nil : circleDiameter }

    static let handSetUnreadSymbol = "asterisk"
    /// The mention mark's symbol name; drawn as the text "@" (see `WNBadgeGlyph`).
    static let mentionSymbol = "at"

    private var fill: AnyShapeStyle {
        switch emphasis {
        case .prominent: AnyShapeStyle(WNColor.fillPrimary)
        case .quiet: AnyShapeStyle(WNColor.backgroundContentTertiary)
        case .neutral: AnyShapeStyle(WNColor.fillSecondary)
        }
    }

    private var foreground: AnyShapeStyle {
        switch emphasis {
        case .prominent: AnyShapeStyle(WNColor.fillContentPrimary)
        case .quiet: AnyShapeStyle(WNColor.backgroundContentPrimary)
        case .neutral: AnyShapeStyle(WNColor.fillContentTertiary)
        }
    }
}

/// The badge's glyph or words in the caption style. A count's digits are medium and monospaced,
/// so the capsule does not change width as the number ticks and its strokes match the `+` and `@`
/// beside it (board round 2026-12-03d: semibold digits read heavier than the glyphs).
private struct WNBadgeGlyph: View {
    let content: WNBadge.Content

    var body: some View {
        switch content {
        case .text(let value):
            Text(verbatim: value)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
        // The mention mark is the typed "@" in the digits' caption font, heavy: the `at` symbol is
        // drawn with finer strokes than a digit at this size, and a stretched-to-fit symbol ignores
        // its weight, so it read thinner than the count beside it whatever weight it was given.
        // Even heavy, the "@" packs more strokes into the circle, so it is the closest match rather
        // than an exact one (board round 2026-12-04b).
        case .symbol(WNBadge.mentionSymbol):
            Text(verbatim: "@")
                .font(.caption2.weight(.heavy))
        case .symbol(let name):
            WNCenteredSymbol(name: name, size: WNBadge.Metrics.symbolSize)
        case .dot:
            EmptyView()
        }
    }
}

/// A symbol fitted into a square by its drawn shape, so it sits at the exact centre of the circle
/// around it. A symbol set as text keeps its type metrics (the baseline, the cap height), which
/// leave a `+` or a pin a fraction of a point off centre in a 16 pt circle.
///
/// Bold, because fitting scales the symbol down from its text size and thins its strokes with it:
/// bold at 8 pt matches the stroke of the badge's medium caption digits, where semibold read
/// lighter than the "2" beside it (board round 2026-12-04).
struct WNCenteredSymbol: View {
    let name: String
    let size: CGFloat
    /// A downward nudge, in points, for a glyph whose weight sits off its box's centre (a pin's head).
    var opticalOffset: CGFloat = 0

    @ScaledMetric(relativeTo: .caption2) private var scale: CGFloat = 1

    var body: some View {
        Image(systemName: name)
            .resizable()
            .fontWeight(.bold)
            .scaledToFit()
            .frame(width: size * scale, height: size * scale)
            .offset(y: opticalOffset * scale)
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
            WNBadge(count: 3, emphasis: .quiet)
            WNBadge(symbol: WNBadge.mentionSymbol)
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
