// coverage:ignore-file
#if DEBUG
    import AppKit

    final class DebugStateOutline: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        typealias Node = DebugBrowserNode
        private weak var browser: DebugBrowser?
        private var groups: [Node] = []
        private var areas: Set<String> = []
        private var search = ""
        private var filterRequest: UUID?
        private var revealRequest: UUID?
        private var expansion: [Node.ID: Bool] = [:]
        private var filteredExpansion: [Node.ID: Bool] = [:]
        private var updating = false
        private weak var focusRequestedIn: NSWindow?

        private func setExpansion(_ id: Node.ID, to value: Bool) {
            if browser?.filtering == true {
                filteredExpansion[id] = value
            } else {
                expansion[id] = value
            }
        }

        func configure() {
            let column = NSTableColumn(identifier: .init("state"))
            column.resizingMask = .autoresizingMask
            addTableColumn(column)
            outlineTableColumn = column
            headerView = nil
            columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            autoresizingMask = [.width]
            style = .inset
            backgroundColor = .clear
            indentationPerLevel = 12
            rowHeight = 24
            allowsMultipleSelection = true
            allowsEmptySelection = true
            allowsColumnReordering = false
            focusRingType = .none
            delegate = self
            dataSource = self
        }

        func update(_ browser: DebugBrowser) {
            updating = true
            defer { updating = false }
            self.browser = browser
            browser.outline = self
            let content = browser.groups
            let filtering = filterRequest != browser.filterRequest
            let reset = areas != browser.selectedAreas || search != browser.search
            let cleared = filtering && (!browser.filtering || (!search.isEmpty && browser.search.isEmpty))
            let returning =
                filtering
                && browser.active.map { name in
                    !groups.contains { $0.shown.contains(name) }
                } == true
            let reveal =
                revealRequest != browser.revealRequest || cleared || returning
                || (filtering && areas != browser.selectedAreas)
            if reset || filtering || content.first !== groups.first {
                let anchors = reset ? [] : scrollAnchors()
                let previousOrigin = visibleRect.origin
                if filtering {
                    filteredExpansion.removeAll()
                    // A search can select rows in several previously folded screens.
                    // Keep every target of the shared comment visible in the status menu too.
                    for group in content where !browser.selected.isDisjoint(with: group.shown) {
                        setExpansion(group.id, to: true)
                        for child in group.children where !browser.selected.isDisjoint(with: child.shown) {
                            setExpansion(child.id, to: true)
                        }
                    }
                }
                let open = browser.filtering ? filteredExpansion : expansion
                groups = content
                areas = browser.selectedAreas
                search = browser.search
                filterRequest = browser.filterRequest
                reloadData()
                for group in groups {
                    guard open[group.id] != false else { continue }
                    expandItem(group)
                    for child in group.children where open[child.id] ?? browser.filtering {
                        expandItem(child)
                    }
                }
                if reset {
                    scroll(.zero)
                } else {
                    restore(anchors, fallback: previousOrigin)
                }
            }
            revealRequest = browser.revealRequest
            if reveal, let active = browser.active,
                let group = groups.first(where: { $0.shown.contains(active) }),
                let parent = group.children.first(where: { $0.shown.contains(active) }),
                let leaf = parent.children.first(where: { $0.name == active })
            {
                for node in [group, parent] {
                    setExpansion(node.id, to: true)
                    expandItem(node)
                }
                let index = row(forItem: leaf)
                if index >= 0 { scrollRowToVisible(index) }
            }
            let selection = IndexSet(
                (0..<numberOfRows).filter { index in
                    guard let name = node(at: index)?.name else { return false }
                    return browser.selected.contains(name)
                })
            if selection != selectedRowIndexes { selectRowIndexes(selection, byExtendingSelection: false) }
            applyFocusRequest()
        }

        /// Saving or discarding removes the editor before SwiftUI enables this view again.
        /// Only the picker that held the keys at that moment can receive them back.
        func focusAfterEditing() {
            guard let window, window.isKeyWindow else { return }
            focusRequestedIn = window
            applyFocusRequest()
        }

        private func applyFocusRequest() {
            guard let requested = focusRequestedIn, isEnabled else { return }
            focusRequestedIn = nil
            DispatchQueue.main.async { [weak self, weak requested] in
                guard let self, let requested, window === requested else { return }
                restoreKeyboardFocus()
            }
        }

        private func node(at index: Int) -> Node? {
            guard index >= 0 && index < numberOfRows else { return nil }
            return item(atRow: index) as? Node
        }

        private var visibleNames: [String] { (0..<numberOfRows).compactMap { node(at: $0)?.name } }

        /// Preserve the first surviving row and its offset within the clip view. Skip a
        /// newly completed group and its descendants, since they moved to the area's foot.
        private struct Anchor {
            let id: Node.ID
            let parentID: Node.ID?
            let offset: CGFloat
            let group: Node.ID
            let wasDone: Bool
        }

        private func scrollAnchors() -> [Anchor] {
            let viewport = visibleRect
            let range = rows(in: viewport)
            guard range.length > 0 else { return [] }
            // If the whole viewport disappears, put the next surviving row at the top.
            // At the end of the area, keep the preceding row at the bottom instead.
            let forward = range.location..<numberOfRows
            let backward = (0..<range.location).reversed()
            return (Array(forward) + Array(backward)).compactMap { index in
                guard let item = node(at: index) else { return nil }
                let parent = self.parent(forItem: item) as? Node
                var root = parent ?? item
                while let ancestor = self.parent(forItem: root) as? Node { root = ancestor }
                let offset: CGFloat
                if NSLocationInRange(index, range) {
                    offset = rect(ofRow: index).minY - viewport.minY
                } else {
                    guard !root.isComplete else { return nil }
                    if case .settled = item.id { return nil }
                    if case .settled = parent?.id { return nil }
                    offset = index < range.location ? viewport.height - rect(ofRow: index).height : 0
                }
                return Anchor(
                    id: item.id, parentID: parent?.id, offset: offset,
                    group: root.id, wasDone: root.isComplete)
            }
        }

        private func restore(_ anchors: [Anchor], fallback: NSPoint) {
            var indices: [Node.ID: Int] = [:]
            for index in 0..<numberOfRows {
                if let id = node(at: index)?.id { indices[id] = index }
            }
            for anchor in anchors {
                guard let index = indices[anchor.id], let item = node(at: index),
                    (parent(forItem: item) as? Node)?.id == anchor.parentID,
                    let group = groups.first(where: { $0.id == anchor.group }),
                    group.isComplete == anchor.wasDone
                else { continue }
                scroll(NSPoint(x: 0, y: rect(ofRow: index).minY - anchor.offset))
                return
            }
            scroll(fallback)
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            (item as? Node)?.children.count ?? groups.count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            ((item as? Node)?.children ?? groups)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Node)?.children.isEmpty == false
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            (item as? Node)?.name != nil
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !updating, let node = notification.userInfo?["NSObject"] as? Node else { return }
            setExpansion(node.id, to: true)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !updating, let node = notification.userInfo?["NSObject"] as? Node else { return }
            setExpansion(node.id, to: false)
            browser?.selected.subtract(node.shown)
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating else { return }
            browser?.selectVisible(selectedRowIndexes.compactMap { node(at: $0)?.name })
        }

        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            if event.modifierFlags.contains(.control) {
                if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            let index = row(at: point)
            guard let item = node(at: index) else { return }
            window?.makeFirstResponder(self)
            if item.name != nil {
                choose(index, event: event)
            } else if isItemExpanded(item) {
                collapseItem(item, collapseChildren: event.modifierFlags.contains(.option))
            } else {
                expandItem(item, expandChildren: event.modifierFlags.contains(.option))
            }
        }

        override func keyDown(with event: NSEvent) {
            guard isEnabled else { return }
            guard event.keyCode == 125 || event.keyCode == 126,
                event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            else {
                super.keyDown(with: event)
                return
            }
            let down = event.keyCode == 125
            let index = browser?.active.flatMap { name in
                (0..<numberOfRows).first { node(at: $0)?.name == name }
            }
            // A folded screen hides the row but keeps its live preview. Continue from
            // that state, even when an unrelated screen is still expanded.
            let folded =
                index == nil && browser?.active.map { name in groups.contains { $0.shown.contains(name) } } == true
            if let browser, browser.activeWasMoved || folded || visibleNames.isEmpty {
                browser.move(down ? 1 : -1)
                update(browser)
                return
            }
            var next = index ?? (down ? -1 : numberOfRows)
            repeat {
                next += down ? 1 : -1
                guard let node = node(at: next) else {
                    if let browser, !event.modifierFlags.contains(.shift) {
                        browser.move(down ? 1 : -1)
                        update(browser)
                    }
                    return
                }
                if node.name != nil {
                    choose(next, event: event)
                    scrollRowToVisible(next)
                    return
                }
            } while true
        }

        private func choose(_ index: Int, event: NSEvent) {
            guard let browser, let name = node(at: index)?.name else { return }
            browser.click(
                name, visible: visibleNames, shift: event.modifierFlags.contains(.shift),
                command: event.modifierFlags.contains(.command))
            update(browser)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let node = node(at: row(at: convert(event.locationInWindow, from: nil))) else { return nil }
            return statusMenu(for: node)
        }

        func statusMenu(for node: Node) -> NSMenu? {
            guard isEnabled, let browser else { return nil }
            let menu = NSMenu()
            menu.delegate = self
            if let name = node.name {
                let names = browser.selected.contains(name) ? visibleNames.filter(browser.selected.contains) : [name]
                addActions(to: menu, names: names, hidden: false)
            } else {
                let matching = Set(groups.flatMap(\.shown))
                let shown = node.all.filter(matching.contains)
                if shown.count < node.all.count {
                    for (title, names, hidden) in [
                        ("Shown (\(shown.count))", shown, false), ("All (\(node.all.count))…", node.all, true),
                    ] {
                        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
                        let submenu = NSMenu()
                        addActions(to: submenu, names: names, hidden: hidden)
                        item.submenu = submenu
                    }
                } else {
                    addActions(to: menu, names: node.all, hidden: false)
                }
            }
            return menu
        }

        private struct Change {
            let names: [String]
            let status: String
            let hidden: Bool
        }

        private func addActions(to menu: NSMenu, names: [String], hidden: Bool) {
            let title = names.count == 1 ? names[0] : "\(names.count) states"
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
            for (label, status) in [
                ("Needs Work", "needsWork"), ("Ready to Check", "ready"), ("Settled", "settled"), ("Clear", "clear"),
            ] {
                if status == "clear" { menu.addItem(.separator()) }
                let item = menu.addItem(withTitle: label, action: #selector(changeStatus(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = Change(names: names, status: status, hidden: hidden)
            }
        }

        @objc private func changeStatus(_ sender: NSMenuItem) {
            guard isEnabled, let change = sender.representedObject as? Change else { return }
            browser?.onStatus(change.names, change.status, change.hidden)
            // The confirmation can temporarily take the keys, even when cancelled.
            restoreKeyboardFocus()
        }

        func menuDidClose(_ menu: NSMenu) {
            restoreKeyboardFocus()
        }

        private func restoreKeyboardFocus() {
            if let window, window.isKeyWindow, isEnabled { window.makeFirstResponder(self) }
        }

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            DebugStateRow()
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            let id = NSUserInterfaceItemIdentifier("state")
            let cell = makeView(withIdentifier: id, owner: self) as? DebugStateCell ?? DebugStateCell()
            cell.identifier = id
            cell.configure(
                node, status: node.name.flatMap { browser?.rows[$0] }, counts: browser?.commentCounts(for: node) ?? [:],
                changed: browser?.verifiedChanges?.isDisjoint(with: node.shown) == false)
            return cell
        }
    }

    private extension DebugBrowserNode {
        var isComplete: Bool {
            guard children.count == 1, case .settled = children[0].id else { return false }
            return true
        }
    }

    private final class DebugStateRow: NSTableRowView {
        override func drawSelection(in dirtyRect: NSRect) {
            NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    }
#endif
