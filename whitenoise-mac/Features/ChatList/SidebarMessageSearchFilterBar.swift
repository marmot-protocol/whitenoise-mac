import MarmotKit
import SwiftUI

/// Compact monochrome Chat, Sender, and Date filter controls shown directly beneath the sidebar
/// search field. Filters map directly to MDK's native `TimelineMessageQueryFfi` parameters so
/// results are narrowed before pagination.
struct SidebarMessageSearchFilterBar: View {
    @Environment(\.locale) private var locale
    let model: SidebarGlobalSearchViewModel
    let chatOptions: [MessageSearchChatOption]
    let senderOptions: [MessageSearchSenderOption]
    @Binding var isDatePopoverPresented: Bool
    var calendar: Calendar = .autoupdatingCurrent
    var now: () -> Date = { Date() }

    private var selectedChatTitle: String? {
        guard let groupId = model.filters.normalizedGroupIdHex else { return nil }
        return chatOptions.first { $0.groupIdHex == groupId }?.title
    }

    private var selectedSenderTitle: String? {
        guard let senderId = model.filters.normalizedSenderAccountIdHex else { return nil }
        if let option = senderOptions.first(where: { $0.accountIdHex == senderId }) {
            return option.isSelf ? L10n.string("You", locale: locale) : option.displayName
        }
        return senderId.count > 12 ? "\(senderId.prefix(8))…\(senderId.suffix(4))" : senderId
    }

    private var selectedDateTitle: String? {
        guard let range = model.filters.normalizedDateRange else { return nil }
        return Self.dateRangeLabel(range, locale: locale, calendar: calendar)
    }

