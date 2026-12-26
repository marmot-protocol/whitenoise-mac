import AppKit
import Testing

@testable import whitenoise_mac

@MainActor
struct DebugScreensAnnotationTests {
    @Test func editingAndDeletingKeepTheOriginalPictureAndUndoRestoresTheWholeThread() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let board = DebugReviewBoard(
            root: root,
            build: .init(
                id: "test", branch: "develop", inputs: ["develop": "first"], builtAt: 0,
                app: "", areas: [], screens: [], shared: false))
        let store = try #require(board.store)
        let version = try #require(board.version)
        let name = "Sign In: wrong key"
        _ = try store.setStatus(.settled, names: [name], version: version, expected: store.load())
        func pin(_ x: CGFloat) -> DebugNoteMark {
            DebugNoteMark(
                tool: "pin", rect: CGRect(x: x, y: 0.5, width: 0, height: 0),
                targetRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                originalSize: CGSize(width: 400, height: 200), pane: "window")
        }
        var edit = DebugNoteDraft(
            names: [name], captured: name, version: version, window: "Main", theme: "dark",
            mark: pin(0.25), picture: Data([1, 2]), text: "Check")
        edit.attach([Data([3, 4])])
        edit = try store.saveDraft(edit)
        let session = DebugAnnotationSession(board: board)
        let picker = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        picker.isReleasedWhenClosed = false
        defer { picker.close() }
        board.picker = picker
        let undo = try #require(picker.undoManager)
        undo.groupsByEvent = false
        func action(_ work: () -> Void) {
            undo.beginUndoGrouping()
            work()
            undo.endUndoGrouping()
        }
        action { session.adjust(edit.id, from: pin(0.25), to: pin(0.5)) }
        edit.text += " this label"
        session.update(edit)
        action { session.discard() }
        #expect(try store.draft() == nil)
        let fixture = NSPanel(
            contentRect: CGRect(x: -10000, y: 100, width: 400, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        fixture.isReleasedWhenClosed = false
        let app = DebugApp(DebugScenario())
        app.window = fixture
        fixture.orderBack(nil)
        defer {
            session.detach()
            fixture.close()
        }
        session.sync(isActive: false) { (app, name, "dark") }
        session.choose(.pin)
        try #require(session.tool == .pin)
        undo.undo()
        #expect(session.tool == nil)
        let showInChat = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: fixture.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        var consumed = false
        action { consumed = session.handle(showInChat) }
        try #require(!consumed)
        #expect(session.draft?.mark == pin(0.5))
        #expect(session.draft?.text == edit.text)
        action { session.publish() }
        let note = try #require(board.notes.comments.first)
        #expect(note.mark == pin(0.5))
        undo.undo()
        #expect(board.notes.comments.isEmpty)
        #expect(board.notes.states[name]?.status == .settled)
        undo.redo()
        #expect(board.notes.states[name]?.status == .needsWork)
        try store.reply(id: note.id, text: "Adjusted spacing")
        action { session.adjust(note.id, from: pin(0.5), to: pin(0.75)) }
        let moved = try #require(board.notes.comments.first)
        #expect(moved.mark == pin(0.75))
        action { session.delete(moved) }
        #expect(try store.load().comments.isEmpty)
        undo.undo()
        let restored = try #require(try store.load().comments.first)
        #expect(restored.id == note.id && restored.text == edit.text)
        #expect(restored.mark == moved.mark)
        #expect(restored.replies.map(\.text) == ["Adjusted spacing"])
        #expect(restored.picture == edit.note.picture && restored.images == edit.note.images)
        #expect(try Data(contentsOf: store.url(for: restored.picture)) == edit.picture)
        let image = try #require(restored.images.first)
        #expect(try Data(contentsOf: store.url(for: image)) == Data([3, 4]))
        undo.redo()
        #expect(try store.load().comments.isEmpty)
    }

    @Test func aRecoveredDraftKeepsTheOriginalVersionAndAcceptsConsecutiveEdits() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DebugNoteStore(root: root)
        let name = "Sign In: wrong key"
        let other = "Retired example"
        let original = DebugNoteDraft(
            names: [name, other], captured: name,
            version: .init(branch: "spacing", inputs: ["spacing": "first"]),
            window: "Main/Sheet", theme: "dark", mark: nil, picture: Data([5]), text: "Move")
        _ = try store.saveDraft(original)
        let board = DebugReviewBoard(
            root: root,
            build: .init(
                id: "test", branch: "develop", inputs: ["develop": "second"], builtAt: 0,
                app: "", areas: [], screens: [], shared: false))
        let session = DebugAnnotationSession(board: board)
        var edit = try #require(session.draft)
        edit.attach([Data([4])])
        session.update(edit)
        // The editor can send the next change before SwiftUI provides the new revision.
        edit.text += " both labels."
        edit.scope = "dark"
        session.update(edit)
        try session.finishWriting()
        #expect(try store.draft()?.text == "Move both labels.")
        #expect(try store.load().comments.isEmpty)
        session.publish()
        #expect(!session.busy)
        #expect(try store.draft() == nil)
        let saved = try #require(board.notes.comments.first)
        #expect(saved.names == [name, other])
        #expect(saved.version == original.version)
        #expect(saved.window == original.window)
        #expect(saved.scope == "dark")
        #expect(saved.theme == "dark")
        #expect(try Data(contentsOf: store.url(for: saved.picture)) == Data([5]))
        let image = try #require(saved.images.first)
        #expect(try Data(contentsOf: store.url(for: image)) == Data([4]))
        #expect(board.browser.ordered.contains(other))
        #expect(board.notes.openCount(name) == 1)
        #expect(board.notes.openCount(other) == 1)
    }

