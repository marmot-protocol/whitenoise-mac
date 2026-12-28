// coverage:ignore-file
#if DEBUG
    import AppKit
    import Observation

    /// A state has one status. A fix is only ready in builds containing every contributing commit.
    extension DebugNotes {
        var fixCommits: Set<String> {
            let sources =
                states.values.compactMap(\.version) + comments.flatMap { $0.targets.values.compactMap(\.version) }
            return Set(
                sources.flatMap { source in
                    source.inputs.compactMap { branch, commit in
                        ["debug-view-comments", "ui-debug-views", "@fixtures"].contains(branch) ? nil : commit
                    }
                })
        }

        func browserRows(current: DebugNoteVersion, included: Set<String>) -> [String: DebugBrowserStatus] {
            var threads: [String: [UUID: DebugNoteTargetStatus]] = [:]
            var missing = [String: Set<String>]()
            func qualify(_ version: DebugNoteVersion?, name: String) {
                guard let version else { return }
                for (branch, commit) in version.inputs
                where branch != "debug-view-comments" && branch != "ui-debug-views" && branch != "@fixtures"
                    && current.inputs[branch] != commit && !included.contains(commit)
                {
                    missing[name, default: []].insert(DebugBuild.title(branch))
                }
            }

            for note in comments {
                for (name, target) in note.targets {
                    threads[name, default: [:]][note.id] = target.status
                    if target.status == .ready { qualify(target.version, name: name) }
                }
            }
            var result = [String: DebugBrowserStatus]()
            for (name, state) in states {
                var detail: String?
                if state.status == .settled || state.status == .ready {
                    qualify(state.version, name: name)
                }
                // Clear removes the row status but retains addressed comments. Their fixes
                // may still be absent from this build when the row is settled later.
                if let branches = missing[name] {
                    if state.status == .settled, let version = state.version {
                        detail = "Settled in " + DebugBuild.title(version.branch)
                    } else {
                        detail = "Missing fix from " + branches.sorted().joined(separator: ", ")
                    }
                }
                result[name] = DebugBrowserStatus(
                    status: state.status?.rawValue ?? "", threads: threads[name, default: [:]],
                    light: state.seen.contains("light"), dark: state.seen.contains("dark"), detail: detail)
            }
            return result
        }
    }

    @Observable
    final class DebugReviewBoard {
        let browser = DebugBrowser()
        let store: DebugNoteStore?
        let version: DebugNoteVersion?
        private(set) var notes = DebugNotes()
        // A shared thread keeps its unsent reply when the picker switches states or filters.
        struct ReplyDraft {
            var text = ""
            var error: String?

            var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        var replyDrafts: [UUID: ReplyDraft] = [:]
        var hasUnsentReplies: Bool { replyDrafts.values.contains { !$0.isEmpty } }
        // A thread can disappear here or in another picker. Undo reattaches its draft by ID.
        var detachedReplies: [UUID] {
            guard !replyDrafts.isEmpty else { return [] }
            let existing = Set(notes.comments.map(\.id))
            return replyDrafts.compactMap { id, draft in
                !draft.isEmpty && !existing.contains(id) ? id : nil
            }.sorted { $0.uuidString < $1.uuidString }
        }
        var issue: String?
        private var readIssue: String?
        var readable: Bool { readIssue == nil }
        var thisBranchOnly = false
        @ObservationIgnored weak var picker: NSWindow?
        // An already-built version is immutable. Retain its last ancestry check if Git
        // is temporarily unavailable at launch. Never reuse it for another build.
        private let evidenceFile: URL?
        private var included = Set<String>()

        init(root: URL?, build: DebugBuild?) {
            store = root.map(DebugNoteStore.init)
            version = build.map { DebugNoteVersion(branch: $0.branch, inputs: $0.inputs) }
            if let root, let id = build?.id, id.count == 32, id.allSatisfy(\.isHexDigit) {
                let file = root.appending(path: "Versions/\(id)/included-v1.json")
                evidenceFile = file
                if let data = try? Data(contentsOf: file),
                    let commits = try? JSONDecoder().decode(Set<String>.self, from: data)
                {
                    included = commits
                }
            } else {
                evidenceFile = nil
            }
            browser.onStatus = { [weak self] names, value, hidden in
                self?.change(names: Set(names), value: value, hidden: hidden)
            }
        }

        func refresh(included commits: [String]? = nil) {
            guard let store, let version else { return }
            do {
                let updated = try store.load()
                if let readIssue {
                    if issue == readIssue { issue = nil }
                    self.readIssue = nil
                }
                let evidence = commits.map { included.union($0) } ?? included
                guard updated != notes || evidence != included else { return }
                if evidence != included, let evidenceFile {
                    try? FileManager.default.createDirectory(
                        at: evidenceFile.deletingLastPathComponent(),
                        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try? JSONEncoder().encode(evidence).write(to: evidenceFile, options: .atomic)
                }
                included = evidence
                notes = updated
                let flagged = notes.states.compactMap { $0.value.status == nil ? nil : $0.key }
                browser.orphanNames = Set(notes.comments.flatMap(\.names)).union(flagged).sorted()
                browser.rows = notes.browserRows(current: version, included: evidence)
            } catch {
                if readIssue != error.localizedDescription {
                    readIssue = error.localizedDescription
                    issue = readIssue
                }
            }
        }

        func confirmLeavingReplies() -> Bool {
            guard hasUnsentReplies else { return true }
            var discard = false
            NSApp.activate()
            NoDefaultConfirmationContent(
                title: "Discard Unsent Replies?",
                message: "Unsent replies will be lost when you quit or switch versions.",
                choices: [.init(title: "Discard Replies") { discard = true }],
                cancelTitle: "Keep Editing"
            ).runModal()
            if !discard { picker?.makeKeyAndOrderFront(nil) }
            return discard
        }

        func saveReply(to id: UUID) {
            guard let store, let draft = replyDrafts[id], !draft.isEmpty else { return }
            let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                try store.reply(id: id, text: DebugNoteReply.designerPrefix + text)
                replyDrafts[id] = nil
                refresh()
            } catch {
                replyDrafts[id]?.error = error.localizedDescription
            }
        }

        func seen(_ name: String, theme: String) {
            guard let store, version != nil, notes.states[name]?.seen.contains(theme) != true else { return }
            do {
                try store.seen(name, theme: theme)
                refresh()
            } catch { issue = error.localizedDescription }
        }

        private func change(names: Set<String>, value: String, hidden: Bool) {
            guard let version, let store, let picker else {
                issue = "Open a version from the branch menu to set a status."
                return
            }
            let status = DebugNoteStatus(rawValue: value)
            guard !names.isEmpty, status != nil || value == "clear" else { return }
            let snapshot = notes
            picker.makeKeyAndOrderFront(nil)
            do {
                if hidden {
                    let alert = NSAlert()
                    alert.messageText = "Change All \(names.count) States?"
                    alert.informativeText = "This includes states hidden by the filter."
                    alert.addButton(withTitle: "Change All")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                let elsewhere = names.filter { browser.rows[$0]?.detail != nil }
                let recheck = names.count == 1 && !elsewhere.isEmpty
                if status == .ready, recheck {
                    let alert = NSAlert()
                    alert.messageText = "Mark Ready in This Version?"
                    alert.informativeText = "This build is missing earlier changes. Use it as the version to check?"
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Mark Ready")
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                }
                if status == .settled, recheck || elsewhere.contains(where: { snapshot.states[$0]?.status != .settled })
                {
                    let alert = NSAlert()
                    alert.messageText = "Settle in This Version?"
                    alert.informativeText =
                        "This build doesn’t include all the changes. Only settle work you’ve checked here."
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Settle Anyway")
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                }
                let change: DebugNoteUndo
                do {
                    change = try store.setStatus(
                        status, names: names, version: version, expected: snapshot, recheck: recheck)
                } catch DebugNoteError.confirm(let count) {
                    let alert = NSAlert()
                    alert.messageText = names.count == 1 ? "Settle This State?" : "Settle \(names.count) States?"
                    alert.informativeText =
                        names.count == 1
                        ? "This state has open comments." : DebugNoteError.confirm(count).localizedDescription
                    alert.addButton(withTitle: "Settle")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                    change = try store.setStatus(
                        status, names: names, version: version, expected: snapshot, confirmed: true, recheck: recheck)
                }
                register(change)
            } catch { issue = error.localizedDescription }
            refresh()
        }

        private func register(_ change: DebugNoteUndo) {
            guard !change.isEmpty, let manager = picker?.undoManager else { return }
            manager.registerUndo(withTarget: self) { board in
                do {
                    if let reverse = try board.store?.undo(change) { board.register(reverse) }
                } catch { board.issue = error.localizedDescription }
                board.refresh()
            }
            manager.setActionName("Status Change")
        }
    }
#endif
