import Combine
import Foundation
import SwiftUI

nonisolated struct ChatEmojiCatalogEntry: Codable, Identifiable, Hashable, Sendable {
    let emoji: String
    let name: String
    let group: Int
    let keywords: [String]

    var id: String { emoji }

    enum CodingKeys: String, CodingKey {
        case emoji = "e"
        case name = "n"
        case group = "g"
        case keywords = "k"
    }
}

nonisolated struct ChatEmojiCatalog: Sendable {
    let entries: [ChatEmojiCatalogEntry]

    private let lookup: [String: ChatEmojiCatalogEntry]
    private let entriesByGroup: [Int: [ChatEmojiCatalogEntry]]
    fileprivate let searchEntries: [ChatEmojiSearchEntry]

    init(entries: [ChatEmojiCatalogEntry]) {
        self.entries = entries
        lookup = Dictionary(entries.map { ($0.emoji, $0) }, uniquingKeysWith: { first, _ in first })
        entriesByGroup = Dictionary(grouping: entries, by: \.group)
        searchEntries = entries.map(ChatEmojiSearchEntry.init)
    }

    static let empty = ChatEmojiCatalog(entries: [])

    func entries(forGroup group: Int) -> [ChatEmojiCatalogEntry] {
        entriesByGroup[group] ?? []
    }

    /// Settings can hold a variant the bundled catalog does not list.
    func quickReactions(from configured: [String]) -> [ChatEmojiCatalogEntry] {
        configured.map { emoji in
            lookup[emoji] ?? ChatEmojiCatalogEntry(emoji: emoji, name: emoji, group: 0, keywords: [])
        }
    }

    func recents(from emojiOrder: [String]) -> [ChatEmojiCatalogEntry] {
        // A selection from Quick Reactions can be a valid variant outside the bundled catalog.
        let available = emojiOrder.filter { lookup[$0] != nil || EmojiPresentation.singleEmoji(in: $0) == $0 }
        return quickReactions(from: available)
    }
}

nonisolated fileprivate struct ChatEmojiSearchEntry: Sendable {
    let entry: ChatEmojiCatalogEntry
    let name: String
    let keywords: [String]

    init(entry: ChatEmojiCatalogEntry) {
        self.entry = entry
        name = entry.name.lowercased()
        keywords = entry.keywords.map { $0.lowercased() }
    }
}

nonisolated enum ChatEmojiSearch {
    static func results(
        in catalog: ChatEmojiCatalog,
        query: String,
        limit: Int = 160
    ) -> [ChatEmojiCatalogEntry] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return Array(catalog.entries.prefix(limit)) }

        return catalog.searchEntries.compactMap { indexed -> (ChatEmojiCatalogEntry, Int)? in
            var score = 0
            for term in terms {
                if indexed.name == term {
                    score += 100
                } else if indexed.name.hasPrefix(term) {
                    score += 60
                } else if indexed.name.contains(term) {
                    score += 35
                } else if indexed.keywords.contains(term) {
                    score += 25
                } else if indexed.keywords.contains(where: { $0.hasPrefix(term) }) {
                    score += 12
                } else if indexed.entry.emoji == term {
                    score += 100
                } else {
                    return nil
                }
            }
            return (indexed.entry, score)
        }
        .sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.name < $1.0.name
        }
        .prefix(limit)
        .map(\.0)
    }
}

/// The picker's size. The width stays near the system character viewer's, so opened from a control
/// at the window's trailing edge it stays inside the window; eight columns across it keep the grid
/// as dense as the viewer's.
enum ChatEmojiPickerMetrics {
    static let width: CGFloat = 352
    static let height: CGFloat = 430
    static let columnCount = 8
    /// Square with the column width (about 38 pt between the grid's 4 pt gaps), for standard and
    /// custom emoji alike.
    static let cellHeight: CGFloat = 38
    /// Around everything inside the picker, on every side: the search field, the grid and the
    /// rail, highlights included (M-192).
    static let inset: CGFloat = 10
}

private struct ChatEmojiCategory: Identifiable {
    let id: Int
    let titleKey: String
    let systemImage: String

    var title: String { L10n.string(titleKey) }

