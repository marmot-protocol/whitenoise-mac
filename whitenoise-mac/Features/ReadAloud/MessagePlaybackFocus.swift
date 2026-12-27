import SwiftUI

/// The one thing in a conversation that may be making sound: Read Aloud or a voice message. Whoever
/// starts claims it, and the previous holder is told to yield (a voice message stops, Read Aloud
/// pauses where it is), so two never play over each other.
///
/// Owned by `ConversationViewModel`, so it goes with the conversation.
@MainActor
final class MessagePlaybackFocus {
    private var holder: (id: UUID, yield: () -> Void)?

    /// Takes the focus and tells the previous holder, if any, to yield. Keep the returned id to
    /// release the focus when playback ends on its own.
    @discardableResult
    func claim(yield: @escaping () -> Void) -> UUID {
        let previous = holder
        let id = UUID()
        holder = (id, yield)
        previous?.yield()
        return id
    }

    func holds(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return holder?.id == id
    }

    /// Gives the focus back; does nothing when someone else has taken it since.
    func release(_ id: UUID?) {
        guard let id, holder?.id == id else { return }
        holder = nil
    }

    /// Tells whatever currently holds playback focus to stop or pause immediately.
    func yieldAll() {
        let previous = holder
        holder = nil
        previous?.yield()
    }
}

extension EnvironmentValues {
    /// The conversation's `MessagePlaybackFocus`, for the transcript's voice message players.
    @Entry var messagePlaybackFocus: MessagePlaybackFocus? = nil
}
