import CoreGraphics
import Foundation
import Testing

@testable import whitenoise_mac

nonisolated struct DebugScreensNoteStoreTests {
    private let store = DebugNoteStore(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    private let source = DebugNoteVersion(branch: "develop", inputs: ["develop": "base"])
    private let fix = DebugNoteVersion(branch: "sign-in", inputs: ["sign-in": "fix"])

    private func draft(_ names: [String] = ["Sign In"]) -> DebugNoteDraft {
        DebugNoteDraft(
            names: names, captured: "Sign In", version: source, window: "Main", theme: "light",
            mark: nil, picture: Data([1]), text: "Check spacing")
    }

    @Test func sharedCommentAndUndoKeepUnrelatedEdits() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let first = try store.publish(draft(["Sign In", "Loading", "Error"]))
        _ = try store.publish(draft())
        let before = try store.load()
        let selection: Set<String> = ["Sign In", "Loading", "Welcome"]
        #expect(throws: DebugNoteError.confirm(2)) {
            try store.setStatus(.settled, names: selection, version: fix, expected: before)
        }
        let undo = try store.setStatus(.settled, names: selection, version: fix, expected: before, confirmed: true)
        let settled = try store.load()
        #expect(settled.comments.count == 2)
        #expect(settled.openCount("Sign In") == 0)
        #expect(settled.openCount("Error") == 1)
        #expect(settled.states["Welcome"]?.version == fix)
        try store.seen("Loading", theme: "dark")
        try store.reply(id: first.id, text: "Adjusted")
        try store.undo(undo)
        let restored = try store.load()
        #expect(restored.openCount("Sign In") == 2)
        #expect(restored.openCount("Loading") == 1)
        #expect(restored.states["Loading"]?.seen == ["dark"])
        #expect(restored.states["Loading"]?.version == source)
        #expect(restored.states["Welcome"]?.status == nil)
        #expect(restored.comments.first?.replies.first?.text == "Adjusted")
    }

    @Test func agentCanOnlyAdvanceOpenTargetsAndTheLastOneMakesAStateReady() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let shared = try store.publish(draft(["Sign In", "Error"]))
        let single = try store.publish(draft())
        try store.ready(id: shared.id, revision: shared.revision, version: fix, names: ["Sign In"])
        let partial = try store.load()
        #expect(partial.openCount("Sign In") == 1)
        #expect(partial.states["Sign In"]?.status == .needsWork)
        #expect(partial.comments.first?.targets["Sign In"]?.version == fix)
        #expect(partial.comments.first?.targets["Error"]?.status == .open)
        #expect(throws: DebugNoteError.changed) {
            try store.ready(id: shared.id, revision: shared.revision, version: fix)
        }
        try store.ready(id: single.id, revision: single.revision, version: fix)
        let ready = try store.load()
        #expect(ready.states["Sign In"]?.status == .ready)
        #expect(ready.states["Sign In"]?.version == fix)
        #expect(ready.states["Error"]?.status == .needsWork)
        let undo = try store.setStatus(.settled, names: ["Sign In"], version: fix, expected: ready)
        _ = try store.publish(draft())
        #expect(throws: DebugNoteError.changed) { try store.undo(undo) }
        #expect(throws: DebugNoteError.changed) {
            try store.setStatus(.settled, names: ["Sign In"], version: fix, expected: ready, confirmed: true)
        }
        #expect(try store.load().openCount("Sign In") == 1)
    }

    @Test func relaunchRecoversPrivateDraftAndConcurrentEditsCannotOverwriteIt() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let mark = DebugNoteMark(
            tool: "pin", rect: CGRect(x: 0.5, y: 0.2, width: 0, height: 0),
            targetRect: CGRect(x: 0.25, y: 0, width: 0.5, height: 1), originalSize: CGSize(width: 400, height: 100),
            pane: "Card")
        let saved = try store.saveDraft(
            DebugNoteDraft(
                names: ["Sign In"], captured: "Sign In", version: source, window: "Sheet", theme: "dark",
                mark: mark, picture: Data([2]), images: [Data([3])]))
        let other = DebugNoteStore(root: store.root)
        #expect(try other.load().comments.isEmpty)
        var recovered = try #require(try other.draft())
        #expect(recovered == saved)
        recovered.text = "Align these"
        recovered.images.append(Data([4]))
        recovered = try other.saveDraft(recovered)
        #expect(throws: DebugNoteError.changed) { try store.discardDraft(saved) }
        #expect(throws: DebugNoteError.changed) { try store.saveDraft(saved) }
        let published = try other.publish(recovered)
        #expect(try store.publish(recovered) == published)
        #expect(throws: DebugNoteError.changed) { try store.publish(saved) }
        #expect(try store.draft() == nil)
        let snapshot = try store.load()
        #expect(snapshot.comments == [published])
        #expect(published.mark == mark)
        #expect(try published.images.map { try Data(contentsOf: store.url(for: $0)) } == recovered.images)
        try other.setScope("dark", id: published.id, expected: snapshot)
        #expect(throws: DebugNoteError.changed) { try store.setScope("light", id: published.id, expected: snapshot) }
        #expect(try store.load().comments.first?.scope == "dark")
    }

    @Test func simultaneousRepliesFromIndependentStoresAreAllKept() async throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let id = try store.publish(draft()).id
        let root = store.root
        let replies = (0..<12).map { "Reply \($0)" }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for reply in replies {
                group.addTask { try DebugNoteStore(root: root).reply(id: id, text: reply) }
            }
            try await group.waitForAll()
        }
        let note = try #require(try store.load().comments.first)
        #expect(note.replies.map(\.text).sorted() == replies.sorted())
    }

    @Test func unfamiliarOrMissingNotesAreNeverReplaced() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let saved = try store.saveDraft(draft())
        for (file, field) in [("draft.json", "schema"), ("notes.json", "future")] {
            let url = store.root.appending(path: file)
            let bytes = try Data(contentsOf: url)
            var future = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            future[field] = 2
            let changed = try JSONSerialization.data(withJSONObject: future)
            try changed.write(to: url)
            #expect(throws: DebugNoteError.incompatible) { try store.draft() }
            #expect(throws: DebugNoteError.incompatible) { try store.publish(saved) }
            #expect(try Data(contentsOf: url) == changed)
            try bytes.write(to: url)
        }
        _ = try store.publish(saved)
        let url = store.root.appending(path: "notes.json")
        try FileManager.default.removeItem(at: url)
        #expect(throws: DebugNoteError.missing) { try store.seen("Sign In", theme: "dark") }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
