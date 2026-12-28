// coverage:ignore-file
#if DEBUG
    import CoreGraphics
    import Foundation

    nonisolated struct DebugNoteVersion: Codable, Equatable, Sendable {
        let branch: String
        let inputs: [String: String]
    }

    nonisolated struct DebugNoteMark: Codable, Equatable, Sendable {
        let tool: String
        /// The mark in the target, then the target in the composite picture. Both use top-left unit coordinates.
        let rect: CGRect
        let targetRect: CGRect
        let originalSize: CGSize
        let pane: String
    }

    nonisolated enum DebugNoteStatus: String, Codable, Sendable {
        case needsWork, ready, settled
    }

    nonisolated struct DebugNoteState: Codable, Equatable, Sendable {
        var status: DebugNoteStatus?
        var version: DebugNoteVersion?
        var seen: Set<String> = []
    }

    nonisolated enum DebugNoteTargetStatus: String, Codable, Sendable {
        case open, ready, closed
    }

    nonisolated struct DebugNoteTarget: Codable, Equatable, Sendable {
        var status: DebugNoteTargetStatus = .open
        var version: DebugNoteVersion?
    }

    nonisolated struct DebugNoteReply: Codable, Equatable, Sendable {
        // Earlier builds reject unknown JSON fields. Keep attribution readable there and in notes read.
        static let designerPrefix = "Designer · "

        let text: String
        let date: Date
    }

    /// One comment, even for a range. Each state can be checked and settled independently.
    nonisolated struct DebugNote: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var revision = UUID()
        var date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        var number = 0
        let names: [String]
        let captured: String
        let version: DebugNoteVersion
        let window: String
        let theme: String
        var mark: DebugNoteMark?
        var picture = UUID()
        var text: String
        var scope: String
        var images: [UUID] = []
        var targets: [String: DebugNoteTarget] = [:]
        var replies: [DebugNoteReply] = []
    }

    nonisolated struct DebugNotes: Codable, Equatable, Sendable {
        var schema = 1
        var states: [String: DebugNoteState] = [:]
        var comments: [DebugNote] = []

        func openCount(_ name: String) -> Int {
            comments.count { $0.targets[name]?.status == .open }
        }
    }

    /// Only the metadata goes into draft.json. Assign the result of saveDraft before the next edit.
    nonisolated struct DebugNoteDraft: Equatable, Sendable {
        var note: DebugNote
        let picture: Data
        private(set) var images: [Data]

        // Equal pastes and missing files still have independent identities.
        mutating func attach(_ pictures: [Data]) {
            images.append(contentsOf: pictures)
            note.images.append(contentsOf: pictures.map { _ in UUID() })
        }

        mutating func removeImage(at index: Int) {
            images.remove(at: index)
            note.images.remove(at: index)
        }

        mutating func applyEdits(from edit: Self) {
            text = edit.text
            scope = edit.scope
            images = edit.images
            note.images = edit.note.images
        }

        var id: UUID { note.id }
        var names: [String] { note.names }
        var captured: String { note.captured }
        var version: DebugNoteVersion { note.version }
        var window: String { note.window }
        var theme: String { note.theme }
        var mark: DebugNoteMark? { note.mark }
        var text: String {
            get { note.text }
            set { note.text = newValue }
        }
        var scope: String {
            get { note.scope }
            set { note.scope = newValue }
        }

        init(
            names: [String], captured: String, version: DebugNoteVersion, window: String, theme: String,
            mark: DebugNoteMark?, picture: Data, text: String = "", scope: String = "both", images: [Data] = []
        ) {
            note = DebugNote(
                names: names, captured: captured, version: version, window: window, theme: theme, mark: mark,
                text: text, scope: scope, images: images.map { _ in UUID() })
            // A new draft has no on-disk revision yet.
            note.revision = note.id
            self.picture = picture
            self.images = images
        }

        init(note: DebugNote, picture: Data, images: [Data]) {
            self.note = note
            self.picture = picture
            self.images = images
        }
    }

    nonisolated enum DebugNoteError: LocalizedError, Equatable {
        case incompatible, changed, invalid, missing, unavailable, missingOriginal, missingPaste, unknownComment
        case confirm(Int)

        var errorDescription: String? {
            switch self {
            case .incompatible: "These notes need a different version of Debug Screens."
            case .changed: "These notes have changed. Check them and try again."
            case .invalid: "Check the comment and its pictures."
            case .missing: "Couldn’t find the saved notes."
            case .unknownComment: "Couldn’t find that comment. Check its ID."
            case .missingOriginal: "The original picture is missing. Copy your text before discarding this draft."
            case .missingPaste: "Remove the missing image before saving this comment."
            case .unavailable: "Debug notes aren’t available here."
            case .confirm(let count):
                count == 1 ? "One of these has open comments." : "\(count) of these have open comments."
            }
        }
    }
#endif
