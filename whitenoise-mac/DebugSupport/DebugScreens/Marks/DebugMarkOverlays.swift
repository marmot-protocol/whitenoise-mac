// coverage:ignore-file
#if DEBUG
    import AppKit

    /// Each surface has its own window. Inactive surfaces pass through even title-bar and resize clicks.
    @MainActor
    final class DebugMarkOverlays {
        private weak var root: NSWindow?
        private var panels: [Int: DebugMarkPanel] = [:]
        private var action: Action?
        private var gesture: Gesture?
        private var submitted = false

        private struct Action {
            let tool: DebugMarkTool
            let begin: (NSWindow) -> Void
            let finish: (NSWindow, DebugMarkTool, CGRect, String) -> Void
            let cancel: () -> Void
        }

        private struct Gesture {
            let action: Action
            let target: NSWindow
            let frame: CGRect
            let start: CGPoint
            let pane: DebugMarkPanes
        }

        var excluded: Set<Int> { Set(panels.values.map(\.windowNumber)) }

        var isDrawing: Bool { gesture != nil }

        func contains(_ id: UUID) -> Bool {
            panels.values.contains { panel in panel.surface.items.contains { $0.id == id } }
        }

        func deselect() {
            for panel in panels.values { panel.surface.selected = nil }
        }

        func canvas(for window: NSWindow) -> DebugMarkCanvas? {
            guard let panel = panels[window.windowNumber], panel.parent === window else { return nil }
            return panel.surface
        }

        isolated deinit { clear() }

        static func suffix(for target: NSWindow, in root: NSWindow) -> String {
            var current = target
            var suffix = ""
            while current !== root {
                let sheet = current.sheetParent
                guard let parent = sheet ?? current.parent else { break }
                let isSheet = sheet != nil || parent.attachedSheet === current
                suffix = (isSheet ? "/Sheet" : "/Panel") + suffix
                current = parent
            }
            return suffix
        }

        func clear() {
            action = nil
            gesture = nil
            submitted = false
            root = nil
            for panel in panels.values { panel.remove() }
            panels.removeAll()
        }

        func update(
            root: NSWindow, marks: [DebugNote], tool: DebugMarkTool?, selected: UUID? = nil,
            begin: @escaping (NSWindow) -> Void,
            finish: @escaping (NSWindow, DebugMarkTool, CGRect, String) -> Void,
            cancel: @escaping () -> Void
        ) {
            if self.root !== root || action?.tool != tool { clear() }
            self.root = root
            action = tool.map { Action(tool: $0, begin: begin, finish: finish, cancel: cancel) }
            let layers = DebugWindowPicture.layers(of: root, excluding: excluded)
            var used: Set<Int> = []
            // A role with several transient children belongs to the frontmost one.
            var roles: Set<String> = []
            for target in layers.reversed() {
                let suffix = Self.suffix(for: target, in: root)
                let notes =
                    roles.insert(suffix).inserted
                    ? marks.filter { note in
                        note.mark != nil && note.window.drop(while: { $0 != "/" }) == suffix
                    } : []
                guard tool != nil || !notes.isEmpty else { continue }
                let id = target.windowNumber
                used.insert(id)
                if panels[id]?.parent !== target {
                    panels[id]?.remove()
                    panels[id] = DebugMarkPanel(target: target, owner: self)
                }
                panels[id]?.update(in: target, notes: notes, drawing: tool != nil)
                panels[id]?.surface.selected = selected
            }
            for id in panels.keys where !used.contains(id) {
                panels.removeValue(forKey: id)?.remove()
            }
        }

        fileprivate func start(at point: CGPoint) {
            guard let root, let action, gesture == nil, !submitted,
                let target = DebugWindowPicture.layers(of: root, excluding: excluded)
                    .last(where: { $0.frame.contains(point) })
            else { return }
            let frame = target.frame
            gesture = Gesture(
                action: action, target: target, frame: frame, start: local(point, in: frame),
                pane: DebugMarkPanes(target))
            action.begin(target)
            move(to: point, ending: false)
        }

        fileprivate func move(to point: CGPoint, ending: Bool) {
            guard let gesture else { return }
            let target = gesture.target
            guard target.isVisible, target.frame == gesture.frame, let panel = panels[target.windowNumber] else {
                cancel()
                return
            }
            let tool = gesture.action.tool
            let rect = tool.rect(
                from: gesture.start, to: local(point, in: gesture.frame), size: gesture.frame.size)
            panel.surface.preview = rect.map { DebugMarkGeometry(tool: tool, rect: $0, number: 0) }
            guard ending else { return }
            guard let rect else {
                cancel()
                return
            }
            self.gesture = nil
            submitted = true
            gesture.action.finish(target, tool, rect, gesture.pane.anchor(for: rect))
        }

        fileprivate func cancel() {
            let callback = action?.cancel
            clear()
            callback?()
        }

        private func local(_ point: CGPoint, in frame: CGRect) -> CGPoint {
            CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        }
    }

    private final class DebugMarkPanel: NSPanel {
        let surface = DebugMarkSurface()
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

        init(target: NSWindow, owner: DebugMarkOverlays) {
            super.init(
                contentRect: target.frame, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isMovable = false
            isExcludedFromWindowsMenu = true
            hidesOnDeactivate = false
            worksWhenModal = true
            animationBehavior = .none
            ignoresMouseEvents = true
            collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
            level = target.level
            surface.owner = owner
            contentView = surface
            target.addChildWindow(self, ordered: .above)
            // Keep a parent's marks behind its sheets and floating controls.
            order(.above, relativeTo: target.windowNumber)
        }

        func update(in target: NSWindow, notes: [DebugNote], drawing: Bool) {
            if frame != target.frame { setFrame(target.frame, display: true) }
            if surface.drawing != drawing {
                ignoresMouseEvents = !drawing
                surface.drawing = drawing
                invalidateCursorRects(for: surface)
            }
            guard !notes.isEmpty else {
                surface.items = []
                surface.marks = []
                return
            }
            let panes = DebugMarkPanes(target)
            surface.items = notes.compactMap { note in
                guard let mark = note.mark, let geometry = panes.live(mark, number: note.number) else { return nil }
                return DebugEditableMark(id: note.id, original: mark, geometry: geometry, panes: panes)
            }
            surface.marks = surface.items.map(\.geometry)
        }

        func remove() {
            surface.owner = nil
            parent?.removeChildWindow(self)
            orderOut(nil)
        }
    }

    private final class DebugMarkSurface: DebugMarkCanvas {
        weak var owner: DebugMarkOverlays?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { drawing && frame.contains(point) ? self : nil }

        override func resetCursorRects() {
            if drawing { addCursorRect(bounds, cursor: .crosshair) }
        }

        override func mouseDown(with event: NSEvent) {
            guard drawing, let window else { return }
            owner?.start(at: window.convertPoint(toScreen: event.locationInWindow))
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            owner?.move(to: window.convertPoint(toScreen: event.locationInWindow), ending: false)
        }

        override func mouseUp(with event: NSEvent) {
            guard let window else { return }
            owner?.move(to: window.convertPoint(toScreen: event.locationInWindow), ending: true)
        }

        override func cancelOperation(_ sender: Any?) { owner?.cancel() }
    }
#endif
