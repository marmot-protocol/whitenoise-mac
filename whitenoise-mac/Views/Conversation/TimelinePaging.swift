import Foundation
import MarmotKit

/// A history page the transcript should load for the messages on screen.
nonisolated struct TimelinePageRequest: Equatable {
    let direction: ConversationPageDirectionFfi
    /// The top visible message, reported to MarmotKit with `set_visible_anchor` before paging.
    let visibleAnchorMessageId: String
}

/// Older history when a visible message is within `edgeRows` of the window's first row, newer
/// when one is within `edgeRows` of its last; older wins when both are due, and the next
/// visibility report asks for the other. Decided from which messages are on screen, not from
/// pixel distances, so it reads the same however tall the rows are.
func timelinePageRequest(
    visibleMessageIds: Set<String>,
    messageIDs: [String],
    hasMoreBefore: Bool,
    hasMoreAfter: Bool,
    edgeRows: Int = 15
) -> TimelinePageRequest? {
    let visibleIndices = messageIDs.indices.filter { visibleMessageIds.contains(messageIDs[$0]) }
    guard let first = visibleIndices.first, let last = visibleIndices.last else { return nil }
    let anchor = messageIDs[first]
    if hasMoreBefore, first < edgeRows {
        return TimelinePageRequest(direction: .older, visibleAnchorMessageId: anchor)
    }
    if hasMoreAfter, last >= messageIDs.count - edgeRows {
        return TimelinePageRequest(direction: .newer, visibleAnchorMessageId: anchor)
    }
    return nil
}

/// The visible messages the reader has reached, for read marking. The bottom-most visible message
/// is only partly on screen unless the transcript is at its foot — a tall message being read, or
/// the next one peeking in — so it counts once the reader reaches the bottom or a later message
/// comes into view.
func timelineReadableMessageIds(
    visibleMessageIds: Set<String>,
    messageIDs: [String],
    isAtBottom: Bool
) -> Set<String> {
    guard !isAtBottom, let lowest = messageIDs.last(where: visibleMessageIds.contains) else {
        return visibleMessageIds
    }
    return visibleMessageIds.subtracting([lowest])
}

/// What reaching the foot of the window should do. A window that ends before the newest message
/// loads the next page; one that ends at it but retains an anchor (an unread open, a jump, a page
/// that reported a visible anchor) is re-attached to the tail, or later arrivals would only flip
/// `hasMoreAfter` and the reader would sit at a foot that never grows.
nonisolated enum TimelineFootAction: Equatable {
    case none
    case loadNewer
    case returnToLatest
}

func timelineFootAction(isAtBottom: Bool, hasMoreAfter: Bool, isFollowingTail: Bool) -> TimelineFootAction {
    guard isAtBottom else { return .none }
    if hasMoreAfter { return .loadNewer }
    return isFollowingTail ? .none : .returnToLatest
}

