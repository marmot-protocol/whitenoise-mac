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
        @ObservationIgnored weak var pictureCanvas: DebugMarkCanvas?
        @ObservationIgnored private var drag: (canvas: DebugMarkCanvas, edit: DebugMarkEdit, frame: CGRect)?
        @ObservationIgnored private var finishingCancelledDrag = false
        @ObservationIgnored private var hoverCursor: NSCursor?
        @ObservationIgnored private var draftActions = NSObject()
        private(set) var selected: UUID?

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
                if draft != nil { cancelTool() }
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
            setCursor(nil)
        }

        func monitorInput() {
            guard input == nil else { return }
            input = NSEvent.addLocalMonitorForEvents(matching: [
                .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseDragged,
                .leftMouseUp, .rightMouseUp, .otherMouseUp, .mouseMoved, .cursorUpdate,
            ]) { [weak self] event in
                if self?.handle(event) == true { return nil }
                return event
            }
        }

        /// The transparent windows stay click-through. Only consume a press on ink, and
        /// the rest of that particular drag, before the underlying control can act on it.
        func handle(_ event: NSEvent) -> Bool {
            guard NSApp.modalWindow == nil else { return false }
            if event.type == .keyDown, handleKey(event) { return true }
            if event.type == .leftMouseDragged || event.type == .leftMouseUp {
                if finishingCancelledDrag {
                    if event.type == .leftMouseUp { finishingCancelledDrag = false }
                    return true
                }
                if let drag {
                    let canvas = drag.canvas
                    let edit = drag.edit
                    guard let window = event.window, let panel = canvas.window, panel.isVisible,
                        panel.frame == drag.frame, canvas.bounds == edit.bounds,
                        canvas.items.contains(edit.item)
                    else {
                        endDrag()
                        return true
                    }
                    let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
                    let point = canvas.convert(panel.convertPoint(fromScreen: screenPoint), from: nil)
                    let rect = edit.rect(at: point)
                    if event.type == .leftMouseDragged {
                        canvas.adjustment = edit.item.display(rect)
                        setCursor(edit.cursor == .openHand ? .closedHand : edit.cursor)
                    } else {
                        endDrag()
                        if rect != edit.item.geometry.rect {
                            adjust(edit.item.id, from: edit.item.original, to: edit.item.adjusted(rect))
                        } else {
                            // A click selects the mark for Delete. A drag leaves typing alone.
                            focusMark()
                        }
                    }
                    return true
                }
            }
            let press = event.type == .leftMouseDown
            let hover = event.type == .mouseMoved || event.type == .cursorUpdate
            if press { finishingCancelledDrag = false }
            if press || hover, drag == nil, tool == nil, !capturing {
                if let window = event.window,
                    let canvas = pictureCanvas?.window === window ? pictureCanvas : overlays.canvas(for: window),
                    let panel = canvas.window,
                    let edit = canvas.hit(
                        at: canvas.convert(
                            panel.convertPoint(fromScreen: window.convertPoint(toScreen: event.locationInWindow)),
                            from: nil)),
                    draft == nil || draft?.id == edit.item.id
                {
                    setCursor(edit.cursor)
                    if press {
                        selected = edit.item.id
                        canvas.selected = selected
                        drag = (canvas, edit, panel.frame)
                        if board.picker?.isKeyWindow != true || !(board.picker?.firstResponder is DebugCommentTextView)
                        {
                            focusMark()
                        }
                    }
                    return true
                }
                setCursor(nil)
                if press, selected != nil { deselect() }
            }
            if !busy, let root, let window = event.window,
                transient != nil || caching != nil, event.type != .cursorUpdate,
                DebugWindowPicture.layers(of: root, excluding: overlays.excluded).contains(window)
            {
                invalidatePanel(keepPicture: event.type == .mouseMoved)
            }
            return false
        }

        private func focusMark() {
            board.picker?.makeKey()
            board.picker?.makeFirstResponder(nil)
        }

        private func setCursor(_ cursor: NSCursor?) {
            guard hoverCursor != cursor else { return }
            if hoverCursor != nil { NSCursor.pop() }
            hoverCursor = cursor
            cursor?.push()
        }

        private func endDrag() {
            drag?.canvas.adjustment = nil
            drag = nil
            setCursor(nil)
        }

        private func deselect() {
            selected = nil
            pictureCanvas?.selected = nil
            overlays.deselect()
        }

        private func handleKey(_ event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
            let window = event.window ?? NSApp.keyWindow
            // While a comment is open the live window still owns its own commands,
            // including Show in Chat (⌘Return) and Escape to close a viewer.
            if draft != nil, drag == nil, !finishingCancelledDrag,
                window !== board.picker, window !== pictureCanvas?.window
            {
                return false
            }
            let responder = window?.firstResponder
            let text = responder as? NSTextView
            let typing =
                text?.isEditable == true || responder is NSTextField
                || (text == nil && responder is NSTextInputClient)
            if event.keyCode == 53, flags.isEmpty {
                if finishingCancelledDrag { return true }
                if drag != nil {
                    finishingCancelledDrag = true
                    endDrag()
                } else if tool != nil || capturing {
                    finishingCancelledDrag = overlays.isDrawing
                    cancelTool()
                } else if selected != nil || text is DebugCommentTextView {
                    if text?.hasMarkedText() == true { return false }
                    deselect()
                    if text is DebugCommentTextView { window?.makeFirstResponder(nil) }
                } else {
                    return false
                }
                return true
            }
            guard drag == nil, !capturing, let window,
                window === board.picker || window === pictureCanvas?.window
                    || root.map({ DebugWindowPicture.layers(of: $0, excluding: overlays.excluded).contains(window) })
                        == true
            else { return false }
            if flags == .command, event.keyCode == 36 || event.keyCode == 76, draft != nil {
                guard text?.hasMarkedText() != true else { return false }
                if let draft, !draft.picture.isEmpty, !draft.images.contains(where: \.isEmpty),
                    !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty
                {
                    publish()
                }
                return true
            }
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "z", flags == .command || flags == [.command, .shift], let undo = board.picker?.undoManager {
                let redo = flags.contains(.shift)
                // Undoing Delete brings back the draft and focuses its fresh editor.
                // Redo can still delete it again until the designer starts typing.
                if typing {
                    guard redo, let editor = text as? DebugCommentTextView, !editor.hasMarkedText(),
                        editor.undoManager?.canUndo == false, editor.undoManager?.canRedo == false
                    else { return false }
                }
                guard redo ? undo.canRedo : undo.canUndo else { return false }
                if redo { undo.redo() } else { undo.undo() }
                return true
            }
            guard !typing, flags.isEmpty, !event.isARepeat else { return false }
            if event.keyCode == 51 || event.keyCode == 117, let selected {
                // The picture loses its canvas on deletion. Keep Undo in reach.
                if window === pictureCanvas?.window { focusMark() }
                if selected == draft?.id {
                    discard()
                } else if let note = board.notes.comments.first(where: { $0.id == selected }) {
                    delete(note)
                }
                return true
            }
            guard let key, available else { return false }
            if key == "c", canComment {
                choose(nil, fromShortcut: true)
                return true
            }
            guard canDraw, let choice = DebugMarkTool.allCases.first(where: { $0.shortcut == key }) else {
                return false
            }
            choose(choice, fromShortcut: true)
            return true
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
                root: snapshot ?? window, marks: snapshot == nil ? marks : [], tool: tool, selected: selected,
                begin: { [weak self] in self?.begin(on: $0) },
                finish: { [weak self] in self?.finish(on: $0, tool: $1, rect: $2, pane: $3) },
                cancel: { [weak self] in self?.cancelTool() })
            if let selected, !overlays.contains(selected),
                !(pictureCanvas?.window?.isVisible == true && pictureCanvas?.items.first?.id == selected)
            {
                deselect()
            }
        }

        func detach() {
            if available { available = false }
            guard root != nil || state != nil || busy && draft == nil else { return }
            cancelTool()
            endDrag()
            deselect()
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
            deselect()
            setCursor(nil)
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
            if choice != nil { focusMark() }
            refresh()
            if choice == nil {
                var target: NSWindow = snapshot ?? root
                while let sheet = target.attachedSheet { target = sheet }
                begin(on: target)
                finish(on: target, tool: nil, rect: .zero, pane: "window")
            }
        }

        private func begin(on target: NSWindow) {
            guard draft == nil, let root, let state, pending == nil, let current = fixture(), current.name == state,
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
                    selected = mark == nil ? nil : draft.id
                    update(draft)
                    refresh()
                    board.picker?.makeKeyAndOrderFront(nil)
                    registerDiscard(draft.id, title: "Add Comment")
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
                guard let self, let active, writer === active, draft?.id == edit.id else { return }
                do {
                    draft = try result.get()
                    draftError = nil
                } catch { draftError = error.localizedDescription }
            }
        }

        /// Wait only at an explicit save, discard or exit. The editor always holds the latest text.
        func finishWriting() throws {
            guard let writer, let latest = draft else { return }
            let result: DebugNoteDraft?
            do {
                result = try writer.flush()
            } catch {
                // Retry with our own last revision. This recovers a temporary disk failure
                // without adopting another process’s edits.
                writer.submit(latest) { _ in }
                result = try writer.flush()
            }
            guard let result, result.id == latest.id else { throw DebugNoteError.changed }
            draft = result
        }

        func mayQuit() -> Bool {
            guard board.confirmLeavingReplies() else { return false }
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
                let result = try store.publishWithUndo(draft)
                board.picker?.undoManager?.removeAllActions(withTarget: draftActions)
                endEditing()
                if let undo = result.undo { register(undo, title: "Add Comment") }
                board.refresh()
                refresh()
            } catch { draftError = error.localizedDescription }
        }

        private func endEditing() {
            deselect()
            writer = nil
            draft = nil
            draftError = nil
            board.browser.focusList()
        }

        private func registerDiscard(_ id: UUID, title: String) {
            guard let manager = board.picker?.undoManager else { return }
            manager.registerUndo(withTarget: draftActions) { [weak self] _ in
                if self?.draft?.id == id { self?.discard(title: title) }
            }
            manager.setActionName(title)
        }

        func discard() {
            discard(title: "Delete Comment")
        }

        private func discard(title: String) {
            guard let store = board.store else { return }
            do {
                try finishWriting()
                guard let saved = draft else { return }
                try store.discardDraft(saved)
                endEditing()
                // Publishing a later draft must not erase the undo history of this one.
                let actions = draftActions
                draftActions = NSObject()
                let manager = board.picker?.undoManager
                manager?.registerUndo(withTarget: self) { session in
                    session.restoreDraft(saved, actions: actions, title: title)
                }
                manager?.setActionName(title)
                refresh()
            } catch { draftError = error.localizedDescription }
        }

        private func restoreDraft(_ saved: DebugNoteDraft, actions: NSObject, title: String) {
            guard let store = board.store, draft == nil else { return }
            do {
                draft = try store.restoreDraft(saved)
                cancelTool()
                draftActions = actions
                selected = saved.mark == nil ? nil : saved.id
                registerDiscard(saved.id, title: title)
                refresh()
            } catch { board.issue = error.localizedDescription }
        }

        func delete(_ note: DebugNote) {
            guard draft == nil else { return }
            perform(.remove(note, nil), title: "Delete Comment")
        }

        func adjust(_ id: UUID, from: DebugNoteMark, to: DebugNoteMark) {
            guard from != to else { return }
            if var edit = draft, edit.id == id {
                guard edit.mark == from else { return }
                edit.note.mark = to
                draft = edit
                update(edit)
                let manager = board.picker?.undoManager
                manager?.registerUndo(withTarget: draftActions) { [weak self] _ in self?.adjust(id, from: to, to: from)
                }
                manager?.setActionName("Adjust Mark")
                refresh()
            } else {
                perform(.move(id, from: from, to: to), title: "Adjust Mark")
            }
        }

        private func perform(_ change: DebugCommentChange, title: String) {
            guard let store = board.store else { return }
            do {
                let reverse = try store.apply(change)
                register(reverse, title: title)
                if case .remove = change { deselect() }
            } catch { board.issue = error.localizedDescription }
            board.refresh()
            refresh()
        }

        private func register(_ change: DebugCommentChange, title: String) {
            guard let manager = board.picker?.undoManager else { return }
            manager.registerUndo(withTarget: self) { session in session.perform(change, title: title) }
            manager.setActionName(title)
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
