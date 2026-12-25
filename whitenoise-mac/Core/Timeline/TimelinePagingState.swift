import Foundation

/// Whether the conversation goes on before or after the messages loaded.
nonisolated struct TimelinePagingState: Equatable, Sendable {
    var hasMoreBefore: Bool
    var hasMoreAfter: Bool

    static let empty = TimelinePagingState(hasMoreBefore: false, hasMoreAfter: false)
}
