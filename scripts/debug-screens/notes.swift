import Foundation

/// Installed outside the app at White Noise Debug Notes/bin/notes. Keep the agent interface narrow.
@main
struct Notes {
    private struct Record: Encodable {
        let comment: DebugNote
        let picture: String
        let images: [String]
    }

    private struct Usage: LocalizedError {
        var errorDescription: String? {
            """
            notes list
            notes read ID
            notes reply ID "text"
            notes ready ID REVISION BRANCH FULL_COMMIT [STATE ...]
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
            try output(open.map(record))
            return
        }
        guard args.count >= 2, let id = UUID(uuidString: args[1]) else { throw Usage() }
        switch args[0] {
        case "read" where args.count == 2:
            guard let note = try store.load().comments.first(where: { $0.id == id }) else {
                throw DebugNoteError.missing
            }
            try output(record(note))
        case "reply" where args.count == 3:
            try store.reply(id: id, text: args[2])
        case "ready" where args.count >= 5:
            let branch = args[3]
            let commit = args[4]
            guard let revision = UUID(uuidString: args[2]), !branch.isEmpty, !branch.hasPrefix("@"),
                commit.utf8.count == 40, commit.allSatisfy(\.isHexDigit)
            else { throw Usage() }
            let version = DebugNoteVersion(branch: branch, inputs: [branch: commit.lowercased()])
            try store.ready(id: id, revision: revision, version: version, names: Set(args.dropFirst(5)))
        default: throw Usage()
        }
    }

    private static func output(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        FileHandle.standardOutput.write(try encoder.encode(value) + Data([10]))
    }
}
