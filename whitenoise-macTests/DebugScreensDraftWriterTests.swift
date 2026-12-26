import Foundation
import Testing

@testable import whitenoise_mac

@MainActor
struct DebugScreensDraftWriterTests {
    private let store = DebugNoteStore(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    private let draft = DebugNoteDraft(
        names: ["Sign In"], captured: "Sign In", version: DebugNoteVersion(branch: "develop", inputs: [:]),
        window: "Main", theme: "light", mark: nil, picture: Data([1]))

    @Test func saveBeforeCallbacksUsesLatestTextScopeAndPictures() async throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let writer = DebugDraftWriter(store: store)
        // Edits typed before the first acknowledgement still carry the original revision.
        writer.submit(draft) { _ in Issue.record("A flushed edit returned to the editor.") }
        _ = try writer.flush()
        var edit = draft
        for index in 1...20 {
            edit.text = "Change \(index)"
            if index == 5 { edit.attach([Data([2])]) }
            if index == 10 { edit.scope = "dark" }
            writer.submit(edit) { _ in Issue.record("A flushed edit returned to the editor.") }
        }
        let saved = try #require(try writer.flush())
        #expect(saved.text == "Change 20")
        #expect(saved.scope == "dark")
        #expect(saved.images == [Data([2])])
        #expect(try store.draft() == saved)
        let note = try store.publish(saved)
        await Task.yield()
        #expect(try store.draft() == nil)
        #expect(try store.load().comments == [note])
    }

    @Test func onlyLatestCallbackCanReplaceTheEditorAndDiscardStaysDiscarded() async throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let writer = DebugDraftWriter(store: store)
        let saved: DebugNoteDraft = try await withCheckedThrowingContinuation { continuation in
            writer.submit(draft) { _ in Issue.record("An older draft reached the editor.") }
            var edit = draft
            edit.text = "Latest"
            writer.submit(edit) { result in continuation.resume(with: result) }
        }
        #expect(saved.text == "Latest")
        try store.discardDraft(try #require(try writer.flush()))
        #expect(try store.draft() == nil)
    }

    @Test func anotherWindowsRevisionCannotBeAdoptedByQueuedEdits() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let writer = DebugDraftWriter(store: store)
        writer.submit(draft) { _ in }
        var other = try #require(try writer.flush())
        other.text = "From another window"
        let external = try DebugNoteStore(root: store.root).saveDraft(other)
        var local = draft
        local.text = "Still typing"
        writer.submit(local) { _ in }
        #expect(throws: DebugNoteError.changed) { try writer.flush() }
        #expect(try store.draft() == external)
    }
}
