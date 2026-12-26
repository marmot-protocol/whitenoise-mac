// coverage:ignore-file
#if DEBUG
    import AppKit
    import Observation

    /// A draft owns the captured state and selection, even if another process updates the notes.
    @Observable
    final class DebugAnnotationSession {
        let board: DebugReviewBoard
        private(set) var draft: DebugNoteDraft?
        private(set) var tool: DebugMarkTool?
        private(set) var capturing = false
        private(set) var frozen = false
        private(set) var available = false
        private(set) var role = "Main"
        private(set) var windows: [String] = []
        private var chosenWindow: String?

        func chooseWindow(_ title: String) {
            guard !busy, windows.contains(title) else { return }
            chosenWindow = title
            refresh()
        }
        private(set) var draftError: String?
        var busy: Bool { tool != nil || capturing || draft != nil }
        var canComment: Bool {
            available && draft == nil && !capturing
                && (board.browser.selected.isEmpty || state.map(board.browser.selected.contains) == true)
        }
        var canDraw: Bool { canComment && board.browser.selected.count < 2 }
        typealias Fixture = (app: DebugApp, name: String, theme: String)
        @ObservationIgnored private var fixture: () -> Fixture? = { nil }
        @ObservationIgnored private weak var root: NSWindow?
        @ObservationIgnored private var state: String?
        @ObservationIgnored private var theme = ""
        @ObservationIgnored private var overlays = DebugMarkOverlays()
        @ObservationIgnored private var pending: Pending?
        @ObservationIgnored private var snapshot: NSPanel?
        @ObservationIgnored private var transient: DebugWindowPicture?
        @ObservationIgnored private var lastPicture = Date.distantPast
        @ObservationIgnored private var lastTransient = Date.distantPast
        @ObservationIgnored private var caching: Task<Void, Never>?
        @ObservationIgnored private var cachedFrames: [Int: CGRect] = [:]

        private struct Pending {
            let target: NSWindow
            let picture: Task<DebugWindowPicture, Error>
            let names: [String]
            let captured: String
            let theme: String
            let role: String
        }

        init(board: DebugReviewBoard) {
            self.board = board
            do { draft = try board.store?.draft() } catch { board.issue = error.localizedDescription }
        }

        func sync(_ current: @escaping () -> Fixture?) {
            fixture = current
            refresh()
        }

        private func refresh() {
            guard let (app, name, appearance) = fixture(), board.version != nil else {
                detach()
                return
            }
            let windows = [
                ("Settings", app.settingsWindow), ("Media & Files", app.mediaLibraryWindow),
                ("Main", app.window),
            ]
            let candidates = windows.compactMap { role, window -> (String, NSWindow)? in
                guard let window, window.isVisible, !window.isMiniaturized, window.alphaValue > 0 else { return nil }
                return (role, window)
            }
            // Window order can put the main conversation ahead of the chosen fixture.
            // Prefer its auxiliary window and let the designer pick another visible window.
            let titles = candidates.map { $0.0 }
            if state != name || self.windows != titles {
                chosenWindow = nil
                self.windows = titles
            }
            guard let (role, window) = candidates.first(where: { $0.0 == chosenWindow }) ?? candidates.first else {
                detach()
                return
            }
            if root !== window || state != name || theme != appearance {
                detach()
                root = window
                state = name
                theme = appearance
                self.role = role
            }
            if !available { available = true }
            guard pending == nil else { return }
            if let snapshot, transient?.windows[window.windowNumber] != window.frame {
                snapshot.orderOut(nil)
                cancelTool()
                board.issue = "The window moved. Choose the tool again."
            }
            if !busy && NSApp.isActive { rememberPanel(in: window) }
            let history = board.notes.history(
                for: name, theme: theme, branch: board.thisBranchOnly ? board.version?.branch : nil)
            var marks = history.shown.filter {
                $0.mark != nil && $0.targets[name]?.status != .closed
                    && ($0.window == role || $0.window.hasPrefix(role + "/"))
            }
            if let draft, draft.captured == name, draft.version == board.version, draft.theme == theme,
                draft.mark != nil, draft.window == role || draft.window.hasPrefix(role + "/")
            {
                marks.append(draft.note)
            }
            overlays.update(
                root: snapshot ?? window, marks: snapshot == nil ? marks : [], tool: tool,
                begin: { [weak self] in self?.begin(on: $0) },
                finish: { [weak self] in self?.finish(on: $0, tool: $1, rect: $2, pane: $3) },
                cancel: { [weak self] in self?.cancelTool() })
        }

        func detach() {
            if available { available = false }
            guard root != nil || state != nil || busy && draft == nil else { return }
            cancelTool()
            overlays.clear()
            caching?.cancel()
            caching = nil
            cachedFrames = [:]
            transient = nil
            lastTransient = .distantPast
            root = nil
            state = nil
        }

        func cancelTool() {
            pending?.picture.cancel()
            pending = nil
            tool = nil
            capturing = false
            snapshot?.orderOut(nil)
            snapshot = nil
            frozen = false
            overlays.clear()
        }

        func choose(_ choice: DebugMarkTool?) {
            guard draft == nil, !capturing else { return }
            if choice == tool, tool != nil {
                cancelTool()
                return
            }
            refresh()
            guard let root, available else { return }
            if choice != nil && !canDraw { return }
            if choice == nil, let name = state, !board.browser.selected.isEmpty,
                !board.browser.selected.contains(name)
            {
                board.issue = "Preview a selected state before adding a comment."
                return
            }
            if snapshot == nil, let transient, Date().timeIntervalSince(lastTransient) < 1,
                Date().timeIntervalSince(lastPicture) < 1.5,
                transient.windows[root.windowNumber] == root.frame
            {
                freeze(transient)
            }
            tool = choice
            refresh()
            if choice == nil {
                var target: NSWindow = snapshot ?? root
                while let sheet = target.attachedSheet { target = sheet }
                begin(on: target)
                finish(on: target, tool: nil, rect: .zero, pane: "window")
            }
        }

        private func begin(on target: NSWindow) {
            guard let root, let state, pending == nil, let current = fixture(), current.name == state,
                current.theme == theme
            else { return }
            let names: Set<String> = tool == nil ? board.browser.selected : [state]
            let selected = names.count <= 1 ? [state] : board.browser.ordered.filter(names.contains)
            guard selected.contains(state), selected.count == max(1, names.count) else {
                board.issue = "Check the selected states and try again."
                cancelTool()
                return
            }
            let excluded = overlays.excluded
            let capturedPanel = snapshot != nil ? transient : nil
            let picture = Task {
                if let capturedPanel { return capturedPanel }
                return try await DebugWindowPicture.capture(root, excluding: excluded)
            }
            let suffix = snapshot == nil ? DebugMarkOverlays.suffix(for: target, in: root) : "/Panel snapshot"
            pending = Pending(
                target: target, picture: picture, names: selected, captured: state, theme: theme,
                role: role + suffix)
            capturing = true
        }

        private func finish(on target: NSWindow, tool: DebugMarkTool?, rect: CGRect, pane: String) {
            guard let request = pending, request.target === target, let version = board.version else { return }
            Task {
                do {
                    let picture = try await request.picture.value
                    guard !request.picture.isCancelled else { return }
                    guard let current = fixture(), current.name == request.captured, current.theme == request.theme,
                        let frame = snapshot?.frame ?? picture.windows[target.windowNumber], frame == target.frame
                    else { throw DebugWindowPicture.Failure.changed }
                    let mark = tool.map {
                        DebugNoteMark(
                            tool: $0.rawValue, rect: rect, targetRect: picture.unitRect(frame),
                            originalSize: frame.size, pane: pane)
                    }
                    let draft = DebugNoteDraft(
                        names: request.names, captured: request.captured, version: version,
                        window: request.role, theme: request.theme, mark: mark, picture: picture.png)
                    cancelTool()
                    self.draft = draft
                    update(draft)
                    board.picker?.makeKeyAndOrderFront(nil)
                } catch {
                    guard !request.picture.isCancelled else { return }
                    cancelTool()
                    board.issue = "Couldn’t take the picture. \(error.localizedDescription)"
                }
            }
        }

        func update(_ edit: DebugNoteDraft) {
            guard var latest = draft, latest.id == edit.id, let store = board.store else { return }
            latest.text = edit.text
            latest.scope = edit.scope
            if latest.images != edit.images { latest.images = edit.images }
            do {
                draft = try store.saveDraft(latest)
                draftError = nil
            } catch {
                draft = latest
                draftError = error.localizedDescription
            }
        }

        func publish() {
            guard let draft, let store = board.store else { return }
            do {
                _ = try store.publish(draft)
                self.draft = nil
                draftError = nil
                board.refresh()
            } catch { draftError = error.localizedDescription }
        }

        func discard() {
            guard let draft, let store = board.store else { return }
            if !draft.text.isEmpty || !draft.images.isEmpty || draft.mark != nil {
                let alert = NSAlert()
                alert.messageText = "Discard this comment?"
                alert.informativeText = "The draft and its pictures will be removed."
                alert.addButton(withTitle: "Keep Editing")
                alert.addButton(withTitle: "Discard")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            do {
                do {
                    try store.discardDraft(draft)
                    self.draft = nil
                } catch DebugNoteError.changed {
                    self.draft = try store.draft()
                    board.issue = "Another window changed this draft. Showing the latest saved version."
                }
                draftError = nil
            } catch { draftError = error.localizedDescription }
        }

        // Some floating controls close on any click outside them. Keep their own window
        // tree in memory while visible and briefly across the click that arms a tool.
        private func rememberPanel(in window: NSWindow) {
            let excluded = overlays.excluded
            let layers = DebugWindowPicture.layers(of: window, excluding: excluded)
            guard layers.dropFirst().contains(where: { $0.sheetParent == nil }) else {
                if Date().timeIntervalSince(lastTransient) >= 1 {
                    transient = nil
                    cachedFrames = [:]
                }
                return
            }
            lastTransient = Date()
            let frames = Dictionary(uniqueKeysWithValues: layers.map { ($0.windowNumber, $0.frame) })
            guard caching == nil, frames != cachedFrames || Date().timeIntervalSince(lastPicture) > 0.5 else { return }
            caching = Task {
                let picture = try? await DebugWindowPicture.capture(window, excluding: excluded)
                guard !Task.isCancelled else { return }
                caching = nil
                if let picture {
                    lastPicture = Date()
                    transient = picture
                    cachedFrames = picture.windows
                }
            }
        }

        private func freeze(_ picture: DebugWindowPicture) {
            guard let image = NSImage(data: picture.png) else { return }
            let panel = NSPanel(
                contentRect: picture.frame, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            let view = NSImageView(frame: CGRect(origin: .zero, size: picture.frame.size))
            view.image = image
            view.imageScaling = .scaleAxesIndependently
            panel.contentView = view
            panel.orderFront(nil)
            snapshot = panel
            frozen = true
        }
    }

    extension DebugWindowPicture {
        func unitRect(_ target: CGRect) -> CGRect {
            CGRect(
                x: (target.minX - frame.minX) / frame.width, y: (frame.maxY - target.maxY) / frame.height,
                width: target.width / frame.width, height: target.height / frame.height)
        }
    }
#endif
