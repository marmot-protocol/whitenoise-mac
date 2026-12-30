//
//  ChatReplacement.swift
//  whitenoise-mac
//
//  Tells the open account that MDK replaced one of its chats.
//

import Combine
import Foundation

/// A chat MDK replaced with a new one to upgrade its encryption (a ReInit). `WorkspaceState` finds out
/// and moves what is stored; whoever holds a copy in memory listens for this and moves that.
nonisolated struct ChatReplacement: Equatable, Sendable {
    let accountId: String
    let oldGroupIdHex: String
    let newGroupIdHex: String

    private static let notificationName = Notification.Name("chatWasReplaced")
    private static let userInfoKey = "replacement"

    /// Reaches every listener for the same runtime before it returns.
    func announce(from runtime: any MarmotRuntime) {
        NotificationCenter.default.post(
            name: Self.notificationName, object: runtime as AnyObject, userInfo: [Self.userInfoKey: self])
    }

    static func announcements(from runtime: any MarmotRuntime) -> AnyPublisher<ChatReplacement, Never> {
        NotificationCenter.default.publisher(for: notificationName, object: runtime as AnyObject)
            .compactMap { $0.userInfo?[userInfoKey] as? ChatReplacement }
            .eraseToAnyPublisher()
    }
}
