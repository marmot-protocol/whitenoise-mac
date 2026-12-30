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

        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return Self.isWelcomeSize(window.frame.size)
            })
        let welcome = window.frame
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
                return Self.keyField(in: host) != nil && Self.hasGrownOrFilledScreen(window, from: welcome)
            })
        #expect(window.frame.width == welcome.width)
        #expect(window.frame.maxY == welcome.maxY)
        #expect(window.frame.height < OnboardingLayout.cardHeight)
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
            #expect(window.frame.width == welcome.width)
            #expect(window.frame.maxY == welcome.maxY)
            #expect((welcome.height...OnboardingLayout.cardHeight).contains(window.frame.height))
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

    /// The window measures the document, not the last viewport. In particular the 520 pt
    /// pane must grow past the test window's initial 400 pt without filling the 680 pt cap.
    @Test(arguments: [(240, 400), (520, 520), (900, 680)])
    func theWindowFitsThePaneWithinItsHeightRange(documentHeight: Int, windowHeight: Int) async throws {
        let window = Self.window(
            hosting: OnboardingCard {
                OnboardingCardScroll { Color.clear.frame(height: CGFloat(documentHeight)) }
            }.onboardingCardWindow())
        defer { window.close() }
        try #require(
            await waitFor(attempts: 500) {
                window.contentView?.layoutSubtreeIfNeeded()
                return window.frame.size == Self.fittedSize(in: window, height: CGFloat(windowHeight))
            })
    }

    @Test func aBackgroundNoticeMakesRoomBelowTheHeaderUntilDismissed() async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        await workspace.bootstrap()
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        try #require(await waitFor(attempts: 500) { Self.isWelcomeSize(window.frame.size) })
        let welcome = window.frame
        let host = try #require(window.contentView)
        host.layoutSubtreeIfNeeded()
        let initial = try #require(OnboardingFixtures.scrollGeometry(in: host))
        let headerHeight = welcome.height - initial.viewportHeight

        workspace.backgroundStatus = "Couldn’t reach your relays. Check your connection and try again."
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                guard let current = OnboardingFixtures.scrollGeometry(in: host) else { return false }
                return window.frame.height - current.viewportHeight > headerHeight
                    && Self.hasGrownOrFilledScreen(window, from: welcome)
            })
        #expect(window.frame.width == welcome.width)
        #expect(window.frame.maxY == welcome.maxY)
        workspace.clearBackgroundStatus()
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return window.frame == welcome
                    && OnboardingFixtures.scrollGeometry(in: host)?.viewportHeight == initial.viewportHeight
            })
    }

    @Test func goingBackShrinksFromTheBottomAfterMovingTheCard() async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        await workspace.bootstrap()
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        try #require(await waitFor(attempts: 500) { Self.isWelcomeSize(window.frame.size) })
        let screen = try #require(NSScreen.main?.visibleFrame)
        let corner = Self.movedCorner(in: screen, from: window.frame)
        window.setFrameTopLeftPoint(corner)
        let welcome = window.frame
        let host = try #require(window.contentView)

        workspace.showLogin()
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return Self.keyField(in: host) != nil && Self.hasGrownOrFilledScreen(window, from: welcome)
            })
        #expect(window.frame.maxY == corner.y)
        #expect(window.frame.minX == corner.x)
        workspace.cancelLogin()
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return Self.keyField(in: host) == nil && window.frame == welcome
            })

        window.contentView = NSView()
        #expect(window.frame.width == Self.windowWidth)
        #expect(window.frame.maxY == corner.y)
        #expect(window.frame.minX == corner.x)
    }

    @Test func theCardLeavesRoomToGrowOnAnOffsetDisplayAndFitsAShortOne() {
        let display = CGRect(x: -1280, y: 80, width: 1280, height: 780)
        let old = CGRect(x: -1550, y: 80, width: 940, height: 620)
        let welcome = OnboardingLayout.windowFrame(
            for: CGSize(width: 480, height: 400), in: display, from: old, isInitial: true)
        let tall = OnboardingLayout.windowFrame(for: Self.cardSize, in: display, from: welcome, isInitial: false)
        #expect(display.contains(welcome))
        #expect(display.contains(tall))
        #expect(tall.maxY == welcome.maxY)
        #expect(tall.minX == welcome.minX)
        #expect(tall.height == 680)
        let short = CGRect(x: -1280, y: 80, width: 1280, height: 600)
        let resized = OnboardingLayout.windowFrame(for: Self.cardSize, in: short, from: tall, isInitial: false)
        #expect(short.contains(resized))
        #expect(resized.height == 600)
    }

    @Test func draggingLowKeepsTheTopEdgeAndLetsTheDocumentScrollToItsEnd() async throws {
        let window = try await Self.cardWindow()
        defer { window.close() }
        let screen = try #require(window.screen?.visibleFrame)
        let host = try #require(window.contentView)
        let height = min(450, screen.height)
        let top = screen.minY + height
        window.setFrameTopLeftPoint(NSPoint(x: screen.minX, y: top))
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                guard window.frame.height == height, let geometry = OnboardingFixtures.scrollGeometry(in: host)
                else { return false }
                return abs(geometry.viewportHeight - height) <= 1
            })
        #expect(window.frame.maxY == top)
        let geometry = try #require(OnboardingFixtures.scrollGeometry(in: host))
        #expect(geometry.documentHeight > geometry.viewportHeight)
        #expect(abs(geometry.maximumVisibleBottom - geometry.documentHeight) <= 1)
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
            try #require(await waitFor { window.frame.size == Self.fittedSize(in: window) })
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

        #expect(window.frame.width == Self.windowWidth)
        #expect(savedFrame == window.frameDescriptor)
    }

    /// A window manager moves the card into its tile. Going back to the old place would throw the
    /// messenger across the screen until the window manager moves it again.
    @Test(arguments: [true, false])
    func theMessengerOpensWhereTheCardWasMovedIfItFits(_ fits: Bool) async throws {
        let screen = try #require(NSScreen.main?.visibleFrame)
        let window = try await Self.cardWindow()
        defer { window.close() }
        let corner =
            fits ? Self.movedCorner(in: screen, from: window.frame) : NSPoint(x: screen.maxX - 100, y: screen.maxY)
        window.setFrameTopLeftPoint(corner)

        window.contentView = NSView()

        #expect(window.frame.width == Self.windowWidth)
        #expect((NSPoint(x: window.frame.minX, y: window.frame.maxY) == corner) == fits)
    }

    /// Sign-out empties the account list a moment before the phase becomes onboarding. A second card
    /// in between flashes the messenger's window and mistakes the first card's window for it.
    @Test func theCardStaysUpWhileSigningOutFinishes() async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        await workspace.bootstrap()
        workspace.phase = .ready
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        try #require(await waitFor(attempts: 500) { Self.isWelcomeSize(window.frame.size) })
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
        #expect(Self.isWelcomeSize(window.frame.size) == startsQuickly)
    }

    @Test func aSignedInLaunchShowsItsWindowAtOnce() async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        workspace.activeAccountId = "saved"
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }

        #expect(await waitFor(attempts: 20) { window.alphaValue < 1 } == false)
    }

    private static let cardSize = NSSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
    private static let windowWidth: CGFloat = 600

    /// On a short display the initial position may already be the visible top left.
    private static func movedCorner(in screen: NSRect, from card: NSRect) -> NSPoint {
        NSPoint(x: card.minX == screen.minX ? screen.maxX - windowWidth : screen.minX, y: screen.maxY)
    }

    private static func fittedSize(in window: NSWindow, height: CGFloat = 680) -> NSSize {
        NSSize(width: 480, height: min(height, window.screen?.visibleFrame.height ?? height))
    }

    private static func isWelcomeSize(_ size: NSSize) -> Bool {
        size.width == 480 && (400..<680).contains(size.height)
    }

    private static func hasGrownOrFilledScreen(_ window: NSWindow, from welcome: NSRect) -> Bool {
        window.frame.height > welcome.height || window.frame.height == window.screen?.visibleFrame.height
    }

    /// A window that has become the onboarding card.
    private static func cardWindow(autosaveName: String = "") async throws -> NSWindow {
        let window = window(
            hosting: OnboardingCard {
                OnboardingCardScroll { Color.clear.frame(height: 2 * OnboardingLayout.cardHeight) }
            }.onboardingCardWindow(),
            autosaveName: autosaveName)
        try #require(await waitFor(attempts: 500) { window.frame.size == fittedSize(in: window) })
        return window
    }

    /// Never ordered onscreen, and small enough to fit any screen.
    private static func window(hosting content: some View, autosaveName: String = "") -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: 400),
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
