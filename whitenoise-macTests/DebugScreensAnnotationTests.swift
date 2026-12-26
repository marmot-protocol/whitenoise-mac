import AppKit
import Testing

@testable import whitenoise_mac

@MainActor
struct DebugScreensAnnotationTests {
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
