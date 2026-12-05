//
//  ChatInfoQuickActionControls.swift
//  whitenoise-mac
//
//  Chat Info quick actions that are not plain buttons: a glass circle that opens a native menu
//  (Mute), the Mute menu's items and its Mute Until… sheet, and a direct chat's Follow circle.
//

import SwiftUI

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

/// Mute Until…: a calendar and a time, from a minute from now, and Mute.
struct ChatMuteUntilSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// The moment notifications come back on.
    let onMute: (Date) -> Void

    /// Fixed when the sheet opens, so the earliest choice does not move under the pointer.
    @State private var earliest: Date
    @State private var deadline: Date

    init(onMute: @escaping (Date) -> Void) {
        self.onMute = onMute
        let now = Date.now
        let calendar = Calendar.current
        let earliest = calendar.date(byAdding: .minute, value: 1, to: now) ?? now
        _earliest = State(initialValue: earliest)
        _deadline = State(initialValue: calendar.date(byAdding: .hour, value: 1, to: now) ?? earliest)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("Mute Until"))
                .font(.headline)

            DatePicker(
                L10n.string("Mute Until"),
                selection: $deadline,
                in: earliest...,
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
            .frame(maxWidth: .infinity)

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
            switch workspace.contactFollowStatus(accountIdHex: accountIdHex) {
            case .loading:
                ChatInfoGlassIconButton(symbol: "person.badge.plus", help: L10n.string("Checking…", locale: locale)) {}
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

#Preview("Follow") {
    ChatInfoFollowButton(accountIdHex: "peer")
        .environment(WorkspaceState.preview())
        .padding()
}