/// Edge-triggered pagination state for the conversation transcript.
///
/// One arrival at an edge triggers at most one page and then latches until the reader moves
/// (`readerScrolled(toward:)`) or the window is reset. The one exception is initial viewport
/// filling: when every drawn row in the window fits on screen (so the reader cannot scroll yet)
/// and a page grows the window strictly in the requested direction without evicting the opposite
/// edge, one more fill page in that same direction is allowed. Once a page evicts the opposite
/// edge, makes no progress, fails, or fills the viewport, paging rests until the reader scrolls.
nonisolated struct TimelinePaginationEdgeState: Equatable {
    /// MarmotKit's conversation window caps its slice at 200 raw rows. Automatic initial viewport
    /// filling stops once the raw window reaches this cap so a stationary sparse chat does not
    /// slide the 200-row window backward and evict the newest visible rows.
    static let maxAutoFillWindowRows = 200

    private(set) var awaitingReaderMove = false
    private(set) var preferredDirection: ConversationPageDirectionFfi?
    private(set) var didEvictNewerOnLastPage = false
    private var pendingViewportFillDirection: ConversationPageDirectionFfi?
    private var requestedEdges: Set<ConversationPageDirectionFfi> = []

    mutating func reset() {
        awaitingReaderMove = false
        preferredDirection = nil
        didEvictNewerOnLastPage = false
        pendingViewportFillDirection = nil
        requestedEdges.removeAll()
    }

    /// Re-arms paging after genuine reader scrolling and records which direction the reader moved
    /// so a short window (where both edges sit within `edgeRows`) pages toward that scroll.
    mutating func readerScrolled(toward direction: ConversationPageDirectionFfi) {
        awaitingReaderMove = false
        preferredDirection = direction
        didEvictNewerOnLastPage = false
        pendingViewportFillDirection = nil
        requestedEdges.remove(direction)
    }

    /// Evaluates the current viewport and returns the next page request, if any.
    mutating func nextRequest(
        visibleMessageIds: Set<String>,
        messageIDs: [String],
        hasMoreBefore: Bool,
        hasMoreAfter: Bool,
        edgeRows: Int = 15,
        allowFootLoadNewer: Bool = false
    ) -> TimelinePageRequest? {
        let visibleIndices = messageIDs.indices.filter { visibleMessageIds.contains(messageIDs[$0]) }
        guard let first = visibleIndices.first, let last = visibleIndices.last else { return nil }

        let nearOlder = hasMoreBefore && first < edgeRows
        let nearNewer = hasMoreAfter && last >= messageIDs.count - edgeRows
        let allDrawnRowsVisible = first == 0 && last == messageIDs.count - 1

        if !nearOlder { requestedEdges.remove(.older) }
        if !nearNewer { requestedEdges.remove(.newer) }

        if let fillDirection = pendingViewportFillDirection {
            pendingViewportFillDirection = nil
            let canContinueFill =
                allDrawnRowsVisible
                && (fillDirection == .older ? hasMoreBefore : hasMoreAfter)
            if canContinueFill {
                awaitingReaderMove = false
                requestedEdges.remove(fillDirection)
            }
        }

        let footLoadNewer =
            allowFootLoadNewer && hasMoreAfter && !didEvictNewerOnLastPage && !requestedEdges.contains(.newer)
        guard !awaitingReaderMove || footLoadNewer else { return nil }

        let direction: ConversationPageDirectionFfi?
        if footLoadNewer {
            direction = .newer
        } else if nearOlder && nearNewer {
            let preferred = preferredDirection ?? .older
            direction = requestedEdges.contains(preferred) ? nil : preferred
        } else if nearOlder, !requestedEdges.contains(.older) {
            direction = .older
        } else if nearNewer, !requestedEdges.contains(.newer) {
            direction = .newer
        } else {
            direction = nil
        }

        guard let direction else { return nil }
        requestedEdges.insert(direction)
        awaitingReaderMove = true
        return TimelinePageRequest(direction: direction, visibleAnchorMessageId: messageIDs[first])
    }

    /// Records completion of a page request and returns whether the transcript should immediately
    /// issue another fill page in the same direction (when a non-evicting page added zero drawn
    /// rows to an unfilled viewport, so the table will report no viewport change).
    @discardableResult
    mutating func pageCompleted(
        direction: ConversationPageDirectionFfi,
        edgesBefore: [String?],
        edgesAfter: [String?],
        rawCountAfter: Int,
        wasUnfilledBeforePage: Bool,
        drawnCountBefore: Int,
        drawnMessageIDsAfter: [String],
        visibleMessageIds: Set<String>,
        succeeded: Bool
    ) -> Bool {
        didEvictNewerOnLastPage = succeeded && direction == .older && edgesAfter.last != edgesBefore.last
        pendingViewportFillDirection = nil
        guard succeeded, edgesAfter != edgesBefore, wasUnfilledBeforePage,
            rawCountAfter < Self.maxAutoFillWindowRows
        else { return false }

        let grewWithoutEvictingOppositeEdge: Bool =
            switch direction {
            case .older:
                edgesAfter.first != edgesBefore.first && edgesAfter.last == edgesBefore.last
            case .newer:
                edgesAfter.last != edgesBefore.last && edgesAfter.first == edgesBefore.first
            }
        guard grewWithoutEvictingOppositeEdge else { return false }

        // If new drawn rows arrived, defer the viewport-full check to the table's layout report
        // (`viewportChanged`) so we see the actual laid-out visibility.
        if drawnMessageIDsAfter.count != drawnCountBefore {
            pendingViewportFillDirection = direction
            return false
        }

        // The raw window grew with zero new drawn rows (for example hidden agent work rows), so the
        // table will not emit a viewport change. Keep filling only while every drawn row fits on screen.
        let visibleIndices = drawnMessageIDsAfter.indices.filter {
            visibleMessageIds.contains(drawnMessageIDsAfter[$0])
        }
        guard let first = visibleIndices.first, let last = visibleIndices.last,
            first == 0, last == drawnMessageIDsAfter.count - 1
        else {
            return false
        }

        awaitingReaderMove = false
        requestedEdges.remove(direction)
        return true
    }
}
