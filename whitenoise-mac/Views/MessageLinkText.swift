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
nonisolated struct MessageLinkRunAttribute: TextAttribute {
    /// A web link's destination, shown on hover: a peer's link text can read as one address and
    /// open another (`[bank.example](https://evil.example)`). Nil for mentions and Nostr links.
    var disclosedURL: URL? = nil
}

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
    static let bodyCoordinateSpace = "wn.messageBodyText"

    struct Region: Equatable, Sendable {
        let rect: CGRect
        var disclosedURL: URL? = nil
    }

    private let regions = Mutex<[String: [Region]]>([:])
    private let hoveredLinkLayouts = Mutex<Set<String>>([])
    private let interactiveControlRects = Mutex<[String: CGRect]>([:])

    func record(_ rects: [CGRect], layoutID: String) {
        record(regions: rects.map { Region(rect: $0) }, layoutID: layoutID)
    }

    func record(regions recorded: [Region], layoutID: String) {
        regions.withLock { $0[layoutID] = recorded }
    }

    /// Records an interactive subview's frame (such as a code block's Copy button) in
    /// `bodyCoordinateSpace` so double-clicking it never triggers a message reaction.
    func recordInteractiveControl(_ rect: CGRect, layoutID: String) {
        interactiveControlRects.withLock { $0[layoutID] = rect }
    }

    func removeInteractiveControl(layoutID: String) {
        interactiveControlRects.withLock { _ = $0.removeValue(forKey: layoutID) }
    }

    func setHovered(isOverLink: Bool, layoutID: String) {
        hoveredLinkLayouts.withLock { hovered in
            if isOverLink {
                hovered.insert(layoutID)
            } else {
                hovered.remove(layoutID)
            }
        }
    }

    var isPointerOverLink: Bool {
        hoveredLinkLayouts.withLock { !$0.isEmpty }
    }

    /// Whether a tap at `point` in the message body's local coordinate space landed on a link,
    /// mention, or interactive control: honors live per-block hover tracking across multi-block
    /// Markdown, checks recorded interactive control frames in `bodyCoordinateSpace`, and falls
    /// back to direct hit-testing when the message has a single recorded link layout (e.g.
    /// synthetic clicks without a prior hover event).
    func isPointOverLink(_ point: CGPoint) -> Bool {
        if isPointerOverLink { return true }
        let overControl = interactiveControlRects.withLock { $0.values.contains { $0.contains(point) } }
        if overControl { return true }
        return regions.withLock { byLayout in
            guard byLayout.count == 1, let onlyRegions = byLayout.values.first else { return false }
            return onlyRegions.contains { $0.rect.contains(point) }
        }
    }

    func linkRects(layoutID: String) -> [CGRect] {
        regions.withLock { $0[layoutID] ?? [] }.map(\.rect)
    }

    func containsLink(at point: CGPoint, layoutID: String) -> Bool {
        linkRects(layoutID: layoutID).contains { $0.contains(point) }
    }

    /// The web destination of the link under `point`, for the hover tooltip.
    func disclosedURL(at point: CGPoint, layoutID: String) -> URL? {
        regions.withLock { $0[layoutID] ?? [] }.first { $0.rect.contains(point) }?.disclosedURL
    }
}

extension EnvironmentValues {
    /// Set by `MessageBubble` outside its selection gate; see `MessageLinkRegions`.
    @Entry var messageLinkRegions: MessageLinkRegions? = nil
    /// Whether the bubble's selection gate is open, so its text is the AppKit selection field
    /// that skips `TextRenderer`; a matching non-selectable text layout paints its mention pills.
    @Entry var messageTextSelectable: Bool = false
}

