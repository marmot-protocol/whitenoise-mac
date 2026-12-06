//
//  MessageLinkText.swift
//  whitenoise-mac
//
//  A message `Text` whose links show the pointing-hand cursor. SwiftUI makes link runs
//  clickable but never changes the cursor over them, and it offers no hit test for a run, so
//  the link geometry is read out of the text layout as it draws.
//

import AppKit
import SwiftUI
import Synchronization

/// Tags the runs of a message `Text` that carry a link. A `TextRenderer` sees only custom
/// `TextAttribute`s on a run, never the `AttributedString`'s own `.link`, so the link runs are
/// split out and marked with this before the text is laid out.
nonisolated struct MessageLinkRunAttribute: TextAttribute {}

/// Tags the link runs that are mentions, which draw on a rounded pill (iOS
/// `MarkdownLinkText`): the run's own rect, 2 pt wider on each side, 4 pt radius.
nonisolated struct MessageMentionRunAttribute: TextAttribute {}

/// The pill behind a mention run, shared by the renderer and the selectable fallback.
nonisolated enum MessageMentionPill {
    static let horizontalOutset: CGFloat = 2
    static let cornerRadius: CGFloat = 4

    static func path(around rect: CGRect) -> Path {
        Path(roundedRect: rect.insetBy(dx: -horizontalOutset, dy: 0), cornerRadius: cornerRadius, style: .continuous)
    }
}

/// Where the link runs of a bubble's texts were last laid out, in each text's own coordinates,
/// keyed by each text's `layoutID`.
///
/// A reference shared from above the bubble's selection gate rather than state on the text:
/// the hovered bubble is the selectable one, and a selectable `Text` is drawn by an AppKit
/// selection field that bypasses `TextRenderer` entirely. The rects recorded while the bubble
/// was drawn unselectable — the same text at the same width — are what the hover tests against,
/// and the gate's branch flip would discard any `@State` below it.
///
/// Keyed by where a text sits in the message rather than by what it says: the same linked words
/// as a heading and as a list item lay out differently, and a text-keyed entry would hand one
/// the other's rects. A key per text view also bounds the store to the bubble's text views, an
/// edit overwriting its own entry instead of adding one.
///
/// Written from the renderer, which SwiftUI may run off the main thread, hence the lock.
nonisolated final class MessageLinkRegions: Sendable {
    private let regions = Mutex<[String: [CGRect]]>([:])
    private let mentions = Mutex<[String: (signature: Int, rects: [CGRect])]>([:])
    private let widths = Mutex<[String: CGFloat]>([:])

    func record(_ rects: [CGRect], layoutID: String) {
        regions.withLock { $0[layoutID] = rects }
    }

    func recordMentions(_ rects: [CGRect], signature: Int, layoutID: String) {
        mentions.withLock { $0[layoutID] = (signature, rects) }
    }

    /// The width the text was last drawn at by the renderer.
    func recordWidth(_ width: CGFloat, layoutID: String) {
        widths.withLock { $0[layoutID] = width }
    }

    /// Where the text's mention pills were last drawn, for the selectable state's backdrop — only
    /// while they still describe it: the same text (`signature`) at the same width. An edit or a
    /// reflow while the text stays selectable leaves no rects rather than pills in old places.
    func mentionRects(layoutID: String, signature: Int, width: CGFloat) -> [CGRect] {
        guard let recorded = mentions.withLock({ $0[layoutID] }), recorded.signature == signature,
            let recordedWidth = widths.withLock({ $0[layoutID] }), abs(recordedWidth - width) < 0.5
        else { return [] }
        return recorded.rects
    }

    func linkRects(layoutID: String) -> [CGRect] {
        regions.withLock { $0[layoutID] ?? [] }
    }

    func containsLink(at point: CGPoint, layoutID: String) -> Bool {
        linkRects(layoutID: layoutID).contains { $0.contains(point) }
    }
}

