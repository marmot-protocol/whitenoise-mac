import AppKit
import SwiftUI

/// Widths and scroll caps of the read-only sheets that size to their contents (M-9, M-31). Short
/// content fits without a scroll bar; a long list scrolls once it reaches the cap.
enum FittedSheetSize {
    /// Report cards carry a reason, date, reporter, explanation and message ID, so Moderation
    /// keeps a wider column than the 400–470 pt one for short editors.
    static let moderationWidth: CGFloat = 520
    static let moderationMaximumScrollHeight: CGFloat = 480
    static let editHistoryWidth: CGFloat = 420
    static let editHistoryMaximumScrollHeight: CGFloat = 440
    static let pollVotesWidth: CGFloat = 400
    static let pollVotesMaximumScrollHeight: CGFloat = 440
}

/// Keep a sheet's header and actions visible while long content scrolls between them. The scroll
/// view is as tall as its content up to `maximumHeight`, decided in layout from the content's ideal
/// height, with no separate measuring pass. SwiftUI fits a sheet's window only when it opens, so
/// when the content's height changes afterwards (Poll Votes loads its voters after opening) the
/// window is refitted to the sheet's new ideal size.
struct FittedSheetScrollView<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let maximumHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        FittedHeightLayout(maximumHeight: maximumHeight) {
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) {
                        min($0.size.height, maximumHeight)
                    } action: {
                        contentHeight = $0
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(SheetWindowRefitter(contentHeight: contentHeight, reduceMotion: reduceMotion))
    }
}

/// Resizes the sheet window around it to the sheet's ideal height whenever `contentHeight` changes,
/// keeping the top edge in place. Outside a sheet (a preview) it does nothing.
private struct SheetWindowRefitter: NSViewRepresentable {
    let contentHeight: CGFloat
    let reduceMotion: Bool

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.reduceMotion = reduceMotion
        if view.contentHeight != contentHeight {
            view.contentHeight = contentHeight
            view.scheduleFit()
        }
    }

    final class Probe: NSView {
        var contentHeight: CGFloat?
        var reduceMotion = false
        private var fitScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleFit()
        }

        func scheduleFit() {
            guard window != nil, !fitScheduled else { return }
            fitScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                fitScheduled = false
                guard let window, window.isSheet, let hosting = window.contentView, let screen = window.screen
                else { return }
                let fitting = hosting.fittingSize.height
                guard fitting > 0 else { return }
                var frame = window.frame
                let availableHeight = frame.maxY - screen.visibleFrame.minY
                guard availableHeight > 0 else { return }
                let height = min(availableHeight, fitting + frame.height - hosting.frame.height)
                guard abs(height - frame.height) > 0.5 else { return }
                frame.origin.y = frame.maxY - height
                frame.size.height = height
                window.setFrame(frame, display: true, animate: !reduceMotion)
            }
        }
    }
}

/// Sizes its one subview to the subview's ideal height, capped at `maximumHeight` and at the height
/// the container offers. A `ScrollView`'s ideal height is the height of its content.
private struct FittedHeightLayout: Layout {
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let fitted = min(ideal.height, maximumHeight)
        return CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal.width,
            height: proposal.height.map { min($0, fitted) } ?? fitted
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

#Preview("Short content") {
    FittedSheetScrollView(maximumHeight: 300) {
        Text(verbatim: "Short content").padding(20)
    }
    .frame(width: FittedSheetSize.pollVotesWidth)
}

#Preview("Long content") {
    FittedSheetScrollView(maximumHeight: 300) {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(1...40, id: \.self) { Text(verbatim: "Row \($0)") }
        }
        .padding(20)
    }
    .frame(width: FittedSheetSize.pollVotesWidth)
}
