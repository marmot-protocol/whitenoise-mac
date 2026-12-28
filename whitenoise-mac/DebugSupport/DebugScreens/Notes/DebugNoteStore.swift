// coverage:ignore-file
#if DEBUG
    import Foundation
    import Synchronization

    /// A stable lock coordinates the app, other builds and the standalone notes tool. Locking the JSON
    /// itself would let two writers own different locks as soon as the first replaced it.
    nonisolated final class DebugNoteStore: Sendable {
        let root: URL

        // Keep draft edits cheap even with a full catalog. Always compare the bytes under flock.
        // A timestamp alone can miss simultaneous edits or a replacement with a newer schema.
        private let cache = Mutex<(bytes: Data, notes: DebugNotes)?>(nil)

        init(root: URL) {
            self.root = root
        }

        func url(for picture: UUID) -> URL {
            root.appending(path: "pictures/\(picture.uuidString).png")
        }

        func load() throws -> DebugNotes { try transaction { $0 } }

        func seen(_ name: String, theme: String) throws {
            guard ["light", "dark"].contains(theme) else { throw DebugNoteError.invalid }
            try transaction { notes in
                _ = notes.states[name, default: DebugNoteState()].seen.insert(theme)
            }
        }

        func setScope(_ scope: String, id: UUID, expected: DebugNotes) throws {
            guard ["light", "dark", "both"].contains(scope) else { throw DebugNoteError.invalid }
            try transaction { notes in
                guard let index = notes.comments.firstIndex(where: { $0.id == id }) else {
                    throw DebugNoteError.unknownComment
                }
                guard notes.comments[index].revision == expected.comments.first(where: { $0.id == id })?.revision
                else { throw DebugNoteError.changed }
                notes.comments[index].scope = scope
                notes.comments[index].revision = UUID()
            }
        }

        private nonisolated struct DraftRecord: Codable {
            var schema = 1
            let note: DebugNote
        }

        func draft() throws -> DebugNoteDraft? {
            try transaction { notes in
                guard let note = try pending(in: notes) else { return nil }
                // Keep the slot and ID of a missing image so the draft can still be edited or discarded.
                func picture(_ id: UUID) throws -> Data {
                    do {
                        return try Data(contentsOf: url(for: id))
                    } catch CocoaError.fileReadNoSuchFile {
                        return Data()
                    }
                }
                return try DebugNoteDraft(note: note, picture: picture(note.picture), images: note.images.map(picture))
            }
        }

        func saveDraft(_ draft: DebugNoteDraft) throws -> DebugNoteDraft {
            try saveDraft(draft, restoring: false)
        }

        func restoreDraft(_ saved: DebugNoteDraft) throws -> DebugNoteDraft {
            var draft = saved
            draft.note.revision = draft.id
            return try saveDraft(draft, restoring: true)
        }

        private func saveDraft(_ draft: DebugNoteDraft, restoring: Bool) throws -> DebugNoteDraft {
            try transaction { notes in
                let previous = try stage(draft, in: notes, restoring: restoring)
                var saved = draft
                saved.note.revision = UUID()
                try replace(DraftRecord(note: saved.note), at: draftFile)
                if let previous, previous.images != saved.note.images {
                    removeUnusedPictures(of: previous, keeping: notes.comments + [saved.note])
                }
                return saved
            }
        }

        func discardDraft(_ draft: DebugNoteDraft) throws {
            try transaction { notes in
                guard let pending = try pending(in: notes) else { return }
                guard pending.id == draft.id, pending.revision == draft.note.revision else {
                    throw DebugNoteError.changed
                }
                try FileManager.default.removeItem(at: draftFile)
                removeUnusedPictures(of: pending, keeping: notes.comments)
            }
        }

        private func removeUnusedPictures(of draft: DebugNote, keeping notes: [DebugNote]) {
            let retained = Set(notes.flatMap { [$0.picture] + $0.images })
            for image in [draft.picture] + draft.images where !retained.contains(image) {
                try? FileManager.default.removeItem(at: url(for: image))
            }
        }

        func publish(_ draft: DebugNoteDraft) throws -> DebugNote {
            try publishWithUndo(draft).note
        }

        func publishWithUndo(
            _ draft: DebugNoteDraft, validateImport: ((DebugNotes, DebugNote?) throws -> Void)? = nil
        ) throws -> (note: DebugNote, undo: DebugCommentChange?) {
            // Imports never own the picker's draft. Check retries and new submissions under
            // the same lock so two simultaneous requests agree on the original and its thread.
            try transaction(publishing: validateImport == nil ? draft.id : nil) { notes in
                let existing = notes.comments.first(where: { $0.id == draft.id })
                try validateImport?(notes, existing)
                if let published = existing {
                    guard published.text == draft.text, published.scope == draft.scope,
                        published.images == draft.note.images, published.picture == draft.note.picture,
                        published.mark == draft.mark
                    else { throw DebugNoteError.changed }
                    return (published, nil)
                }
                if validateImport != nil, try pending(in: notes) != nil { throw DebugNoteError.changed }
                guard !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty
                else {
                    throw DebugNoteError.invalid
                }
                guard !draft.picture.isEmpty else { throw DebugNoteError.missingOriginal }
                guard !draft.images.contains(where: \.isEmpty) else { throw DebugNoteError.missingPaste }
                _ = try stage(draft, in: notes)
                var comment = draft.note
                comment.revision = UUID()
                if comment.mark != nil {
                    let highest = notes.comments.lazy.filter { $0.captured == draft.captured }.map(\.number).max() ?? 0
                    guard highest < Int.max - 1 else { throw DebugNoteError.invalid }
                    comment.number = 1 + highest
                }
                let names = Set(comment.names)
                let before = notes.rows(names)
                for name in comment.names {
                    comment.targets[name] = DebugNoteTarget()
                    notes.states[name, default: DebugNoteState()].status = .needsWork
                    notes.states[name]?.version = comment.version
                }
                notes.comments.append(comment)
                return (comment, .remove(comment, notes.commentStatusChange(from: before)))
            }
        }

        private var draftFile: URL { root.appending(path: "draft.json") }

        private func pending(in notes: DebugNotes) throws -> DebugNote? {
            guard let record = try read(DraftRecord.self, from: draftFile) else { return nil }
            // The notes file is the commit point. Even a crash before removing the draft can't duplicate it.
            return notes.comments.contains { $0.id == record.note.id } ? nil : record.note
        }

        private func stage(_ draft: DebugNoteDraft, in notes: DebugNotes, restoring: Bool = false) throws -> DebugNote?
        {
            let prior = try pending(in: notes)
            guard draft.note.revision == (prior?.revision ?? draft.id),
                prior == nil || prior?.id == draft.id, !notes.comments.contains(where: { $0.id == draft.id })
            else { throw DebugNoteError.changed }
            guard Set(draft.names).count == draft.names.count, draft.names.contains(draft.captured),
                draft.mark == nil || draft.names.count == 1, ["light", "dark"].contains(draft.theme),
                ["light", "dark", "both"].contains(draft.scope), draft.images.count == draft.note.images.count
            else { throw DebugNoteError.invalid }

            let old = Set((prior?.images ?? []) + [prior?.picture].compactMap(\.self))
            for (id, data) in zip([draft.note.picture] + draft.note.images, [draft.picture] + draft.images) {
                let file = url(for: id)
                if old.contains(id), data.isEmpty || FileManager.default.fileExists(atPath: file.path) { continue }
                // Undo can restore an incomplete draft. Retain each missing slot so the
                // editor can offer the same repair and publication stays blocked.
                if restoring && data.isEmpty { continue }
                guard !data.isEmpty else { throw DebugNoteError.invalid }
                if FileManager.default.fileExists(atPath: file.path) {
                    guard try Data(contentsOf: file) == data else { throw DebugNoteError.changed }
                } else {
                    try write(data, to: file)
                }
            }
            return prior
        }

        func transaction<Result>(publishing id: UUID? = nil, _ change: (inout DebugNotes) throws -> Result) throws
            -> Result
        {
            let manager = FileManager.default
            let environment = ProcessInfo.processInfo.environment
            if environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
                || environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            {
                let temporary = manager.temporaryDirectory.resolvingSymlinksInPath().path
                guard root.resolvingSymlinksInPath().path.hasPrefix(temporary + "/") else {
                    throw DebugNoteError.unavailable
                }
            }
            try manager.createDirectory(
                at: root.appending(path: "pictures"), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let lock = open(root.appending(path: "notes.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(lock) }
            while flock(lock, LOCK_EX) != 0 {
                if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            defer { flock(lock, LOCK_UN) }
            let file = root.appending(path: "notes.json")
            let existing = try read(DebugNotes.self, from: file)
            let initialized = lseek(lock, 0, SEEK_END)
            guard existing != nil || initialized == 0 else { throw DebugNoteError.missing }
            var notes = existing ?? DebugNotes()
            let result = try change(&notes)
            if existing != notes { try replace(notes, at: file) }
            if initialized == 0 {
                guard ftruncate(lock, 1) == 0, fsync(lock) == 0 else { throw POSIXError(.EIO) }
            }
            if let id, let record = try? read(DraftRecord.self, from: draftFile), record.note.id == id {
                try? manager.removeItem(at: draftFile)
                removeUnusedPictures(of: record.note, keeping: notes.comments)
            }
            return result
        }

        private func read<Value: Codable>(_ type: Value.Type, from file: URL) throws -> Value? {
            let data: Data
            do {
                data = try Data(contentsOf: file)
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
            if type == DebugNotes.self, let cached = cache.withLock({ $0 }), cached.bytes == data {
                return cached.notes as? Value
            }
            let raw = try JSONSerialization.jsonObject(with: data)
            guard (raw as? [String: Any])?["schema"] as? Int == 1 else { throw DebugNoteError.incompatible }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let value: Value
            do {
                value = try decoder.decode(type, from: data)
            } catch is DecodingError {
                throw DebugNoteError.incompatible
            }
            // Codable ignores unknown keys. Refuse an additive change too, even if its writer forgot to bump schema.
            guard Self.sameFields(raw, try JSONSerialization.jsonObject(with: encode(value))) else {
                throw DebugNoteError.incompatible
            }
            if let notes = value as? DebugNotes {
                guard Set(notes.comments.map(\.id)).count == notes.comments.count,
                    notes.comments.allSatisfy({ note in
                        note.names.contains(note.captured) && Set(note.names) == Set(note.targets.keys)
                            && (note.mark == nil || note.number > 0) && note.number < Int.max
                    })
                else { throw DebugNoteError.invalid }
                cache.withLock { $0 = (data, notes) }
            }
            return value
        }

        private static func sameFields(_ lhs: Any, _ rhs: Any) -> Bool {
            if let left = lhs as? [String: Any], let right = rhs as? [String: Any] {
                return left.keys == right.keys && left.allSatisfy { sameFields($0.value, right[$0.key]!) }
            }
            if let left = lhs as? [Any], let right = rhs as? [Any] {
                return left.count == right.count && zip(left, right).allSatisfy { sameFields($0, $1) }
            }
            return true
        }

        private func encode(_ value: some Encodable) throws -> Data {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(value)
        }

        private func replace(_ value: some Encodable, at file: URL) throws {
            let data = try encode(value)
            try write(data, to: file)
            if let notes = value as? DebugNotes {
                cache.withLock { $0 = (data, notes) }
            }
        }

        private func write(_ data: Data, to file: URL) throws {
            let temp = file.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
            try data.write(to: temp, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: temp) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
            let handle = try FileHandle(forWritingTo: temp)
            try handle.synchronize()
            try handle.close()
            guard rename(temp.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
#endif
