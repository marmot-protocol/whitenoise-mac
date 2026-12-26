// coverage:ignore-file
#if DEBUG
    import Foundation

    /// Only undoing a new comment reverses its automatic status change. Explicit deletion
    /// keeps the designer's status. Pictures stay immutable on disk across Undo and Redo.
    nonisolated enum DebugCommentChange: Sendable {
        case move(UUID, from: DebugNoteMark, to: DebugNoteMark)
        case remove(DebugNote, DebugNoteUndo?)
        case restore(DebugNote, at: Int, DebugNoteUndo?)
    }

    nonisolated extension DebugNotes {
        // Inserting a comment owns only the status changes it actually made. A shared
        // comment can reopen one state while the others already needed work.
        func commentStatusChange(from before: [String: DebugNoteUndo.Row]) -> DebugNoteUndo? {
            let changed = before.filter { name, row in
                row.status != states[name]?.status || row.version != states[name]?.version
            }
            guard !changed.isEmpty else { return nil }
            return DebugNoteUndo(before: changed, after: rows(Set(changed.keys)))
        }
    }

    nonisolated extension DebugNoteStore {
        func apply(_ change: DebugCommentChange) throws -> DebugCommentChange {
            try transaction { notes in
                switch change {
                case .move(let id, let from, let to):
                    guard let index = notes.comments.firstIndex(where: { $0.id == id }),
                        notes.comments[index].mark == from
                    else { throw DebugNoteError.changed }
                    notes.comments[index].mark = to
                    notes.comments[index].revision = UUID()
                    return .move(id, from: to, to: from)
                case .remove(let note, let status):
                    guard let index = notes.comments.firstIndex(where: { $0.id == note.id }) else {
                        throw DebugNoteError.changed
                    }
                    // Undoing a move or a status edit issues a new revision. Compare the
                    // actual contents so an intervening reply can never be silently removed.
                    var expected = note
                    expected.revision = notes.comments[index].revision
                    guard notes.comments[index] == expected else { throw DebugNoteError.changed }
                    if let status {
                        // A newer status or another agent's work wins on that row.
                        let current = notes.rows(Set(status.after.keys))
                        notes.apply(status.before.filter { current[$0.key] == status.after[$0.key] })
                    }
                    notes.comments.remove(at: index)
                    return .restore(note, at: index, status)
                case .restore(var note, let index, let status):
                    guard !notes.comments.contains(where: { $0.id == note.id }) else { throw DebugNoteError.changed }
                    // Another build may have reused the number while this mark was deleted.
                    if note.mark != nil {
                        let used = notes.comments.filter { $0.captured == note.captured }.map(\.number)
                        if used.contains(note.number), let last = used.max() {
                            guard last < Int.max - 1 else { throw DebugNoteError.invalid }
                            note.number = last + 1
                        }
                    }
                    let names = Set(note.names)
                    let before = notes.rows(names)
                    // Reapply each automatic change only while its row still matches.
                    // On a newer row preserve other targets and reopen the restored work.
                    let replay = status?.after.filter { before[$0.key] == status?.before[$0.key] } ?? [:]
                    notes.apply(replay)
                    for (name, target) in note.targets where replay[name] == nil {
                        let row = before[name]?.status
                        if target.status == .open, row == .ready || row == .settled {
                            notes.states[name]?.status = .needsWork
                            notes.states[name]?.version = note.version
                        } else if target.status == .ready, row == .settled {
                            notes.states[name]?.status = .ready
                            notes.states[name]?.version = target.version
                        }
                    }
                    note.revision = UUID()
                    notes.comments.insert(note, at: min(index, notes.comments.count))
                    return .remove(note, notes.commentStatusChange(from: before))
                }
            }
        }
    }
#endif
