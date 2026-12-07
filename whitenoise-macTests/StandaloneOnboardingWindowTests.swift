import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct StandaloneOnboardingWindowTests {
    enum SignInResult {
        case accepted
        case refused
    }

    @Test(arguments: [SignInResult.accepted, .refused])
    func theStandaloneWindowReturnsToChatsOnlyAfterSuccessfulSignIn(_ result: SignInResult) async throws {
        let previousAccount = UserDefaults.standard.object(forKey: WorkspaceState.activeAccountKey)
        let previousSidebarWidth = UserDefaults.standard.object(forKey: WorkspaceState.chatListWidthKey)
        defer {
            restoreDefault(previousAccount, forKey: WorkspaceState.activeAccountKey)
            restoreDefault(previousSidebarWidth, forKey: WorkspaceState.chatListWidthKey)
        }
        let account = AccountSummaryFfi(
            label: "Cedar", accountIdHex: String(repeating: "c", count: 64),
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: account)
        if result == .refused {
            runtime.beginOnboardingError = MarmotKitError.InvalidIdentity(details: "fixture refusal")
        }
        let workspace = WorkspaceState(clientFactory: { runtime })
        let session = SessionState()
        await workspace.bootstrap()

        // Attach the real shell to a titled window without ordering it onscreen.
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 1020, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        let messengerFrame = window.frame
        let messengerTransparency = window.titlebarAppearsTransparent
        let messengerBackgroundDrag = window.isMovableByWindowBackground
        let messengerFullSize = window.styleMask.contains(.fullSizeContentView)
        let shell = MessengerShellView(
            settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel()
        )
        .transaction {
            $0.disablesAnimations = true
            $0.animation = nil
        }
        .environment(workspace)
        .environment(session)
        let host = NSHostingView(rootView: shell)
        host.sizingOptions = []
        window.contentView = host
        defer { window.close() }

        let cardSize = NSSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return window.frame.size == cardSize
            })
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.titlebarAppearsTransparent)
        #expect(window.isMovableByWindowBackground)
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.collectionBehavior.contains(.fullScreenNone))
        #expect(window.titleVisibility == .hidden)
        #expect(window.standardWindowButton(.closeButton)?.isHidden == true)

        workspace.showLogin()
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return Self.keyField(in: host) != nil
            })
        let field = try #require(Self.keyField(in: host))
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("nsec1cedar", replacementRange: editor.selectedRange())
        try #require(await waitFor(attempts: 500) { workspace.loginIdentity == "nsec1cedar" })

        // AppKit routes Return from the active field editor through the sign-in pane.
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        if result == .refused {
            try #require(
                await waitFor(attempts: 500) {
                    host.layoutSubtreeIfNeeded()
                    return workspace.lastError == SignInFailure.message && Self.keyField(in: host)?.stringValue == ""
                })
            #expect(workspace.authenticationMode == .login)
            #expect(workspace.activeAccount == nil && !workspace.showsMessengerChrome)
            #expect(window.frame.size == cardSize)
            #expect(!window.styleMask.contains(.resizable))
            return
        }

        try #require(await waitFor(attempts: 500) { workspace.showsMessengerChrome })
        #expect(runtime.begunOnboardingIdentities == ["nsec1cedar"])
        #expect(workspace.activeAccount?.accountIdHex == account.accountIdHex)
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return window.frame == messengerFrame
            })
        #expect(window.styleMask.contains(.resizable))
        // EmptyDetailView hides its own title. The window restores its background dragging,
        // title bar transparency and full-size content independently of the detail pane.
        #expect(window.titlebarAppearsTransparent == messengerTransparency)
        #expect(window.isMovableByWindowBackground == messengerBackgroundDrag)
        #expect(window.styleMask.contains(.fullSizeContentView) == messengerFullSize)
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(window.standardWindowButton(.closeButton)?.isHidden == false)
    }

    private static func keyField(in view: NSView) -> NSSecureTextField? {
        if let field = view as? NSSecureTextField { return field }
        for child in view.subviews {
            if let field = keyField(in: child) { return field }
        }
        return nil
    }
}
