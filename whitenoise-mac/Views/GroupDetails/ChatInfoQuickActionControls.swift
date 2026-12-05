//
//  ChatInfoQuickActionControls.swift
//  whitenoise-mac
//
//  Chat Info quick actions that are not plain buttons: the caption under every circle and the row
//  that spaces them (M-159), a glass circle that opens a native menu (Mute), the Mute menu's items
//  and its Mute Until… sheet (M-160), and a direct chat's Follow circle.
//

import SwiftUI

/// One quick action: its circle, and under it a footnote caption, as iOS's `DetailsQuickAction`
/// (M-159). The caption is one line that shrinks a little before it truncates; it is hidden from
/// accessibility because the circle already carries the action's name.
struct ChatInfoQuickAction<Control: View>: View {
    let caption: String
    @ViewBuilder let control: Control

    var body: some View {
        VStack(spacing: ChatInfoActionMorphMetrics.captionSpacing) {
            control
            Text(caption)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(ChatInfoActionMorphMetrics.captionMinimumScaleFactor)
                .accessibilityHidden(true)
        }
    }
}

/// The quick actions' row: one column per action, every column as wide as the widest caption needs
/// (never narrower than a circle, and narrowed to fit the pane), so the circles stay evenly spaced
/// and the row stays centred whatever the captions measure.
struct ChatInfoQuickActionsLayout: Layout {
    var spacing: CGFloat = ChatInfoActionMorphMetrics.actionSpacing

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let column = columnWidth(proposal: proposal, subviews: subviews)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        return CGSize(width: rowWidth(column: column, count: subviews.count), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let column = columnWidth(proposal: proposal, subviews: subviews)
        var x = bounds.midX - rowWidth(column: column, count: subviews.count) / 2
        for subview in subviews {
            subview.place(
                at: CGPoint(x: x + column / 2, y: bounds.minY),
                anchor: .top,
                proposal: ProposedViewSize(width: column, height: nil)
            )
            x += column + spacing
        }
    }

    private func columnWidth(proposal: ProposedViewSize, subviews: Subviews) -> CGFloat {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        guard let available = proposal.width, available.isFinite else { return widest }
        let count = CGFloat(subviews.count)
        let fitting = (available - spacing * (count - 1)) / count
        return max(ChatInfoActionMorphMetrics.circleDiameter, min(widest, fitting))
    }

    private func rowWidth(column: CGFloat, count: Int) -> CGFloat {
        column * CGFloat(count) + spacing * CGFloat(count - 1)
    }
}

/// A quick action that opens a native menu: the same clear glass circle as
/// `ChatInfoGlassIconButton` (bordered before macOS 26), with the system's own menu under it, which
/// is glass on macOS 26.
struct ChatInfoGlassMenu<Content: View>: View {
    let symbol: String
    let help: String
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            // A menu's button ignores `.buttonStyle(.glass)` and draws a flat grey disc, so the
            // label carries the same clear glass circle as the quick actions beside it.
            Menu {
                content
            } label: {
                ChatInfoGlassIconGlyph(symbol: symbol)
                    .frame(
                        width: ChatInfoActionMorphMetrics.circleDiameter,
                        height: ChatInfoActionMorphMetrics.circleDiameter
                    )
                    .contentShape(Circle())
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help(help)
            .accessibilityLabel(help)
        } else {
            Menu {
                content
            } label: {
                ChatInfoGlassIconGlyph(symbol: symbol)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .buttonStyle(.bordered)
            .fixedSize()
            .help(help)
            .accessibilityLabel(help)
        }
    }
}

/// The Mute menu: the fixed lengths, Mute Until… for a moment of the reader's choosing, then the
/// mute with no end. Text only, as the chat rows' Mute menu.
struct ChatMuteMenuItems: View {
    @Environment(\.locale) private var locale
    /// Mutes for the interval, or until turned back on for `nil`.
    let onMute: (TimeInterval?) -> Void
    let onMuteUntil: () -> Void