    static let all = [
        // One outline style across the rail, like the system character viewer's tabs.
        Self(id: 0, titleKey: "Smileys & People", systemImage: "face.smiling"),
        Self(id: 1, titleKey: "People & Body", systemImage: "person"),
        Self(id: 2, titleKey: "Animals & Nature", systemImage: "pawprint"),
        Self(id: 3, titleKey: "Food & Drink", systemImage: "fork.knife"),
        Self(id: 4, titleKey: "Travel & Places", systemImage: "car"),
        Self(id: 5, titleKey: "Activities", systemImage: "soccerball"),
        Self(id: 6, titleKey: "Objects", systemImage: "lightbulb"),
        Self(id: 7, titleKey: "Symbols", systemImage: "heart"),
        Self(id: 8, titleKey: "Flags", systemImage: "flag"),
    ]
}

@MainActor
final class ChatEmojiPickerModel: ObservableObject {
    @Published private(set) var catalog = ChatEmojiCatalog.empty
    @Published private(set) var searchResults: [ChatEmojiCatalogEntry] = []
    /// The trimmed query `searchResults` was computed for, so the grid never flashes "No Results"
    /// while a newly typed query is still running on the background task (E01).
    @Published private(set) var completedQuery = ""
    @Published private(set) var didFail = false

    private static var cachedCatalog: ChatEmojiCatalog?
    private var loadTask: Task<ChatEmojiCatalog, Error>?

    func load() async {
        guard catalog.entries.isEmpty else { return }
        if let cachedCatalog = Self.cachedCatalog {
            catalog = cachedCatalog
            return
        }
        guard let url = Bundle.main.url(forResource: "emoji", withExtension: "json") else {
            didFail = true
            return
        }
        let task: Task<ChatEmojiCatalog, Error>
        if let loadTask {
            task = loadTask
        } else {
            let newTask = Task.detached(priority: .userInitiated) {
                let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                let entries = try JSONDecoder().decode([ChatEmojiCatalogEntry].self, from: data)
                return ChatEmojiCatalog(entries: entries)
            }
            loadTask = newTask
            task = newTask
        }
        do {
            let catalog = try await task.value
            loadTask = nil
            Self.cachedCatalog = catalog
            self.catalog = catalog
        } catch {
            loadTask = nil
            didFail = true
        }
    }

    func search(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            completedQuery = ""
            return
        }
        let catalog = self.catalog
        let results = await Task.detached(priority: .userInitiated) {
            ChatEmojiSearch.results(in: catalog, query: query)
        }.value
        guard !Task.isCancelled else { return }
        searchResults = results
        completedQuery = trimmed
    }
}

enum ChatEmojiRecents {
    static let key = "chat.emoji-picker.recents"
    static let maximumCount = 40

    static func values(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? ChatReactionDefaults.quick
    }

    @discardableResult
    static func record(_ emoji: String, defaults: UserDefaults = .standard) -> [String] {
        var result = values(defaults: defaults).filter { $0 != emoji }
        result.insert(emoji, at: 0)
        let stored = Array(result.prefix(maximumCount))
        defaults.set(stored, forKey: key)
        return stored
    }
}

private enum ChatEmojiRailSelection: Hashable {
    case custom
    case quick
    case recent
    case category(Int)
}

/// The picker grid's scroll view, which the sections measure themselves against to tell the rail
/// which one is at the top.
private let chatEmojiGridCoordinateSpace = "chatEmojiGrid"

/// Works out the rail's section from where every drawn section sits in the grid, on each scroll
/// step: the section spanning a line just inside the grid's top edge, and at the end of the
/// grid, where the last sections can never reach the top, the last one in view. A rail tap pins its
/// section there until the grid scrolls away from the end. Earlier the sections reported only as
/// they crossed the top line, so the rail stuck on a section a fast scroll skipped past, and at the
/// end on whichever section last reached the top.
///
/// A reference the view never observes: it takes every frame of a scroll without redrawing the
/// picker, and calls `onChange` only when the section actually changes. A section the lazy grid
/// has stopped drawing keeps the frame it last had, already outside the view, so it never counts.
@MainActor
private final class ChatEmojiRailTracker {
    private struct Entry {
        let section: ChatEmojiRailSelection
        let order: Int
        let minY: CGFloat
        let maxY: CGFloat
    }

    /// The first section starts below the fade at rest. Track the first unobscured point.
    static let topFade: CGFloat = 6
    private static let topLine = topFade + 1

