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
                OnboardingCardScroll { _ in Color.clear.frame(height: CGFloat(documentHeight)) }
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
        let host = try #require(window.contentView)
        // AppKit can resize the window one layout pass before the scroll view catches up.
        // Until the window reaches its limit, both Welcome actions should fit without scrolling.
        func fittedViewport() -> OnboardingFixtures.ScrollGeometry? {
            host.layoutSubtreeIfNeeded()
            guard let geometry = OnboardingFixtures.scrollGeometry(in: host) else { return nil }
            let canGrow = window.frame.height < Self.fittedSize(in: window).height
            if canGrow && geometry.documentHeight > geometry.viewportHeight + 1 { return nil }
            return geometry
        }
        try #require(
            await waitFor(attempts: 500) {
                fittedViewport() != nil && Self.isWelcomeSize(window.frame.size)
            })
        let welcome = window.frame
        let initial = try #require(fittedViewport())
        let headerHeight = welcome.height - initial.viewportHeight

        workspace.backgroundStatus = "Couldn’t reach your relays. Check your connection and try again."
        try #require(
            await waitFor(attempts: 500) {
                guard let current = fittedViewport() else { return false }
                return window.frame.height - current.viewportHeight > headerHeight
                    && Self.hasGrownOrFilledScreen(window, from: welcome)
            })
        #expect(window.frame.width == welcome.width)
        #expect(window.frame.maxY == welcome.maxY)
        if window.frame.height < Self.fittedSize(in: window).height {
            // A short notice should leave both Welcome actions in view without scrolling.
            let visible = try #require(OnboardingFixtures.scrollGeometry(in: host))
            #expect(visible.documentHeight <= visible.viewportHeight + 1)
        }
        workspace.clearBackgroundStatus()
        try #require(
            await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return window.frame == welcome
                    && OnboardingFixtures.scrollGeometry(in: host)?.viewportHeight == initial.viewportHeight
            })
    }

    @Test func aLongCardNoticeScrollsWithoutTakingOverTheForm() throws {
        let names = (1...100).map { "Person \($0)" }.joined(separator: ", ")
        let banner = BackgroundStatusBannerContent(status: "Couldn't add \(names) to the group.", onDismiss: {})
            .environment(\.isStandaloneOnboarding, true)
            .frame(width: OnboardingLayout.contentWidth)
        let size = OnboardingFixtures.hostedSize(banner)
        #expect(size.height < OnboardingLayout.minimumCardHeight / 2)
        let scroll = try #require(OnboardingFixtures.scrollGeometry(banner, size: size))
        #expect(scroll.viewportHeight > 0 && scroll.documentHeight > scroll.viewportHeight)
        #expect(abs(scroll.maximumVisibleBottom - scroll.documentHeight) <= 1)
    }

    @Test func stackedNoticesLeaveTheCentreOfTheLoadingPaneClear() throws {
        let workspace = WorkspaceState.preview()
        workspace.backgroundStatus = (1...100).map { "Person \($0)" }.joined(separator: ", ")
        let header = OnboardingCardHeader(exit: nil)
            .padding(.top, OnboardingLayout.cardEdgeInset)
            .environment(\.onboardingStatusBanner, BackgroundStatusBanner(chatLinkNotice: ChatLinkNoticeViewModel()))
            .environment(\.onboardingCardIsOffline, true)
            .environment(\.isStandaloneOnboarding, true)
            .environment(workspace)
            .frame(width: OnboardingLayout.cardWidth)
        let size = OnboardingFixtures.hostedSize(header)
        let spinner = OnboardingFixtures.hostedSize(ProgressView())
        #expect(size.height + spinner.height / 2 < OnboardingLayout.minimumCardHeight / 2)
        let scroll = try #require(OnboardingFixtures.scrollGeometry(header, size: size))
        #expect(scroll.viewportHeight > 0 && scroll.documentHeight > scroll.viewportHeight)
        #expect(abs(scroll.maximumVisibleBottom - scroll.documentHeight) <= 1)
    }

    @Test func aShortSheetKeepsItsExitAndTheEndOfItsFormReachable() throws {
        var header: CGRect?
        let card = OnboardingCard {
            VStack(spacing: 0) {
                OnboardingCardHeader(exit: .cancel {})
                    .padding([.horizontal, .top], OnboardingLayout.cardEdgeInset)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: {
                        header = $0
                    }
                OnboardingCardScroll { _ in Color.clear.frame(height: 900) }
            }
        }
        let size = CGSize(width: 480, height: 520)
        let scroll = try #require(OnboardingFixtures.scrollGeometry(card, size: size))
        let row = try #require(header)
        #expect(abs(row.minY) <= 1)
        #expect(abs(row.maxY + scroll.viewportHeight - size.height) <= 1)
        #expect(abs(scroll.maximumVisibleBottom - scroll.documentHeight) <= 1)
    }

    /// A short form can fill the space above its actions without making the last scroll
    /// viewport the new minimum height when an expanded notice collapses.
    @Test func aFittedCardCanShrinkAfterFillingTheTallestViewport() {
        func card(expanded: Bool) -> some View {
            OnboardingCard {
                OnboardingScaffold {
                    Color.clear.frame(height: 40)
                } content: {
                    Color.clear.frame(height: expanded ? 800 : 60)
                } actions: {
                    Color.clear.frame(height: 40)
                }
            }
        }

        let host = NSHostingView(rootView: card(expanded: false))
        for (expanded, height) in [(false, 400), (true, 680), (false, 400)] {
            host.rootView = card(expanded: expanded)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize == CGSize(width: 480, height: CGFloat(height)))
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
        }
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

        let moved = CGRect(x: -240, y: 180, width: 480, height: 400)
        let straddling = OnboardingLayout.windowFrame(for: Self.cardSize, in: display, from: moved, isInitial: false)
        #expect(straddling.minX == moved.minX)
    }

    @Test func draggingLowKeepsTheTopEdgeAndLetsTheDocumentScrollToItsEnd() async throws {
        let window = try await Self.cardWindow()
        defer { window.close() }
        let screen = try #require(window.screen?.visibleFrame)
        let host = try #require(window.contentView)
        // A low drag reduces the viewport, then moving up restores the same document's ideal height.
        for top in [screen.minY + min(450, screen.height), screen.maxY] {
            let height = min(680, top - screen.minY)
            window.setFrameTopLeftPoint(NSPoint(x: screen.minX, y: top))
            let resized = await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                return window.frame.height == height
            }
            try #require(resized, "Expected height \(height) at top \(top), got \(window.frame) on \(screen)")
            let fitted = await waitFor(attempts: 500) {
                host.layoutSubtreeIfNeeded()
                guard let geometry = OnboardingFixtures.scrollGeometry(in: host) else { return false }
                return abs(geometry.viewportHeight - height) <= 1
            }
            #expect(window.frame.height == height)
            #expect(window.frame.maxY == top)
            let geometry = try #require(OnboardingFixtures.scrollGeometry(in: host))
            #expect(fitted, "Viewport \(geometry.viewportHeight) in \(host.frame), window \(window.frame)")
            #expect(geometry.documentHeight > geometry.viewportHeight)
            #expect(abs(geometry.maximumVisibleBottom - geometry.documentHeight) <= 1)
        }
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

    /// Even if the roster takes time to load, the first visible frame is the compact splash.
    @Test(arguments: [true, false])
    func aSignedOutLaunchShowsOnlyTheCompactWindow(_ startsQuickly: Bool) async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(window.alphaValue == 0)

        if startsQuickly { await workspace.bootstrap() }

        try #require(await waitFor(attempts: 500) { window.alphaValue == 1 })
        #expect(Self.isWelcomeSize(window.frame.size))
        if !startsQuickly {
            let splash = window.frame
            #expect(splash.size == Self.fittedSize(in: window, height: 400))
            await workspace.bootstrap()
            #expect(
                await waitFor(attempts: 20) { window.frame.maxY != splash.maxY || window.frame.width != 480 } == false)
        }
    }

    @Test func returningFromTheChooserDoesNotFlashTheCompactWindow() async throws {
        let workspace = WorkspaceState.preview()
        workspace.activeAccountId = nil
        workspace.phase = .bootstrapping
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await waitFor(attempts: 10) { window.alphaValue > 0 } == false)

        workspace.restoreOrSelectFirstAccount()
        try #require(workspace.activeAccountId != nil)
        #expect(await waitFor { window.alphaValue == 1 && window.frame.width == Self.windowWidth })
        #expect(window.styleMask.contains(.resizable))
    }

    @Test func aSignedInLaunchShowsItsWindowAtOnce() async throws {
        let workspace = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        workspace.activeAccountId = "saved"
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }

        #expect(
            await waitFor(attempts: 20) {
                window.alphaValue < 1 || window.frame.width != Self.windowWidth
                    || !window.styleMask.contains(.resizable)
            } == false)
    }

    @Test(arguments: [true, false])
    func startupFailureUsesTheCardEvenWithASavedAccount(_ hasSavedAccount: Bool) async throws {
        let workspace = WorkspaceState(clientFactory: { throw CocoaError(.fileWriteOutOfSpace) })
        if hasSavedAccount { workspace.activeAccountId = "saved" }
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        await workspace.bootstrap()
        guard case .failed = workspace.phase else {
            Issue.record("Expected a failed launch")
            return
        }
        try #require(
            await waitFor(attempts: 500) {
                window.contentView?.layoutSubtreeIfNeeded()
                return window.alphaValue == 1 && Self.isWelcomeSize(window.frame.size)
            })
        #expect(window.standardWindowButton(.closeButton)?.isHidden == true)
    }

    @Test func signingOutWithOneSurvivorKeepsTheMessengerFrameDuringReload() async throws {
        let workspace = WorkspaceState(accounts: Array(AccountItem.samples.prefix(2)))
        let departingID = try #require(workspace.activeAccountId)
        let window = Self.window(hosting: Self.shell(workspace))
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        let original = window.frame

        // Hold the intermediate state while AccountExit waits for the roster.
        workspace.isSigningOutAccount = true
        workspace.accountRoster.markSignedOut(accountId: departingID)
        #expect(
            await waitFor(attempts: 20) {
                window.contentView?.layoutSubtreeIfNeeded()
                return window.frame != original || !window.styleMask.contains(.resizable)
            } == false)
    }

    @Test func theChooserKeepsItsFrameUnderAddProfileUntilChatsOpen() async throws {
        let workspace = WorkspaceState.preview()
        let account = try #require(workspace.activeAccountId)
        workspace.activeAccountId = nil
        let addProfile = AddProfileSheetModel()
        let window = Self.window(hosting: Self.shell(workspace, addProfile: addProfile))
        defer { window.close() }
        try #require(await waitFor(attempts: 500) { Self.isWelcomeSize(window.frame.size) })
        let chooser = window.frame

        addProfile.begin(in: workspace)
        #expect(await waitFor(attempts: 20) { window.frame != chooser } == false)
        workspace.activeAccountId = account
        #expect(await waitFor(attempts: 20) { window.frame != chooser } == false)

        // App Lock replaces the shell. On return, the new account's setup is still
        // presented over a clear backing, with no chooser to measure.
        let restored = Self.window(hosting: Self.shell(workspace, addProfile: addProfile))
        defer { restored.close() }
        #expect(await waitFor(attempts: 500) { restored.frame.size == Self.fittedSize(in: restored, height: 400) })
        workspace.phase = .ready
        #expect(await waitFor(attempts: 500) { window.frame.width == Self.windowWidth })
        #expect(window.styleMask.contains(.resizable))
    }

    @Test func welcomeAcceptsReturnOnlyAfterTheNewAccountsCheckpointReadFindsNoSetup() async throws {
        let previous = AccountItem.samples[0]
        let incoming = AccountItem.samples[1]
        let workspace = WorkspaceState(accounts: [previous, incoming])
        workspace.phase = .onboarding
        let session = SessionState()
        let runtime = FakeMarmotRuntime(accounts: [])
        await session.activate(account: previous, runtime: runtime, connectivityAvailable: true)
        try #require(await waitFor { session.accountScope?.onboarding.hasReadCheckpoint == true })

        // After cancellation, a different sign-in updates the active account before
        // the app replaces the previous account's empty checkpoint.
        workspace.activeAccountId = incoming.id
        let host = HostedViewWindow(
            MessengerShellView(
                settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel()
            )
            .environment(workspace)
            .environment(session),
            size: CGSize(width: 1000, height: 760))
        defer { host.close() }

        try Self.pressReturn(in: host.window)
        #expect(await host.settle(timeout: .milliseconds(200)) { workspace.authenticationMode != .landing } == false)

        // Only the incoming account's own empty read makes Welcome actionable again.
        await session.activate(account: incoming, runtime: runtime, connectivityAvailable: true)
        try #require(await host.settle { session.accountScope?.onboarding.hasReadCheckpoint == true })
        try #require(await host.steadyDrawing() != nil)
        try Self.pressReturn(in: host.window)
        #expect(await host.settle { workspace.authenticationMode == .signUp })
        await session.deactivate()
    }

    @Test(arguments: [true, false])
    func addProfileFitsTheStepAndKeepsItsHeightUntilChatsOpen(restoresCheckpoint: Bool) async throws {
        let workspace = WorkspaceState.preview()
        let addProfile = AddProfileSheetModel()
        addProfile.begin(in: workspace)
        let id = try #require(addProfile.presentationID)
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.onboardingState = OnboardingFixtures.snapshot(steps: [], ready: true)
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        // The sheet starts centred on its parent and grows down from its top edge.
        // Keep the parent on the display so Sign In has room to reach its ideal height.
        let screen = try #require(NSScreen.main?.visibleFrame)
        let parent = CGSize(width: 1000, height: min(760, screen.height))
        let window = OffscreenTestWindow(size: parent)
        defer {
            model.stop()
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameTopLeftPoint(CGPoint(x: screen.midX - parent.width / 2, y: screen.maxY))
        window.orderBack(nil)
        let presenter = Color.clear.sheet(isPresented: .constant(true)) {
            OnboardingView(model: model, chatLinkNotice: ChatLinkNoticeViewModel(), addProfile: addProfile)
                .environment(\.onboardingPresentation, .sheet)
                .environment(workspace)
                .environment(SessionState())
                .presentationSizing(.fitted)
                .interactiveDismissDisabled()
        }
        window.contentView = NSHostingView(rootView: presenter)

        func settle(_ predicate: @MainActor () -> Bool) async -> Bool {
            await waitFor(attempts: 500) {
                window.contentView?.layoutSubtreeIfNeeded()
                window.attachedSheet?.contentView?.layoutSubtreeIfNeeded()
                return predicate()
            }
        }
        try #require(await settle { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        let content = try #require(sheet.contentView)
        try #require(await settle { Self.isWelcomeSize(content.frame.size) })
        let display = try #require(sheet.screen?.visibleFrame, "Sheet \(sheet.frame), parent \(window.frame)")
        let welcome = content.frame.size
        // Confirm that this sheet receives Return before checking the same shortcut during handoff.
        content.layoutSubtreeIfNeeded()
        try Self.pressReturn(in: sheet)
        try #require(await settle { workspace.authenticationMode == .signUp })
        await workspace.cancelSignUp()
        workspace.showLogin()
        let fitted = await settle {
            Self.keyField(in: content) != nil && content.frame.height > welcome.height
                && abs(content.frame.height - content.fittingSize.height) <= 1
        }
        try #require(
            fitted,
            "Welcome \(welcome), Sign In \(content.frame), ideal \(content.fittingSize), sheet \(sheet.frame) on \(display)"
        )
        let form = content.frame.size
        #expect(form.width == 480 && form.height <= 680)
        #expect(window.frame.size == parent)
        workspace.cancelLogin()
        try #require(await settle { Self.keyField(in: content) == nil && content.frame.size == welcome })
        workspace.showLogin()
        try #require(await settle { Self.keyField(in: content) != nil && content.frame.size == form })

        workspace.activeAccountId = AccountItem.samples[1].id
        workspace.authenticationMode = .landing
        if restoresCheckpoint {
            try #require(addProfile.didFinishSignIn(in: workspace, presentationID: id))
            #expect(await waitFor(attempts: 20) { content.frame.size != form } == false)

            // The shell waits for its roster reload after restoring an already-ready checkpoint.
            model.start()
            try #require(await settle { model.hasReadCheckpoint && model.canEnterChats })
            content.layoutSubtreeIfNeeded()
            try Self.pressReturn(in: sheet)
            #expect(
                await waitFor(attempts: 20) {
                    content.frame.size != form || workspace.authenticationMode != .landing
                } == false)
        }

        // Direct sign-in reaches Chats in the same turn. Hold the sheet through native
        // dismissal and let SwiftUI update its key equivalents before pressing Return.
        workspace.phase = .ready
        #expect(
            await waitFor(attempts: 20) {
                content.layoutSubtreeIfNeeded()
                return content.frame.size != form
            } == false)
        try Self.pressReturn(in: sheet)
        #expect(
            await waitFor(attempts: 20) {
                content.layoutSubtreeIfNeeded()
                return content.frame.size != form || workspace.authenticationMode != .landing
            } == false)
        #expect(window.attachedSheet === sheet)
        #expect(window.frame.size == parent)
    }

    private static let cardSize = NSSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
    private static let windowWidth: CGFloat = 600

    private static func pressReturn(in window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        _ = window.performKeyEquivalent(with: event)
    }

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
                OnboardingCardScroll { _ in Color.clear.frame(height: 2 * OnboardingLayout.cardHeight) }
            }.onboardingCardWindow(),
            autosaveName: autosaveName)
        let fitted = await waitFor(attempts: 500) { window.frame.size == fittedSize(in: window) }
        if !fitted { window.close() }
        try #require(fitted, "Initial card frame \(window.frame)")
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

    private static func shell(_ workspace: WorkspaceState, addProfile: AddProfileSheetModel? = nil) -> some View {
        MessengerShellView(
            settings: SettingsWindowCoordinator(workspace: workspace), addProfile: addProfile ?? AddProfileSheetModel()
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