    var body: some View {
        let durations = ChatMuteDuration.allCases
        ForEach(durations.filter { $0.interval != nil }) { duration in
            Button(L10n.string(duration.titleKey, locale: locale)) { onMute(duration.interval) }
        }

        Divider()

        Button(L10n.string("Mute Until…", locale: locale), action: onMuteUntil)

        let unending = durations.filter { $0.interval == nil }
        if !unending.isEmpty {
            Divider()
            ForEach(unending) { duration in
                Button(L10n.string(duration.titleKey, locale: locale)) { onMute(nil) }
            }
        }
    }
}

/// Mute Until…: a Date field and a Time field, from a minute from now, and Mute (M-160). Each field
/// is the compact date picker, which opens the system's calendar popover from the date, instead of
/// the full graphical calendar and clock.
/// The Mute Until sheet's quick picks (M-160). Each is a fixed clock time, so it reads the same
/// whenever the sheet opens; one that would already be past, or is the day itself, is left out.
enum MuteUntilPreset: CaseIterable, Hashable {
    case tonight
    case tomorrow
    case thisWeekend
    case nextWeek

    var title: String {
        switch self {
        case .tonight: L10n.string("Tonight")
        case .tomorrow: L10n.string("Tomorrow")
        case .thisWeekend: L10n.string("This Weekend")
        case .nextWeek: L10n.string("Next Week")
        }
    }

    /// When notifications come back for this pick, or nil when it does not apply right now.
    func date(after now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        func at(_ hour: Int, daysFromToday days: Int) -> Date? {
            calendar.date(byAdding: .day, value: days, to: today)
                .flatMap { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: $0) }
        }
        switch self {
        case .tonight:
            // Only while there is still an evening ahead to mute through.
            guard calendar.component(.hour, from: now) < 19 else { return nil }
            return at(20, daysFromToday: 0)
        case .tomorrow:
            return at(8, daysFromToday: 1)
        case .thisWeekend:
            // On a Saturday or Sunday it is already the weekend.
            guard !calendar.isDateInWeekend(now) else { return nil }
            return nextDay(.saturday, after: today, calendar: calendar).flatMap { at(8, daysFromToday: $0) }
        case .nextWeek:
            return nextDay(.monday, after: today, calendar: calendar).flatMap { at(8, daysFromToday: $0) }
        }
    }

    private enum Weekday: Int {
        case monday = 2
        case saturday = 7
    }

    /// Days from `today` to the next given weekday, never today itself.
    private func nextDay(_ weekday: Weekday, after today: Date, calendar: Calendar) -> Int? {
        let current = calendar.component(.weekday, from: today)
        let days = (weekday.rawValue - current + 7) % 7
        return days == 0 ? 7 : days
    }
}

