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

    @Test func restoringAnOpenCommentKeepsAnotherAgentsReadyWorkAndAllowsReview() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let first = try store.publish(draft())
        let second = try store.publish(draft())
        let firstUndo = try store.apply(.remove(first, nil))
        let firstRedo = try store.apply(firstUndo)
        let third = try store.publish(draft())
        try store.ready(id: third.id, revision: third.revision, version: fix)
        let restore = try store.apply(firstRedo)
        try store.ready(id: second.id, revision: second.revision, version: fix)
        let redo = try store.apply(restore)
        let restored = try store.load()
        #expect(restored.states["Sign In"]?.status == .needsWork)
        #expect(restored.comments.count == 3)
        #expect(restored.comments.dropFirst().allSatisfy { $0.targets["Sign In"]?.status == .ready })
        let again = try store.apply(redo)
        #expect(try store.load().states["Sign In"]?.status == .ready)
        _ = try store.apply(again)
        let current = try #require(try store.load().comments.first)
        try store.ready(id: first.id, revision: current.revision, version: fix)
        #expect(try store.load().openCount("Sign In") == 0)
    }

    @Test func undoAddingASharedCommentRestoresOnlyItsOwnStatuses() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let first = try store.publish(draft())
        _ = try store.setStatus(.settled, names: ["Loading"], version: fix, expected: store.load())
        let added = try store.publishWithUndo(draft(["Sign In", "Loading"]))
        try store.ready(id: first.id, revision: first.revision, version: fix)
        let redo = try store.apply(#require(added.undo))
        let undone = try store.load()
        #expect(undone.comments.map(\.id) == [first.id])
        #expect(undone.comments.first?.targets["Sign In"]?.status == .ready)
        #expect(undone.states["Loading"]?.status == .settled)
        _ = try store.apply(redo)
        let redone = try store.load()
        #expect(redone.states["Loading"]?.status == .needsWork)
        #expect(redone.comments.first?.targets["Sign In"]?.version == fix)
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

    @Test(arguments: [DebugNoteStatus.ready, .settled])
    func bulkReapplyKeepsOriginalBranchAndUndoIgnoresUntouchedRows(_ status: DebugNoteStatus) throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        _ = try store.setStatus(status, names: ["Welcome"], version: fix, expected: store.load())
        let undo = try store.setStatus(status, names: ["Welcome", "Sign In"], version: source, expected: store.load())
        #expect(try store.load().states["Welcome"]?.version == fix)
        _ = try store.setStatus(.needsWork, names: ["Welcome"], version: source, expected: store.load())
        try store.undo(undo)
        let updated = try store.load()
        #expect(updated.states["Sign In"]?.status == nil)
        #expect(updated.states["Welcome"]?.status == .needsWork)
    }

    @Test func unmarkedCommentsDoNotTakeNumbersFromMarks() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let mark = DebugNoteMark(
            tool: "pin", rect: .zero, targetRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            originalSize: CGSize(width: 400, height: 100), pane: "Card")
        func marked() -> DebugNoteDraft {
            DebugNoteDraft(
                names: ["Sign In"], captured: "Sign In", version: source, window: "Main", theme: "light",
                mark: mark, picture: Data([1]), text: "Move this")
        }
        _ = try store.publish(draft(["Sign In", "Loading"]))
        #expect(try store.publish(marked()).number == 1)
        _ = try store.publish(draft())
        let second = try store.publish(marked())
        #expect(second.number == 2)
        let undo = try store.apply(.remove(second, nil))
        let newer = try store.publish(marked())
        _ = try store.apply(undo)
        let notes = try store.load()
        #expect(notes.comments.first { $0.id == newer.id }?.number == 2)
        #expect(notes.comments.first { $0.id == second.id }?.number == 3)
    }

    @Test func manualReadyKeepsTheBranchOfPreviouslyAddressedComments() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let first = try store.publish(draft())
        _ = try store.publish(draft())
        try store.ready(id: first.id, revision: first.revision, version: fix)
        _ = try store.setStatus(.ready, names: ["Sign In"], version: source, expected: store.load())
        let notes = try store.load()
        #expect(notes.comments.first?.targets["Sign In"]?.version == fix)
        #expect(notes.comments.last?.targets["Sign In"]?.version == source)
        #expect(notes.openCount("Sign In") == 0)
    }

    @Test func agentMustReadNewRepliesBeforeMarkingReady() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let first = try store.publish(draft())
        try DebugNoteStore(root: store.root).reply(id: first.id, text: "Also check the dark theme")
        #expect(throws: DebugNoteError.changed) {
            try store.ready(id: first.id, revision: first.revision, version: fix)
        }
        let current = try #require(try store.load().comments.first)
        try store.ready(id: current.id, revision: current.revision, version: fix)
        #expect(try store.load().states["Sign In"]?.status == .ready)
    }

    @Test func repeatedPastesCanBeRemovedIndependently() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        var edit = draft()
        let image = Data([9])
        edit.attach([image])
        edit = try store.saveDraft(edit)
        edit.attach([image])
        edit = try store.saveDraft(edit)
        try #require(Set(edit.note.images).count == 2)
        let remaining = edit.note.images[1]
        edit.removeImage(at: 0)
        edit = try store.saveDraft(edit)
        #expect(edit.note.images == [remaining])
        #expect(try store.draft()?.images == [image])
        #expect(try store.publish(edit).images == [remaining])
    }

    @Test func aMissingPasteCanBeRemovedWithoutLosingOtherDraftImages() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        var original = draft()
        original.attach([Data([2]), Data([3])])
        let saved = try store.saveDraft(original)
        try FileManager.default.removeItem(at: store.url(for: saved.note.images[0]))
        var recovered = try #require(try store.draft())
        try store.discardDraft(recovered)
        _ = try store.restoreDraft(recovered)
        recovered = try #require(try store.draft())
        #expect(recovered.text == original.text)
        #expect(recovered.images == [Data(), Data([3])])
        #expect(throws: DebugNoteError.missingPaste) { try store.publish(recovered) }
        recovered.removeImage(at: 0)
        let published = try store.publish(recovered)
        #expect(published.images == [saved.note.images[1]])
        #expect(try Data(contentsOf: store.url(for: published.images[0])) == Data([3]))
        #expect(published.text == original.text)
    }

    @Test func aMissingOriginalKeepsTheDraftPrivateAndRecoverableUntilDiscarded() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let saved = try store.saveDraft(draft())
        try FileManager.default.removeItem(at: store.url(for: saved.note.picture))
        var recovered = try #require(try store.draft())
        #expect(recovered.picture.isEmpty)
        #expect(recovered.note == saved.note)
        recovered.text = "Keep these edits too"
        recovered = try store.saveDraft(recovered)
        #expect(throws: DebugNoteError.missingOriginal) { try store.publish(recovered) }
        #expect(throws: DebugNoteError.changed) { try store.discardDraft(saved) }
        #expect(try store.load().comments.isEmpty)
        #expect(try store.draft() == recovered)
        try store.discardDraft(recovered)
        #expect(try store.draft() == nil)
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
        recovered.attach([Data([4])])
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

    @MainActor @Test func historyKeepsSharedCommentsAndHonorsBothFilters() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let shared = try store.publish(draft(["Sign In", "Loading"]))
        let second = try store.publish(
            DebugNoteDraft(
                names: ["Sign In"], captured: "Sign In", version: fix, window: "Main", theme: "dark",
                mark: nil, picture: Data([1]), text: "Check the contrast", scope: "dark"))
        let notes = try store.load()
        let all = notes.history(for: "Sign In", theme: "dark", branch: nil)
        #expect(all.shown.map(\.id) == [shared.id, second.id])
        #expect(notes.history(for: "Loading", theme: "dark", branch: nil).shown == [shared])
        let filtered = notes.history(for: "Sign In", theme: "light", branch: fix.branch)
        #expect(filtered.shown.isEmpty)
        #expect(filtered.hidden == 2)
        #expect(notes.history(for: "Sign In", theme: "light", branch: nil).shown == [shared])
    }

    @Test func deliberateRecheckCanReplaceARewrittenCommit() throws {
        defer { try? FileManager.default.removeItem(at: store.root) }
        _ = try store.setStatus(.settled, names: ["Sign In"], version: fix, expected: store.load())
        let change = try store.setStatus(
            .settled, names: ["Sign In"], version: source, expected: store.load(), recheck: true)
        #expect(try store.load().states["Sign In"]?.version == source)
        try store.undo(change)
        #expect(try store.load().states["Sign In"]?.version == fix)
    }

    @Test(arguments: [true, false]) func explicitlyCheckingReadyAgainReplacesOnlyThatSharedTarget(afterClear: Bool)
        throws
    {
        defer { try? FileManager.default.removeItem(at: store.root) }
        let comment = try store.publish(draft(["Sign In", "Loading"]))
        try store.ready(id: comment.id, revision: comment.revision, version: fix)
        if afterClear {
            _ = try store.setStatus(nil, names: ["Sign In"], version: source, expected: store.load())
        }
        let change = try store.setStatus(
            .ready, names: ["Sign In"], version: source, expected: store.load(), recheck: true)
        let result = try #require(try store.load().comments.first)
        #expect(result.targets["Sign In"]?.version == source)
        #expect(result.targets["Loading"]?.version == fix)
        try store.undo(change)
        #expect(try store.load().comments.first?.targets["Sign In"]?.version == fix)
    }
}
