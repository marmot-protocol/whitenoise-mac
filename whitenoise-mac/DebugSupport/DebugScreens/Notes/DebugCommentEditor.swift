// coverage:ignore-file
#if DEBUG
    import AppKit
    import ImageIO
    import SwiftUI

    struct DebugCommentEditor: View {
        let draft: DebugNoteDraft
        let update: (DebugNoteDraft) -> Void
        let publish: () -> Void
        let discard: () -> Void

        @State private var pending: DebugNoteDraft?
        @State private var composing = false
        @State private var showingStates = false

        // AppKit can deliver consecutive changes before SwiftUI updates the representable.
        private var current: DebugNoteDraft {
            guard let pending, pending.id == draft.id, pending.note.revision == draft.note.revision else {
                return draft
            }
            return pending
        }

        private func edit(_ change: (inout DebugNoteDraft) -> Void) {
            var next = current
            change(&next)
            pending = next
            update(next)
        }

        private var scope: Binding<String> {
            Binding {
                current.scope
            } set: { value in
                edit { $0.scope = value }
            }
        }

        var body: some View {
            let note = current
            let missingImage = note.images.contains(where: \.isEmpty)
            let empty = note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && note.images.isEmpty
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if note.names.count > 1 {
                        Button {
                            showingStates.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: "Comment on \(note.names.count) states").font(.headline)
                                Image(systemName: "chevron.down").font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Show all states")
                        .popover(isPresented: $showingStates) {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 8) {
                                    ForEach(note.names, id: \.self) { name in
                                        Text(verbatim: name).textSelection(.enabled)
                                    }
                                }
                                .padding()
                            }
                            .frame(width: 300, height: min(220, CGFloat(note.names.count) * 24 + 24))
                        }
                    } else {
                        Text(verbatim: "Comment").font(.headline)
                    }
                    Spacer(minLength: 0)
                    Picker(selection: scope) {
                        Text(verbatim: "Both Themes").tag("both")
                        Text(verbatim: "Light Only").tag("light")
                        Text(verbatim: "Dark Only").tag("dark")
                    } label: {
                        Text(verbatim: "Show In")
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                HStack(spacing: 4) {
                    Text(verbatim: "Picture of \(note.captured)").help(Text(verbatim: note.captured))
                    Spacer(minLength: 0)
                    Image(systemName: note.theme == "light" ? "sun.max" : "moon")
                        .help(Text(verbatim: note.theme == "light" ? "Light" : "Dark"))
                    Text(verbatim: DebugBuild.title(note.version.branch))
                        .truncationMode(.middle).help(Text(verbatim: note.version.branch))
                }
                .lineLimit(1).font(.callout).foregroundStyle(.secondary)
                DebugCommentField(
                    text: note.text, composing: $composing,
                    change: { value in
                        if current.text != value { edit { $0.text = value } }
                    },
                    attach: { images in edit { $0.attach(images) } }
                )
                .id(note.id)
                .frame(height: DebugCommentField.height)
                HStack {
                    Text(verbatim: "Paste images with ⌘V").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button(action: discard) { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help(Text(verbatim: note.note.deleteHelp))
                        .disabled(composing)
                    Button(action: publish) { Text(verbatim: "Save") }
                        .wnPrimaryButtonStyle().keyboardShortcut(.return, modifiers: .command)
                        .help("Save Comment (⌘Return)")
                        .disabled(composing || empty || note.picture.isEmpty || missingImage)
                }
                if note.picture.isEmpty || missingImage {
                    let error: DebugNoteError = note.picture.isEmpty ? .missingOriginal : .missingPaste
                    Text(verbatim: error.localizedDescription).font(.callout)
                }
                if !note.images.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 8) {
                            ForEach(note.images.indices, id: \.self) { index in
                                DebugPastedPicture(data: note.images[index]) {
                                    edit { next in
                                        guard next.note.images.indices.contains(index),
                                            next.note.images[index] == note.note.images[index]
                                        else { return }
                                        next.removeImage(at: index)
                                    }
                                }
                                .id(note.note.images[index])
                            }
                        }
                    }
                }
            }
            .controlSize(.small)
        }
    }

    private struct DebugPastedPicture: View {
        let data: Data
        let remove: () -> Void
        @State private var thumbnail: NSImage?

        var body: some View {
            HStack(spacing: 4) {
                Group {
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFit()
                    } else {
                        Image(systemName: "exclamationmark.triangle")
                    }
                }
                .frame(width: 48, height: 40)
                .task {
                    if !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
                        let pixels = CGImageSourceCreateThumbnailAtIndex(
                            source, 0,
                            [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceThumbnailMaxPixelSize: 96,
                            ] as CFDictionary)
                    {
                        thumbnail = NSImage(cgImage: pixels, size: .zero)
                    }
                }
                Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove Image")
            }
        }
    }

    private struct DebugCommentField: NSViewRepresentable {
        let text: String
        @Binding var composing: Bool
        let change: (String) -> Void
        let attach: ([Data]) -> Void

        static let font = NSFont.preferredFont(forTextStyle: .body)
        static let height = 3 * NSLayoutManager().defaultLineHeight(for: font) + 12

        func makeNSView(context: Context) -> NSScrollView {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .bezelBorder
            let editor = DebugCommentTextView()
            editor.isRichText = false
            editor.importsGraphics = false
            editor.allowsUndo = true
            editor.font = Self.font
            editor.textContainerInset = NSSize(width: 4, height: 4)
            editor.textContainer?.widthTracksTextView = true
            editor.isHorizontallyResizable = false
            editor.isVerticallyResizable = true
            editor.minSize = NSSize(width: 0, height: Self.height - 4)
            editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            editor.autoresizingMask = [.width]
            editor.string = text
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            scroll.documentView = editor
            return scroll
        }

        func updateNSView(_ scroll: NSScrollView, context: Context) {
            guard let editor = scroll.documentView as? DebugCommentTextView else { return }
            editor.attach = attach
            editor.change = { value, marked in
                composing = marked
                if !marked { change(value) }
            }
            if !editor.hasMarkedText(), editor.string != text { editor.string = text }
        }

        static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
            guard let editor = scroll.documentView as? DebugCommentTextView else { return }
            editor.change = nil
            editor.attach = nil
            editor.undoManager?.removeAllActions()
        }
    }

    /// The normal Edit menu and text shortcuts stay with the field, including its own undo history.
    final class DebugCommentTextView: NSTextView {
        var change: ((String, Bool) -> Void)?
        var attach: (([Data]) -> Void)?
        // An undo can replace the text without going through didChangeText(). Report the
        // final value once the group has finished, including when multiple edits coalesce.
        private lazy var textUndo: UndoManager = {
            let manager = UndoManager()
            for name: Notification.Name in [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(reportText), name: name, object: manager)
            }
            return manager
        }()

        override var undoManager: UndoManager? { textUndo }

        // AppKit otherwise delivers these Edit menu actions to the window, whose
        // next undo can remove the entire draft. Keep them here even at the end of typing history.
        @objc(undo:) private func undoTyping(_ sender: Any?) {
            if textUndo.canUndo { textUndo.undo() }
        }

        // A just-restored draft has no typing history yet. Match ⇧⌘Z in the Edit menu.
        private var draftRedo: UndoManager? {
            guard !hasMarkedText(), !textUndo.canUndo, !textUndo.canRedo,
                let history = window?.undoManager, history.canRedo
            else { return nil }
            return history
        }

        @objc(redo:) private func redoTyping(_ sender: Any?) {
            if textUndo.canRedo { textUndo.redo() } else { draftRedo?.redo() }
        }

        override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            switch menuItem.action {
            case #selector(undoTyping(_:)):
                menuItem.title = textUndo.undoMenuItemTitle
                return textUndo.canUndo
            case #selector(redoTyping(_:)):
                let history = draftRedo ?? textUndo
                menuItem.title = history.redoMenuItemTitle
                return history.canRedo
            default: return super.validateMenuItem(menuItem)
            }
        }

        @objc private func reportText(_ notification: Notification? = nil) {
            change?(string, hasMarkedText())
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                window.makeFirstResponder(self)
                scrollRangeToVisible(selectedRange())
            }
        }

        override func didChangeText() {
            super.didChangeText()
            if !textUndo.isUndoing && !textUndo.isRedoing { reportText() }
        }

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            reportText()
        }

        override func unmarkText() {
            let marked = hasMarkedText()
            super.unmarkText()
            if marked { change?(string, false) }
        }

        private static let imageTypes = NSImage.imageTypes.map { NSPasteboard.PasteboardType($0) } + [.fileURL]

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            Self.imageTypes + super.readablePasteboardTypes
        }

        override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            if Self.imageTypes.contains(type), let attach {
                let images = OutgoingMediaPasteboardReader.attachments(from: board).compactMap { item -> Data? in
                    let source: CGImageSource?
                    switch item.payload {
                    case .imageData(let data, _): source = CGImageSourceCreateWithData(data as CFData, nil)
                    case .fileURL(let url): source = CGImageSourceCreateWithURL(url as CFURL, nil)
                    }
                    guard let source,
                        let image = CGImageSourceCreateThumbnailAtIndex(
                            source, 0,
                            [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                            ] as CFDictionary)
                    else { return nil }
                    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                }
                if !images.isEmpty {
                    attach(images)
                    return true
                }
            }
            return super.readSelection(from: board, type: type)
        }
    }

    #Preview("Shared comment") {
        let draft = DebugNoteDraft(
            names: ["Sign In", "Loading"], captured: "Sign In",
            version: DebugNoteVersion(branch: "develop", inputs: [:]), window: "Main", theme: "dark",
            mark: nil, picture: Data([1]), text: "Check the spacing above the button.")
        return DebugCommentEditor(draft: draft, update: { _ in }, publish: {}, discard: {})
            .padding(12).frame(width: 340)
    }

    #Preview("Missing image") {
        DebugPastedPicture(data: Data(), remove: {}).padding()
    }

    #Preview("Comment field") {
        DebugCommentField(text: "", composing: .constant(false), change: { _ in }, attach: { _ in })
            .frame(width: 316, height: DebugCommentField.height)
    }
#endif
