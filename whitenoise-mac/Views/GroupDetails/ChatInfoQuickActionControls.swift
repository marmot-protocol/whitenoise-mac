//
//  ChatInfoQuickActionControls.swift
//  whitenoise-mac
//
//  Chat Info quick actions that are not plain buttons: the caption under every pill and the row
//  that spaces them (M-159, M-174), a glass pill that opens a native menu (Mute, Disappearing), the
//  Mute menu's items, and a direct chat's Follow pill.
//

import SwiftUI

/// One quick action: its pill, and under it a footnote caption, as iOS's `DetailsQuickAction`
/// (M-159). The caption is one line that shrinks a little before it truncates; it is hidden from
/// accessibility because the pill already carries the action's name.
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

/// The quick actions' row: one column per action, every column as wide as the widest caption or the
/// narrowest pill needs (narrowed to fit the pane). Each pill fills its column, so the pills share one
/// width and one gap, and the row stays centred whatever the captions measure (M-174).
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
        return max(ChatInfoActionMorphMetrics.pillHeight, min(widest, fitting))
    }

    private func rowWidth(column: CGFloat, count: Int) -> CGFloat {
        column * CGFloat(count) + spacing * CGFloat(count - 1)
    }
}

/// A quick action that opens a native menu: the same clear glass pill as
/// `ChatInfoGlassIconButton` (bordered before macOS 26), with the system's own menu under it, which
/// is glass on macOS 26.
struct ChatInfoGlassMenu<Content: View>: View {
    let symbol: String
    let help: String
    /// Drawn as the filled pill while what it controls is on (a disappearing timer, M-165).
    var isFilled = false
    @ViewBuilder let content: Content

    var body: some View {
        if isFilled {
            Menu {
                content
            } label: {
                ChatInfoGlassIconGlyph(symbol: symbol, isFilled: true)
                    .chatInfoFilledPill()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize(horizontal: false, vertical: true)
            .help(help)
            .accessibilityLabel(help)
        } else if #available(macOS 26.0, *) {
            // A menu's button ignores `.buttonStyle(.glass)` and draws a flat grey disc, so the
            // label carries the same clear glass pill as the quick actions beside it.
            Menu {
                content
            } label: {
                ChatInfoGlassIconGlyph(symbol: symbol)
                    .chatInfoPillFrame()
                    .glassEffect(.regular.interactive(), in: Capsule())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize(horizontal: false, vertical: true)
            .help(help)
            .accessibilityLabel(help)
        } else {
            Menu {
                content
            } label: {
                ChatInfoGlassIconGlyph(symbol: symbol)
                    .chatInfoPillWidth()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .buttonStyle(.bordered)
            .fixedSize(horizontal: false, vertical: true)
            .help(help)
            .accessibilityLabel(help)
        }
    }
}

/// The Mute menu: while muted, Off first (the bell, unmuting), then the fixed lengths, each with a
/// clock, then the mute with no end, with the muted bell (Chat Info's menus carry a symbol on every
/// item).
struct ChatMuteMenuItems: View {
    @Environment(\.locale) private var locale
    /// Mutes for the interval, or until turned back on for `nil`.
    let onMute: (TimeInterval?) -> Void
    /// Set while the chat is muted: draws Off, which unmutes (M-172).
    var onUnmute: (() -> Void)? = nil
    var selectedMode: ChatNotificationMode? = nil
    var isMuted = false
    var onSelectAll: (() -> Void)? = nil
    var onSelectDirectMentionsOnly: (() -> Void)? = nil

    var body: some View {
        // Menus draw their symbols only when asked to (K03, M-166).
        Group {
            if let onUnmute {
                Button(L10n.string("Off", locale: locale), systemImage: "bell", action: onUnmute)
                Divider()
            }

            if let onSelectAll, let onSelectDirectMentionsOnly {
                Toggle(
                    isOn: Binding(
                        get: { !isMuted && selectedMode == .all },
                        set: { _ in onSelectAll() }
                    )
                ) {
                    Label(L10n.string("All", locale: locale), systemImage: "bell")
                }

                Toggle(
                    isOn: Binding(
                        get: { !isMuted && selectedMode == .directMentionsOnly },
                        set: { _ in onSelectDirectMentionsOnly() }
                    )
                ) {
                    Label(L10n.string("Only Direct Mentions", locale: locale), systemImage: "bell.badge")
                }

                Divider()
            }

            let durations = ChatMuteDuration.allCases
            ForEach(durations.filter { $0.interval != nil }) { duration in
                Button(L10n.string(duration.titleKey, locale: locale), systemImage: "clock") {
                    onMute(duration.interval)
                }
            }

            let unending = durations.filter { $0.interval == nil }
            if !unending.isEmpty {
                Divider()
                ForEach(unending) { duration in
                    Button(L10n.string(duration.titleKey, locale: locale), systemImage: "bell.slash") {
                        onMute(nil)
                    }
                }
            }
        }
        .menuLabelIcons()
    }
}

/// A direct chat's Follow as a quick action: the person's follow state in the pill, the same
/// toggle as the profile's Follow button. Following draws a person with a minus, and a click unfollows,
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
                            symbol: isFollowing ? "person.badge.minus" : "person.badge.plus",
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
        ChatMuteMenuItems(onMute: { _ in }, onUnmute: {})
    }
    .padding()
}

#Preview("Captioned quick actions") {
    ChatInfoQuickActionsLayout {
        ChatInfoQuickAction(caption: "Mute") {
            ChatInfoGlassIconButton(symbol: "bell", help: "Mute", action: {})
        }
        ChatInfoQuickAction(caption: "1 week") {
            ChatInfoGlassIconButton(
                symbol: "timer", help: "Disappearing messages: 1 week", isFilled: true, action: {})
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
