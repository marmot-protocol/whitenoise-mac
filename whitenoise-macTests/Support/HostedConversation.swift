import AppKit
import MarmotKit
import SwiftUI

@testable import whitenoise_mac

/// A chat open in the app's own window over the fake runtime: its rows go through everything they
/// go through in the app, from MarmotKit's snapshot to the cell on screen.
@MainActor
final class HostedConversation {
    let runtime: FakeMarmotRuntime
    let workspace: WorkspaceState
    let model: ConversationViewModel
    let host: HostedViewWindow
    private let scope: AccountScope
    private let session = SessionState()
    private let projection = ConversationProjectionCoordinator()
    private let window: FakeConversationWindowSubscription

    private struct NotOpened: Error {}

    init(
        _ row: ChatListRowFfi, showing snapshot: ConversationWindowSnapshotFfi,
        size: CGSize = CGSize(width: 1000, height: 640)
    ) async throws {
        runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.conversationWindowInitialSnapshots[row.groupIdHex] = snapshot
        workspace = WorkspaceState(clientFactory: { [runtime] in runtime })
        await workspace.bootstrap()
        guard let account = workspace.activeAccount else { throw NotOpened() }
        await workspace.applyChatRows([row], account: account)
        workspace.selection = .chat(row.groupIdHex)
        await session.activate(account: account, runtime: runtime, connectivityAvailable: true)
        await projection.synchronize(scope: session.accountScope, workspace: workspace)
        guard let scope = session.accountScope, let model = scope.selectedConversationModel,
            let window = runtime.openedConversationWindows[row.groupIdHex]
        else { throw NotOpened() }
        self.scope = scope
        self.model = model
        self.window = window
        host = HostedViewWindow(
            MessengerShellView(
                settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel()
            )
            .environment(workspace)
            .environment(session),
            size: size)
    }

    /// Replaces what the chat shows, as MarmotKit's next snapshot does.
    func show(_ snapshot: ConversationWindowSnapshotFfi) async {
        window.latestSnapshot = snapshot
        await model.returnToLatest()
    }

    func close() async {
        host.close()
        await scope.cancelAll()
    }
}