    private var entries: [String: Entry] = [:]
    private var viewportHeight: CGFloat = 0
    private var isAtEnd = false
    private var pinned: ChatEmojiRailSelection?
    private(set) var current: ChatEmojiRailSelection?
    var onChange: (ChatEmojiRailSelection?) -> Void = { _ in }

    func sectionMoved(key: String, section: ChatEmojiRailSelection, order: Int, frame: CGRect) {
        entries[key] = Entry(section: section, order: order, minY: frame.minY, maxY: frame.maxY)
        resolve()
    }

    func remove(key: String) {
        entries.removeValue(forKey: key)
        resolve()
    }

    func scrolled(viewportHeight: CGFloat, isAtEnd: Bool) {
        self.viewportHeight = viewportHeight
        self.isAtEnd = isAtEnd
        if !isAtEnd { pinned = nil }
        resolve()
    }

    /// A rail tap: the section shows at once and holds at the end of the grid while it is in view.
    func select(_ section: ChatEmojiRailSelection) {
        pinned = section
        set(section)
    }

    /// A new query rebuilds the sections; the rail starts again from the first one.
    func reset() {
        entries = [:]
        pinned = nil
        isAtEnd = false
        set(nil)
    }

    private func resolve() {
        let next: ChatEmojiRailSelection?
        if isAtEnd {
            let inView = entries.values
                .filter { $0.maxY > Self.topLine && $0.minY < viewportHeight }
                .sorted { $0.order < $1.order }
            if let pinned, inView.contains(where: { $0.section == pinned }) {
                next = pinned
            } else {
                next = inView.last?.section
            }
        } else {
            // The gap between two sections changes nothing.
            next = entries.values.first { $0.minY <= Self.topLine && $0.maxY > Self.topLine }?.section
        }
        if let next { set(next) }
    }

    private func set(_ section: ChatEmojiRailSelection?) {
        guard section != current else { return }
        current = section
        onChange(section)
    }
}

struct ChatEmojiPicker: View {
    let disabledEmoji: Set<String>
    /// Custom emoji and emoji sets, offered where a pick can send one: a conversation's composer and
    /// reactions. A custom pick reaches `onPick` as its `:shortcode:` token.
    let custom: CustomEmojiPickerContent?
    /// Emoji Recently Used leaves out. A reaction picker opened from the quick reactions passes
    /// them, so the section never repeats the row the user just came from.
    let recentExclusions: Set<String>
    /// The six Quick Reactions, shown as their own row where the picker offers them (the composer's
    /// panel, M-187), with `onEditQuickReactions` opening where they are edited.
    let quickReactions: [String]
    let onEditQuickReactions: (() -> Void)?
    /// Opens scrolled to the custom emoji (the + menu's Custom Emoji).
    let startsAtCustomEmoji: Bool
    /// Closes a picker that is not in a popover (Escape with an empty search).
    let onDismiss: (() -> Void)?
    let defaults: UserDefaults
    let onPick: (String) -> Void

    @StateObject private var model = ChatEmojiPickerModel()
    @State private var query = ""
    @State private var searchClearRequest: UUID?
    /// The rail's section, from `railTracker`; nil until it has one, when the rail highlights the
    /// first section shown.
    @State private var visibleSection: ChatEmojiRailSelection?
    @State private var railTracker = ChatEmojiRailTracker()
    @State private var recentEmoji = ChatReactionDefaults.quick
    @State private var isBrowsingEmojiSets = false
    @Environment(\.dismiss) private var dismiss

    @State private var didScrollToStart = false

    init(
        disabledEmoji: Set<String> = [],
        custom: CustomEmojiPickerContent? = nil,
        recentExclusions: Set<String> = [],
        quickReactions: [String] = [],
        onEditQuickReactions: (() -> Void)? = nil,
        startsAtCustomEmoji: Bool = false,
        defaults: UserDefaults = .standard,
        onDismiss: (() -> Void)? = nil,
        onPick: @escaping (String) -> Void
    ) {
        self.disabledEmoji = disabledEmoji
        self.custom = custom
        self.recentExclusions = recentExclusions
        self.quickReactions = quickReactions
        self.onEditQuickReactions = onEditQuickReactions
        self.startsAtCustomEmoji = startsAtCustomEmoji
        self.defaults = defaults
        self.onDismiss = onDismiss
        self.onPick = onPick
    }

