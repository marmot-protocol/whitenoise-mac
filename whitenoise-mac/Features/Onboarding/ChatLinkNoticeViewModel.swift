import Observation

/// The reminder belongs to the window session, even while a profile is being added.
/// Dismissing it never consumes the pending link.
@MainActor @Observable final class ChatLinkNoticeViewModel {
    private(set) var isPresented = false

    func present() {
        isPresented = true
    }

    func dismiss() {
        isPresented = false
    }
}
