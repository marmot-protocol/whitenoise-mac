import AppKit
import Testing

@testable import whitenoise_mac

/// Opt in only. WindowServer has to draw these fixtures on a real display to check the glass.
@MainActor @Suite(.serialized)
struct DebugScreensCaptureTests {
    nonisolated private static let folder = ProcessInfo.processInfo.environment["DEBUG_CAPTURE_PROOF"]

    @Test(.enabled(if: folder != nil))
    func captureFixtureWindows() async throws {
        let destination = URL(fileURLWithPath: try #require(Self.folder))
        print("Screen capture access before proof: \(CGPreflightScreenCaptureAccess())")
        let sections = DebugParts.all.flatMap(\.sections)
        var names = [
            "Sign In: wrong key", "Welcome: adding another profile", "Link This Mac: offer",
            "Approve a Device: compare emoji", "Profile Settings: find a photo", "Media and Files: all chats",
        ]
        if #available(macOS 26, *) { names.append("Chat List Filters: panel open") }
        for name in names {
            do {
                let screen = try #require(sections.flatMap(\.screens).first { $0.name == name })
                let app = DebugApp(screen.scenario)
                await app.open()
                let host = HostedDebugApp(app, visibleForCapture: true)
                defer { host.close() }
                host.main.center()
                try #require(await host.settle { host.hasSettled })
                if let page = screen.scenario.settingsPage {
                    host.openSettings(at: page)
                    host.settings?.center()
                }
                host.begin()
                let check = DebugReadiness.check(for: screen, in: String(name.prefix { $0 != ":" }))
                try #require(await host.settle { check.isReached(app) && host.shows(in: check.place) })
                let root = host.mediaLibrary ?? host.settings ?? host.main
                if root === host.mediaLibrary { root.center() }
                try await Task.sleep(for: .milliseconds(700))
                print("Capturing \(name)", DebugWindowPicture.layers(of: root).map { ($0.className, $0.frame) })
                let picture = try await DebugWindowPicture.capture(root)
                if let sheet = root.attachedSheet { #expect(picture.windows[sheet.windowNumber] == sheet.frame) }
                let bitmap = try #require(NSBitmapImageRep(data: picture.png))
                #expect(bitmap.pixelsWide >= Int(root.frame.width * root.backingScaleFactor))
                if name == "Sign In: wrong key" || name == "Profile Settings: find a photo"
                    || name == "Media and Files: all chats"
                {
                    try await checkPin(host, on: root.attachedSheet ?? root, name: name)
                }
                if name == "Chat List Filters: panel open" {
                    try await checkClosingPanel(host, name: name, picture: picture)
                }
                try picture.png.write(to: destination.appendingPathComponent(name + ".png"))
            } catch {
                Issue.record("Capture failed for \(name): \(error)")
            }
        }
    }

    private func makeSession(_ name: String, directory: URL) -> DebugAnnotationSession {
        let board = DebugReviewBoard(
            root: directory,
            build: .init(
                id: "sample", branch: "develop", inputs: ["develop": "sample"], builtAt: 0,
                app: "", areas: [], screens: [], shared: false))
        board.browser.reveal(name)
        return DebugAnnotationSession(board: board)
    }

    private func checkClosingPanel(_ host: HostedDebugApp, name: String, picture: DebugWindowPicture) async throws {
        let panel = try #require(DebugWindowPicture.layers(of: host.main).dropFirst().first)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(name, directory: directory)
        defer { session.detach() }
        session.sync(isActive: true) { (host.app, name, "light") }
        try await Task.sleep(for: .milliseconds(900))
        session.sync(isActive: true) { (host.app, name, "light") }
        // A command shortcut closes the floating filter before Add Comment runs.
        panel.orderOut(nil)
        session.choose(nil, fromShortcut: true)
        try #require(await host.settle { session.draft != nil || session.board.issue != nil })
        let draft = try #require(session.draft)
        #expect(draft.window == "Main/Panel snapshot")
        let saved = try #require(NSBitmapImageRep(data: draft.picture))
        let original = try #require(NSBitmapImageRep(data: picture.png))
        #expect(saved.pixelsHigh == original.pixelsHigh)
        #expect(saved.pixelsWide == original.pixelsWide)
        try session.finishWriting()
    }

    private func checkPin(_ host: HostedDebugApp, on target: NSWindow, name: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(name, directory: directory)
        let board = session.board
        defer { session.detach() }
        session.sync { (host.app, name, "light") }
        session.choose(.pin)
        print("Drawing on", name, session.role, session.available, session.canDraw, session.frozen)
        let panel = try #require(target.childWindows?.first { $0.contentView is DebugMarkCanvas })
        let surface = try #require(panel.contentView)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 60, y: 80), modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: 1))
        }
        surface.mouseDown(with: try event(.leftMouseDown))
        surface.mouseUp(with: try event(.leftMouseUp))
        try #require(await host.settle { session.draft != nil || board.issue != nil })
        var draft = try #require(session.draft, "\(board.issue ?? "No draft")")
        #expect(draft.captured == name)
        #expect(draft.mark?.originalSize == target.frame.size)
        #expect(
            draft.window
                == (host.settings != nil ? "Settings/Sheet" : host.mediaLibrary != nil ? "Media & Files" : "Main"))
        draft.text = "Check the spacing."
        session.update(draft)
        session.publish()
        session.sync { (host.app, name, "light") }
        let ink = try #require(target.childWindows?.first { $0.contentView is DebugMarkCanvas })
        #expect(ink.ignoresMouseEvents)
        #expect((ink.contentView as? DebugMarkCanvas)?.marks.first?.number == 1)
        session.choose(nil)
        try #require(await host.settle { session.draft != nil || board.issue != nil })
        let next = try #require(session.draft, "\(board.issue ?? "No second draft")")
        let pixels = try #require(NSBitmapImageRep(data: next.picture))
        let mark = try #require(draft.mark)
        let point = DebugMarkGeometry.map(mark.rect, into: mark.targetRect)
        let x = Int(point.minX * CGFloat(pixels.pixelsWide))
        let y = Int(point.minY * CGFloat(pixels.pixelsHigh))
        let color = try #require(pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        #expect(!(color.redComponent > 0.9 && color.greenComponent < 0.15 && color.blueComponent > 0.4))
    }
}
