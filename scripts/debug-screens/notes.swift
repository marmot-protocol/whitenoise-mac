import Foundation

/// Installed outside the app at White Noise Debug Notes/bin/notes. Keep the agent interface narrow.
@main
struct Notes {
    private struct Summary: Encodable {
        let id: UUID
        let revision: UUID
        let names: [String]
        let branch: String
        let text: String
    }

    private struct Record: Encodable {
        let comment: DebugNote
        let picture: String
        let images: [String]
    }

    private struct Usage: LocalizedError {
        var errorDescription: String? {
            """
            notes list
            notes needs-work
            notes read ID
            notes reply ID "text"
            notes ready ID REVISION BRANCH FULL_COMMIT [STATE ...]
            notes ready-state BRANCH FULL_COMMIT STATE [STATE ...]
            """
        }
    }

    static func main() {
        do {
            try run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private static func run(_ args: [String]) throws {
        guard let bin = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent(),
            bin.lastPathComponent == "bin"
        else { throw DebugNoteError.unavailable }
        let store = DebugNoteStore(root: bin.deletingLastPathComponent())

        func record(_ note: DebugNote) -> Record {
            Record(
                comment: note, picture: store.url(for: note.picture).path,
                images: note.images.map { store.url(for: $0).path })
        }

        if args == ["list"] {
            let open = try store.load().comments.filter { $0.targets.values.contains { $0.status == .open } }
            try output(
                open.map { note in
                    Summary(
                        id: note.id, revision: note.revision, names: note.names, branch: note.version.branch,
                        text: note.text)
                })
            return
        }
        func withoutOpenComments(_ notes: DebugNotes) -> Set<String> {
            var names = Set(notes.states.filter { $0.value.status == .needsWork }.keys)
            for note in notes.comments {
                for (name, target) in note.targets where target.status == .open { names.remove(name) }
            }
            return names
        }
        if args == ["needs-work"] {
            try output(withoutOpenComments(store.load()).sorted())
            return
        }
        if args.first == "ready-state", args.count >= 4 {
            let version = try fix(branch: args[1], commit: args[2])
            let names = Set(args.dropFirst(3))
            let notes = try store.load()
            guard names.isSubset(of: withoutOpenComments(notes)) else { throw DebugNoteError.changed }
            // setStatus checks the same rows and their targets again under the write lock.
            _ = try store.setStatus(.ready, names: names, version: version, expected: notes)
            return
        }
        guard args.count >= 2, let id = UUID(uuidString: args[1]) else { throw Usage() }
        switch args[0] {
        case "read" where args.count == 2:
            guard let note = try store.load().comments.first(where: { $0.id == id }) else {
                throw DebugNoteError.unknownComment
            }
            try output(record(note))
        case "reply" where args.count == 3:
            try store.reply(id: id, text: args[2])
        case "ready" where args.count >= 5:
            guard let revision = UUID(uuidString: args[2]) else { throw Usage() }
            let version = try fix(branch: args[3], commit: args[4])
            try store.ready(id: id, revision: revision, version: version, names: Set(args.dropFirst(5)))
        default: throw Usage()
        }
    }

    private static func fix(branch: String, commit: String) throws -> DebugNoteVersion {
        let reserved = ["develop", "master", "ui-debug-views", "debug-view-comments", "wn-debug-mix"]
        guard !branch.isEmpty, !branch.hasPrefix("@"), !reserved.contains(branch),
            !branch.hasPrefix("release/"), !branch.hasPrefix("automation/"),
            commit.utf8.count == 40, commit.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { throw Usage() }
        return DebugNoteVersion(branch: branch, inputs: [branch: commit.lowercased()])
    }

    private static func output(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        FileHandle.standardOutput.write(try encoder.encode(value) + Data([10]))
    }
}
