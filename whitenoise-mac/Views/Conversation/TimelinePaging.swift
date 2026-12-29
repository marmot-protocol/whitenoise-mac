import CoreGraphics
import Foundation
import MarmotKit

/// A history page the transcript should load for the messages on screen.
nonisolated struct TimelinePageRequest: Equatable {
    let direction: ConversationPageDirectionFfi
    /// The top visible message, reported to MarmotKit with `set_visible_anchor` before paging.
    let visibleAnchorMessageId: String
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

/// Signed vertical reader scroll delta (`newY - oldY`, flipped table coordinates: negative toward
/// older rows, positive toward newer rows), returning `nil` for elastic overscroll rebound back
/// toward `0...maxY` so macOS trackpad rubber-banding never flips paging direction.
nonisolated func timelineReaderScrollDeltaY(
    from oldY: CGFloat,
    to newY: CGFloat,
    maxY: CGFloat
) -> CGFloat? {
    let clampedMaxY = max(0, maxY)
    let oldClamped = min(max(0, oldY), clampedMaxY)
    let newClamped = min(max(0, newY), clampedMaxY)
    let clampedDelta = newClamped - oldClamped
    if clampedDelta != 0 { return clampedDelta }

    // Outside the top edge: pulling further negative is an intentional older scroll; snapping back
    // toward 0 is elastic rebound.
    if newY < 0 || oldY < 0 {
        return newY < oldY ? (newY - oldY) : nil
    }
    // Outside the bottom edge: pulling further past `maxY` is an intentional newer scroll;
    // snapping back toward `maxY` is elastic rebound.
    if newY > clampedMaxY || oldY > clampedMaxY {
        return newY > oldY ? (newY - oldY) : nil
    }
    return nil
}

/// Immediate follow-up action after a page request completes.
nonisolated enum TimelinePageCompletionAction: Equatable {
    case none
    /// Unfilled viewport grew strictly in the requested direction without adding drawn rows;
    /// keep filling toward that same edge.
    case continueFill
    /// Foot-driven `.newer` paging advanced the raw window through hidden rows while the reader
    /// stayed at the foot with more newer history ahead; continue advancing `.newer`.
    case continueFootNewer
    /// Foot-driven `.newer` paging reached the end of the chat (`hasMoreAfter == false`) while the
    /// reader remained at the foot of a retained window; re-attach to the live tail.
    case returnToLatest
}

/// Edge-triggered pagination state for the conversation transcript.
///
/// One arrival at an edge triggers at most one page and then latches until the reader moves
/// (`readerScrolled(toward:)`) or the window is reset. Two bounded continuations are allowed:
/// 1. Initial viewport filling: when every drawn row fits on screen and an `.older` fill grows the
///    raw window below `maxAutoFillWindowRows` without evicting the previous raw tail.
/// 2. Foot-driven `.newer` advancement: when a reader at the foot of a retained window advances
///    `.newer` through hidden rows with raw progress while `hasMoreAfter` remains true, or
///    re-attaches to latest once `.newer` reaches the end of the chat.
nonisolated struct TimelinePaginationEdgeState: Equatable {
    /// MarmotKit's conversation window caps its slice at 200 raw rows. Automatic initial viewport
    /// filling stops once the raw window reaches this cap so a stationary sparse chat does not
    /// slide the 200-row window backward and evict the newest visible rows.
    static let maxAutoFillWindowRows = 200

    private(set) var awaitingReaderMove = false
    private(set) var preferredDirection: ConversationPageDirectionFfi?
    private(set) var didEvictNewerOnLastPage = false
    private var pendingViewportFillDirection: ConversationPageDirectionFfi?
    private var pendingFootNewerAfterLayout = false
    private var pendingReturnToLatestAfterNewerPage = false
    private var requestedEdges: Set<ConversationPageDirectionFfi> = []

    mutating func reset() {
        awaitingReaderMove = false
        preferredDirection = nil
        didEvictNewerOnLastPage = false
        pendingViewportFillDirection = nil
        pendingFootNewerAfterLayout = false
        pendingReturnToLatestAfterNewerPage = false
        requestedEdges.removeAll()
    }

    /// Re-arms paging after genuine reader scrolling and records which direction the reader moved
    /// so a short window (where both edges sit within `edgeRows`) pages toward that scroll.
    mutating func readerScrolled(toward direction: ConversationPageDirectionFfi) {
        awaitingReaderMove = false
        preferredDirection = direction
        didEvictNewerOnLastPage = false
        pendingViewportFillDirection = nil
        pendingFootNewerAfterLayout = false
        pendingReturnToLatestAfterNewerPage = false
        requestedEdges.remove(direction)
    }

    /// Consumes a deferred post-layout `.newer` foot continuation once the table reports its new
    /// layout: re-arms only `.newer` (keeping `awaitingReaderMove` intact so `.older` stays
    /// latched) if the reader remained at the bottom.
    mutating func consumePendingFootNewer(isAtBottom: Bool) -> Bool {
        guard pendingFootNewerAfterLayout else { return false }
        pendingFootNewerAfterLayout = false
        guard isAtBottom else { return false }
        requestedEdges.remove(.newer)
        return true
    }

    /// Consumes a deferred post-layout tail re-attachment once the table lays out the final
    /// `.newer` page: returns `true` only if the reader stayed at the bottom.
    mutating func consumePendingReturnToLatest(isAtBottom: Bool) -> Bool {
        guard pendingReturnToLatestAfterNewerPage else { return false }
        pendingReturnToLatestAfterNewerPage = false
        return isAtBottom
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

    /// Records completion of a page request using raw (unfiltered) MarmotKit snapshot IDs and
    /// returns any immediate follow-up action.
    @discardableResult
    mutating func pageCompleted(
        direction: ConversationPageDirectionFfi,
        rawFirstBefore: String?,
        rawLastBefore: String?,
        rawMessageIDsAfter: [String],
        hasMoreAfter: Bool,
        isFollowingTail: Bool,
        isAtBottom: Bool,
        wasUnfilledBeforePage: Bool,
        drawnMessageIDsBefore: [String],
        drawnMessageIDsAfter: [String],
        visibleMessageIds: Set<String>,
        succeeded: Bool
    ) -> TimelinePageCompletionAction {
        let evictedNewer =
            succeeded && direction == .older
            && rawLastBefore != nil
            && !rawMessageIDsAfter.contains(rawLastBefore!)
        didEvictNewerOnLastPage = evictedNewer
        pendingViewportFillDirection = nil
        pendingFootNewerAfterLayout = false
        pendingReturnToLatestAfterNewerPage = false
        guard succeeded else { return .none }

        let rawFirstAfter = rawMessageIDsAfter.first
        let rawLastAfter = rawMessageIDsAfter.last
        let tailDrawnChanged = drawnMessageIDsAfter.last != drawnMessageIDsBefore.last

        if direction == .newer {
            if !hasMoreAfter, !isFollowingTail {
                if !tailDrawnChanged {
                    return isAtBottom ? .returnToLatest : .none
                }
                pendingReturnToLatestAfterNewerPage = true
                return .none
            }
            if hasMoreAfter, rawLastAfter != rawLastBefore {
                if !tailDrawnChanged {
                    if isAtBottom {
                        // Keep `awaitingReaderMove = true` so `.older` cannot oscillate while
                        // foot `.newer` advances through hidden rows.
                        requestedEdges.remove(.newer)
                        return .continueFootNewer
                    }
                    return .none
                }
                pendingFootNewerAfterLayout = true
                return .none
            }
            return .none
        }

        guard rawFirstAfter != rawFirstBefore || rawLastAfter != rawLastBefore,
            wasUnfilledBeforePage,
            rawMessageIDsAfter.count < Self.maxAutoFillWindowRows
        else { return .none }

        let grewWithoutEvictingOppositeEdge = rawFirstAfter != rawFirstBefore && !evictedNewer
        guard grewWithoutEvictingOppositeEdge else { return .none }

        // If new drawn rows arrived, defer the viewport-full check to the table's layout report
        // (`viewportChanged`) so we see the actual laid-out visibility.
        if drawnMessageIDsAfter.count != drawnMessageIDsBefore.count {
            pendingViewportFillDirection = direction
            return .none
        }

        // The raw window grew with zero new drawn rows (for example hidden agent work rows), so the
        // table will not emit a viewport change. Keep filling only while every drawn row fits on screen.
        let visibleIndices = drawnMessageIDsAfter.indices.filter {
            visibleMessageIds.contains(drawnMessageIDsAfter[$0])
        }
        guard let first = visibleIndices.first, let last = visibleIndices.last,
            first == 0, last == drawnMessageIDsAfter.count - 1
        else {
            return .none
        }

        awaitingReaderMove = false
        requestedEdges.remove(direction)
        return .continueFill
    }
}
