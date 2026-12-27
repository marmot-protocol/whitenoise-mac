import AppKit
import SwiftUI

/// Where the field's caret is, kept outside SwiftUI's observation: it changes with every caret move
/// and nothing redraws from it. Dictation reads it when it starts: its words go in there (M-180).
@MainActor
final class ComposerCaretTracker {
    weak var textView: NSTextView?

    func focusPreservingSelection() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }

    private var selection = NSRange(location: NSNotFound, length: 0)
    private var textLength = 0

    func reset() {
        selection = NSRange(location: NSNotFound, length: 0)
        textLength = 0
    }

    func update(selection: NSRange, textLength: Int) {
        self.selection = selection
        self.textLength = textLength
    }

    /// The caret's range in `text`, or the end of it when the caret was never placed or `text` is
    /// no longer the text it was placed in.
    func selection(in text: String) -> NSRange {
        let length = (text as NSString).length
        guard selection.location != NSNotFound, textLength == length,
            NSMaxRange(selection) <= length
        else { return NSRange(location: length, length: 0) }
        return selection
    }
}

/// Where a draft taller than the field is scrolled to, for the field's own scroll knob: the text
/// view's system scroller is off, because it would take a column beside the text and draw a track.
/// The text view reports here; the knob reads it and drags through it.
@MainActor @Observable
final class ComposerTextScroll {
    /// The draft is taller than the field.
    private(set) var overflows = false
    /// Expanding can reveal more lines, even if the expanded field currently shows the full draft.
    var exceedsCollapsedHeight = false
    /// The scrolled offset, 0 at the top of the draft and 1 at its end.
    private(set) var position: CGFloat = 0
    /// The share of the draft in view, 0 to 1.
    private(set) var proportion: CGFloat = 1
    @ObservationIgnored private weak var scrollView: NSScrollView?

    func update(from scrollView: NSScrollView) {
        self.scrollView = scrollView
        let content = scrollView.documentView?.frame.height ?? 0
        let visible = scrollView.contentView.bounds.height
        let overflows = content > visible + 0.5
        let proportion = overflows ? max(0, min(1, visible / content)) : 1
        let position = overflows ? max(0, min(1, scrollView.contentView.bounds.minY / (content - visible))) : 0
        if overflows != self.overflows { self.overflows = overflows }
        if abs(proportion - self.proportion) > 0.001 { self.proportion = proportion }
        if abs(position - self.position) > 0.001 { self.position = position }
    }

    /// Scrolls the draft so `position` (0 top, 1 end) is in view.
    func scroll(to position: CGFloat) {
        guard let scrollView, let content = scrollView.documentView?.frame.height else { return }
        let visible = scrollView.contentView.bounds.height
        guard content > visible else { return }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, min(1, position)) * (content - visible)))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// The field's scroll knob while the draft is taller than the field: a thin gray capsule on
/// the field's trailing edge, no track, 4 pt in from the edge like the attachment tiles. Dragging
/// it, or clicking where it runs, scrolls the draft.
struct ComposerScrollKnob: View {
    static let width: CGFloat = 4
    static let minLength: CGFloat = 16

    let position: CGFloat
    let proportion: CGFloat
    let onScroll: (CGFloat) -> Void

    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let length = max(Self.minLength, proxy.size.height * proportion)
            let travel = max(0, proxy.size.height - length)
            Capsule()
                .fill(Color.primary.opacity(0.3))
                .frame(width: Self.width, height: length)
                .offset(y: travel * position)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard travel > 0 else { return }
                            let start =
                                dragStart
                                ?? {
                                    // A press off the knob first brings its centre under the pointer.
                                    let knob = travel * position
                                    let onKnob = value.startLocation.y >= knob && value.startLocation.y <= knob + length
                                    let origin = onKnob ? position : (value.startLocation.y - length / 2) / travel
                                    return max(0, min(1, origin))
                                }()
                            dragStart = start
                            onScroll(start + value.translation.height / travel)
                        }
                        .onEnded { _ in dragStart = nil }
                )
        }
        .frame(width: Self.width + 4)
        .accessibilityHidden(true)
    }
}

#Preview("Composer scroll knob") {
    HStack(spacing: 24) {
        ComposerScrollKnob(position: 0, proportion: 0.4) { _ in }
        ComposerScrollKnob(position: 0.6, proportion: 0.4) { _ in }
        ComposerScrollKnob(position: 1, proportion: 0.15) { _ in }
    }
    .frame(height: 96)
    .padding()
}
