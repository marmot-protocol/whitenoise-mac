import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// What the main window says while MarmotKit cannot open a chat or the chat list.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LoadFailureTests: WorkspaceTestSupport {
    @Test func aChatThatCannotOpenSaysWhyUntilItDoes() async throws {
        var opened = ProjectionMigrationTests.conversationSnapshot(sequence: 1, title: "Team")
        opened.messages = [
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(
                    id: "message", groupIdHex: "group", sender: "a", plaintext: "Back at last", recordedAt: 1))
        ]
        // The first try fails and the second waits, so the failed state stays until it is let go.
        let secondTry = AsyncFfiGate()
        secondTry.isEnabled = true
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.openConversationWindowHandler = { [opened] attempt, _, _, _ in
            if attempt == 1 { throw MarmotKitError.StorageFull(details: "") }
            await secondTry.passIfArmed()
            return FakeConversationWindowSubscription(initial: opened)
        }
        defer { secondTry.release() }

        try await withMainWindow(
            runtime, openedOn: chatListRow(groupIdHex: "group", title: "Team", preview: "", sender: "a", timelineAt: 1)
        ) { host, scope in
            await secondTry.waitUntilReached()
            let failed = try #require(await host.steadyDrawing(timeout: .seconds(20)))
            #expect(DrawnText.contains("Couldn't load conversation", in: failed))
            #expect(DrawnText.contains("out of storage", in: failed))
            #expect(!DrawnText.contains("Loading messages", in: failed))

            secondTry.release()
            let model = try #require(scope.selectedConversationModel)
            #expect(await host.settle(timeout: .seconds(20)) { model.hasPresentedWindow })
            let shown = try #require(await host.steadyDrawing(timeout: .seconds(20)))
            #expect(DrawnText.contains("Back at last", in: shown))
            #expect(!DrawnText.contains("Couldn't load", in: shown))
        }
    }

    @Test func aChatListThatCannotLoadSaysWhyAndNotThatThereAreNoChats() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        // As above: the first read fails and the second waits.
        runtime.openPresentedChatListErrors = [MarmotKitError.StorageFull(details: "")]
        runtime.openPresentedChatListGate.isEnabled = true
        runtime.openChatListWindowErrors = Array(repeating: MarmotKitError.StorageFull(details: ""), count: 50)
        defer { runtime.openPresentedChatListGate.release() }

        try await withMainWindow(runtime) { host, scope in
            await runtime.openPresentedChatListGate.waitUntilReached()
            let failed = try #require(await host.steadyDrawing(timeout: .seconds(20)))
            // Reading both columns can insert "No Chat Selected" between lines of the error.
            let sidebar = CGRect(
                x: 0, y: 0, width: MessagesLayout.chatListColumnWidth * HostedViewWindow.scale,
                height: CGFloat(failed.pixelsHigh))
            let image = try #require(failed.cgImage?.cropping(to: sidebar))
            let chatList = NSBitmapImageRep(cgImage: image)
            #expect(DrawnText.contains("Couldn't load chats", in: chatList))
            #expect(DrawnText.contains("out of storage", in: chatList))
            #expect(!DrawnText.contains("Start a new chat", in: failed))

            // An account that really has none is told so once its list has been read.
            runtime.openPresentedChatListGate.release()
            #expect(await host.settle(timeout: .seconds(20)) { scope.chatListModel.hasLoaded })
            let empty = try #require(await host.steadyDrawing(timeout: .seconds(20)))
            #expect(DrawnText.contains("Start a new chat", in: empty))
            #expect(!DrawnText.contains("Couldn't load", in: empty))
        }
    }

    /// Runs `body` on the main window over `runtime`, with `chat` open in it if there is one.
    private func withMainWindow(
        _ runtime: FakeMarmotRuntime, openedOn chat: ChatListRowFfi? = nil,
        _ body: (HostedViewWindow, AccountScope) async throws -> Void
    ) async throws {
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let account = try #require(workspace.activeAccount)
        if let chat {
            await workspace.applyChatRows([chat], account: account)
            workspace.selectChat(try #require(workspace.activeChats.first))
        }
        let session = SessionState()
        await session.activate(account: account, runtime: runtime, connectivityAvailable: true)
        await ConversationProjectionCoordinator().synchronize(scope: session.accountScope, workspace: workspace)
        let scope = try #require(session.accountScope)
        let host = HostedViewWindow(
            MessengerShellView(
                settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel()
            )
            .environment(workspace)
            .environment(session),
            size: CGSize(width: 1000, height: 640))
        let outcome: Result<Void, any Error>
        do {
            outcome = .success(try await body(host, scope))
        } catch {
            outcome = .failure(error)
        }
        host.close()
        await scope.cancelAll()
        try outcome.get()
    }
}
