import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct SidebarProfileSwitcherTests {
    private enum Choice: Equatable {
        case profile(String)
        case addProfile
        case settings
    }

    @MainActor private final class Switcher {
        private(set) var choices: [Choice] = []
        private(set) var panelHeight: CGFloat = 0
        let accounts = Array(AccountItem.samples.prefix(2))
        private let busy: Bool

        init(busy: Bool = false) {
            self.busy = busy
        }

        func host() -> HostedViewWindow {
            let view = SidebarProfileSwitcherView(
                signedInAccounts: accounts, activeAccount: accounts[0], isAccountMutationInProgress: busy,
                attentionModel: nil, onSelectAccount: { self.choices.append(.profile($0.id)) },
                onAddProfile: { self.choices.append(.addProfile) }, onOpenSettings: { self.choices.append(.settings) }
            )
            .onPreferenceChange(SidebarFootPanelHeightKey.self) { self.panelHeight = $0 }
            .transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            }
            .environment(WorkspaceState.preview())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            return HostedViewWindow(view, size: CGSize(width: 300, height: 430))
        }

        func open(in host: HostedViewWindow) async throws {
            let bounds = try #require(host.window.contentView?.bounds)
            let barCenter =
                bounds.height - SidebarProfileSwitcherView.footBottomPadding - MessagesLayout.sidebarFootBarHeight / 2
            host.click(at: CGPoint(x: bounds.midX, y: barCenter))
            try #require(await host.settle { self.panelHeight > SidebarProfileSwitcherView.footBottomPadding })
        }
    }

    enum Row: Int {
        case otherProfile = 1
        case addProfile
        case settings
    }

    // The resting bar and the glass panel share one surface. The sidebar uses the published
    // height to keep chats clear of the panel. Use it to click the four rows in this fixture.
    private static func click(_ row: Row, in switcher: Switcher, host: HostedViewWindow) throws {
        let bounds = try #require(host.window.contentView?.bounds)
        let bottomPadding = SidebarProfileSwitcherView.footBottomPadding
        let height = switcher.panelHeight - bottomPadding
        let top = bounds.height - switcher.panelHeight
        let rowCount = switcher.accounts.count + 2
        host.click(at: CGPoint(x: bounds.midX, y: top + height * (CGFloat(row.rawValue) + 0.5) / CGFloat(rowCount)))
    }

    @Test(arguments: [Row.otherProfile, .addProfile])
    func choosingASidebarRowDeliversItsActionAndClosesThePanel(_ row: Row) async throws {
        let switcher = Switcher()
        let host = switcher.host()
        defer { host.close() }
        try await switcher.open(in: host)
        try Self.click(row, in: switcher, host: host)
        let expected: Choice = row == .otherProfile ? .profile(switcher.accounts[1].id) : .addProfile
        #expect(await host.settle { switcher.panelHeight == 0 })
        #expect(switcher.choices == [expected])
    }

    @Test func anAccountChangeDisablesProfileChoicesButKeepsSettingsAvailable() async throws {
        let switcher = Switcher(busy: true)
        let host = switcher.host()
        defer { host.close() }
        try await switcher.open(in: host)
        try Self.click(.otherProfile, in: switcher, host: host)
        try Self.click(.addProfile, in: switcher, host: host)
        try Self.click(.settings, in: switcher, host: host)
        #expect(await host.settle { switcher.panelHeight == 0 })
        #expect(switcher.choices == [.settings])
    }
}