extension EnvironmentValues {
    /// Set by `MessageBubble` outside its selection gate; see `MessageLinkRegions`.
    @Entry var messageLinkRegions: MessageLinkRegions? = nil
    /// Whether the bubble's selection gate is open, so its text is the AppKit selection field
    /// that skips `TextRenderer`; mention pills are then drawn behind it from recorded rects.
    @Entry var messageTextSelectable: Bool = false
}

/// Records each line's link runs as it draws them, and draws a pill behind each mention run.
nonisolated struct MessageLinkRegionRecorder: TextRenderer {
    let layoutID: String
    let regions: MessageLinkRegions
    var mentionFill: Color = .clear
    /// Which text the recorded mention rects belong to; see `MessageLinkRegions.mentionRects`.
    var signature: Int = 0

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var rects: [CGRect] = []
        var mentionRects: [CGRect] = []
        for line in layout {
            for run in line where run[MessageLinkRunAttribute.self] != nil {
                let rect = run.typographicBounds.rect
                rects.append(rect)
                if run[MessageMentionRunAttribute.self] != nil {
                    mentionRects.append(rect)
                    context.fill(MessageMentionPill.path(around: rect), with: .color(mentionFill))
                }
            }
            context.draw(line)
        }
        regions.record(rects, layoutID: layoutID)
        regions.recordMentions(mentionRects, signature: signature, layoutID: layoutID)
    }
}

/// The mention pills behind a selectable text, which AppKit draws without the renderer. The
/// rects are the ones the renderer recorded for the same text at the same width.
struct MessageMentionPillBackdrop: View {
    let regions: MessageLinkRegions
    let layoutID: String
    let signature: Int
    let fill: Color

    var body: some View {
        Canvas { context, size in
            for rect in regions.mentionRects(layoutID: layoutID, signature: signature, width: size.width) {
                context.fill(MessageMentionPill.path(around: rect), with: .color(fill))
            }
        }
        .allowsHitTesting(false)
    }
}

extension AttributedString {
    nonisolated var containsLink: Bool {
        runs[\.link].contains { link, _ in link != nil }
    }
}

/// How a link reads on the bubble it is drawn on (F07, T07). The display model colors a real link
/// in the app's blue, which clears the received bubble but not the inverted sent one. A text inside
/// a bubble swaps that color for the bubble's own link role. A mention is a link with no color of
/// its own and keeps the bubble's tint. A search mark keeps its highlighter pair.
nonisolated enum MessageLinkStyle {
    static func recoloring(_ text: AttributedString, to color: Color?) -> AttributedString {
        guard let color else { return text }
        var result = text
        for run in text.runs where run.link != nil && run.foregroundColor != nil && run.backgroundColor == nil {
            result[run.range].foregroundColor = color
        }
        return result
    }
}

extension Text {
    /// `CustomEmojiTextBuilder.text(text, glyphs:)`, with every link run tagged
    /// `MessageLinkRunAttribute`. The runs keep their own attributes, `.link` included, so they
    /// stay clickable, and the emoji inside each run still draw as images.
    static func markingLinks(_ text: AttributedString, glyphs: CustomEmojiGlyphs = .none) -> Text {
        var result: Text?
        for (link, range) in text.runs[\.link] {
            var segment = CustomEmojiTextBuilder.text(AttributedString(text[range]), glyphs: glyphs)
            if link != nil {
                segment = segment.customAttribute(MessageLinkRunAttribute())
                // A mention is the one link with no underline of its own (the display model
                // underlines every other link): semibold, on a pill.
                if text[range].underlineStyle == nil {
                    segment = segment.fontWeight(.semibold).customAttribute(MessageMentionRunAttribute())
                }
            }
            result = result.map { $0 + segment } ?? segment
        }
        return result ?? CustomEmojiTextBuilder.text(text, glyphs: glyphs)
    }
}

/// A message's inline text, optionally followed by `trailing` (the bubble's metadata spacer),
/// that shows the pointing hand over its links. Text without a link is a plain `Text`, so the
/// common bubble pays for neither the renderer nor the hover tracking.
///
/// `layoutID` names this text's place in the message (see `MessageLinkRegions`); it must be
/// unique among the texts of one bubble and stable across renders.
struct MessageLinkText: View {
    let text: AttributedString
    let layoutID: String
    var trailing: Text? = nil
    var glyphs: CustomEmojiGlyphs = .none

