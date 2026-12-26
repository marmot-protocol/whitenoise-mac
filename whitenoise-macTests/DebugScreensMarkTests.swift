import AppKit
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor
struct DebugScreensMarkTests {
    @Test func keyboardAndPointerEditsStayOutOfTextFieldsAndEscapeCancelsAnActiveDrag() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let board = DebugReviewBoard(
            root: root,
            build: .init(
                id: "test", branch: "develop", inputs: ["develop": "first"], builtAt: 0,
                app: "", areas: [], screens: [], shared: false))
        let name = "Sign In: wrong key"
        let fixture = panel(CGRect(x: -10000, y: 100, width: 400, height: 200))
        let picker = panel(CGRect(x: -10500, y: 100, width: 300, height: 200))
        board.picker = picker
        let app = DebugApp(DebugScenario())
        app.window = fixture
        let mark = DebugNoteMark(
            tool: "pin", rect: CGRect(x: 0.25, y: 0.5, width: 0, height: 0),
            targetRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            originalSize: fixture.frame.size, pane: "window")
        let store = try #require(board.store)
        _ = try store.publish(
            .init(
                names: [name], captured: name, version: #require(board.version),
                window: "Main", theme: "light", mark: mark, picture: Data([1]), text: "Here"))
        board.refresh()
        let session = DebugAnnotationSession(board: board)
        defer {
            session.detach()
            fixture.close()
            picker.close()
        }
        let field = NSTextView()
        fixture.contentView = field
        fixture.orderBack(nil)
        session.sync(isActive: false) { (app, name, "light") }
        func key(_ code: UInt16, _ value: String, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: fixture.windowNumber, context: nil, characters: value,
                    charactersIgnoringModifiers: value,
                    isARepeat: false, keyCode: code))
            return session.handle(event)
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> Bool {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: CGPoint(x: x, y: 100),
                    modifierFlags: [], timestamp: 0, windowNumber: fixture.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return session.handle(event)
        }
        try #require(fixture.makeFirstResponder(field))
        for letter in ["r", "v", "h", "p", "c"] { #expect(try !key(0, letter)) }
        #expect(try !key(6, "z", .command))
        try #require(fixture.makeFirstResponder(nil))
        #expect(try key(15, "r"))
        #expect(session.tool == .box)
        let surface = try #require(fixture.childWindows?.compactMap { $0.contentView as? DebugMarkCanvas }.first)
        let overlay = try #require(surface.window)
        let down = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0,
                windowNumber: overlay.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1))
        surface.mouseDown(with: down)
        #expect(session.capturing)
        #expect(try key(53, "\u{1B}"))
        #expect(try mouse(.leftMouseUp, 300))
        #expect(session.tool == nil && !session.capturing && session.draft == nil)
        session.sync(isActive: false) { (app, name, "light") }
        #expect(try mouse(.leftMouseDown, 100))
        #expect(try mouse(.leftMouseDragged, 200))
        #expect(try key(53, "\u{1B}"))
        #expect(try mouse(.leftMouseUp, 200))
        #expect(board.notes.comments.first?.mark == mark)
        #expect(try !mouse(.leftMouseDown, 300))
        #expect(session.selected == nil)
        #expect(try mouse(.leftMouseDown, 100))
        #expect(try mouse(.leftMouseDragged, 150))
        #expect(try mouse(.leftMouseDragged, 175))
        #expect(try mouse(.leftMouseUp, 200))
        #expect(board.notes.comments.first?.mark?.rect.midX == 0.5)
        #expect(try key(6, "z", .command))
        #expect(board.notes.comments.first?.mark == mark)
        #expect(try key(6, "Z", [.command, .shift]))
        #expect(board.notes.comments.first?.mark?.rect.midX == 0.5)
        try #require(fixture.makeFirstResponder(field))
        #expect(try !key(51, "\u{7F}"))
        #expect(try !key(117, "\u{F728}"))
        try #require(fixture.makeFirstResponder(nil))
        #expect(try key(117, "\u{F728}"))
        #expect(board.notes.comments.isEmpty)
    }

    @Test func resizeHandlesKeepTheOppositeEdgeFixedAndLeaveTheBoxInteriorClickable() throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 200)
        let rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let mark = DebugNoteMark(
            tool: "box", rect: rect, targetRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            originalSize: bounds.size, pane: "window")
        let item = DebugEditableMark(
            id: UUID(), original: mark, geometry: .init(tool: .box, rect: rect, number: 1), panes: nil)
        func hit(_ x: CGFloat, _ y: CGFloat) -> DebugMarkEdit? {
            DebugMarkEdit(item: item, point: CGPoint(x: x, y: y), bounds: bounds, selected: true)
        }
        #expect(hit(200, 100) == nil)
        for x: CGFloat in [100, 200, 300] {
            for y: CGFloat in [50, 100, 150] where x != 200 || y != 100 {
                let edit = try #require(hit(x, y))
                let resized = edit.rect(at: CGPoint(x: x + 50, y: y + 25))
                #expect(resized.minX == (x == 100 ? 0.375 : 0.25))
                #expect(resized.maxX == (x == 300 ? 0.875 : 0.75))
                #expect(resized.minY == (y == 50 ? 0.375 : 0.25))
                #expect(resized.maxY == (y == 150 ? 0.875 : 0.75))
            }
        }
        let border = try #require(hit(150, 50))
        #expect(border.rect(at: .zero) == CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
    }

    @Test func draggingInsideASheetUsesItsOwnScaleAndKeepsLinesEdgeToEdge() throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 200)
        let sheet = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        for tool in [DebugMarkTool.vertical, .horizontal, .pin] {
            let rect = try #require(tool.rect(from: .zero, to: CGPoint(x: 200, y: 100), size: bounds.size))
            let mark = DebugNoteMark(
                tool: tool.rawValue, rect: rect, targetRect: sheet, originalSize: bounds.size, pane: "window")
            let item = DebugEditableMark(
                id: UUID(), original: mark, geometry: .init(tool: tool, rect: rect, number: 1), panes: nil)
            let edit = try #require(
                DebugMarkEdit(item: item, point: CGPoint(x: 200, y: 100), bounds: bounds, selected: false))
            let moved = edit.rect(at: CGPoint(x: 250, y: 75))
            #expect(moved.size == rect.size)
            #expect(moved.minX == (tool == .horizontal ? 0 : 0.75))
            #expect(moved.minY == (tool == .vertical ? 0 : 0.25))
        }
    }

    @Test func boxesCanBeDrawnBackwardsAndDraggedPastAnEdge() {
        let size = CGSize(width: 400, height: 200)
        let start = CGPoint(x: 300, y: 150)
        let box = DebugMarkTool.box.rect(from: start, to: CGPoint(x: -10, y: 50), size: size)
        #expect(box == CGRect(x: 0, y: 0.25, width: 0.75, height: 0.5))
        #expect(DebugMarkTool.box.rect(from: start, to: CGPoint(x: 301, y: 90), size: size) == nil)
        #expect(DebugMarkTool.pin.rect(from: start, to: start, size: size)?.origin == CGPoint(x: 0.75, y: 0.75))
    }

    @Test func fullLengthLinesStopAtTheSheetEdgesInTheOriginalPicture() throws {
        let size = CGSize(width: 400, height: 200)
        let end = CGPoint(x: 100, y: 100)
        let target = CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.25)
        for (tool, expected) in [
            (DebugMarkTool.vertical, CGRect(x: 0.375, y: 0.125, width: 0, height: 0.25)),
            (DebugMarkTool.horizontal, CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0)),
        ] {
            let rect = try #require(tool.rect(from: .zero, to: end, size: size))
            let mark = DebugNoteMark(
                tool: tool.rawValue, rect: rect, targetRect: target, originalSize: size, pane: "window")
            let drawing = try #require(DebugMarkGeometry.picture(mark, number: 8))
            #expect(drawing.rect == expected)
            #expect(drawing.number == 8)
        }
    }

    @Test func wideningChatKeepsBothSideColumnsInPlaceAndTheOriginalUnchanged() throws {
        let original = DebugMarkPanes(width: 1_000, sidebar: 250, inspector: 250)
        let wider = DebugMarkPanes(width: 1_500, sidebar: 250, inspector: 250)
        for (x, expected) in [(125, 125), (375, 500), (875, 1_375)] {
            let point = CGRect(x: CGFloat(x) / original.width, y: 0.5, width: 0, height: 0)
            let mark = DebugNoteMark(
                tool: "pin", rect: point, targetRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                originalSize: CGSize(width: original.width, height: 600), pane: original.anchor(for: point))
            let live = try #require(wider.live(mark, number: 1))
            #expect(abs(live.rect.minX * wider.width - CGFloat(expected)) < 0.01)
            #expect(DebugMarkGeometry.picture(mark, number: 1)?.rect == point)
            if x == 875 {
                let closed = DebugMarkPanes(width: wider.width, sidebar: 250)
                #expect(closed.live(mark, number: 1) == nil)
            }
        }
        #expect(original.anchor(for: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.3)) == "window")
    }

    @Test func overlaysStayOutOfPicturesAndOnlyHandleClicksWhileArmed() throws {
        let root = panel(CGRect(x: 80, y: 120, width: 320, height: 160))
        let child = panel(CGRect(x: 290, y: 140, width: 100, height: 100))
        let overlays = DebugMarkOverlays()
        defer {
            overlays.clear()
            root.removeChildWindow(child)
            child.close()
            root.close()
        }
        root.orderBack(nil)
        root.addChildWindow(child, ordered: .above)
        let mark = DebugNoteMark(
            tool: "pin", rect: CGRect(x: 0.5, y: 0.5, width: 0, height: 0),
            targetRect: CGRect(x: 0, y: 0, width: 1, height: 1), originalSize: root.frame.size, pane: "window")
        let note = DebugNote(
            number: 3, names: ["Sample"], captured: "Sample",
            version: DebugNoteVersion(branch: "example", inputs: [:]),
            window: "Main", theme: "light", mark: mark, text: "Check here", scope: "both")
        var began: NSWindow?
        var ended: NSWindow?
        var result: CGRect?
        var cancelled = false
        func update(_ tool: DebugMarkTool?) {
            overlays.update(
                root: root, marks: [note], tool: tool, begin: { began = $0 },
                finish: { target, _, rect, _ in
                    ended = target
                    result = rect
                },
                cancel: { cancelled = true })
        }
        update(nil)
        let inactive = try #require(root.childWindows?.first { overlays.excluded.contains($0.windowNumber) })
        #expect(inactive.ignoresMouseEvents)
        #expect(inactive.contentView?.hitTest(CGPoint(x: 50, y: 50)) == nil)
        #expect((inactive.contentView as? DebugMarkCanvas)?.marks.first?.number == 3)
        update(.pin)
        let active = try #require(root.childWindows?.first { overlays.excluded.contains($0.windowNumber) })
        let surface = try #require(active.contentView)
        #expect(!active.canBecomeKey)
        #expect(!active.ignoresMouseEvents)
        #expect(surface.hitTest(CGPoint(x: 50, y: 50)) === surface)
        #expect(DebugWindowPicture.layers(of: root, excluding: overlays.excluded) == [root, child])
        #expect(DebugMarkOverlays.suffix(for: child, in: root) == "/Panel")

        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: active.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let location = CGPoint(x: 80, y: 120)
        surface.mouseDown(with: try event(.leftMouseDown, location))
        #expect(began === root)
        #expect(ended == nil)
        update(.pin)
        surface.mouseUp(with: try event(.leftMouseUp, location))
        #expect(ended === root)
        #expect(result == CGRect(x: 0.25, y: 0.25, width: 0, height: 0))
        #expect(!cancelled)
        overlays.clear()
        #expect(root.childWindows == [child])
        #expect(child.childWindows?.isEmpty != false)
    }

    private func panel(_ rect: CGRect) -> NSPanel {
        let window = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        return window
    }
}
