import Foundation
import ImageIO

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
            notes create APP PNG < finding.json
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

        if args.first == "create", args.count == 3 {
            let request = try JSONDecoder().decode(
                Submission.self, from: FileHandle.standardInput.readDataToEndOfFile())
            let note = try request.publish(
                app: URL(fileURLWithPath: args[1]), png: URL(fileURLWithPath: args[2]), in: store)
            try output(record(note))
            return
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
            guard !args[2].hasPrefix(DebugNoteReply.designerPrefix) else { throw DebugNoteError.invalid }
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

/// One finding on a captured fixture window. The first state owns the picture.
private struct Submission: Decodable {
    let id: UUID
    let build: String
    let names: [String]
    let window: String
    let theme: String
    let scope: String?
    let text: String
    let mark: Mark?

    struct Mark: Decodable {
        let tool: String
        let rect: CGRect
        let scale: Int

        func stored(width: Int, height: Int) throws -> DebugNoteMark {
            guard [1, 2].contains(scale) else { throw DebugNoteError.invalid }
            let size = CGSize(width: CGFloat(width) / CGFloat(scale), height: CGFloat(height) / CGFloat(scale))
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            guard rect.origin.x >= 0, rect.origin.y >= 0,
                rect.size.width >= 0, rect.size.height >= 0, rect.maxX <= 1, rect.maxY <= 1
            else { throw DebugNoteError.invalid }
            switch tool {
            case "box" where rect.width * size.width >= 3 && rect.height * size.height >= 3: break
            case "pin" where rect.size == .zero: break
            case "vertical" where rect.minY == 0 && rect.width == 0 && rect.height == 1: break
            case "horizontal" where rect.minX == 0 && rect.width == 1 && rect.height == 0: break
            default: throw DebugNoteError.invalid
            }
            return DebugNoteMark(tool: tool, rect: rect, targetRect: unit, originalSize: size, pane: "window")
        }
    }

    private struct Refusal: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    private struct Stamp: Decodable {
        let id: String
        let branch: String
        let inputs: [String: String]
    }

    private func version(of app: URL) throws -> DebugNoteVersion {
        let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let bundle = info["CFBundleIdentifier"] as? String,
            ["dev.ipf.whitenoise.mac.dev", "dev.ipf.whitenoise.mac.debugscreens"].contains(bundle),
            info["WhiteNoiseBuildFlavor"] as? String == "development",
            let raw = info["WNDebugVersion"] as? String
        else { throw DebugNoteError.unavailable }
        let stamp = try JSONDecoder().decode(Stamp.self, from: Data(raw.utf8))
        guard stamp.id == build, !build.isEmpty, !stamp.branch.isEmpty, !stamp.inputs.isEmpty else {
            throw Refusal(reason: "The build has changed. Check the original capture.")
        }
        return DebugNoteVersion(branch: stamp.branch, inputs: stamp.inputs)
    }

    func publish(app: URL, png: URL, in store: DebugNoteStore) throws -> DebugNote {
        let roles = window.components(separatedBy: "/")
        guard let captured = names.first, Set(names).count == names.count,
            names.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
            mark == nil || names.count == 1, ["Main", "Settings", "Media & Files"].contains(roles[0]),
            roles.dropFirst().allSatisfy({ ["Sheet", "Panel"].contains($0) }),
            ["light", "dark"].contains(theme), scope == nil || scope == theme || scope == "both"
        else { throw DebugNoteError.invalid }
        let version = try version(of: app)
        let picture = try Data(contentsOf: png)
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw DebugNoteError.invalid }
        var draft = DebugNoteDraft(
            names: names, captured: captured, version: version, window: window, theme: theme,
            mark: try mark?.stored(width: image.width, height: image.height), picture: picture, text: text,
            scope: scope ?? theme)
        draft.note.id = id
        draft.note.revision = id
        // The immutable original survives deletion for Undo. Its name reserves this request
        // even when the designer deletes the thread in a picker with an older schema.
        draft.note.picture = id
        return try store.publishWithUndo(draft) { notes, existing in
            if let saved = existing {
                guard saved.names == names, saved.captured == captured, saved.version == version,
                    saved.window == window, saved.theme == theme,
                    try Data(contentsOf: store.url(for: saved.picture)) == picture
                else { throw DebugNoteError.changed }
                return
            }
            guard !FileManager.default.fileExists(atPath: store.url(for: id).path) else {
                throw Refusal(reason: "This import was deleted or interrupted. Check the thread before posting again.")
            }
            for name in names {
                guard let state = notes.states[name], state.seen.contains(theme) else {
                    throw Refusal(
                        reason: "No recorded \(theme) view of “\(name)”. Check the fixture name and appearance.")
                }
                guard state.status == nil || state.status == .needsWork else {
                    throw Refusal(reason: "“\(name)” is already ready or settled. Leave it for the designer.")
                }
            }
        }.note
    }
}