    @Environment(\.messageLinkRegions) private var sharedRegions
    @Environment(\.messageBubblePolarity) private var bubblePolarity
    @Environment(\.messageTextSelectable) private var isSelectable
    @State private var localRegions = MessageLinkRegions()
    @State private var cursor = MessageLinkCursor()

    var body: some View {
        if text.containsLink {
            let regions = sharedRegions ?? localRegions
            // Color only: the runs, and so the line breaks the row was measured with, are unchanged.
            let styled = MessageLinkStyle.recoloring(text, to: bubblePolarity?.link)
            let mentionFill = (bubblePolarity ?? .received).mentionFill
            let signature = styled.hashValue
            appendingTrailing(to: .markingLinks(styled, glyphs: glyphs))
                .textRenderer(
                    MessageLinkRegionRecorder(
                        layoutID: layoutID, regions: regions, mentionFill: mentionFill, signature: signature)
                )
                .background {
                    if isSelectable {
                        MessageMentionPillBackdrop(
                            regions: regions, layoutID: layoutID, signature: signature, fill: mentionFill)
                    }
                }
                // The width the renderer drew at, so the backdrop can tell its rects went stale.
                // Nil while selectable, so the renderer's next unselectable draw always records anew.
                .onGeometryChange(for: CGFloat?.self) { [isSelectable] proxy in
                    isSelectable ? nil : proxy.size.width
                } action: { width in
                    if let width { regions.recordWidth(width, layoutID: layoutID) }
                }
                .onContinuousHover(coordinateSpace: .local) { phase in
                    cursor.sync(isOverLink: Self.isOverLink(phase, in: regions, layoutID: layoutID))
                }
                .onDisappear { cursor.sync(isOverLink: false) }
        } else {
            appendingTrailing(to: CustomEmojiTextBuilder.text(text, glyphs: glyphs))
        }
    }

    private func appendingTrailing(to body: Text) -> Text {
        guard let trailing else { return body }
        return body + trailing
    }

    /// Whether a hover update leaves the pointer on one of the text's recorded links.
    static func isOverLink(_ phase: HoverPhase, in regions: MessageLinkRegions, layoutID: String) -> Bool {
        switch phase {
        case .active(let location): regions.containsLink(at: location, layoutID: layoutID)
        case .ended: false
        }
    }

    /// A sentence with one link in the middle, for the preview.
    static let sample: AttributedString = {
        var text = AttributedString("Read the spec at ")
        var link = AttributedString("marmot.build")
        link.link = URL(string: "https://marmot.build")
        link.underlineStyle = .single
        text.append(link)
        text.append(AttributedString(" before Friday."))
        return text
    }()
}

/// The pointing hand for one `MessageLinkText`, pushed on entering a link and popped on leaving
/// it. Remembers whether it pushed, so a hover update that stays on (or off) a link changes
/// nothing, and leaving a link — or the text disappearing while the pointer is on one — pops
/// exactly what was pushed and never the cursor of whatever lies underneath.
struct MessageLinkCursor {
    private(set) var hasPushed = false

    mutating func sync(
        isOverLink: Bool,
        push: () -> Void = { NSCursor.pointingHand.push() },
        pop: () -> Void = { NSCursor.pop() }
    ) {
        if isOverLink, !hasPushed {
            push()
            hasPushed = true
        } else if !isOverLink, hasPushed {
            pop()
            hasPushed = false
        }
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 12) {
        MessageLinkText(text: MessageLinkText.sample, layoutID: "preview")
        ForEach([MessageBubblePolarity.received, .sent], id: \.self) { polarity in
            MessageLinkText(text: MessageLinkText.sample, layoutID: "preview")
                .foregroundStyle(polarity.content)
                .padding(10)
                .background(polarity.fill, in: .rect(cornerRadius: 14))
                .environment(\.messageBubblePolarity, polarity)
        }
    }
    .font(MessageTypography.body)
    .padding()
}
