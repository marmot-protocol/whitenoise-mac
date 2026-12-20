import Foundation
import MarmotKit

/// Reads one authoritative conversation window snapshot for a targeted message without leaking
/// projection subscription ownership into the `Session` layer.
@MainActor
protocol ConversationMessageSnapshotReading {
    func readSnapshot(
        accountRef: String,
        accountIdHex: String,
        groupIdHex: String,
        messageIdHex: String,
        timeoutMs: UInt32,
        client: any MarmotRuntime
    ) async throws -> ConversationWindowSnapshotFfi?
}

/// Lower-layer owner of short-lived `ConversationWindowSubscription` lookups used by background
/// notification actions. Keeps projection subscription open/read/cancel below `Session/AccountScope`.
@MainActor
final class ConversationMessageSnapshotReader: ConversationMessageSnapshotReading {
    func readSnapshot(
        accountRef: String,
        accountIdHex: String,
        groupIdHex: String,
        messageIdHex: String,
        timeoutMs: UInt32,
        client: any MarmotRuntime
    ) async throws -> ConversationWindowSnapshotFfi? {
        try Task.checkCancellation()
        let subscription = try await client.openConversationWindow(
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            mode: .message,
            messageIdHex: messageIdHex,
            initialRows: 1,
            timeoutMs: timeoutMs
        )
        if Task.isCancelled {
            await client.cancelConversationWindow(subscription: subscription)
            throw CancellationError()
        }
        let snapshot = client.conversationWindowSnapshot(subscription: subscription)
        await client.cancelConversationWindow(subscription: subscription)
        return snapshot
    }
}
