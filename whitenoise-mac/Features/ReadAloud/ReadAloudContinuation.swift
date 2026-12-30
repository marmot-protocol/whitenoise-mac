import Foundation

/// What Read Aloud needs to go on beyond one message in one open chat. Supplied by `AccountScope`,
/// whose one `ReadAloudViewModel` outlives the chats; the default follows nothing, reads nothing
/// by itself and offers no desktop controls.
nonisolated struct ReadAloudContinuation {
    var makeFeed:
        @MainActor (
            _ groupIdHex: String, _ target: ReadAloudFeedTarget,
            _ onEvent: @escaping @MainActor (ReadAloudFeedEvent) -> Void
        ) -> (any ReadAloudFeeding)? = { _, _, _ in nil }
    /// Whether the chat is the open one, on screen, in the active app.
    var isChatVisible: @MainActor (_ groupIdHex: String) -> Bool = { _ in false }
    /// The blocked accounts, lowercased; nil until the list has been read, when anyone may be.
    var blockedAccountIDs: @MainActor () -> Set<String>? = { [] }
    /// Whether the message was deleted from this device only, which MarmotKit does not know.
    var isHidden: @MainActor (_ groupIdHex: String, _ messageId: String) -> Bool = { _, _ in false }
    /// The chats opted into Auto-Read when the account opened.
    var autoReadGroupIds: Set<String> = []
    /// Saves one chat's choice and returns every chat opted in, as stored.
    var saveAutoRead: @MainActor (_ isOn: Bool, _ groupIdHex: String) throws -> Set<String> = { isOn, groupIdHex in
        isOn ? [groupIdHex] : []
    }
    var makeMediaControls: @MainActor () -> (any ReadAloudMediaControlling)? = { nil }
}

/// The Mac's own voice, voices and media controls, replaced together in tests.
nonisolated struct ReadAloudSystem {
    var makeSpeaker: @MainActor () -> any ReadAloudSpeaking = { SystemReadAloudSpeaker() }
    var voices: @MainActor () -> [ReadAloudVoice] = { ReadAloudVoice.installed() }
    var makeMediaControls: @MainActor () -> (any ReadAloudMediaControlling)? = { SystemReadAloudMediaControls() }
}
