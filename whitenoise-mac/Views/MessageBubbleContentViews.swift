import SwiftUI

/// Keeps a run's hidden timestamp reachable: VoiceOver still reads it, and hovering the bubble
/// shows it as a tooltip — the pointer's answer to a footer only the run's last row draws.
struct HiddenMessageMetadata: ViewModifier {
    /// A visible footer already supplies the spoken label, even when it shows only the expiry pie.
    let label: String?
    /// Shown on hover.
    let help: String

    // No `if` around `content`: a run gaining a row flips the row above it, and a branch would
    // rebuild that bubble's whole subtree instead of updating it.
    func body(content: Content) -> some View {
        content
            .help(help)
            .overlay(alignment: .bottomTrailing) {
                if let label {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityRepresentation { Text(label) }
                        .allowsHitTesting(false)
                }
            }
    }
}

nonisolated extension MessageTypography {
    /// A message that is a single emoji, drawn large on the transcript as Messages does: the
    /// system font at a fixed size, since no text style reaches it.
    static let loneEmoji: Font = .system(size: 60)
}

extension View {
    /// Enable text selection only when `enabled`. `.textSelection(.enabled)` and `.disabled`
    /// are distinct types, so a ternary won't type-check. The inactive case states `.disabled`
    /// rather than leaving the bubble to inherit: the app enables selection globally
    /// (ContentView), so a bubble that applied nothing would pick up a selection NSView from
    /// the environment — exactly what whitenoise-mac#205 forbids across the transcript.
    @ViewBuilder
    func textSelectable(_ enabled: Bool) -> some View {
        if enabled {
            textSelection(.enabled)
        } else {
            textSelection(.disabled)
        }
    }
}

/// The chat bubble's fill, in `MessageBubbleShape` — symmetric, and a capsule once the message is
/// short enough that half its height is the smaller radius.
///
/// The sent fill is the opaque inverted `fillPrimary`. The received fill is the native
/// `secondarySystemFill`, which always composites over the transcript's own opaque surface, so it
/// reads the same on every row. Neither carries a stroke. See `MessageBubblePolarity`.
///
/// The message a menu or reaction picker is acting on takes a clearly darker step of its fill, on
/// the bubble's own shape, so the target reads without a band across the transcript.
struct BubbleBackground: View {
    let polarity: MessageBubblePolarity
    var isHighlighted = false

    var body: some View {
        // One shape in every state, only its colors change: a switch between differently built
        // fills swapped the view, and the swap faded the bubble out for a moment when it became
        // the target (a reaction pill's click, a menu).
        MessageBubbleShape()
            // Sent: two steps up the ramp, not the hover step: a menu covers most of a short
            // bubble, so the edge left showing has to read as marked at a glance.
            .fill(isHighlighted && polarity == .sent ? Self.sentHighlightFill : polarity.fill)
            .overlay {
                // Received: the system fill ladder's next step is too close to the resting gray to
                // read as the target, so the bubble takes a wash of the label color over its own
                // fill: darker in light appearance, lighter in dark, on the bubble only.
                MessageBubbleShape()
                    .fill(isHighlighted && polarity == .received ? Self.receivedHighlightWash : Color.clear)
            }
    }

    static let receivedHighlightWash = Color(nsColor: .labelColor).opacity(0.08)
    static let sentHighlightFill = Color(
        nsColor: .wnDynamic("wn.sentBubbleActionTarget", light: WNColorRamp.neutral700, dark: WNColorRamp.neutral300))
}

/// A bubble's parts stacked at its leading edge, as a leading `VStack` would, except that a part
/// marked `MessageBubbleFillsWidthKey` (the reply quote) is stretched to the widest part. The quote
/// then spans the bubble whether the message under it is longer or shorter, without a short message
/// being pushed out to the bubble's maximum width. One deterministic pass with no measured state,
/// like `MessageRowContentStack` (whitenoise-mac#205).
struct MessageBubbleColumn: Layout {
    let spacing: CGFloat
    /// Caps the width the column hands its parts, so a shell that follows its content (files
    /// alone) still stops at the album's width. Nil leaves the offer as it is.
    var maxWidth: CGFloat? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = cappedWidth(proposal.width)
        let width = Self.columnWidth(of: subviews, offeredWidth: offered)
        let height = subviews.map {
            $0.sizeThatFits(Self.proposal(for: $0, columnWidth: width, offeredWidth: offered)).height
        }
        .reduce(0, +)
        return CGSize(width: width, height: height + spacing * CGFloat(max(0, subviews.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        let offered = cappedWidth(proposal.width)
        for subview in subviews {
            let offer = Self.proposal(for: subview, columnWidth: bounds.width, offeredWidth: offered)
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: offer)
            y += subview.sizeThatFits(offer).height + spacing
        }
    }

    private func cappedWidth(_ offered: CGFloat?) -> CGFloat? {
        guard let maxWidth else { return offered }
        return offered.map { min($0, maxWidth) } ?? maxWidth
    }

    /// A stretched part is offered the column's width; every other part the width the column was.
    private static func proposal(
        for subview: LayoutSubview, columnWidth: CGFloat, offeredWidth: CGFloat?
    ) -> ProposedViewSize {
        ProposedViewSize(width: subview[MessageBubbleFillsWidthKey.self] ? columnWidth : offeredWidth, height: nil)
    }

    /// The widest part. A stretched part counts at its natural width, capped by the offer, since
    /// it reports any width it is offered.
    private static func columnWidth(of subviews: Subviews, offeredWidth: CGFloat?) -> CGFloat {
        subviews.map { subview in
            guard subview[MessageBubbleFillsWidthKey.self] else {
                return subview.sizeThatFits(ProposedViewSize(width: offeredWidth, height: nil)).width
            }
            let natural = subview.sizeThatFits(.unspecified).width
            return offeredWidth.map { min(natural, $0) } ?? natural
        }
        .max() ?? 0
    }
}

/// Marks a part a `MessageBubbleColumn` stretches to the column's width.
nonisolated struct MessageBubbleFillsWidthKey: LayoutValueKey {
    static let defaultValue = false
}