struct ChatMuteUntilSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// The moment notifications come back on.
    let onMute: (Date) -> Void

    /// Fixed when the sheet opens, so the earliest choice does not move under the pointer.
    @State private var earliest: Date
    @State private var deadline: Date
    /// The quick picks that are still ahead of the moment the sheet opened.
    private let presets: [(preset: MuteUntilPreset, date: Date)]

    init(onMute: @escaping (Date) -> Void) {
        self.onMute = onMute
        let now = Date.now
        let calendar = Calendar.current
        let earliest = calendar.date(byAdding: .minute, value: 1, to: now) ?? now
        _earliest = State(initialValue: earliest)
        _deadline = State(initialValue: calendar.date(byAdding: .hour, value: 1, to: now) ?? earliest)
        presets = MuteUntilPreset.allCases.compactMap { preset in
            preset.date(after: now, calendar: calendar).map { (preset, $0) }
        }
    }

    /// The pick the fields currently show, or none once they are edited by hand.
    private var selectedPreset: Binding<MuteUntilPreset?> {
        Binding(
            get: { presets.first { $0.date == deadline }?.preset },
            set: { choice in
                if let date = presets.first(where: { $0.preset == choice })?.date { deadline = date }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("Mute Until"))
                .font(.headline)

            Picker(L10n.string("Mute Until"), selection: selectedPreset) {
                ForEach(presets, id: \.preset) { item in
                    Text(item.preset.title).tag(Optional(item.preset))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            // Both fields edit the one moment; the range keeps either from choosing the past.
            Form {
                DatePicker(
                    L10n.string("Date"),
                    selection: $deadline,
                    in: earliest...,
                    displayedComponents: .date
                )
                DatePicker(
                    L10n.string("Time"),
                    selection: $deadline,
                    in: earliest...,
                    displayedComponents: .hourAndMinute
                )
            }
            .formStyle(.columns)
            .datePickerStyle(.compact)

            HStack(spacing: 8) {
                Spacer()
                Button(L10n.string("Cancel"), role: .cancel) { dismiss() }
                    .wnSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("Mute")) { onMute(deadline) }
                    .wnPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .fixedSize()
    }
}

/// A direct chat's Follow as a quick action: the person's follow state in the circle, the same
/// toggle as the profile's Follow button. Following draws a checked person, and a click unfollows,
/// as a muted bell unmutes.
struct ChatInfoFollowButton: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    let accountIdHex: String

    var body: some View {
        // Never offered for another identity on this device, as the profile's control.
        if workspace.canOfferFollow(accountIdHex: accountIdHex) {
            let status = workspace.contactFollowStatus(accountIdHex: accountIdHex)
            ChatInfoQuickAction(caption: L10n.string(caption(for: status), locale: locale)) {
                Group {
                    switch status {
                    case .loading:
                        ChatInfoGlassIconButton(
                            symbol: "person.badge.plus", help: L10n.string("Checking…", locale: locale)
                        ) {}
                        .disabled(true)

                    case .known(let isFollowing):
                        ChatInfoGlassIconButton(
                            symbol: isFollowing ? "person.fill.checkmark" : "person.badge.plus",
                            help: L10n.string(isFollowing ? "Unfollow" : "Follow", locale: locale)
                        ) {
                            Task { await workspace.toggleFollow(accountIdHex: accountIdHex) }
                        }
                        .disabled(workspace.isTogglingFollow)

                    case .unavailable:
                        // A failed read is a problem to retry, not a missing feature.
                        ChatInfoGlassIconButton(
                            symbol: "arrow.clockwise",
                            help: L10n.string("Couldn't check whether you follow this person.", locale: locale)
                        ) {
                            Task { await workspace.refreshFollowStatus(forContactIdHex: accountIdHex) }
                        }
                    }
                }
                .accessibilityIdentifier("inspector.action.follow")
            }
        }
    }

    /// Unfollow only while following; the action is Follow while the state is read or retried.
    private func caption(for status: ContactFollowStatus) -> String {
        if case .known(true) = status { return "Unfollow" }
        return "Follow"
    }
}

#Preview("Mute menu") {
    ChatInfoGlassMenu(symbol: "bell", help: "Mute") {
        ChatMuteMenuItems(onMute: { _ in }, onMuteUntil: {})
    }
    .padding()
}

#Preview("Mute Until") {
    ChatMuteUntilSheet(onMute: { _ in })
}

#Preview("Captioned quick actions") {
    ChatInfoQuickActionsLayout {
        ChatInfoQuickAction(caption: "Mute") {
            ChatInfoGlassIconButton(symbol: "bell", help: "Mute", action: {})
        }
        ChatInfoQuickAction(caption: "Disappearing") {
            ChatInfoGlassIconButton(symbol: "timer", help: "Disappearing messages", action: {})
        }
        ChatInfoQuickAction(caption: "Archive") {
            ChatInfoGlassIconButton(symbol: "archivebox", help: "Archive Group…", action: {})
        }
        ChatInfoQuickAction(caption: "Edit") {
            ChatInfoGlassIconButton(symbol: "pencil", help: "Edit Group Info", action: {})
        }
    }
    .frame(width: 348)
    .padding()
}

#Preview("Follow") {
    ChatInfoFollowButton(accountIdHex: "peer")
        .environment(WorkspaceState.preview())
        .padding()
}
