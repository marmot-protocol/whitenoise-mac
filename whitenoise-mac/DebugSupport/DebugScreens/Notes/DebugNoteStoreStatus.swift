// coverage:ignore-file
#if DEBUG
    import Foundation

    /// A status command owns only its own rows and their thread dispositions. Reading a state in a
    /// different theme, replying to a note or changing a different row must survive Undo.
    nonisolated struct DebugNoteUndo: Sendable, Equatable {
        fileprivate nonisolated struct Row: Equatable, Sendable {
            var status: DebugNoteStatus?
            var version: DebugNoteVersion?
            var targets: [UUID: DebugNoteTarget] = [:]
        }

        fileprivate let before: [String: Row]
        fileprivate let after: [String: Row]
    }

    nonisolated extension DebugNotes {
        fileprivate func rows(_ names: Set<String>) -> [String: DebugNoteUndo.Row] {
            var rows = [String: DebugNoteUndo.Row]()
            for name in names {
                let state = states[name]
                rows[name] = DebugNoteUndo.Row(status: state?.status, version: state?.version)
            }
            for note in comments {
                for (name, target) in note.targets where names.contains(name) {
                    rows[name]?.targets[note.id] = target
                }
            }
            return rows
        }

        fileprivate mutating func apply(_ rows: [String: DebugNoteUndo.Row]) {
            for index in comments.indices {
                let note = comments[index]
                for (name, target) in note.targets {
                    guard let row = rows[name], let next = row.targets[note.id],
                        next != target || row.status != states[name]?.status || row.version != states[name]?.version
                    else { continue }
                    comments[index].targets[name] = next
                    comments[index].revision = UUID()
                }
            }
            for (name, row) in rows {
                states[name, default: DebugNoteState()].status = row.status
                states[name]?.version = row.version
            }
        }
    }

    nonisolated extension DebugNoteStore {
        func setStatus(
            _ status: DebugNoteStatus?, names: Set<String>, version: DebugNoteVersion, expected: DebugNotes,
            confirmed: Bool = false
        ) throws -> DebugNoteUndo {
            try transaction { notes in
                let before = notes.rows(names)
                guard before == expected.rows(names) else { throw DebugNoteError.changed }
                if status == .settled, !confirmed {
                    let count = before.values.count { $0.targets.values.contains { $0.status == .open } }
                    if count > 0 { throw DebugNoteError.confirm(count) }
                }

                let after = before.mapValues { row in
                    var next = row
                    next.status = status
                    next.version = status == nil ? nil : version
                    next.targets = row.targets.mapValues { target in
                        guard target.status != .closed else { return target }
                        switch status {
                        case .settled: return DebugNoteTarget(status: .closed, version: version)
                        case .ready: return DebugNoteTarget(status: .ready, version: version)
                        case .needsWork: return DebugNoteTarget()
                        case nil: return target
                        }
                    }
                    return next
                }
                notes.apply(after)
                return DebugNoteUndo(before: before, after: after)
            }
        }

        @discardableResult
        func undo(_ change: DebugNoteUndo) throws -> DebugNoteUndo {
            try transaction { notes in
                guard notes.rows(Set(change.after.keys)) == change.after else { throw DebugNoteError.changed }
                notes.apply(change.before)
                return DebugNoteUndo(before: change.after, after: change.before)
            }
        }

        func reply(id: UUID, text: String) throws {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DebugNoteError.invalid }
            try transaction { notes in
                guard let index = notes.comments.firstIndex(where: { $0.id == id }) else {
                    throw DebugNoteError.missing
                }
                notes.comments[index].replies.append(
                    DebugNoteReply(
                        text: text, date: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))))
            }
        }

        /// The agent can only advance an open item. Never turn a stale reply into a status change.
        func ready(id: UUID, revision: UUID, version: DebugNoteVersion, names: Set<String> = []) throws {
            try transaction { notes in
                guard let index = notes.comments.firstIndex(where: { $0.id == id }),
                    notes.comments[index].revision == revision
                else { throw DebugNoteError.changed }
                let open = Set(notes.comments[index].targets.filter { $0.value.status == .open }.keys)
                let selected = names.isEmpty ? open : names
                guard !selected.isEmpty, selected.isSubset(of: open) else { throw DebugNoteError.changed }
                notes.comments[index].revision = UUID()
                for name in selected {
                    guard let row = notes.states[name], row.status == .needsWork || row.status == nil else {
                        throw DebugNoteError.changed
                    }
                    notes.comments[index].targets[name] = DebugNoteTarget(status: .ready, version: version)
                    if notes.openCount(name) == 0 {
                        notes.states[name]?.status = .ready
                        notes.states[name]?.version = version
                    }
                }
            }
        }
    }
#endif
