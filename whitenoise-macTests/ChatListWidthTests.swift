import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
struct ChatListWidthTests {
    @Test func resizingTheMessengerKeepsTheChatListVisibleAtThreeHundredPoints() async throws {
        let workspace = WorkspaceState.preview()
        let host = HostedViewWindow(
            MessengerShellView(
                settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel()
            )
            .environment(workspace)
            .environment(SessionState()),
            size: CGSize(width: 1000, height: 640))
        defer { host.close() }

        func sidebar(in view: NSView) -> NSView? {
            if let split = view as? NSSplitView, split.isVertical, split.arrangedSubviews.count >= 2,
                let controller = split.delegate as? NSSplitViewController,
                let item = controller.splitViewItems.first
            {
                return item.viewController.view
            }
            return view.subviews.lazy.compactMap { sidebar(in: $0) }.first
        }

        let content = try #require(host.window.contentView)
        for width: CGFloat in [1000, 840, 1160] {
            host.window.setContentSize(CGSize(width: width, height: 640))
            #expect(
                await host.settle {
                    guard let column = sidebar(in: content) else { return false }
                    return !column.isHiddenOrHasHiddenAncestor && abs(column.frame.width - 300) <= 1
                })
        }
    }
}
