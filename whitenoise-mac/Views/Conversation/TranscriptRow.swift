import SwiftUI

/// What a transcript row's height depends on beyond its own message: anything here changing
/// re-measures the row. Kept in the row value so the table's height cache sees it.
nonisolated struct TranscriptRowContext: Equatable {
    let canVoteInPolls: Bool
    let showsDebugMetadata: Bool
    let isSelectionMode: Bool
    let localeIdentifier: String
    let referenceDay: Int
    let isDirect: Bool
    /// Decides which rows of a direct chat name their sender, so it changes their height too.
    var directPeerAccountIdHex: String?
}

/// One row of the transcript table.
nonisolated enum TranscriptRow: Identifiable, Equatable {
    case loadingOlder
    case message(
        TimelineMessageDisplayItem,
        showsUnreadDivider: Bool,
        /// The open search, on the row of the match the reader is on; its words are marked in the
        /// bubble. Part of the row's value so a new query redraws the row.
        searchHighlight: MessageSearchHighlight?,
        context: TranscriptRowContext,
        /// Where the history just above came from, on the first live row after imported ones: the
        /// transcript marks where messages stop being copied from another device.
        importedAbove: MessageImportSource? = nil,
        /// Where the row sits in its run of messages from one person (`MessageClusterProjection`).
        cluster: MessageClusterPosition = .standalone,
        /// The reader opened this long message with "Read more". Part of the row's value so the
        /// table re-measures the row when it opens.
        isBodyExpanded: Bool = false
    )
    case loadingNewer
    case pending(PendingOutgoingMessageRow, cluster: MessageClusterPosition = .standalone)
    case footer(height: CGFloat = 28)

    /// Loading indicators and the foot do not travel with the messages, so they never anchor the
    /// reader's position (`TranscriptTableView.anchorsPosition`).
    var anchorsPosition: Bool {
        switch self {
        case .message, .pending: true
        case .loadingOlder, .loadingNewer, .footer: false
        }
    }

    /// A message the reader just opened with "Read more" grows downward from where its top is,
    /// even at the foot of the transcript, so reading continues from where the preview stopped
    /// (`TranscriptTableView.holdsTop`). A search match is opened by the search instead
    /// (`ConversationViewModel.searchMatchDidChange(to:)`), and is already drawn whole: the search
    /// places it on screen itself, so it holds nothing.
    static func holdsTop(from old: TranscriptRow, to new: TranscriptRow) -> Bool {
        guard case .message(_, _, let oldHighlight, _, _, _, let wasExpanded) = old,
            case .message(_, _, let newHighlight, _, _, _, let isExpanded) = new
        else { return false }
        return !wasExpanded && isExpanded && oldHighlight == nil && newHighlight == nil
    }

    var id: String {
        switch self {
        case .loadingOlder: "transcript-loading-older"
        case .message(let item, _, _, _, _, _, _): item.message.id
        case .loadingNewer: "transcript-loading-newer"
        case .pending(let row, _): "transcript-pending-\(row.id.uuidString)"
        case .footer: "transcript-footer"
        }
    }

    static func == (lhs: TranscriptRow, rhs: TranscriptRow) -> Bool {
        switch (lhs, rhs) {
        case (.loadingOlder, .loadingOlder), (.loadingNewer, .loadingNewer):
            return true
        case (
            .message(let a, let dividerA, let matchA, let contextA, let importedA, let clusterA, let expandedA),
            .message(let b, let dividerB, let matchB, let contextB, let importedB, let clusterB, let expandedB)
        ):
            return a.message == b.message && a.dayLabel == b.dayLabel && dividerA == dividerB
                && matchA == matchB && contextA == contextB && importedA == importedB && clusterA == clusterB
                && expandedA == expandedB
        case (.pending(let a, let clusterA), .pending(let b, let clusterB)):
            return a == b && clusterA == clusterB
        case (.footer(let a), .footer(let b)):
            return a == b
        default:
            return false
        }
    }

    /// The transcript's rows: the window's messages between its loading indicators, then the
    /// messages still being sent, then the foot.
    /// A subagent thread's transcript: its rows drawn as the main chat draws its own, with the
    /// open search's match and words, and no paging, pending sends or unread divider of its own.
    static func threadRows(
        _ messages: [MessageItem],
        searchMatchMessageId: String?,
        searchHighlight: MessageSearchHighlight?,
        context: TranscriptRowContext,
        expandedBodies: ExpandedMessageBodies = ExpandedMessageBodies(),
        footerHeight: CGFloat = 28
    ) -> [TranscriptRow] {
        rows(
            displayItems: TimelineMessageDisplayItem.make(from: messages),
            paging: .empty,
            pendingOutgoingRows: [],
            unreadDividerMessageId: nil,
            searchMatchMessageId: searchMatchMessageId,
            searchHighlight: searchHighlight,
            context: context,
            expandedBodies: expandedBodies,
            footerHeight: footerHeight
        )
    }

    static func rows(
        displayItems: [TimelineMessageDisplayItem],
        paging: TimelinePagingState,
        pendingOutgoingRows: [PendingOutgoingMessageRow],
        unreadDividerMessageId: String?,
        searchMatchMessageId: String? = nil,
        searchHighlight: MessageSearchHighlight? = nil,
        context: TranscriptRowContext,
        expandedBodies: ExpandedMessageBodies = ExpandedMessageBodies(),
        footerHeight: CGFloat = 28
    ) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        rows.reserveCapacity(displayItems.count + pendingOutgoingRows.count + 3)
        if paging.hasMoreBefore { rows.append(.loadingOlder) }
        var previousImport: MessageImportSource?
        for item in displayItems {
            let importSource = item.message.importSource
            rows.append(
                .message(
                    item,
                    showsUnreadDivider: item.message.id == unreadDividerMessageId,
                    searchHighlight: item.message.id == searchMatchMessageId ? searchHighlight : nil,
                    context: context,
                    importedAbove: importSource == nil ? previousImport : nil,
                    isBodyExpanded: expandedBodies.contains(item.message.id)
                ))
            previousImport = importSource
        }
        if paging.hasMoreAfter { rows.append(.loadingNewer) }
        rows += pendingOutgoingRows.map { TranscriptRow.pending($0) }
        rows.append(.footer(height: footerHeight))
        let entries = rows.indices.map { index in
            rows[index].clusterEntry(after: index > rows.startIndex ? rows[index - 1] : nil)
        }
        let positions = MessageClusterProjection.positions(for: entries)
        return zip(rows, positions).map { $0.placed(in: $1) }
    }

    /// What this row groups as, or nil when it breaks a run of messages.
    ///
    /// A failed send starts its own run after a committed message: it draws "Not delivered" where
    /// its time would be, so continuing the run would leave the run with no time at all.
    private func clusterEntry(after previous: TranscriptRow?) -> MessageClusterProjection.Entry? {
        switch self {
        case .message(let item, let showsUnreadDivider, _, _, let importedAbove, _, _):
            MessageClusterProjection.Entry(
                message: item.message,
                followsBoundary: showsUnreadDivider || importedAbove != nil
            )
        case .pending(let row, _):
            MessageClusterProjection.Entry(
                author: .me,
                sentAt: row.createdAt,
                followsBoundary: row.isFailed && previous?.isMessage == true
            )
        case .loadingOlder, .loadingNewer, .footer:
            nil
        }
    }

    private var isMessage: Bool {
        if case .message = self { true } else { false }
    }

    private func placed(in cluster: MessageClusterPosition) -> TranscriptRow {
        switch self {
        case .message(
            let item, let showsUnreadDivider, let searchHighlight, let context, let importedAbove, _, let isBodyExpanded
        ):
            .message(
                item,
                showsUnreadDivider: showsUnreadDivider,
                searchHighlight: searchHighlight,
                context: context,
                importedAbove: importedAbove,
                cluster: cluster,
                isBodyExpanded: isBodyExpanded
            )
        case .pending(let row, _):
            .pending(row, cluster: cluster)
        case .loadingOlder, .loadingNewer, .footer:
            self
        }
    }

    /// The day the floating date shows while this row is the top one on screen: its own day, unless
    /// it carries that day's header and the header is still on screen.
    func pinnedDay(startsAboveViewport: Bool) -> Date? {
        switch self {
        case .message(let item, _, _, _, _, _, _):
            item.dayLabel == nil || startsAboveViewport ? item.message.sentAt : nil
        case .pending(let row, _):
            row.createdAt
        case .loadingOlder, .loadingNewer, .footer:
            nil
        }
    }

    /// Room above and below the row's content. Rows in one run sit close together and a run keeps
    /// a wider gap from whatever comes next, as on iOS; every other row keeps the standard gap.
    /// While selecting, a message keeps room for its selection band around it (M-199).
    var verticalInsets: (top: CGFloat, bottom: CGFloat) {
        let cluster: MessageClusterPosition
        switch self {
        case .message(_, _, _, let context, _, let position, _):
            let insets = Self.clusterInsets(position)
            guard context.isSelectionMode else { return insets }
            let least = TranscriptRowHighlight.selectionRowInset
            return (max(insets.top, least), max(insets.bottom, least))
        case .pending(_, let position):
            cluster = position
        case .loadingOlder, .loadingNewer, .footer:
            return (Self.standardInset, Self.standardInset)
        }
        return Self.clusterInsets(cluster)
    }

    private static func clusterInsets(_ cluster: MessageClusterPosition) -> (top: CGFloat, bottom: CGFloat) {
        (
            cluster.startsCluster ? clusterEdgeInset : withinClusterInset,
            cluster.endsCluster ? clusterEdgeInset : withinClusterInset
        )
    }

    /// Half the gap between two rows of one run (3pt in all) and between two runs (16pt in all),
    /// iOS's standard-density spacing.
    static let withinClusterInset: CGFloat = 1.5
    static let clusterEdgeInset: CGFloat = 8
    static let standardInset: CGFloat = 6
}
