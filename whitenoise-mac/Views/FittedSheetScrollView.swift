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
/// height, with no separate measuring pass. Content that loads after the sheet opens still changes
/// its height.
struct FittedSheetScrollView<Content: View>: View {
    let maximumHeight: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        FittedHeightLayout(maximumHeight: maximumHeight) {
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Sizes its one subview to the subview's ideal height, capped at `maximumHeight`. A `ScrollView`'s
/// ideal height is the height of its content.
///
/// The fitted height is reported whatever height is proposed. A sheet window proposes its current
/// height, so honouring a smaller proposal would pin the list to the height the sheet opened at:
/// a sheet that opens while its rows load would never grow once they arrive. Reporting the fitted
/// height lets the window resize to the content; `maximumHeight` keeps it on screen.
private struct FittedHeightLayout: Layout {
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let fitted = min(ideal.height, maximumHeight)
        return CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal.width,
            height: fitted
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
