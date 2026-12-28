// coverage:ignore-file
#if DEBUG
    import SwiftUI

    extension DebugNotes {
        func history(for name: String, theme: String, branch: String?) -> (shown: [DebugNote], hidden: Int) {
            var shown: [DebugNote] = []
            var hidden = 0
            for comment in comments where comment.targets[name] != nil {
                if (branch == nil || comment.version.branch == branch)
                    && (comment.scope == "both" || comment.scope == theme)
                {
                    shown.append(comment)
                } else {
                    hidden += 1
                }
            }
            return (shown, hidden)
        }
    }

    extension DebugNote {
        var deleteHelp: String {
            let action =
                mark == nil ? (targets.isEmpty ? "Delete Draft" : "Delete Comment") : "Delete Mark and Comment (⌫ or ⌦)"
            return "\(action)\nUndo (⌘Z) · Redo (⇧⌘Z)"
        }
    }

    struct DebugCommentHistory: View {
        @Bindable var board: DebugReviewBoard
        let name: String
        let theme: String
        var session: DebugAnnotationSession?

        var body: some View {
            let branch = board.thisBranchOnly ? board.version?.branch : nil
            let history = board.notes.history(for: name, theme: theme, branch: branch)
            LazyVStack(alignment: .leading, spacing: 12, pinnedViews: [.sectionHeaders]) {
                Section {
                    if history.hidden > 0 {
                        Text(verbatim: "\(history.hidden) hidden by theme or branch")
                            .foregroundStyle(.secondary)
                    } else if history.shown.isEmpty {
                        Text(verbatim: "No comments yet").foregroundStyle(.secondary)
                    }
                    ForEach(history.shown) { comment in
                        DebugCommentRow(board: board, name: name, comment: comment, session: session)
                    }
                } header: {
                    HStack {
                        Text(verbatim: "Comments").font(.headline)
                        Spacer()
                        Picker(selection: $board.thisBranchOnly) {
                            Text(verbatim: "All Branches").tag(false)
                            Text(verbatim: "This Branch").tag(true)
                        } label: {
                            Text(verbatim: "Comments")
                        }
                        .labelsHidden().fixedSize().controlSize(.small)
                        .disabled(board.version == nil)
                    }
                    .padding(.vertical, 8)
                    .background(.background)
                }
            }
            .font(.callout)
        }
    }

    private struct DebugCommentRow: View {
        let board: DebugReviewBoard
        let name: String
        let comment: DebugNote
        var session: DebugAnnotationSession?
        @FocusState private var editingReply: Bool

        var body: some View {
            GroupBox {
                cardContent()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
            }
            .fixedSize(horizontal: false, vertical: true)
        }

        private func cardContent() -> some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if comment.mark != nil {
                        DebugCountBadge(number: comment.number, status: comment.targets[name]?.status ?? .open)
                            .help(Text(verbatim: "Mark \(comment.number)"))
                    }
                    Image(systemName: comment.theme == "light" ? "sun.max" : "moon")
                    Text(verbatim: DebugBuild.title(comment.version.branch))
                        .lineLimit(1).truncationMode(.middle)
                        .help(Text(verbatim: comment.version.branch))
                    Spacer(minLength: 0)
                    Menu {
                        Picker(selection: scope) {
                            Text(verbatim: "Both Themes").tag("both")
                            Text(verbatim: "Light Only").tag("light")
                            Text(verbatim: "Dark Only").tag("dark")
                        } label: {
                            Text(verbatim: "Show In")
                        }
                        .pickerStyle(.inline)
                        if let session {
                            Divider()
                            Button(role: .destructive) {
                                session.delete(comment)
                            } label: {
                                Text(verbatim: comment.mark == nil ? "Delete Comment" : "Delete Mark and Comment")
                            }
                            .help(Text(verbatim: comment.deleteHelp))
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(Text(verbatim: "Comment Options"))
                }
                .foregroundStyle(.secondary)
                if comment.names.count > 1 {
                    DisclosureGroup {
                        ForEach(comment.names, id: \.self) { target in
                            Text(verbatim: target).textSelection(.enabled)
                        }
                    } label: {
                        Text(verbatim: "\(comment.names.count) states")
                    }
                }
                if !comment.text.isEmpty {
                    Text(verbatim: comment.text).font(.body).textSelection(.enabled)
                }
                if comment.mark != nil, comment.window.hasSuffix("/Panel snapshot") {
                    Text(verbatim: "Mark shown on the saved picture only").font(.caption).foregroundStyle(.secondary)
                }
                if let store = board.store, !comment.images.isEmpty {
                    AgentFlowLayout(spacing: 12) {
                        ForEach(comment.images.indices, id: \.self) { index in
                            let url = store.url(for: comment.images[index])
                            Button {
                                DebugPictureViewer.open(comment, image: NSImage(contentsOf: url), original: false)
                            } label: {
                                Text(verbatim: "Image \(index + 1)")
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.primary)
                }
                ForEach(comment.replies.indices, id: \.self) { index in
                    let reply = comment.replies[index]
                    let prefix = DebugNoteReply.designerPrefix
                    let mine = reply.text.hasPrefix(prefix)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(verbatim: mine ? "You" : "Reply").fontWeight(.medium)
                            Text(reply.date, format: .dateTime.month().day().hour().minute())
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: mine ? String(reply.text.dropFirst(prefix.count)) : reply.text)
                            .textSelection(.enabled)
                    }
                    .padding(.leading, 12)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(comment.date, format: .dateTime.month().day().hour().minute())
                        switch comment.targets[name]?.status {
                        case .ready:
                            if let fix = comment.targets[name]?.version {
                                Text(verbatim: "Ready in \(DebugBuild.title(fix.branch))").lineLimit(1).truncationMode(
                                    .middle)
                            } else {
                                Text(verbatim: "Ready to check")
                            }
                        case .closed:
                            if let version = comment.targets[name]?.version {
                                Text(verbatim: "Settled in " + DebugBuild.title(version.branch))
                                    .lineLimit(1).truncationMode(.middle)
                            } else {
                                Text(verbatim: "Settled")
                            }
                        default: EmptyView()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let store = board.store {
                        if board.replyDrafts[comment.id] == nil {
                            Button {
                                board.replyDrafts[comment.id] = .init()
                                editingReply = true
                            } label: {
                                Text(verbatim: "Reply")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                        }
                        Button {
                            DebugPictureViewer.open(
                                comment, image: NSImage(contentsOf: store.url(for: comment.picture)),
                                original: true, session: session
                            )
                        } label: {
                            Text(verbatim: "View Picture")
                        }
                        .help(Text(verbatim: "\(comment.captured) · \(comment.windowTitle)"))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
                if let draft = board.replyDrafts[comment.id] {
                    TextField(
                        text: replyText, prompt: Text(verbatim: "Write a reply"), axis: .vertical
                    ) {
                        Text(verbatim: "Reply")
                    }
                    .labelsHidden()
                    .lineLimit(2...6)
                    .wnRoundedField()
                    .focused($editingReply)
                    .onExitCommand { board.replyDrafts[comment.id] = nil }
                    if let error = draft.error {
                        Text(verbatim: error).font(.callout).textSelection(.enabled)
                    }
                    HStack {
                        Spacer()
                        Button {
                            board.replyDrafts[comment.id] = nil
                        } label: {
                            Text(verbatim: "Cancel")
                        }
                        .wnSecondaryButtonStyle()
                        Button {
                            board.saveReply(to: comment.id)
                        } label: {
                            Text(verbatim: "Save Reply")
                        }
                        .wnPrimaryButtonStyle()
                        .keyboardShortcut(editingReply ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        .help("Save Reply (⌘Return)")
                        .disabled(draft.isEmpty)
                    }
                    .controlSize(.small)
                }
            }
        }

        private var replyText: Binding<String> {
            let id = comment.id
            return Binding {
                board.replyDrafts[id]?.text ?? ""
            } set: { value in
                board.replyDrafts[id]?.text = value
            }
        }

        private var scope: Binding<String> {
            Binding {
                comment.scope
            } set: { value in
                do {
                    guard let store = board.store else { throw DebugNoteError.unavailable }
                    try store.setScope(value, id: comment.id, expected: board.notes)
                } catch { board.issue = error.localizedDescription }
                board.refresh()
            }
        }
    }

    #Preview("Comments") {
        DebugCommentHistory(board: DebugReviewBoard(root: nil, build: nil), name: "Sign In", theme: "light")
            .padding().frame(width: 340)
    }

    #Preview("Reply") {
        let note = DebugNote(
            names: ["Sign In", "Welcome"], captured: "Sign In",
            version: DebugNoteVersion(branch: "develop", inputs: [:]), window: "Main", theme: "light",
            mark: nil, text: "Align the labels.", scope: "both",
            replies: [DebugNoteReply(text: "Adjusted.", date: .now)])
        return DebugCommentRow(board: DebugReviewBoard(root: nil, build: nil), name: "Welcome", comment: note)
            .padding().frame(width: 340)
    }
#endif