    var body: some View {
        SidebarFilterChipFlowLayout(spacing: 4) {
            Menu {
                Button {
                    model.setChatFilter(nil)
                } label: {
                    filterMenuItemLabel(
                        L10n.string("All Chats", locale: locale),
                        isSelected: model.filters.normalizedGroupIdHex == nil
                    )
                }
                if !chatOptions.isEmpty {
                    Divider()
                    ForEach(chatOptions) { option in
                        Button {
                            model.setChatFilter(option.groupIdHex)
                        } label: {
                            filterMenuItemLabel(
                                option.title,
                                isSelected: model.filters.normalizedGroupIdHex == option.groupIdHex
                            )
                        }
                    }
                }
            } label: {
                SidebarMessageSearchFilterChip(
                    title: selectedChatTitle ?? L10n.string("Chat", locale: locale),
                    systemImage: "bubble.left.and.bubble.right",
                    isActive: selectedChatTitle != nil,
                    maxWidth: 168
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help(selectedChatTitle ?? L10n.string("Filter by chat", locale: locale))
            .accessibilityLabel(L10n.string("Filter by chat", locale: locale))
            .accessibilityValue(selectedChatTitle ?? L10n.string("All Chats", locale: locale))
            .accessibilityIdentifier("message.search.filter.chat")

            Menu {
                Button {
                    model.setSenderFilter(nil)
                } label: {
                    filterMenuItemLabel(
                        L10n.string("Anyone", locale: locale),
                        isSelected: model.filters.normalizedSenderAccountIdHex == nil
                    )
                }
                if !senderOptions.isEmpty {
                    Divider()
                    ForEach(senderOptions) { option in
                        Button {
                            model.setSenderFilter(option.accountIdHex)
                        } label: {
                            filterMenuItemLabel(
                                option.isSelf ? L10n.string("You", locale: locale) : option.displayName,
                                isSelected: model.filters.normalizedSenderAccountIdHex == option.accountIdHex
                            )
                        }
                    }
                }
            } label: {
                SidebarMessageSearchFilterChip(
                    title: selectedSenderTitle ?? L10n.string("Sender", locale: locale),
                    systemImage: "person",
                    isActive: model.filters.normalizedSenderAccountIdHex != nil,
                    maxWidth: 168
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help(selectedSenderTitle ?? L10n.string("Filter by sender", locale: locale))
            .accessibilityLabel(L10n.string("Filter by sender", locale: locale))
            .accessibilityValue(selectedSenderTitle ?? L10n.string("Anyone", locale: locale))
            .accessibilityIdentifier("message.search.filter.sender")

            Button {
                isDatePopoverPresented.toggle()
            } label: {
                SidebarMessageSearchFilterChip(
                    title: selectedDateTitle ?? L10n.string("Date", locale: locale),
                    systemImage: "calendar",
                    isActive: model.filters.normalizedDateRange != nil
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: true)
            .help(selectedDateTitle ?? L10n.string("Filter by date", locale: locale))
            .accessibilityLabel(L10n.string("Filter by date", locale: locale))
            .accessibilityValue(selectedDateTitle ?? L10n.string("Any Date", locale: locale))
            .accessibilityIdentifier("message.search.filter.date")
            .popover(isPresented: $isDatePopoverPresented, arrowEdge: .bottom) {
                SidebarMessageSearchDatePopover(
                    dateRange: Binding(
                        get: { model.filters.normalizedDateRange },
                        set: { model.setDateRangeFilter($0) }
                    ),
                    calendar: calendar,
                    now: now,
                    onDismiss: { isDatePopoverPresented = false }
                )
                .environment(\.locale, locale)
            }

            if model.hasActiveFilters {
                Button {
                    isDatePopoverPresented = false
                    model.clearFilters()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.string("Clear Filters", locale: locale))
                .accessibilityLabel(L10n.string("Clear Filters", locale: locale))
                .accessibilityIdentifier("message.search.filters.clear")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.search.filters")
    }

    @ViewBuilder
    private func filterMenuItemLabel(_ title: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    static func dateRangeLabel(
        _ range: MessageSearchDateRange,
        locale: Locale,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMMd")

        switch (range.startDate, range.endDate) {
        case (let start?, let end?):
            if calendar.isDate(start, inSameDayAs: end) {
                return formatter.string(from: start)
            }
            return String(
                format: L10n.string("%@ – %@", locale: locale),
                formatter.string(from: start),
                formatter.string(from: end)
            )
        case (let start?, nil):
            return String(format: L10n.string("From %@", locale: locale), formatter.string(from: start))
        case (nil, let end?):
            return String(format: L10n.string("Until %@", locale: locale), formatter.string(from: end))
        case (nil, nil):
            return L10n.string("Any Date", locale: locale)
        }
    }
}

/// Left-aligned wrapping layout so Chat, Sender, and Date chips sit on one row when idle and wrap
/// cleanly inside the 300 pt sidebar when active with long titles, date ranges, or translations.
nonisolated private struct SidebarFilterChipFlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = Self.chipSize(subview, maxWidth: maxWidth)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = Self.chipSize(subview, maxWidth: bounds.width)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }

    private static func chipSize(_ subview: LayoutSubview, maxWidth: CGFloat) -> CGSize {
        let natural = subview.sizeThatFits(.unspecified)
        guard maxWidth.isFinite, natural.width > maxWidth else { return natural }
        return subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
    }
}

private struct SidebarMessageSearchFilterChip: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    var maxWidth: CGFloat? = nil

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(isActive ? WNColor.fillContentPrimary : Color.secondary)
        .padding(.horizontal, 8)
        .frame(maxWidth: maxWidth, alignment: .leading)
        .frame(height: 24)
        .background {
            if isActive {
                Capsule().fill(WNColor.fillPrimary)
            } else {
                Capsule()
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        Capsule()
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    }
            }
        }
        .contentShape(Capsule())
    }
}

/// Native date-range popover offering quick presets (Today, Last 7 Days, Last 30 Days) and
/// explicit inclusive From / To calendar pickers.
struct SidebarMessageSearchDatePopover: View {
    @Environment(\.locale) private var locale
    @Binding var dateRange: MessageSearchDateRange?
    var calendar: Calendar = .autoupdatingCurrent
    var now: () -> Date = { Date() }
    var onDismiss: () -> Void = {}

    private var todayRange: MessageSearchDateRange {
        MessageSearchDateRange.today(now: now(), calendar: calendar)
    }

    private var last7DaysRange: MessageSearchDateRange {
        MessageSearchDateRange.lastDays(7, now: now(), calendar: calendar)
    }

    private var last30DaysRange: MessageSearchDateRange {
        MessageSearchDateRange.lastDays(30, now: now(), calendar: calendar)
    }

    private var hasStartDate: Binding<Bool> {
        Binding(
            get: { dateRange?.startDate != nil },
            set: { enabled in
                var next = dateRange ?? MessageSearchDateRange()
                if enabled {
                    let defaultDay = calendar.startOfDay(for: next.endDate ?? now())
                    next.startDate = defaultDay
                } else {
                    next.startDate = nil
                }
                dateRange = next.isEmpty ? nil : next.normalized(calendar: calendar)
            }
        )
    }

    private var hasEndDate: Binding<Bool> {
        Binding(
            get: { dateRange?.endDate != nil },
            set: { enabled in
                var next = dateRange ?? MessageSearchDateRange()
                if enabled {
                    let today = calendar.startOfDay(for: now())
                    let defaultDay = next.startDate.map { max($0, today) } ?? today
                    next.endDate = defaultDay
                } else {
                    next.endDate = nil
                }
                dateRange = next.isEmpty ? nil : next.normalized(calendar: calendar)
            }
        )
    }

    private var startDateBinding: Binding<Date> {
        Binding(
            get: { dateRange?.startDate ?? calendar.startOfDay(for: now()) },
            set: { picked in
                let day = calendar.startOfDay(for: picked)
                var next = dateRange ?? MessageSearchDateRange()
                next.startDate = day
                if let end = next.endDate, end < day {
                    next.endDate = day
                }
                dateRange = next.normalized(calendar: calendar)
            }
        )
    }

    private var endDateBinding: Binding<Date> {
        Binding(
            get: { dateRange?.endDate ?? calendar.startOfDay(for: now()) },
            set: { picked in
                let day = calendar.startOfDay(for: picked)
                var next = dateRange ?? MessageSearchDateRange()
                next.endDate = day
                if let start = next.startDate, start > day {
                    next.startDate = day
                }
                dateRange = next.normalized(calendar: calendar)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                presetButton(
                    title: L10n.string("Today", locale: locale),
                    range: todayRange,
                    identifier: "message.search.filter.date.today"
                )
                presetButton(
                    title: L10n.string("Last 7 Days", locale: locale),
                    range: last7DaysRange,
                    identifier: "message.search.filter.date.last7"
                )
                presetButton(
                    title: L10n.string("Last 30 Days", locale: locale),
                    range: last30DaysRange,
                    identifier: "message.search.filter.date.last30"
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    WNToggle(L10n.string("From", locale: locale), isOn: hasStartDate, presentation: .checkbox)
                        .accessibilityIdentifier("message.search.filter.date.fromToggle")
                    Spacer(minLength: 8)
                    if dateRange?.startDate != nil {
                        DatePicker(
                            L10n.string("From", locale: locale),
                            selection: startDateBinding,
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .accessibilityIdentifier("message.search.filter.date.fromPicker")
                    }
                }

                HStack(spacing: 8) {
                    WNToggle(L10n.string("To", locale: locale), isOn: hasEndDate, presentation: .checkbox)
                        .accessibilityIdentifier("message.search.filter.date.toToggle")
                    Spacer(minLength: 8)
                    if dateRange?.endDate != nil {
                        DatePicker(
                            L10n.string("To", locale: locale),
                            selection: endDateBinding,
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .accessibilityIdentifier("message.search.filter.date.toPicker")
                    }
                }
            }

            Divider()

            HStack {
                Button(L10n.string("Clear Date", locale: locale)) {
                    dateRange = nil
                }
                .wnSecondaryButtonStyle()
                .controlSize(.small)
                .disabled(dateRange == nil)
                .accessibilityIdentifier("message.search.filter.date.clear")

                Spacer(minLength: 0)

                Button(L10n.string("Done", locale: locale), action: onDismiss)
                    .wnPrimaryButtonStyle()
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(minWidth: 256)
        .onExitCommand(perform: onDismiss)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.search.filter.date.popover")
    }

    private func presetButton(title: String, range: MessageSearchDateRange, identifier: String) -> some View {
        let isSelected = dateRange?.normalized(calendar: calendar) == range
        return Button {
            dateRange = range
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(isSelected ? WNColor.fillContentPrimary : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background {
                    if isSelected {
                        Capsule().fill(WNColor.fillPrimary)
                    } else {
                        Capsule()
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay {
                                Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                            }
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// Builds deduplicated, nickname-aware Chat and Sender filter options for the sidebar search bar.
nonisolated enum SidebarMessageSearchFilterOptions {
    static func chatOptions(from chats: [ChatItem]) -> [MessageSearchChatOption] {
        var seen = Set<String>()
        return chats.compactMap { chat in
            guard seen.insert(chat.id).inserted else { return nil }
            return MessageSearchChatOption(groupIdHex: chat.id, title: chat.title)
        }
        .sorted { lhs, rhs in
            let order = lhs.title.localizedStandardCompare(rhs.title)
            return order == .orderedSame ? lhs.groupIdHex < rhs.groupIdHex : order == .orderedAscending
        }
    }

    static func senderOptions(
        localAccountIdHex: String?,
        localDisplayName: String,
        chats: [ChatItem],
        filteredGroupIdHex: String?,
        selectedChatMembers: [MessageSearchSenderOption],
        cachedGroupMembers: [String: [GroupMemberDetailsFfi]],
        results: [GlobalMessageSearchResult],
        nicknames: ContactNicknames,
        blockedSenders: Set<String>,
        hasKnownBlockList: Bool = true
    ) -> [MessageSearchSenderOption] {
        let selfHex = localAccountIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let blocked = Set(blockedSenders.map { $0.lowercased() })
        var byId: [String: MessageSearchSenderOption] = [:]

        func isHidden(_ id: String, isSelf: Bool) -> Bool {
            !isSelf && (!hasKnownBlockList || blocked.contains(id))
        }

        func insert(accountIdHex raw: String, fallbackName: String?) {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty else { return }
            let isSelf = id == selfHex
            if isHidden(id, isSelf: isSelf) { return }
            let resolved: String
            if isSelf {
                resolved = PeerDisplayText.sanitize(localDisplayName) ?? abbreviated(id)
            } else if let nickname = nicknames.nickname(forContactAccountIdHex: id) {
                resolved = nickname
            } else if let fallback = PeerDisplayText.sanitize(fallbackName) {
                resolved = fallback
            } else {
                resolved = abbreviated(id)
            }
            if let existing = byId[id] {
                if existing.displayName == abbreviated(id), resolved != abbreviated(id) {
                    byId[id] = MessageSearchSenderOption(accountIdHex: id, displayName: resolved, isSelf: isSelf)
                }
            } else {
                byId[id] = MessageSearchSenderOption(accountIdHex: id, displayName: resolved, isSelf: isSelf)
            }
        }

        func insertOption(_ option: MessageSearchSenderOption) {
            guard !isHidden(option.accountIdHex, isSelf: option.isSelf) else { return }
            if let existing = byId[option.accountIdHex] {
                if existing.displayName == abbreviated(option.accountIdHex),
                    option.displayName != abbreviated(option.accountIdHex)
                {
                    byId[option.accountIdHex] = option
                }
            } else {
                byId[option.accountIdHex] = option
            }
        }

        if let selfHex, !selfHex.isEmpty {
            insert(accountIdHex: selfHex, fallbackName: localDisplayName)
        }

        if let groupId = filteredGroupIdHex {
            for option in selectedChatMembers {
                insertOption(option)
            }
            if let cached = cachedGroupMembers[groupId] {
                for member in cached {
                    let normalizedID = member.memberIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if let option = member.messageSearchSenderOption(
                        localAccountIdHex: localAccountIdHex,
                        localDisplayName: localDisplayName,
                        nicknames: nicknames,
                        isBlocked: isHidden(normalizedID, isSelf: normalizedID == selfHex)
                    ) {
                        insertOption(option)
                    }
                }
            }
            if let chat = chats.first(where: { $0.id == groupId }),
                let peerId = chat.directPeerAccountIdHex
            {
                insert(accountIdHex: peerId, fallbackName: chat.title)
            }
        } else {
            for chat in chats {
                if let peerId = chat.directPeerAccountIdHex {
                    insert(accountIdHex: peerId, fallbackName: chat.title)
                }
            }
            for members in cachedGroupMembers.values {
                for member in members {
                    let normalizedID = member.memberIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if let option = member.messageSearchSenderOption(
                        localAccountIdHex: localAccountIdHex,
                        localDisplayName: localDisplayName,
                        nicknames: nicknames,
                        isBlocked: isHidden(normalizedID, isSelf: normalizedID == selfHex)
                    ) {
                        insertOption(option)
                    }
                }
            }
        }

        for result in results where filteredGroupIdHex == nil || result.groupId == filteredGroupIdHex {
            insert(accountIdHex: result.senderId, fallbackName: result.senderName)
        }

        return byId.values.sorted { lhs, rhs in
            if lhs.isSelf != rhs.isSelf { return lhs.isSelf }
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            return order == .orderedSame ? lhs.accountIdHex < rhs.accountIdHex : order == .orderedAscending
        }
    }

    private static func abbreviated(_ value: String) -> String {
        guard value.count > 12 else { return value }
        return "\(value.prefix(8))…\(value.suffix(4))"
    }
}

#Preview("Sidebar search filter bar — inactive") {
    @Previewable @State var isDateOpen = false
    let model = SidebarGlobalSearchViewModel(debounce: .zero)
    SidebarMessageSearchFilterBar(
        model: model,
        chatOptions: [
            MessageSearchChatOption(groupIdHex: "g1", title: "Design Crew"),
            MessageSearchChatOption(groupIdHex: "g2", title: "Book Club"),
        ],
        senderOptions: [
            MessageSearchSenderOption(accountIdHex: "self", displayName: "You", isSelf: true),
            MessageSearchSenderOption(accountIdHex: "ana", displayName: "Ana", isSelf: false),
        ],
        isDatePopoverPresented: $isDateOpen
    )
    .padding()
    .frame(width: MessagesLayout.chatListColumnWidth)
}

#Preview("Sidebar search filter bar — active") {
    @Previewable @State var isDateOpen = false
    let model = SidebarGlobalSearchViewModel(debounce: .zero)
    model.setChatFilter("g1")
    model.setSenderFilter("ana")
    model.setDateRangeFilter(MessageSearchDateRange.lastDays(7))
    return SidebarMessageSearchFilterBar(
        model: model,
        chatOptions: [
            MessageSearchChatOption(groupIdHex: "g1", title: "Design Crew"),
            MessageSearchChatOption(groupIdHex: "g2", title: "Book Club"),
        ],
        senderOptions: [
            MessageSearchSenderOption(accountIdHex: "self", displayName: "You", isSelf: true),
            MessageSearchSenderOption(accountIdHex: "ana", displayName: "Ana", isSelf: false),
        ],
        isDatePopoverPresented: $isDateOpen
    )
    .padding()
    .frame(width: MessagesLayout.chatListColumnWidth)
}

#Preview("Sidebar search filter chip") {
    HStack(spacing: 8) {
        SidebarMessageSearchFilterChip(title: "Chat", systemImage: "bubble.left.and.bubble.right", isActive: false)
        SidebarMessageSearchFilterChip(
            title: "Design Crew", systemImage: "bubble.left.and.bubble.right", isActive: true)
    }
    .padding()
}

#Preview("Sidebar search date popover") {
    @Previewable @State var range: MessageSearchDateRange? = MessageSearchDateRange.lastDays(7)
    SidebarMessageSearchDatePopover(dateRange: $range)
}
