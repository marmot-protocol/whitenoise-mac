//
//  SettingsSidebarView.swift
//  whitenoise-mac
//
//  Native macOS Settings sidebar (S01): active profile summary/QR and Add Profile at the top,
//  the #1036 category list in a native sidebar `List(selection:)`, clearly separated destructive
//  account actions at the bottom, and the app version footer.
//

import AppKit
import SwiftUI

struct SettingsSidebarView: View {
    @Environment(\.locale) private var locale
    let coordinator: SettingsWindowCoordinator
    let account: AccountItem
    let devicesAvailable: Bool
    let isAccountMutationInProgress: Bool
    let preferredLocale: Locale

    /// Hosted here rather than on the Sign Out row: a sheet anchored to a list row scrolls the
    /// list to reveal that row when it opens, which pushes the identity row under the window
    /// controls.
    @State private var isSigningOut = false

    private var selection: Binding<SettingsPage?> {
        Binding(
            get: { coordinator.parentPage },
            set: { destination in
                guard let destination else { return }
                select(destination)
            }
        )
    }

    var body: some View {
        List(selection: selection) {
            Section {
                SettingsSidebarActiveProfileRow(
                    account: account,
                    preferredLocale: preferredLocale
                )
                SettingsSidebarAddProfileRow(onAddProfile: coordinator.beginAddProfile)
            }

            ForEach(
                Array(
                    SettingsPage.sidebarGroups.map {
                        Self.visiblePages(in: $0, devicesAvailable: devicesAvailable)
                    }.enumerated()
                ),
                id: \.offset
            ) { _, group in
                Section {
                    ForEach(group) { page in
                        SettingsSidebarCategoryRow(
                            page: page,
                            isSelected: coordinator.parentPage == page,
                            hasOpenChild: coordinator.parentPage == page
                                && (coordinator.page != page || coordinator.step != nil),
                            onReselect: {
                                coordinator.navigate(to: page)
                            }
                        )
                        .tag(page)
                    }
                }
            }

            SettingsSidebarDestructiveSection(
                isDeleteProfileSelected: coordinator.parentPage == .deleteProfile,
                isDisabled: isAccountMutationInProgress,
                onSignOut: { isSigningOut = true }
            )
        }
        .listStyle(.sidebar)
        .textSelection(.disabled)
        .accessibilityIdentifier("settings.sidebar")
        // The version sits in the list's bottom inset, so the last rows scroll up above it rather
        // than under a divider, and the rows clear the window controls at the top.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SettingsSidebarVersionFoot()
        }
        .settingsSidebarScrollEdges()
        .sheet(isPresented: $isSigningOut) {
            SignOutSheet(account: account)
                .environment(\.locale, preferredLocale)
        }
    }

    /// Navigates from the sidebar, refusing Delete Profile while an account mutation is active.
    func select(_ destination: SettingsPage) {
        if destination == .deleteProfile && isAccountMutationInProgress {
            return
        }
        coordinator.navigate(to: destination)
    }

    /// Devices is listed only when linking is available on the active runtime.
    static func visiblePages(in group: [SettingsPage], devicesAvailable: Bool) -> [SettingsPage] {
        group.filter { $0 != .devices || devicesAvailable }
    }
}

private struct SettingsSidebarActiveProfileRow: View {
    @Environment(\.locale) private var locale
    let account: AccountItem
    let preferredLocale: Locale
    @State private var isQRPresented = false

