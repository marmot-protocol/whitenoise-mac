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
    let scope: AccountScope
    private let session = SessionState()
    private let projection = ConversationProjectionCoordinator()
    private let window: FakeConversationWindowSubscription

    private struct NotOpened: Error {}

    /// Opens the chat, runs `body` and closes the chat again, also when `body` throws.
    static func with(
        _ row: ChatListRowFfi, showing snapshot: ConversationWindowSnapshotFfi,
        size: CGSize = CGSize(width: 1000, height: 640), otherAccounts: [AccountSummaryFfi] = [],
        listing groups: [AppGroupRecordFfi] = [],
        _ body: @MainActor (HostedConversation) async throws -> Void
    ) async throws {
        let chat = try await HostedConversation(
            row, showing: snapshot, size: size, otherAccounts: otherAccounts, listing: groups)
        do {
            try await body(chat)
        } catch {
            await chat.close()
            throw error
        }
        await chat.close()
    }

    private init(
        _ row: ChatListRowFfi, showing snapshot: ConversationWindowSnapshotFfi, size: CGSize,
        otherAccounts: [AccountSummaryFfi], listing groups: [AppGroupRecordFfi]
    ) async throws {
        runtime = FakeMarmotRuntime(accounts: [desktopAccount()] + otherAccounts)
        runtime.conversationWindowInitialSnapshots[row.groupIdHex] = snapshot
        workspace = WorkspaceState(clientFactory: { [runtime] in runtime })
        await workspace.bootstrap()
        guard let account = workspace.activeAccount else { throw NotOpened() }
        await workspace.applyChatRows([row], account: account)
        // The scope's own list, which the forward sheet draws, is read when the session opens.
        if !groups.isEmpty { runtime.installGroups(groups) }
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

    /// Brings the selected chat in, as the app does when the selection or the profile changes.
    func synchronize() async {
        await projection.synchronize(scope: scope, workspace: workspace)
    }

    /// Replaces what the chat shows, as MarmotKit's next snapshot does.
    func show(_ snapshot: ConversationWindowSnapshotFfi) async {
        window.latestSnapshot = snapshot
        await model.returnToLatest()
    }

    private func close() async {
        host.close()
        await scope.cancelAll()
    }
}