    var body: some View {
        Group {
            if isBrowsingEmojiSets, let library = custom?.emojiSets {
                EmojiSetBrowser(library: library, onBack: { isBrowsingEmojiSets = false })
            } else {
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        PickerSearchField(
                            prompt: L10n.string("Search emoji"),
                            text: $query,
                            // The floating composer panel owns the field even when returning from Emoji Sets.
                            focusOnAppear: onDismiss == nil,
                            focusInPanelOnAppear: onDismiss != nil,
                            clearRequest: searchClearRequest
                        )
                        .padding(.horizontal, ChatEmojiPickerMetrics.inset)
                        .padding(.top, ChatEmojiPickerMetrics.inset)
                        // The grid's own top margin and fade make up the rest of the gap.
                        .padding(.bottom, 2)
                        ChatEmojiGridContent(
                            model: model,
                            query: query,
                            recentEmoji: shownRecentEmoji,
                            quickReactions: quickReactions,
                            onEditQuickReactions: onEditQuickReactions,
                            disabledEmoji: disabledEmoji,
                            custom: custom,
                            onPickStandard: { emoji in
                                recentEmoji = ChatEmojiRecents.record(emoji, defaults: defaults)
                                onPick(emoji)
                            },
                            onPickCustom: { onPick($0.token) },
                            railTracker: railTracker
                        )
                        // Search results have none of the rail's sections, so the rail steps away
                        // while a query is shown rather than offering jumps to nothing.
                        if isShowingSections {
                            ChatEmojiCategoryRail(
                                sections: railSections,
                                selection: visibleSection ?? railSections.first,
                                proxy: proxy,
                                onSelect: { railTracker.select($0) },
                                onManageSets: custom?.emojiSets == nil ? nil : { isBrowsingEmojiSets = true }
                            )
                        }
                    }
                    .onChange(of: canScrollToCustomEmoji, initial: true) { _, available in
                        guard startsAtCustomEmoji, available, !didScrollToStart else { return }
                        didScrollToStart = true
                        DispatchQueue.main.async {
                            proxy.scrollTo(ChatEmojiRailSelection.custom.scrollID, anchor: .top)
                            railTracker.select(.custom)
                        }
                    }
                }
                .pickerEscapeHandler(handleEscape)
            }
        }
        .frame(width: ChatEmojiPickerMetrics.width, height: ChatEmojiPickerMetrics.height)
        // In a popover, an opaque page under the grid, drawn inside the popover's own outline, so the
        // transcript's dark bubbles never show through the emoji as bands and the popover keeps its
        // rim. The composer's panel brings its own glass (`ComposerGlassWindow`).
        .background {
            if onDismiss == nil {
                Color.clear.pickerContentBackground()
            }
        }
        .task {
            recentEmoji = ChatEmojiRecents.values(defaults: defaults)
        }
        .task {
            await custom?.emojiSets?.loadInstalledIfNeeded()
        }
        .task(id: query) {
            await model.load()
            await model.search(query: query)
        }
        // A query replaces the sections and clearing it rebuilds them at the top, so the rail starts
        // again from the first section until the grid reports otherwise.
        .onChange(of: isShowingSections) { railTracker.reset() }
        .onChange(of: isBrowsingEmojiSets) { railTracker.reset() }
        .onAppear {
            railTracker.onChange = { visibleSection = $0 }
        }
    }

    /// Escape clears a query first, then closes the picker.
    private func handleEscape() {
        if !query.isEmpty {
            query = ""
            searchClearRequest = UUID()
        } else if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private var isShowingSections: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Recently Used as this picker shows it: the stored history less `recentExclusions`. Picks
    /// are still recorded against the whole history.
    private var shownRecentEmoji: [String] {
        recentExclusions.isEmpty ? recentEmoji : recentEmoji.filter { !recentExclusions.contains($0) }
    }

    private var canScrollToCustomEmoji: Bool {
        !model.catalog.entries.isEmpty && isShowingSections && railSections.contains(.custom)
    }

    /// The rail's jumps, only to sections the grid actually shows, in the grid's order.
    private var railSections: [ChatEmojiRailSelection] {
        var sections: [ChatEmojiRailSelection] = []
        if onEditQuickReactions != nil, !quickReactions.isEmpty {
            sections.append(.quick)
        }
        if !model.catalog.recents(from: shownRecentEmoji).isEmpty {
            sections.append(.recent)
        }
        if let custom, !CustomEmojiSendCatalog.pickerGroups(custom.sendables).isEmpty {
            sections.append(.custom)
        }
        sections += ChatEmojiCategory.all.map { .category($0.id) }
        return sections
    }
}