    var body: some View {
        Button {
            isQRPresented = true
        } label: {
            HStack(spacing: 10) {
                // The display name, not `account.initials`: the avatar derives the same two
                // letters the Profile page and the profile switcher show.
                ProfileImageAvatarView(
                    seed: account.accountIdHex,
                    initials: account.displayName,
                    sanitizedPictureURL: account.sanitizedPictureURL,
                    size: MessagesLayout.settingsProfileAvatarSize,
                    isSelected: false
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    CopyableKeyLabel(
                        accountIdHex: account.accountIdHex,
                        head: 8,
                        tail: 6,
                        showsCopyButton: false
                    )
                }

                Spacer(minLength: 0)

                Image(systemName: "qrcode")
                    .font(.body)
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, SettingsSidebarRowMetrics.horizontalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .help(L10n.string("Show npub QR code", locale: locale))
        .accessibilityIdentifier("settings.sidebar.active-profile")
        .sheet(isPresented: $isQRPresented) {
            PublicIdentityQRCodeSheet(
                account: account,
                displayName: account.displayName
            )
            .environment(\.locale, preferredLocale)
        }
    }
}

private struct SettingsSidebarAddProfileRow: View {
    @Environment(\.locale) private var locale
    let onAddProfile: () -> Void

    var body: some View {
        Button(action: onAddProfile) {
            Label {
                Text(L10n.string("Add Profile…", locale: locale))
                    .fontWeight(.regular)
            } icon: {
                Image(systemName: "person.badge.plus")
                    .foregroundStyle(.primary)
            }
            .settingsSidebarRowContent(isSelected: false)
        }
        .buttonStyle(.plain)
        .listItemTint(.monochrome)
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("settings.sidebar.add-profile")
    }
}

/// Every sidebar row sets `.listItemTint(.monochrome)`: the sidebar list style otherwise tints
/// row symbols with the accent. Symbols are template symbols in primary ink (M-22, M-33), and the
/// selected row wears the main sidebar's quiet gray fill with primary text (M-36) instead of the
/// list's own highlight.
private struct SettingsSidebarCategoryRow: View {
    let page: SettingsPage
    let isSelected: Bool
    let hasOpenChild: Bool
    let onReselect: () -> Void

    var body: some View {
        Group {
            if hasOpenChild {
                // Clicking an already-selected parent row (for example Data Usage while viewing
                // Manage Storage) does not change `List(selection:)`, so wrap the active parent in
                // a plain button to return from the nested sub-page.
                Button(action: onReselect) {
                    SettingsSidebarCategoryLabel(page: page)
                        .settingsSidebarRowContent(isSelected: isSelected)
                }
                .buttonStyle(.plain)
            } else {
                SettingsSidebarCategoryLabel(page: page)
                    .settingsSidebarRowContent(isSelected: isSelected)
            }
        }
        .listItemTint(.monochrome)
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier(page.sidebarAccessibilityIdentifier)
    }
}

private struct SettingsSidebarCategoryLabel: View {
    @Environment(\.locale) private var locale
    let page: SettingsPage

    var body: some View {
        Label {
            // An explicit weight: a row view the list reuses can otherwise keep the bold the
            // list gives a selected row, so a previously selected row stays bold. The quiet fill
            // is the only selection cue (M-36).
            Text(page.title(in: locale))
                .fontWeight(.regular)
        } icon: {
            Image(systemName: page.systemImage)
                .foregroundStyle(.primary)
        }
    }
}

private struct SettingsSidebarDestructiveSection: View {
    @Environment(\.locale) private var locale
    let isDeleteProfileSelected: Bool
    let isDisabled: Bool
    let onSignOut: () -> Void

    var body: some View {
        Section {
            Label {
                Text(SettingsPage.deleteProfile.title(in: locale))
                    .fontWeight(.regular)
            } icon: {
                Image(systemName: SettingsPage.deleteProfile.systemImage)
                    .foregroundStyle(.primary)
            }
            .settingsSidebarRowContent(isSelected: isDeleteProfileSelected)
            .tag(SettingsPage.deleteProfile)
            .listItemTint(.monochrome)
            .listRowInsets(EdgeInsets())
            .disabled(isDisabled)
            .selectionDisabled(isDisabled)
            .accessibilityIdentifier(SettingsPage.deleteProfile.sidebarAccessibilityIdentifier)

            Button(action: onSignOut) {
                // Neutral like every sidebar row (M-5, M-22): red belongs only to the sheet's
                // confirming action. The ellipsis says a sheet follows (M-30).
                Label {
                    Text(L10n.string("Sign Out…", locale: locale))
                        .fontWeight(.regular)
                } icon: {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(.primary)
                }
                .settingsSidebarRowContent(isSelected: false)
            }
            .buttonStyle(.plain)
            .listItemTint(.monochrome)
            .listRowInsets(EdgeInsets())
            .disabled(isDisabled)
            .accessibilityIdentifier("settings.sidebar.sign-out")
        }
    }
}

/// The app version under the list, in the list's bottom inset.
private struct SettingsSidebarVersionFoot: View {
    var body: some View {
        SettingsVersionFooter()
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background { SettingsSidebarFootBackground() }
    }
}

/// On macOS 26 the list's soft bottom scroll edge already keeps rows from reading through the
/// version, so the foot needs no backing of its own. Earlier releases have no edge effect, so it
/// takes the bar material there.
private struct SettingsSidebarFootBackground: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            Color.clear
        } else {
            Rectangle().fill(.bar)
        }
    }
}

