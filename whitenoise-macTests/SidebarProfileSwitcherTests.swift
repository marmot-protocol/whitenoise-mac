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

    enum Row {
        case otherProfile
        case addProfile
        case settings
    }

    // Use the panel height observed by the sidebar. Profile rows have the same avatar and
    // vertical padding as the resting bar. The two footer buttons divide the remaining space
    // below the padded divider. Aim for the center of each hit area, clear of its neighbors.
    private static func click(_ row: Row, in switcher: Switcher, host: HostedViewWindow) throws {
        let bounds = try #require(host.window.contentView?.bounds)
        let inset = MessagesLayout.sidebarProfileSwitcherPanelInset
        let top = bounds.height - switcher.panelHeight + inset
        let bottom = bounds.height - SidebarProfileSwitcherView.footBottomPadding - inset
        let profileHeight = MessagesLayout.sidebarFootBarHeight
        let dividerHeight: CGFloat = 8 + 1 / host.window.backingScaleFactor
        let footerTop = top + CGFloat(switcher.accounts.count) * profileHeight + dividerHeight
        let footerRowHeight = (bottom - footerTop) / 2
        let centerY: CGFloat
        switch row {
        case .otherProfile: centerY = top + 1.5 * profileHeight
        case .addProfile: centerY = footerTop + footerRowHeight / 2
        case .settings: centerY = bottom - footerRowHeight / 2
        }
        host.click(at: CGPoint(x: bounds.midX, y: centerY))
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

    @Test func nativeCancelClosesTheSwitcherWithoutMakingAChoice() async throws {
        let switcher = Switcher()
        let host = switcher.host()
        defer { host.close() }
        try await switcher.open(in: host)
        let responder = try #require(host.window.firstResponder)
        try #require(responder.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil))
        #expect(await host.settle { switcher.panelHeight == 0 })
        #expect(switcher.choices.isEmpty)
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
