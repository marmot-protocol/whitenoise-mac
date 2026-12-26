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
        @ObservationIgnored private var writer: DebugDraftWriter?
        @ObservationIgnored private var input: Any?
        private var readIssue: String?
        private var readable: Bool { readIssue == nil }
        var busy: Bool { tool != nil || capturing || draft != nil }
        var canComment: Bool {
            available && readable && board.readable && draft == nil && !capturing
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
        @ObservationIgnored private weak var focusedPanel: NSWindow?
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
            recover()
        }

        private func recover() {
            do {
                draft = try board.store?.draft()
                if let readIssue, board.issue == readIssue { board.issue = nil }
                readIssue = nil
            } catch {
                if readIssue != error.localizedDescription {
                    readIssue = error.localizedDescription
                    board.issue = readIssue
                }
            }
        }

        func retryDraftIfNeeded() {
            guard !readable, board.readable, !busy else { return }
            recover()
        }

        isolated deinit {
            if let input { NSEvent.removeMonitor(input) }
        }

        private func monitorInput() {
            guard input == nil else { return }
            input = NSEvent.addLocalMonitorForEvents(matching: [
                .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseDragged,
                .leftMouseUp, .rightMouseUp, .otherMouseUp, .mouseMoved,
            ]) { [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown {
                    if event.keyCode == 53,
                        event.modifierFlags.intersection([.control, .command, .shift, .option]).isEmpty,
                        tool != nil || capturing
                    {
                        cancelTool()
                        return nil
                    }
                    if event.modifierFlags.contains([.control, .option, .command]),
                        let key = event.charactersIgnoringModifiers?.lowercased(),
                        ["1", "2", "3", "4", "n"].contains(key)
                    {
                        return event
                    }
                }
                if !busy, let root, let window = event.window,
                    transient != nil || caching != nil,
                    DebugWindowPicture.layers(of: root, excluding: overlays.excluded).contains(window)
                {
                    // Crossing the window on the way to a tool must not erase the only
                    // picture of a popover. Replace it once the pointer comes to rest.
                    invalidatePanel(keepPicture: event.type == .mouseMoved)
                }
                return event
            }
        }

        private func invalidatePanel(keepPicture: Bool = false) {
            caching?.cancel()
            caching = nil
            cachedFrames = [:]
            guard !keepPicture else { return }
            transient = nil
            lastTransient = .distantPast
        }

        func sync(isActive: Bool = NSApp.isActive, _ current: @escaping () -> Fixture?) {
            fixture = current
            refresh(rememberPanels: isActive)
        }

        private func refresh(rememberPanels: Bool = false) {
            guard let (app, name, appearance) = fixture(), board.version != nil, board.store != nil else {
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
            monitorInput()
            guard pending == nil else { return }
            if let snapshot, transient?.windows[window.windowNumber] != window.frame {
                snapshot.orderOut(nil)
                cancelTool()
                board.issue = "The window moved. Choose the tool again."
            }
            if !busy && snapshot == nil && rememberPanels && readable && board.readable {
                rememberPanel(in: window, app: app)
            }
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
            if let input { NSEvent.removeMonitor(input) }
            input = nil
            root = nil
            focusedPanel = nil
            state = nil
        }

        func cancelTool() {
            invalidatePanel()
            pending?.picture.cancel()
            pending = nil
            tool = nil
            capturing = false
            snapshot?.orderOut(nil)
            snapshot = nil
            frozen = false
            overlays.clear()
        }

        func choose(_ choice: DebugMarkTool?, fromShortcut: Bool = false) {
            guard draft == nil, !capturing else { return }
            if choice == tool, tool != nil {
                cancelTool()
                return
            }
            refresh()
            guard let root, available, board.readable, readable else { return }
            // A different build can have recovered or created a draft since launch.
            recover()
            guard draft == nil, readable else { return }
            if choice != nil && !canDraw { return }
            if choice == nil, let name = state, !board.browser.selected.isEmpty,
                !board.browser.selected.contains(name)
            {
                board.issue = "Preview a selected state before adding a comment."
                return
            }
            caching?.cancel()
            caching = nil
            if snapshot == nil, let transient, Date().timeIntervalSince(lastTransient) < 1,
                transient.windows[root.windowNumber] == root.frame
            {
                // Only an in-window overlay that still has focus can refresh in place.
                // A floating filter starts closing on the shortcut while its parent stays key.
                let liveNote =
                    fromShortcut && choice == nil && transient.windows.count == 1 && root.isKeyWindow
                    && fixture().map { needsFocus(root, app: $0.app) } == true
                if !liveNote { freeze(transient) }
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
            latest.applyEdits(from: edit)
            draft = latest
            let active = writer ?? DebugDraftWriter(store: store)
            writer = active
            active.submit(latest) { [weak self, weak active] result in
                guard let self, let active, writer === active else { return }
                do {
                    draft = try result.get()
                    draftError = nil
                } catch { draftError = error.localizedDescription }
            }
        }

        /// Wait only at an explicit save, discard or exit. The editor always holds the latest text.
        func finishWriting() throws {
            guard let writer, let latest = draft else { return }
            do {
                if let saved = try writer.flush() { draft = saved }
            } catch {
                // Retry with our own last revision. This recovers a temporary disk failure
                // without adopting another process’s edits.
                writer.submit(latest) { _ in }
                if let saved = try writer.flush() { draft = saved }
            }
        }

        func mayQuit() -> Bool {
            do {
                try finishWriting()
                return true
            } catch {
                draftError = error.localizedDescription
                board.picker?.makeKeyAndOrderFront(nil)
                let alert = NSAlert()
                alert.messageText = "Your comment hasn’t been saved."
                alert.informativeText = "Copy your text before quitting. " + error.localizedDescription
                alert.addButton(withTitle: "Keep Editing")
                alert.addButton(withTitle: "Quit Without Saving")
                return alert.runModal() == .alertSecondButtonReturn
            }
        }

        func publish() {
            guard let store = board.store else { return }
            do {
                try finishWriting()
                guard let draft else { return }
                _ = try store.publish(draft)
                endEditing()
                board.refresh()
            } catch { draftError = error.localizedDescription }
        }

        private func endEditing() {
            writer = nil
            draft = nil
            draftError = nil
            board.browser.focusList()
        }

        func discard() {
            guard let draft else { return }
            if !draft.text.isEmpty || !draft.images.isEmpty || draft.mark != nil || draftError != nil {
                let alert = NSAlert()
                alert.messageText = "Discard this comment?"
                alert.informativeText = "Your unsaved changes will be lost."
                alert.addButton(withTitle: "Keep Editing")
                alert.addButton(withTitle: "Discard")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            guard let store = board.store else {
                endEditing()
                return
            }
            do {
                try finishWriting()
                if let saved = self.draft { try store.discardDraft(saved) }
                endEditing()
            } catch {
                endEditing()
                board.issue = "Couldn’t remove the saved draft. " + error.localizedDescription
            }
        }

        // Some floating controls close on any click outside them. Keep their own window
        // tree in memory while visible and briefly across the click that arms a tool.
        private func needsFocus(_ window: NSWindow, app: DebugApp) -> Bool {
            WindowEscapeKeyMonitor.hasTransientOverlay(in: window)
                || (app.window === window && app.session.accountScope?.globalMessageSearch.isFieldFocused == true)
        }

        private func rememberPanel(in window: NSWindow, app: DebugApp) {
            let excluded = overlays.excluded
            let layers = DebugWindowPicture.layers(of: window, excluding: excluded)
            guard layers.allSatisfy({ $0.alphaValue >= 0.99 }) else { return }
            // The filter unregisters before its window animates closed. Don't mistake
            // that same child for a new panel, even if the pointer moved during closing.
            let focused = needsFocus(window, app: app)
            let child = layers.dropFirst().first { $0.sheetParent == nil }
            if focused || child == nil { focusedPanel = child }
            guard focused || (child != nil && child !== focusedPanel) else {
                if Date().timeIntervalSince(lastTransient) >= 1 {
                    transient = nil
                    cachedFrames = [:]
                }
                return
            }
            lastTransient = Date()
            let frames = Dictionary(uniqueKeysWithValues: layers.map { ($0.windowNumber, $0.frame) })
            guard caching == nil, frames != cachedFrames else { return }
            caching = Task {
                // Take an early picture, then replace it after the opening animation
                // and any delayed results. Static panels never run a continuous capture loop.
                for delay in [0, 420, 1200] {
                    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                    guard !Task.isCancelled else { return }
                    let current = DebugWindowPicture.layers(of: window, excluding: excluded)
                    guard current == layers, current.allSatisfy({ $0.alphaValue >= 0.99 }),
                        needsFocus(window, app: app) == focused
                    else { break }
                    let picture = try? await DebugWindowPicture.capture(window, excluding: excluded)
                    guard !Task.isCancelled else { return }
                    if let picture, picture.windows == frames,
                        needsFocus(window, app: app) == focused
                    {
                        transient = picture
                        cachedFrames = picture.windows
                    }
                }
                caching = nil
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
