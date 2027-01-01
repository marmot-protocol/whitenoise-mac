import Observation

/// The reminder belongs to the window session, even while a profile is being added.
/// Dismissing it never consumes the pending link.
@MainActor @Observable final class ChatLinkNoticeViewModel {
    // A link can arrive before the roster loads. Show it if launch reaches onboarding,
    // but keep a direct launch into Chats quiet while the queued link opens.
    enum Presentation {
        case onboardingOnly, presented, dismissed
    }

    private(set) var presentation = Presentation.onboardingOnly

    func showsBanner(in workspace: WorkspaceState) -> Bool {
        presentation == .presented && workspace.phase == .ready
            && workspace.pendingDeepLink?.isOpening == false && workspace.backgroundStatus == nil
    }

    func present() {
        presentation = .presented
    }

    func dismiss() {
        presentation = .dismissed
    }
}