    @Test func aDraftBecomesEditableAgainWhenItsFileReturns() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DebugNoteStore(root: root)
        let saved = try store.saveDraft(
            .init(
                names: ["Example"], captured: "Example",
                version: .init(branch: "develop", inputs: [:]), window: "Main", theme: "light",
                mark: nil, picture: Data([1]), text: "Keep this draft"))
        let file = root.appending(path: "draft.json")
        let original = try Data(contentsOf: file)
        try Data(#"{"schema":2}"#.utf8).write(to: file)
        let session = DebugAnnotationSession(board: DebugReviewBoard(root: root, build: nil))
        session.retryDraftIfNeeded()
        #expect(session.draft == nil)
        #expect(session.board.issue != nil)
        try original.write(to: file)
        session.retryDraftIfNeeded()
        #expect(session.draft == saved)
        #expect(session.board.issue == nil)
    }

    @Test func saveRetriesTheLastEditWhenStorageBecomesAvailableAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DebugNoteStore(root: root)
        var edit = try store.saveDraft(
            .init(
                names: ["Example"], captured: "Example",
                version: .init(branch: "develop", inputs: [:]), window: "Main", theme: "light",
                mark: nil, picture: Data([1]), text: "First"))
        let session = DebugAnnotationSession(board: DebugReviewBoard(root: root, build: nil))
        let pictures = root.appending(path: "pictures")
        let original = root.appending(path: "preserved")
        try FileManager.default.moveItem(at: pictures, to: original)
        try Data([0]).write(to: pictures)
        edit.text = "Keep this edit"
        session.update(edit)
        for _ in 0..<100 where session.draftError == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(session.draftError != nil)
        try FileManager.default.removeItem(at: pictures)
        try FileManager.default.moveItem(at: original, to: pictures)
        session.publish()
        #expect(session.draft == nil)
        #expect(try store.load().comments.map(\.text) == ["Keep this edit"])
    }

    @Test func aStaleEditorKeepsTheUnsavedTextAndDoesNotOverwriteTheNewerDraft() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DebugNoteStore(root: root)
        var previous = try store.saveDraft(
            .init(
                names: ["Example"], captured: "Example",
                version: .init(branch: "develop", inputs: [:]), window: "Main", theme: "light",
                mark: nil, picture: Data([1]), text: "First"))
        let session = DebugAnnotationSession(board: DebugReviewBoard(root: root, build: nil))
        var edit = previous
        previous.text = "Saved elsewhere"
        _ = try store.saveDraft(previous)
        edit.text = "My edit"
        session.update(edit)
        session.publish()
        #expect(session.draftError != nil)
        #expect(session.draft?.text == "My edit")
        #expect(try store.draft()?.text == "Saved elsewhere")
        #expect(try store.load().comments.isEmpty)
    }
}
