import MarmotKit
import SwiftUI

/// One "history may be incomplete" notice with the user's dismissal.
///
/// A plain-value view: the caller resolves the wording and owns the dismissal, so the same
/// banner serves the account list and a group's recovery section (Chat Info). The monochrome look
/// below applies to both on purpose: the notice reads the same wherever it appears.
struct HistoryNoticeBanner: View {
    let message: String
    let isDismissing: Bool
    let onDismiss: () -> Void

    var body: some View {
        // Monochrome (M-22): the neutral surface with a primary-color warning triangle; Title Case
        // like the other sidebar notices. Dismiss is the × in the sidebar's box, and the callout's
        // capsule elsewhere (Chat Info).
        WNCallout(
            title: L10n.string("History May Be Incomplete"),
            message: message,
            intent: .primary,
            systemImage: "exclamationmark.triangle",
            dismiss: WNCalloutAction(
                title: L10n.string("Dismiss"),
                isDisabled: isDismissing,
                perform: onDismiss
            )
        )
    }
}

/// The account-wide notices (those with no group), stacked under the chat list header.
///
/// Deliberately inside the drawer rather than on the window's top edge, which belongs to
/// `BackgroundStatusBanner` and the offline band.
struct AccountHistoryNoticesView: View {
    let model: HistoryNoticesViewModel
    @Environment(\.wnCalloutPlacement) private var placement

    var body: some View {
        let notices = model.accountNotices
        if !notices.isEmpty {
            // In the sidebar each box carries its own margin above and below.
            VStack(spacing: placement == .sidebarRow ? 0 : 8) {
                ForEach(notices, id: \.noticeId) { notice in
                    HistoryNoticeBanner(
                        message: HistoryNoticePresentation.message(for: notice.cause),
                        isDismissing: model.dismissing.contains(notice.noticeId),
                        onDismiss: { Task { await model.dismiss([notice.noticeId]) } }
                    )
                }
                if let error = model.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // On the boxes' text column: the sidebar rows have no inset of their own.
                        // Less the box's outset to the rows' fills (`chatRowFillOutset`).
                        .padding(
                            .leading,
                            placement == .sidebarRow
                                ? WNSidebarCallout.textColumnLeading - MessagesLayout.chatRowFillOutset : 0
                        )
                        .padding(
                            .trailing,
                            placement == .sidebarRow
                                ? WNSidebarCallout.padding - MessagesLayout.chatRowFillOutset : 0
                        )
                        .padding(.bottom, placement == .sidebarRow ? WNSidebarCallout.verticalMargin : 0)
                }
            }
            // A row of the chat list: each box's own margin is the row's only vertical padding.
        }
    }
}

#Preview("Banner, Chat Info") {
    HistoryNoticeBanner(
        message: HistoryNoticePresentation.message(for: .deliveryLoss),
        isDismissing: false,
        onDismiss: {}
    )
    .padding()
    .frame(width: 320)
}

#Preview("Dismissing, sidebar") {
    HistoryNoticeBanner(
        message: HistoryNoticePresentation.message(for: .maintenanceBoundary),
        isDismissing: true,
        onDismiss: {}
    )
    .padding()
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}

#Preview("Account notices") {
    AccountHistoryNoticesView(
        model: .preview(notices: [
            HistoryNoticeFfi(noticeId: "a", cause: .deliveryLoss, groupIdHex: nil, parkedAtMs: nil),
            HistoryNoticeFfi(noticeId: "b", cause: .incrementalHistory, groupIdHex: nil, parkedAtMs: nil),
            HistoryNoticeFfi(noticeId: "c", cause: .epochGap, groupIdHex: "group", parkedAtMs: nil),
        ])
    )
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}