private struct ChatEmojiGridContent: View {
    @ObservedObject var model: ChatEmojiPickerModel
    let query: String
    let recentEmoji: [String]
    let quickReactions: [String]
    let onEditQuickReactions: (() -> Void)?
    let disabledEmoji: Set<String>
    let custom: CustomEmojiPickerContent?
    let onPickStandard: (String) -> Void
    let onPickCustom: (CustomEmojiSendable) -> Void
    fileprivate let railTracker: ChatEmojiRailTracker

    var body: some View {
        if model.catalog.entries.isEmpty, !model.didFail {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.didFail {
            WNEmptyStateView(title: L10n.string("Emoji Unavailable"), systemImage: "face.dashed")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let customMatches = trimmed.isEmpty ? [] : (custom?.matching(query) ?? [])
            let standardMatches = model.completedQuery == trimmed ? model.searchResults : []
            if !trimmed.isEmpty, model.completedQuery == trimmed, customMatches.isEmpty, standardMatches.isEmpty {
                WNEmptyStateView(
                    title: L10n.string("No Results"),
                    systemImage: "magnifyingglass"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    // Headers scroll with their emoji: a plain caption on the popover, with no band
                    // of its own to pin.
                    LazyVStack(alignment: .leading, spacing: 10) {
                        // Quick Reactions lead where offered (M-187), then Recently Used, Custom Emoji
                        // and the standard categories: the system character viewer's order.
                        if trimmed.isEmpty {
                            if let onEditQuickReactions, !quickReactions.isEmpty {
                                ChatEmojiQuickReactionsSection(
                                    entries: model.catalog.quickReactions(from: quickReactions),
                                    disabledEmoji: disabledEmoji,
                                    onEdit: onEditQuickReactions,
                                    onPick: onPickStandard
                                )
                                .reportsFrame(.quick, key: "quick", order: 0, to: railTracker)
                                .id("quick")
                            }
                            let recents = model.catalog.recents(from: recentEmoji)
                            if !recents.isEmpty {
                                ChatEmojiSection(
                                    title: L10n.string("Recently Used"),
                                    entries: recents,
                                    disabledEmoji: disabledEmoji,
                                    onPick: onPickStandard
                                )
                                .reportsFrame(.recent, key: "recent", order: 1, to: railTracker)
                                .id("recent")
                            }
                        }
                        if let custom {
                            if trimmed.isEmpty {
                                let groups = CustomEmojiSendCatalog.pickerGroups(custom.sendables)
                                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                    CustomEmojiPickerSection(
                                        title: group.title, emoji: group.emoji, content: custom,
                                        disabledEmoji: disabledEmoji, onPick: onPickCustom
                                    )
                                    .reportsFrame(
                                        .custom, key: "custom-\(group.id)", order: 100 + index, to: railTracker
                                    )
                                    // The rail's Custom Emoji control scrolls to the first group.
                                    .id(group.id == groups.first?.id ? "custom" : "custom-\(group.id)")
                                }
                            } else if !customMatches.isEmpty {
                                CustomEmojiPickerSection(
                                    title: L10n.string("Custom Emoji"), emoji: customMatches, content: custom,
                                    disabledEmoji: disabledEmoji, onPick: onPickCustom)
                            }
                        }
                        if trimmed.isEmpty {
                            ForEach(Array(ChatEmojiCategory.all.enumerated()), id: \.element.id) { index, category in
                                ChatEmojiSection(
                                    title: category.title,
                                    entries: model.catalog.entries(forGroup: category.id),
                                    disabledEmoji: disabledEmoji,
                                    onPick: onPickStandard
                                )
                                .reportsFrame(
                                    .category(category.id), key: "category-\(category.id)", order: 1000 + index,
                                    to: railTracker
                                )
                                .id("category-\(category.id)")
                            }
                        } else if !standardMatches.isEmpty {
                            ChatEmojiSection(
                                title: L10n.string("Search Results"),
                                entries: standardMatches,
                                disabledEmoji: disabledEmoji,
                                onPick: onPickStandard
                            )
                        }
                    }
                    .padding(.horizontal, ChatEmojiPickerMetrics.inset)
                }
                // Rows dissolve under the search field and above the rail rather than being cut.
                .pickerScrollEdgeFade(top: ChatEmojiRailTracker.topFade)
                .coordinateSpace(.named(chatEmojiGridCoordinateSpace))
                .onScrollGeometryChange(for: ChatEmojiGridScroll.self) { geometry in
                    ChatEmojiGridScroll(
                        viewportHeight: geometry.containerSize.height,
                        isAtEnd: geometry.contentOffset.y + geometry.containerSize.height
                            >= geometry.contentSize.height - 2
                    )
                } action: { _, scroll in
                    railTracker.scrolled(viewportHeight: scroll.viewportHeight, isAtEnd: scroll.isAtEnd)
                }
            }
        }
    }
}

