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

    func recents(from emojiOrder: [String]) -> [ChatEmojiCatalogEntry] {
        emojiOrder.compactMap { lookup[$0] }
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

struct ChatEmojiPicker: View {
    let disabledEmoji: Set<String>
    /// Custom emoji and emoji sets, offered where a pick can send one: a conversation's composer and
    /// reactions. A custom pick reaches `onPick` as its `:shortcode:` token.
    let custom: CustomEmojiPickerContent?
    /// The six Quick Reactions, shown as their own row where the picker offers them (the composer's
    /// panel, M-187), with `onEditQuickReactions` opening where they are edited.
    let quickReactions: [String]
    let onEditQuickReactions: (() -> Void)?
    /// Opens scrolled to the custom emoji (the + menu's Custom Emoji).
    let startsAtCustomEmoji: Bool
    /// Closes a picker that is not in a popover (Escape with an empty search).
    let onDismiss: (() -> Void)?
    let onPick: (String) -> Void

    @StateObject private var model = ChatEmojiPickerModel()
    @State private var query = ""
    /// The section at the top of the grid, reported by the sections as they scroll; nil until the
    /// first report, when the rail highlights the first section shown.
    @State private var visibleSection: ChatEmojiRailSelection?
    @State private var recentEmoji = ChatReactionDefaults.quick
    @State private var isBrowsingEmojiSets = false
    @Environment(\.dismiss) private var dismiss

    @State private var didScrollToStart = false

    init(
        disabledEmoji: Set<String> = [],
        custom: CustomEmojiPickerContent? = nil,
        quickReactions: [String] = [],
        onEditQuickReactions: (() -> Void)? = nil,
        startsAtCustomEmoji: Bool = false,
        onDismiss: (() -> Void)? = nil,
        onPick: @escaping (String) -> Void
    ) {
        self.disabledEmoji = disabledEmoji
        self.custom = custom
        self.quickReactions = quickReactions
        self.onEditQuickReactions = onEditQuickReactions
        self.startsAtCustomEmoji = startsAtCustomEmoji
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
                            focusOnAppear: true
                        )
                        .padding(.horizontal, ChatEmojiPickerMetrics.inset)
                        .padding(.top, ChatEmojiPickerMetrics.inset)
                        // The grid's own top margin and fade make up the rest of the gap.
                        .padding(.bottom, 2)
                        ChatEmojiGridContent(
                            model: model,
                            query: query,
                            recentEmoji: recentEmoji,
                            quickReactions: quickReactions,
                            onEditQuickReactions: onEditQuickReactions,
                            disabledEmoji: disabledEmoji,
                            custom: custom,
                            onPickStandard: { emoji in
                                recentEmoji = ChatEmojiRecents.record(emoji)
                                onPick(emoji)
                            },
                            onPickCustom: { onPick($0.token) },
                            onVisibleSectionChange: { visibleSection = $0 }
                        )
                        // Search results have none of the rail's sections, so the rail steps away
                        // while a query is shown rather than offering jumps to nothing.
                        if isShowingSections {
                            ChatEmojiCategoryRail(
                                sections: railSections,
                                selection: visibleSection ?? railSections.first,
                                proxy: proxy,
                                onSelect: { visibleSection = $0 },
                                onManageSets: custom?.emojiSets == nil ? nil : { isBrowsingEmojiSets = true }
                            )
                        }
                    }
                    // Once the catalog has drawn its sections, a picker opened for the custom emoji
                    // scrolls to them.
                    .onChange(of: model.catalog.entries.isEmpty) { _, isEmpty in
                        guard startsAtCustomEmoji, !isEmpty, !didScrollToStart else { return }
                        didScrollToStart = true
                        DispatchQueue.main.async {
                            proxy.scrollTo(ChatEmojiRailSelection.custom.scrollID, anchor: .top)
                            visibleSection = .custom
                        }
                    }
                }
                .pickerEscapeHandler {
                    if !query.isEmpty {
                        query = ""
                    } else if let onDismiss {
                        onDismiss()
                    } else {
                        dismiss()
                    }
                }
            }
        }
        .frame(width: ChatEmojiPickerMetrics.width, height: ChatEmojiPickerMetrics.height)
        // In a popover, an opaque page under the grid, drawn inside the popover's own outline, so the
        // transcript's dark bubbles never show through the emoji as bands and the popover keeps its
        // rim. The composer's panel brings its own glass (`composerFloatingPanel`).
        .background {
            if onDismiss == nil {
                Color.clear.pickerContentBackground()
            }
        }
        .task {
            recentEmoji = ChatEmojiRecents.values()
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
        .onChange(of: query) { visibleSection = nil }
    }

    private var isShowingSections: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The rail's jumps, only to sections the grid actually shows, in the grid's order.
    private var railSections: [ChatEmojiRailSelection] {
        var sections: [ChatEmojiRailSelection] = []
        if onEditQuickReactions != nil, !quickReactions.isEmpty {
            sections.append(.quick)
        }
        if !model.catalog.recents(from: recentEmoji).isEmpty {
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
    let onVisibleSectionChange: (ChatEmojiRailSelection) -> Void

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
                                    entries: model.catalog.recents(from: quickReactions),
                                    disabledEmoji: disabledEmoji,
                                    onEdit: onEditQuickReactions,
                                    onPick: onPickStandard
                                )
                                .reportsTopSection(.quick, to: onVisibleSectionChange)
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
                                .reportsTopSection(.recent, to: onVisibleSectionChange)
                                .id("recent")
                            }
                        }
                        if let custom {
                            if trimmed.isEmpty {
                                let groups = CustomEmojiSendCatalog.pickerGroups(custom.sendables)
                                ForEach(groups) { group in
                                    CustomEmojiPickerSection(
                                        title: group.title, emoji: group.emoji, content: custom,
                                        disabledEmoji: disabledEmoji, onPick: onPickCustom
                                    )
                                    .reportsTopSection(.custom, to: onVisibleSectionChange)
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
                            ForEach(ChatEmojiCategory.all) { category in
                                ChatEmojiSection(
                                    title: category.title,
                                    entries: model.catalog.entries(forGroup: category.id),
                                    disabledEmoji: disabledEmoji,
                                    onPick: onPickStandard
                                )
                                .reportsTopSection(.category(category.id), to: onVisibleSectionChange)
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
                .pickerScrollEdgeFade()
                .coordinateSpace(.named(chatEmojiGridCoordinateSpace))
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

/// The Quick Reactions row's last cell: a gray circle with an ellipsis, the size an emoji's hover
/// wash takes, so it reads as part of the row rather than a header link.
private struct ChatEmojiEditQuickReactionsCell: View {
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let title = L10n.string("Edit Quick Reactions in Settings")
        Button(action: action) {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(
                    isHovering ? WNColor.fillSecondaryHover : Color(nsColor: .secondarySystemFill),
                    in: Circle()
                )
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
            Text(entry.emoji)
                .font(.system(size: 24))
                // At its own size: a few glyphs (🫡) draw wider than the width the grid offers a
                // squeezed Text, which cut them off.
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

extension View {
    /// Reports `section` once this section reaches the top of the picker grid, so the rail follows
    /// scrolling rather than the last button pressed. A section counts while it spans a line just
    /// inside the grid's top edge; the gap between two sections changes nothing.
    fileprivate func reportsTopSection(
        _ section: ChatEmojiRailSelection,
        to report: @escaping (ChatEmojiRailSelection) -> Void
    ) -> some View {
        onGeometryChange(for: Bool.self) { proxy in
            let frame = proxy.frame(in: .named(chatEmojiGridCoordinateSpace))
            return frame.minY <= 1 && frame.maxY > 1
        } action: { isAtTop in
            if isAtTop { report(section) }
        }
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

extension View {
    /// The composer's emoji panel chrome (M-178, M-192): the `+` menu's glass panel, standing over
    /// the transcript with no tail, closed by a click outside it.
    func composerFloatingPanel(onOutsideClick: @escaping () -> Void) -> some View {
        background {
            ComposerSurfaceEventMonitor(onOutsideClick: onOutsideClick)
        }
        .composerGlassPanel(pageOpacity: 0.9)
    }
}
