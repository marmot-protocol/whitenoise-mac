import CoreGraphics
import Testing

@testable import whitenoise_mac

/// The window's content asks for 940 pt, or 600 pt while Chat Info's 340 pt pane is beside it
/// (M-148). Asking for 940 again while the pane is still on its way out makes the window grow by
/// the pane's width, so the reduced minimum also holds while a close settles (#1419).
@MainActor
struct ChatInfoWindowMinimumTests {
    private let full: CGFloat = 940
    private let reduced: CGFloat = 600

    private func width(
        chrome: Bool = true, holding: Bool = false, wanted: Bool = false, belongsToChat: Bool = true
    ) -> CGFloat {
        ChatInfoWindowMinimum.contentWidth(
            showsMessengerChrome: chrome, holdsReducedMinimum: holding, wantsChatInfoPane: wanted,
            paneBelongsToSelectedChat: belongsToChat)
    }

    @Test func theFullMinimumAppliesWhileChatInfoIsClosed() {
        #expect(width() == full)
    }

    @Test func theReducedMinimumAppliesWhileChatInfoShowsForTheSelectedChat() {
        #expect(width(wanted: true) == reduced)
    }

    @Test func aPaneForAnotherChatOrAccountDoesNotReduceTheMinimum() {
        #expect(width(wanted: true, belongsToChat: false) == full)
    }

    @Test func theReducedMinimumHoldsWhileAClosingPaneSettles() {
        #expect(width(holding: true) == reduced)
    }

    @Test func aHoldOutranksTheChatAndAccountChecks() {
        // Switching chats or accounts closes Chat Info in the same moment the selection changes.
        #expect(width(holding: true, belongsToChat: false) == reduced)
    }

    @Test func nothingReducesTheMinimumOutsideTheMessenger() {
        #expect(width(chrome: false, holding: true, wanted: true) == full)
    }

    @Test func startingMessageSelectionTakesChatInfoAwayAndSoNeedsTheHold() {
        let workspace = WorkspaceState.preview()
        workspace.isGroupDetailsPresented = true
        #expect(workspace.wantsChatInfoPane)

        workspace.selectedTimelineMessageIds = ["message"]
        #expect(!workspace.wantsChatInfoPane, "the inspector leaves while messages are selected")

        workspace.selectedTimelineMessageIds = []
        #expect(workspace.wantsChatInfoPane)
    }

    @Test func chatInfoIsNotWantedUntilSomethingAsksForIt() {
        let workspace = WorkspaceState.preview()
        #expect(!workspace.wantsChatInfoPane)
    }
}
