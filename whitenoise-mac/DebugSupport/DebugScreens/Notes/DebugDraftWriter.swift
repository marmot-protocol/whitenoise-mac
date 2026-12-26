// coverage:ignore-file
#if DEBUG
    import Foundation
    import Synchronization

    /// One writer per draft. The worker never waits for a main-actor callback, so a final
    /// Save, Discard or Quit can drain the queue even before the UI receives a revision.
    @MainActor
    final class DebugDraftWriter {
        typealias Completion = @MainActor (Result<DebugNoteDraft, Error>) -> Void

        private nonisolated struct Buffer: Sendable {
            var pending: (id: UUID, edit: DebugNoteDraft)?
            var revision: UUID?
            var result: Result<DebugNoteDraft, Error>?
        }

        private nonisolated let store: DebugNoteStore
        private let queue = DispatchQueue(label: "Debug Screens draft", qos: .userInitiated)
        private nonisolated let buffer = Mutex(Buffer())
        private var draftID: UUID?
        private var callback: (id: UUID, complete: Completion)?

        init(store: DebugNoteStore) {
            self.store = store
        }

        /// The latest edit replaces any waiting edit. The mutex never spans a store operation.
        func submit(_ edit: DebugNoteDraft, completion: @escaping Completion) {
            guard draftID == nil || draftID == edit.id else {
                completion(.failure(DebugNoteError.changed))
                return
            }
            draftID = edit.id
            let id = UUID()
            callback = (id, completion)
            let enqueue = buffer.withLock { state in
                let idle = state.pending == nil
                if state.revision == nil { state.revision = edit.note.revision }
                state.pending = (id, edit)
                return idle
            }
            if enqueue { queue.async { self.saveNext() } }
        }

        private nonisolated func saveNext() {
            guard
                let work = buffer.withLock({ state in
                    defer { state.pending = nil }
                    if let revision = state.revision { state.pending?.edit.note.revision = revision }
                    return state.pending
                })
            else { return }

            let result = Result { try store.saveDraft(work.edit) }
            buffer.withLock { state in
                state.result = result
                // Only our own successful write advances the expected revision. Never adopt
                // another window's on-disk revision to make a conflicting save succeed.
                if case .success(let saved) = result { state.revision = saved.note.revision }
            }
            let id = work.id
            DispatchQueue.main.async { [weak self] in
                guard let self, let callback, callback.id == id else { return }
                self.callback = nil
                callback.complete(result)
            }
        }

        /// Consumes any undelivered completion. The caller now owns the saved revision.
        func flush() throws -> DebugNoteDraft? {
            callback = nil
            queue.sync {}
            return try buffer.withLock { $0.result }?.get()
        }
    }
#endif