/// The sidebar rows' inner geometry, matching the main sidebar's chat rows.
private enum SettingsSidebarRowMetrics {
    static let horizontalPadding: CGFloat = 8
    static let selectionCornerRadius: CGFloat = 10
}

/// The selected row's quiet fill: the system's own unemphasized selection gray, which is already
/// neutral and does not change with focus (M-36).
private struct SettingsSidebarSelectionFill: View {
    let isSelected: Bool

    var body: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: SettingsSidebarRowMetrics.selectionCornerRadius, style: .continuous)
                .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
        } else {
            Color.clear
        }
    }
}

/// Turns off the sidebar list's own selection drawing for the row it sits in, so the accent
/// highlight never shows under `SettingsSidebarSelectionFill`. SwiftUI has no modifier for a
/// `List`'s selection highlight on macOS, and the selection itself has to stay for arrow-key
/// navigation, so this sets the hosting AppKit row view's `selectionHighlightStyle` to `.none`.
/// It re-checks on layout and drawing because the table reuses row views.
private struct SettingsSidebarRowHighlightSuppressor: NSViewRepresentable {
    func makeNSView(context: Context) -> SuppressingView { SuppressingView() }

    func updateNSView(_ nsView: SuppressingView, context: Context) {
        nsView.suppressEnclosingRowHighlight()
    }

    final class SuppressingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            suppressEnclosingRowHighlight()
        }

        override func layout() {
            super.layout()
            suppressEnclosingRowHighlight()
        }

        override func viewWillDraw() {
            super.viewWillDraw()
            suppressEnclosingRowHighlight()
        }

        /// Never takes a click: the row underneath does.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func suppressEnclosingRowHighlight() {
            var ancestor = superview
            while let view = ancestor {
                if let rowView = view as? NSTableRowView {
                    if rowView.selectionHighlightStyle != .none { rowView.selectionHighlightStyle = .none }
                    return
                }
                if view is NSTableView { return }
                ancestor = view.superview
            }
        }
    }
}

extension View {
    /// A sidebar row's shared geometry and selection: the same inner padding on every row, a
    /// whole-row target, and the main sidebar's quiet gray fill when selected, with the list's own
    /// highlight switched off (M-36). Pair it with `.listRowInsets(EdgeInsets())` on the row.
    fileprivate func settingsSidebarRowContent(isSelected: Bool) -> some View {
        padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsSidebarRowMetrics.horizontalPadding)
            .contentShape(Rectangle())
            .background {
                SettingsSidebarSelectionFill(isSelected: isSelected)
                    .background { SettingsSidebarRowHighlightSuppressor() }
            }
    }

    /// The top edge keeps the sidebar's default effect: a hard edge would draw a hairline and a
    /// shaded band under the window controls. The bottom edge is soft, so rows fade under the
    /// version. macOS 26 and later only.
    @ViewBuilder
    fileprivate func settingsSidebarScrollEdges() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.automatic, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            self
        }
    }
}

#Preview("Settings sidebar version foot") {
    SettingsSidebarVersionFoot()
        .frame(width: 260)
}

#Preview("Settings sidebar") {
    let workspace = WorkspaceState.preview()
    let coordinator = SettingsWindowCoordinator(workspace: workspace)
    SettingsSidebarView(
        coordinator: coordinator,
        account: AccountItem.samples[0],
        devicesAvailable: true,
        isAccountMutationInProgress: false,
        preferredLocale: .current
    )
    .environment(workspace)
    .frame(width: 260, height: 640)
}
