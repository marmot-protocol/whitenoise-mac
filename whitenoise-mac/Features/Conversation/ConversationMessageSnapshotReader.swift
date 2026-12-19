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

    func cancel(accountIdHex: String) async
}

/// Lower-layer owner of short-lived `ConversationWindowSubscription` lookups used by background
/// notification actions. Keeps projection subscription open/read/cancel below `Session/AccountScope`.
@MainActor
final class ConversationMessageSnapshotReader: ConversationMessageSnapshotReading {
    private struct ActiveLookup {
        let accountIdHex: String
        let client: any MarmotRuntime
        let subscription: ConversationWindowSubscription
    }

    private var activeLookups: [UUID: ActiveLookup] = [:]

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
        let lookupID = UUID()
        activeLookups[lookupID] = ActiveLookup(
            accountIdHex: accountIdHex.lowercased(),
            client: client,
            subscription: subscription
        )
        defer {
            if let entry = activeLookups.removeValue(forKey: lookupID) {
                Task { @MainActor in
                    await entry.client.cancelConversationWindow(subscription: entry.subscription)
                }
            }
        }
        if Task.isCancelled {
            if let entry = activeLookups.removeValue(forKey: lookupID) {
                await entry.client.cancelConversationWindow(subscription: entry.subscription)
            }
            throw CancellationError()
        }
        let snapshot = client.conversationWindowSnapshot(subscription: subscription)
        if let entry = activeLookups.removeValue(forKey: lookupID) {
            await entry.client.cancelConversationWindow(subscription: entry.subscription)
        }
        return snapshot
    }

    func cancel(accountIdHex: String) async {
        let normalized = accountIdHex.lowercased()
        let matchingIDs = activeLookups.compactMap { id, entry in
            entry.accountIdHex == normalized ? id : nil
        }
        for id in matchingIDs {
            if let entry = activeLookups.removeValue(forKey: id) {
                await entry.client.cancelConversationWindow(subscription: entry.subscription)
            }
        }
    }
}