private struct ChatEmojiSection: View {
    let title: String
    let entries: [ChatEmojiCatalogEntry]
    let disabledEmoji: Set<String>
    let onPick: (String) -> Void

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 4), count: ChatEmojiPickerMetrics.columnCount)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            EmojiPickerSectionHeader(title: title)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(entries) { entry in
                    ChatEmojiGridCell(
                        entry: entry,
                        isDisabled: disabledEmoji.contains(entry.emoji),
                        onPick: { onPick(entry.emoji) }
                    )
                }
            }
        }
    }
}

/// The Quick Reactions (M-187): the six emoji the message actions offer, picked like any other, then
/// a quiet "…" circle in the same row that opens Settings → Preferences, where they are chosen
/// (M-192).
private struct ChatEmojiQuickReactionsSection: View {
    let entries: [ChatEmojiCatalogEntry]
    let disabledEmoji: Set<String>
    let onEdit: () -> Void
    let onPick: (String) -> Void

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 4), count: ChatEmojiPickerMetrics.columnCount)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            EmojiPickerSectionHeader(title: L10n.string("Quick Reactions"))
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(entries) { entry in
                    ChatEmojiGridCell(
                        entry: entry,
                        isDisabled: disabledEmoji.contains(entry.emoji),
                        onPick: { onPick(entry.emoji) }
                    )
                }
                ChatEmojiEditQuickReactionsCell(action: onEdit)
            }
        }
    }
}

/// The Quick Reactions row's last cell: an outlined ellipsis circle that opens the Quick Reactions
/// settings, on the row rather than a header link.
private struct ChatEmojiEditQuickReactionsCell: View {
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let title = L10n.string("Edit Quick Reactions in Settings")
        Button(action: action) {
            // An outlined symbol with the composer controls' circular wash under the pointer, so it
            // reads as a control beside the emoji, like Emoji, Voice and Dictate.
            // Drawn at the emoji's own size (24 pt) so it lines up with the row.
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
                .composerControlHighlight(isHovering: isHovering, isActive: false)
                .frame(maxWidth: .infinity, minHeight: ChatEmojiPickerMetrics.cellHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("emojiPicker.editQuickReactions")
    }
}

/// A picker section's title: a plain secondary caption on the popover, scrolling with its emoji.
struct EmojiPickerSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

#Preview("Emoji picker section header") {
    EmojiPickerSectionHeader(title: L10n.string("Recently Used"))
        .padding(10)
        .frame(width: ChatEmojiPickerMetrics.width)
}

private struct ChatEmojiGridCell: View {
    let entry: ChatEmojiCatalogEntry
    let isDisabled: Bool
    let onPick: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onPick) {
            // Drawn at its natural size and centred: a glyph wider than its advance (🫡) would
            // otherwise be clipped to the proposed width.
            Text(entry.emoji)
                .font(.system(size: 24))
                .fixedSize()
                .frame(maxWidth: .infinity, minHeight: ChatEmojiPickerMetrics.cellHeight)
                .background(
                    isHovering && !isDisabled ? WNColor.fillSecondaryHover : .clear,
                    in: Circle()
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.28 : 1)
        .onHover { isHovering = $0 }
        .help(entry.name)
        .accessibilityLabel(entry.name)
    }
}

