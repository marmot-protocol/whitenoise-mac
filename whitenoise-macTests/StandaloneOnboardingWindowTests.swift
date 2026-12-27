import AppKit
import Combine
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

    /// SwiftUI makes the window resizable again when its content's size limits change, and a tiling
    /// window manager sends any window it can resize back to its tile.
    @Test func theCardSettlesUnderATilingWindowManager() async throws {
        let window = try await Self.cardWindow()
        defer { window.close() }

        var resizes = 0
        window.styleMask.insert(.resizable)
        while window.styleMask.contains(.resizable), resizes < 10 {
            window.setFrame(NSRect(x: 0, y: 0, width: 1450, height: 870), display: false)
            resizes += 1
            try #require(await waitFor { window.frame.size == Self.cardSize })
        }

        #expect(resizes == 1)
    }

    /// The next launch centres the card in the saved frame.
    @Test func theCardNeverSavesItsOwnWindowFrame() async throws {
        let name = "StandaloneOnboardingWindowTests-\(UUID().uuidString)"
        defer { NSWindow.removeFrame(usingName: name) }
        var savedFrame: String? { UserDefaults.standard.string(forKey: "NSWindow Frame \(name)") }
        let window = try await Self.cardWindow(autosaveName: name)
        defer { window.close() }
        #expect(savedFrame == nil)

        window.contentView = NSView()

        #expect(window.frame.size != Self.cardSize)
        #expect(savedFrame == window.frameDescriptor)
    }

    /// A window manager moves the card into its tile. Going back to the old place would throw the
    /// messenger across the screen until the window manager moves it again.
    @Test(arguments: [true, false])
    func theMessengerOpensWhereTheCardWasMovedIfItFits(_ fits: Bool) async throws {
        let screen = try #require(NSScreen.main?.visibleFrame)
        let window = try await Self.cardWindow()
        defer { window.close() }
        let corner = NSPoint(x: fits ? screen.minX : screen.maxX - 100, y: screen.maxY)
        window.setFrameTopLeftPoint(corner)

        window.contentView = NSView()

        #expect(window.frame.size != Self.cardSize)
        #expect((NSPoint(x: window.frame.minX, y: window.frame.maxY) == corner) == fits)
    }

    /// Sign-out empties the account list a moment before the phase becomes onboarding. A second card
    /// in between flashes the messenger's window and mistakes the first card's window for it.
    @Test func theCardStaysUpWhileSigningOutFinishes() async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        await workspace.bootstrap()
        workspace.phase = .ready
        let window = try await Self.cardWindow(hosting: Self.shell(workspace))
        defer { window.close() }
        var resizes = 0
        let observation = NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: window)
            .sink { _ in resizes += 1 }
        defer { observation.cancel() }

        workspace.phase = .onboarding

        #expect(await waitFor(attempts: 20) { resizes > 0 } == false)
    }

    /// The window opens at the messenger's size, becomes the card, and a tiling window manager then
    /// moves it. A start too slow to wait for shows its splash.
    @Test(arguments: [true, false])
    func aSignedOutLaunchHidesItsWindowUntilItSettles(_ startsQuickly: Bool) async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.alphaValue == 0)

        if startsQuickly { await workspace.bootstrap() }

        try #require(await waitFor(attempts: 500) { window.alphaValue == 1 })
        #expect((window.frame.size == Self.cardSize) == startsQuickly)
    }

    @Test func aSignedInLaunchShowsItsWindowAtOnce() async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        workspace.activeAccountId = "saved"
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }

        #expect(await waitFor(attempts: 20) { window.alphaValue < 1 } == false)
    }

    private static let cardSize = NSSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)

    /// A window that has become the onboarding card.
    private static func cardWindow(
        hosting content: some View = Color.clear.frame(width: cardSize.width, height: cardSize.height)
            .onboardingCardWindow(),
        autosaveName: String = ""
    ) async throws -> NSWindow {
        let window = window(hosting: content, autosaveName: autosaveName)
        try #require(await waitFor(attempts: 500) { window.frame.size == cardSize })
        return window
    }

    /// Never ordered onscreen, and small enough to fit any screen.
    private static func window(hosting content: some View, autosaveName: String = "") -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName(autosaveName)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        return window
    }

    private static func shell(_ workspace: WorkspaceState) -> some View {
        MessengerShellView(
            settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel()
        )
        .environment(workspace)
        .environment(SessionState())
    }

    private static func keyField(in view: NSView) -> NSSecureTextField? {
        if let field = view as? NSSecureTextField { return field }
        for child in view.subviews {
            if let field = keyField(in: child) { return field }
        }
        return nil
    }
}
