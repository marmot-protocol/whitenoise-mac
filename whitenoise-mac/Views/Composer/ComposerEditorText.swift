import SwiftUI

/// AppKit ranges index UTF-16 code units. Canonically equivalent spellings can have different
/// boundaries, so edits guarded by an NSRange need the exact representation of the draft.
nonisolated struct ComposerEditorText: Equatable {
    let string: String

    init(_ string: String) {
        self.string = string
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.string.utf16.elementsEqual(rhs.string.utf16)
    }
}

/// Text the field inserts on its next update without moving the caret elsewhere: an emoji at the
/// selection, or dictated words at the caret dictation started from (`range`). A `range` no longer
/// inside the text falls back to the selection.
struct ComposerEmojiInsertion: Equatable {
    let id = UUID()
    let emoji: String
    var range: NSRange?
    var draftKey: WorkspaceState.ComposerDraftKey?
    var editedMessageID: String?
    var expectedText: ComposerEditorText?
    /// An emoji pick returns to typing. A speech update respects the current first responder.
    var requestsFocus = true
    /// Escape reinstates selected identities together with the text it restores.
    var restoredMentions: [ComposerMentionSelection]?
    /// An optional mention marker added inside the inserted text (its `range` is relative to the
    /// start of `emoji`), e.g. `@Agent /command` inserted in a group chat.
    var addedMention: ComposerMentionSelection?
}
