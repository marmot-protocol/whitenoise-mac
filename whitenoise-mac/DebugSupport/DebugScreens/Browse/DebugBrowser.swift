// coverage:ignore-file
#if DEBUG
    import SwiftUI

    struct DebugBrowserStatus: Equatable {
        var status = ""
        var open = 0
        var light = false
        var dark = false
        var detail: String?

        var settled: Bool { status == "settled" && detail == nil && open == 0 }
        var ready: Bool { status == "ready" && detail == nil && open == 0 }
    }

    /// A heading keeps its entire membership. Filtering can narrow the visible subset but
    /// must never silently change what "All" in a context menu means.
    final class DebugBrowserNode {
        enum ID: Hashable {
            case group(String, String)
            case screen(String, String)
            case settled(String, String)
            case state(String)
        }
        let id: ID
        let title: String
        let children: [DebugBrowserNode]
        let all: [String]
        let shown: [String]
        let progress: String?
        var name: String? {
            guard case .state(let name) = id else { return nil }
            return name
        }

        init(id: ID, title: String, children: [DebugBrowserNode] = [], all: [String], progress: String? = nil) {
            self.id = id
            self.title = title
            self.children = children
            self.all = all
            self.shown = children.isEmpty ? all : children.flatMap(\.shown)
            self.progress = progress
        }
    }

    @Observable
    final class DebugBrowser {
        enum Filter: String, CaseIterable {
            case all = "All States"
            case left = "What’s Left"
            case ready = "Ready to Check"
        }

        @ObservationIgnored weak var outline: DebugStateOutline?
        @ObservationIgnored var onSelect: (String) -> Void = { _ in }
        @ObservationIgnored var onStatus: ([String], String, Bool) -> Void = { _, _, _ in }
        var active: String?
        var selected: Set<String> = []
        var search = "" { didSet { if search != oldValue { rebuild(filtering: true) } } }
        var filter = Filter.all { didSet { if filter != oldValue { rebuild(filtering: true) } } }
        var changedOnly = false { didSet { if changedOnly != oldValue { rebuild(filtering: true) } } }
        var changed: Set<String>? {
            didSet {
                if changed == nil && changedOnly {
                    changedOnly = false
                } else if changedOnly && changed != oldValue {
                    rebuild(filtering: true)
                }
            }
        }
        var orphanNames: [String] = [] { didSet { if orphanNames != oldValue { rebuild() } } }
        var rows: [String: DebugBrowserStatus] = [:] {
            didSet {
                if rows != oldValue {
                    // Settling and Undo both move rows to a possibly folded parent.
                    // Keep the live preview, but never leave a moved row in a batch.
                    if selected.count != 1 || selected.first != active {
                        selected = selected.filter { (rows[$0]?.settled == true) == (oldValue[$0]?.settled == true) }
                    }
                    rebuild()
                }
            }
        }
        private(set) var area = ""
        private(set) var areas: [String] = []
        private(set) var pages: [String: [DebugBrowserNode]] = [:]
        private(set) var revealRequest = UUID()
        private(set) var filterRequest = UUID()
        private let catalog: DebugBrowserCatalog
        private let names: Set<String>
        /// Search can temporarily show another area without changing where browsing resumes.
        private var preferredArea = ""
        private var rangeAnchor: String?
        private var hiddenSelection: String?
        /// Keep both neighbors from the moment of selection. The next action can move the
        /// active row to Settled or hide it under a filter, without changing the preview.
        private var priorOrder: [String] = []
        private var wasSettled = false

        init(parts: [DebugPart] = DebugParts.all) {
            let index = DebugBrowserCatalog(parts: parts)
            catalog = index
            names = Set(index.groups.flatMap(\.entries).map(\.name))
            rebuild(filtering: true)
            preferredArea = area
        }

        var groups: [DebugBrowserNode] { pages[area] ?? [] }
        var ordered: [String] { areas.flatMap { pages[$0, default: []].flatMap(\.shown) } }
        // Neighbors must outlive a temporary filter, even if its only result is settled
        // before search is cleared. move() intersects this order with today's candidates.
        private var navigationOrder: [String] {
            guard filtering else { return ordered }
            return catalog.including(orphanNames.filter { !$0.isEmpty && !names.contains($0) })
                .flatMap { $0.entries.map(\.name) }
        }

        var filtering: Bool { filter != .all || changedOnly || !search.isEmpty }

        func focusList() {
            outline?.focusAfterEditing()
        }

        func chooseArea(_ title: String) {
            if preferredArea != title { hiddenSelection = nil }
            preferredArea = title
            guard title != area else { return }
            area = title
            hiddenSelection = nil
            rangeAnchor = nil
            selected.removeAll()
            if let active, groups.contains(where: { $0.shown.contains(active) }) {
                // Returning to the live preview restores its neighbors before a status
                // change can move it into Settled or remove it from this filter.
                priorOrder = navigationOrder
                wasSettled = rows[active]?.settled == true
                revealRequest = UUID()
            } else {
                priorOrder = []
            }
        }

        func clearFilters() {
            filter = .all
            changedOnly = false
            search = ""
        }

        /// Used for a version handoff. The caller is already opening the state.
        func reveal(_ name: String) {
            if !ordered.contains(name) { clearFilters() }
            guard let title = areas.first(where: { pages[$0]?.contains { $0.shown.contains(name) } == true }) else {
                return
            }
            chooseArea(title)
            selected = [name]
            rangeAnchor = name
            remember(name)
            revealRequest = UUID()
        }

        var activeWasMoved: Bool {
            guard let active, !priorOrder.isEmpty else { return false }
            return (!wasSettled && rows[active]?.settled == true) || !ordered.contains(active)
        }

        func move(_ offset: Int) {
            let all = ordered
            let left = all.filter { rows[$0]?.settled != true }
            // Starting in Settled is an explicit request to browse those rows too.
            let browsingSettled = wasSettled && active.flatMap { rows[$0] }?.settled == true && !priorOrder.isEmpty
            let current = browsingSettled || left.isEmpty ? all : left
            guard let first = current.first else { return }
            let candidates = Set(current)
            let local = groups.flatMap(\.shown)
            var next = local.first(where: candidates.contains) ?? first
            if let active, activeWasMoved, let index = priorOrder.firstIndex(of: active) {
                let count = priorOrder.count
                for step in 1...count {
                    let name = priorOrder[(index + (offset < 0 ? -step : step) + count) % count]
                    if candidates.contains(name) {
                        next = name
                        break
                    }
                }
            } else if let active, groups.contains(where: { $0.shown.contains(active) }),
                let index = current.firstIndex(of: active)
            {
                next = current[(index + (offset % current.count) + current.count) % current.count]
            } else if priorOrder.isEmpty, offset != 0, local.allSatisfy({ rows[$0]?.settled == true }) {
                // Explicitly choosing a finished area should let the arrows open it,
                // even when another area still has work.
                next = (offset < 0 ? local.last : local.first) ?? first
            }
            reveal(next)
            onSelect(next)
        }

        /// Only expanded leaves count toward a range. The active preview follows the last
        /// click even when Command removes that state from the batch.
        func click(_ name: String, visible: [String], shift: Bool, command: Bool) {
            selected.formIntersection(visible)
            if shift, let rangeAnchor, let start = visible.firstIndex(of: rangeAnchor),
                let end = visible.firstIndex(of: name)
            {
                if !command { selected.removeAll() }
                selected.formUnion(visible[min(start, end)...max(start, end)])
            } else {
                if command {
                    if !selected.insert(name).inserted { selected.remove(name) }
                } else {
                    selected = [name]
                }
                rangeAnchor = name
            }
            remember(name)
            onSelect(name)
        }

        func selectVisible(_ names: [String]) {
            selected = Set(names)
            guard let first = names.first, active.map(selected.contains) != true else { return }
            rangeAnchor = first
            remember(first)
            onSelect(first)
        }

        private func remember(_ name: String) {
            preferredArea = area
            hiddenSelection = nil
            active = name
            priorOrder = navigationOrder
            wasSettled = rows[name]?.settled == true
        }

        private func rebuild(filtering: Bool = false) {
            let groups = catalog.including(orphanNames.filter { !$0.isEmpty && !names.contains($0) })
            let terms = search.split(whereSeparator: \.isWhitespace)
            var titles: [String] = []
            var remaining: [String: [DebugBrowserNode]] = [:]
            var finished: [String: [DebugBrowserNode]] = [:]
            for group in groups {
                let visible = group.entries.filter { entry in
                    if changedOnly, changed?.contains(entry.name) != true { return false }
                    if filter == .left, rows[entry.name]?.settled == true { return false }
                    if filter == .ready, rows[entry.name]?.ready != true { return false }
                    return terms.allSatisfy { entry.search.localizedStandardContains($0) }
                }
                guard !visible.isEmpty else { continue }
                if !titles.contains(group.area) { titles.append(group.area) }
                let done = group.entries.filter { rows[$0.name]?.settled == true }.count
                let node = makeNode(group, visible: visible, done: done)
                if done == group.entries.count {
                    finished[group.area, default: []].append(node)
                } else {
                    remaining[group.area, default: []].append(node)
                }
            }
            areas = titles
            pages = remaining.merging(finished, uniquingKeysWith: +)
            if filtering, titles.contains(preferredArea) {
                area = preferredArea
            } else if !titles.contains(area), filtering || !groups.contains(where: { $0.area == area }) {
                area = titles.first ?? area
            }
            if filtering { filterRequest = UUID() }
            let shown = Set(self.groups.flatMap(\.shown))
            // A search or a status filter can hide the preview's highlight. Restore
            // just that single selection, never a batch or a Command-deselected row.
            if let active {
                // Clearing a narrow search brings the neighbors back before the next settlement.
                if filtering, shown.contains(active), !activeWasMoved { priorOrder = navigationOrder }
                if selected == [active], !shown.contains(active) { hiddenSelection = active }
                if hiddenSelection == active, shown.contains(active), selected.isEmpty {
                    selected = [active]
                    hiddenSelection = nil
                }
            }
            selected.formIntersection(shown)
            if filtering {
                if selected.count == 1 {
                    rangeAnchor = selected.first
                } else if rangeAnchor.map(selected.contains) != true {
                    rangeAnchor = nil
                }
            }
        }

        private func makeNode(
            _ group: DebugBrowserCatalog.Group, visible: [DebugBrowserCatalog.Entry], done: Int
        ) -> DebugBrowserNode {
            let left = visible.filter { rows[$0.name]?.settled != true }
            let completed = visible.filter { rows[$0.name]?.settled == true }
            var children: [DebugBrowserNode] = []
            var seen: Set<String> = []
            for entry in left where seen.insert(entry.screen).inserted {
                let screen = entry.screen
                let all = group.entries.filter { $0.screen == screen }.map(\.name)
                let states = left.filter { $0.screen == screen }.map {
                    DebugBrowserNode(id: .state($0.name), title: $0.title, all: [$0.name])
                }
                children.append(
                    DebugBrowserNode(id: .screen(group.area, screen), title: screen, children: states, all: all))
            }
            if !completed.isEmpty {
                let settled = completed.map {
                    DebugBrowserNode(id: .state($0.name), title: $0.name, all: [$0.name])
                }
                children.append(
                    DebugBrowserNode(
                        id: .settled(group.area, group.title), title: "Settled", children: settled,
                        all: group.entries.filter { rows[$0.name]?.settled == true }.map(\.name),
                        progress: String(completed.count)))
            }
            return DebugBrowserNode(
                id: .group(group.area, group.title), title: group.title, children: children,
                all: group.entries.map(\.name), progress: "\(done) of \(group.entries.count)")
        }
    }
#endif