private struct ChatEmojiCategoryRail: View {
    let sections: [ChatEmojiRailSelection]
    /// The section at the top of the grid, so the highlight always names what is in view.
    let selection: ChatEmojiRailSelection?
    let proxy: ScrollViewProxy
    let onSelect: (ChatEmojiRailSelection) -> Void
    /// Opens the emoji-set browser, where the picker offers custom emoji with sets behind them.
    let onManageSets: (() -> Void)?

    var body: some View {
        // No spacing between the buttons: with every section and Emoji Sets the row is nearly the
        // panel's width, and any more would push it past the insets (M-192).
        HStack(spacing: 0) {
            ForEach(sections, id: \.self) { section in
                ChatEmojiRailButton(
                    systemImage: section.systemImage,
                    label: section.label,
                    selected: selection == section
                ) {
                    onSelect(section)
                    proxy.scrollTo(section.scrollID, anchor: .top)
                }
            }
            if let onManageSets {
                // Not a section: a way out to the set browser, set apart at the rail's far end.
                // Equal spacers either side keep the divider centred between the last section and
                // Emoji Sets, whatever room the sections leave.
                Spacer(minLength: 0)
                Divider()
                    .frame(height: 16)
                    .padding(.horizontal, 4)
                Spacer(minLength: 0)
                ChatEmojiRailButton(
                    systemImage: "square.grid.2x2",
                    label: L10n.string("Emoji Sets"),
                    selected: false,
                    action: onManageSets
                )
                .accessibilityIdentifier("emojiPicker.emojiSets")
            }
        }
        // The picker's inset on every side, so the first and last highlights line up with the
        // search field's edges.
        .padding(.horizontal, ChatEmojiPickerMetrics.inset)
        .padding(.top, 4)
        .padding(.bottom, ChatEmojiPickerMetrics.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ChatEmojiRailSelection {
    fileprivate var systemImage: String {
        switch self {
        case .custom: "sparkles"
        case .quick: "star"
        case .recent: "clock"
        case .category(let id): ChatEmojiCategory.all.first(where: { $0.id == id })?.systemImage ?? "face.smiling"
        }
    }

    fileprivate var label: String {
        switch self {
        case .custom: L10n.string("Custom Emoji")
        case .quick: L10n.string("Quick Reactions")
        case .recent: L10n.string("Recently Used")
        case .category(let id): ChatEmojiCategory.all.first(where: { $0.id == id })?.title ?? ""
        }
    }

    fileprivate var scrollID: String {
        switch self {
        case .custom: "custom"
        case .quick: "quick"
        case .recent: "recent"
        case .category(let id): "category-\(id)"
        }
    }
}

private struct ChatEmojiGridScroll: Equatable {
    let viewportHeight: CGFloat
    let isAtEnd: Bool
}

extension View {
    /// Hands this section's frame in the picker grid to the rail's tracker on every scroll step, so
    /// the rail follows scrolling rather than the last button pressed.
    fileprivate func reportsFrame(
        _ section: ChatEmojiRailSelection,
        key: String,
        order: Int,
        to tracker: ChatEmojiRailTracker
    ) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(chatEmojiGridCoordinateSpace))
        } action: { frame in
            tracker.sectionMoved(key: key, section: section, order: order, frame: frame)
        }
        .onDisappear { tracker.remove(key: key) }
    }
}

private struct ChatEmojiRailButton: View {
    let systemImage: String
    let label: String
    let selected: Bool
    let action: () -> Void

    static let side: CGFloat = 24

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.callout)
                .foregroundStyle(
                    selected ? WNColor.textPrimary : Color(nsColor: .secondaryLabelColor)
                )
                // A round pill, the same width at every position: thirteen of them (every section
                // plus Emoji Sets) and the divider fit the picker's width inside its insets.
                .frame(width: ChatEmojiRailButton.side, height: ChatEmojiRailButton.side)
                .background(
                    Color.primary.opacity(selected ? 0.12 : isHovering ? 0.07 : 0),
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

#Preview("Emoji picker") {
    ChatEmojiPicker(onPick: { _ in })
}

#Preview("Emoji picker with Quick Reactions") {
    ChatEmojiPicker(
        quickReactions: ChatReactionDefaults.quick,
        onEditQuickReactions: {},
        onDismiss: {},
        onPick: { _ in }
    )
}
