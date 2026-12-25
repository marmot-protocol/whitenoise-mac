import SwiftUI

/// Lets a transcript control (Reply, Edit) hand keyboard focus to the composer. One per
/// conversation, held in `ConversationView` state and passed down through the environment:
/// rows only call `request()` and never read `requestID`, so a request re-renders the composer
/// alone, not the transcript.
///
/// A request stays pending until the text view actually takes focus and consumes it. Retiring it
/// here rather than in the text view's coordinator is what stops a composer rebuilt later in the
/// same chat (after selection mode, a voice recording, …) from mistaking an old request for a
/// new one.
@Observable
final class ComposerFocusRequester {
    private(set) var requestID: UUID?

    func request() {
        requestID = UUID()
    }

    /// Retires `id` if it is still the pending request; a newer request is left alone.
    func consume(_ id: UUID) {
        guard requestID == id else { return }
        requestID = nil
    }
}

private struct ComposerFocusRequesterKey: EnvironmentKey {
    static let defaultValue = ComposerFocusRequester()
}

extension EnvironmentValues {
    var composerFocusRequester: ComposerFocusRequester {
        get { self[ComposerFocusRequesterKey.self] }
        set { self[ComposerFocusRequesterKey.self] = newValue }
    }
}