/// Records each line's link runs as it draws them, and draws a pill behind each mention run.
nonisolated struct MessageLinkRegionRecorder: TextRenderer {
    let layoutID: String
    let regions: MessageLinkRegions
    var mentionFill: Color = .clear
    var drawsText = true

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var recorded: [MessageLinkRegions.Region] = []
        for line in layout {
            for run in line {
                guard let link = run[MessageLinkRunAttribute.self] else { continue }
                let rect = run.typographicBounds.rect
                recorded.append(MessageLinkRegions.Region(rect: rect, disclosedURL: link.disclosedURL))
                if run[MessageMentionRunAttribute.self] != nil {
                    context.fill(MessageMentionPill.path(around: rect), with: .color(mentionFill))
                }
            }
            if drawsText { context.draw(line) }
        }
        regions.record(regions: recorded, layoutID: layoutID)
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
        let segments = text.runs[AttributeScopes.FoundationAttributes.LinkAttribute.self, MarkdownMentionAttribute.self]
        for (link, isMention, range) in segments {
            var segment = CustomEmojiTextBuilder.text(AttributedString(text[range]), glyphs: glyphs)
            if let link {
                let isWeb = ["http", "https"].contains(link.scheme?.lowercased() ?? "")
                segment = segment.customAttribute(
                    MessageLinkRunAttribute(disclosedURL: isWeb && isMention != true ? link : nil))
                if isMention == true {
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
    /// The web link under the pointer, named in the tooltip so a link's text cannot hide where
    /// it goes.
    @State private var hoveredURL: URL?

    var body: some View {
        if text.containsLink {
            let regions = sharedRegions ?? localRegions
            // Color only: the runs, and so the line breaks the row was measured with, are unchanged.
            let styled = MessageLinkStyle.recoloring(text, to: bubblePolarity?.link)
            let mentionFill = (bubblePolarity ?? .received).mentionFill
            let marked = appendingTrailing(to: .markingLinks(styled, glyphs: glyphs))
            marked
                .textRenderer(MessageLinkRegionRecorder(layoutID: layoutID, regions: regions, mentionFill: mentionFill))
                .background {
                    if isSelectable {
                        // The native selection field draws the glyphs. A non-selectable layout
                        // paints only the pills and updates link hit regions as this text reflows.
                        marked
                            .textSelection(.disabled)
                            .textRenderer(
                                MessageLinkRegionRecorder(
                                    layoutID: layoutID, regions: regions, mentionFill: mentionFill, drawsText: false)
                            )
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onContinuousHover(coordinateSpace: .local) { phase in
                    let overLink = Self.isOverLink(phase, in: regions, layoutID: layoutID)
                    cursor.sync(isOverLink: overLink)
                    regions.setHovered(isOverLink: overLink, layoutID: layoutID)
                    let hovered = Self.disclosedURL(phase, in: regions, layoutID: layoutID)
                    if hovered != hoveredURL { hoveredURL = hovered }
                }
                .help(hoveredURL.map { Self.tooltip(for: $0) } ?? "")
                .onDisappear {
                    cursor.sync(isOverLink: false)
                    regions.setHovered(isOverLink: false, layoutID: layoutID)
                }
        } else {
            appendingTrailing(to: CustomEmojiTextBuilder.text(text, glyphs: glyphs))
        }
    }

    private func appendingTrailing(to body: Text) -> Text {
        guard let trailing else { return body }
        return body + trailing
    }

    /// The web destination under the pointer, if any.
    static func disclosedURL(_ phase: HoverPhase, in regions: MessageLinkRegions, layoutID: String) -> URL? {
        switch phase {
        case .active(let location): regions.disclosedURL(at: location, layoutID: layoutID)
        case .ended: nil
        }
    }

    /// What the tooltip says for `url`: the address as the browser will be handed it, with an
    /// internationalized host in its ASCII (punycode) form, so a look-alike host cannot pass for
    /// the real one. A long address is cut in the middle of what follows its host, never in the
    /// host: a sender could pad the host so the domain that matters falls in the cut.
    static func tooltip(for url: URL) -> String {
        let limit = 300
        guard url.absoluteString.count > limit else { return url.absoluteString }
        // The host's range indexes the components' own string, so cut that one.
        let components = URLComponents(string: url.absoluteString)
        let text = components?.string ?? url.absoluteString
        let hostEnd = (components?.rangeOfPort ?? components?.rangeOfHost)?.upperBound ?? text.startIndex
        let origin = text[..<hostEnd]
        let rest = text[hostEnd...]
        let kept = max(limit - origin.count, 60) / 2
        guard rest.count > kept * 2 else { return text }
        return origin + rest.prefix(kept) + "…" + rest.suffix(kept)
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
