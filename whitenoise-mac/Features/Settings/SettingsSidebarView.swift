//
//  SettingsSidebarView.swift
//  whitenoise-mac
//
//  Native macOS Settings sidebar (S01): a profile card at the top (the active profile with its QR,
//  then Add Profile… or Switch Profile, as on iOS; Switch Profile drops the chat list's profile panel down under the card), the #1036 category list in a native sidebar `List(selection:)`, clearly separated destructive
//  account actions at the bottom, and the app version footer.
//

import AppKit
import SwiftUI

struct SettingsSidebarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let coordinator: SettingsWindowCoordinator
    let account: AccountItem
    let devicesAvailable: Bool
    var devicesBadgeCount: Int = 0
    var isPostQuantumReady: Bool = false
    let isAccountMutationInProgress: Bool
    let preferredLocale: Locale
    /// Every signed-in profile, the active one included. With two or more, the profile card offers
    /// Switch Profile instead of Add Profile….
    var signedInAccounts: [AccountItem] = []
    /// Selects another signed-in profile the way the chat list's profile switcher does.
    var onSelectAccount: (AccountItem) -> Void = { _ in }
    /// Unread counts for the profile panel's rows, as the chat list's switcher shows them.
    var attentionModel: AccountAttentionViewModel? = nil

    /// Switch Profile's panel, the chat list's switcher panel dropped down under the profile card.
    /// Hosted over the whole list rather than in the card's row, so it draws over the rows below.
    @FocusState private var isSwitcherButtonFocused: Bool
    @State private var isSwitcherOpen = false
    /// Opened from the keyboard: the panel starts with its first row highlighted, as a menu does.
    @State private var switcherOpenedByKeyboard = false
    /// A mouse-down that closed the panel can still activate Switch Profile on the matching mouse-up.
    @State private var closingMouseEventNumber: Int64?
    /// The profile card's and the list's frames, to place the panel under the card.
    @State private var cardFrame: CGRect = .zero
    @State private var listFrame: CGRect = .zero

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
                SettingsSidebarProfileCard(
                    account: account,
                    isPostQuantumReady: isPostQuantumReady,
                    signedInAccounts: signedInAccounts,
                    preferredLocale: preferredLocale,
                    switcherFocus: $isSwitcherButtonFocused,
                    onOpenSwitcher: openSwitcher,
                    onAddProfile: coordinator.beginAddProfile
                )
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: { frame in
                    if cardFrame.minY != frame.minY { setSwitcherOpen(false) }
                    cardFrame = frame
                }
                .onDisappear { setSwitcherOpen(false) }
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
                            badgeCount: page == .devices ? devicesBadgeCount : 0,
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

            // The version is the list's last item, after Delete Profile and Sign Out…, in a
            // section of its own so it keeps the gap that separates two groups of rows. It
            // scrolls with the list, so no row ever sits under it.
            Section {
                SettingsSidebarVersionFoot()
            }
        }
        .listStyle(.sidebar)
        .textSelection(.disabled)
        .accessibilityIdentifier("settings.sidebar")
        .settingsSidebarScrollEdges()
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            listFrame = $0
        }
        .overlay(alignment: .topLeading) {
            // Only the panel animates: a transaction over the whole sidebar would also animate
            // the card's row as the list updates, and its avatars blinked.
            ZStack(alignment: .topLeading) {
                if isSwitcherOpen {
                    let top = cardFrame.maxY - listFrame.minY + Self.switcherPanelGap
                    SidebarProfileSwitcherPanel(
                        entries: switcherEntries,
                        activeAccountId: account.id,
                        isAccountMutationInProgress: isAccountMutationInProgress,
                        highlightsFirstRow: switcherOpenedByKeyboard,
                        maxHeight: max(0, listFrame.height - top - Self.switcherPanelGap),
                        showsSettings: false,
                        // The card's corners, so the two read as one family rather than stitched.
                        cornerRadius: SettingsSidebarProfileCardMetrics.cornerRadius,
                        onChoose: chooseInSwitcher,
                        onDismiss: {
                            setSwitcherOpen(false)
                            isSwitcherButtonFocused = true
                        },
                        onResign: resignSwitcher
                    )
                    // The profile card's own surface, so the panel reads as part of it.
                    .background(
                        Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(
                            cornerRadius: SettingsSidebarProfileCardMetrics.cornerRadius, style: .continuous)
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 16, y: 4)
                    .frame(width: cardFrame.width)
                    .offset(x: cardFrame.minX - listFrame.minX, y: top)
                    // Drops down from under the card, as a pop-up menu opens from its control.
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: isSwitcherOpen)
        }
        .onChange(of: signedInAccounts.contains { $0.id != account.id }) { _, hasOtherAccounts in
            if !hasOtherAccounts { setSwitcherOpen(false) }
        }
        .sheet(isPresented: $isSigningOut) {
            SignOutSheet(account: account)
                .environment(\.locale, preferredLocale)
        }
    }

    /// Between the profile card's bottom edge and the panel under it.
    private static let switcherPanelGap: CGFloat = 6

    private var switcherEntries: [SidebarProfileSwitcherPanel.AccountEntry] {
        let attention = SidebarProfileAttentionSummary.compute(
            signedInAccounts: signedInAccounts,
            unreadCountForAccountIdHex: { attentionModel?.unreadCount(accountIdHex: $0) }
        )
        return signedInAccounts.map {
            SidebarProfileSwitcherPanel.AccountEntry(account: $0, unreadCount: attention.unreadCount(for: $0))
        }
    }

    private func openSwitcher(on event: NSEvent?) {
        let closingMouseEventNumber = self.closingMouseEventNumber
        self.closingMouseEventNumber = nil
        if let closingMouseEventNumber, event?.type == .leftMouseUp || event?.type == .leftMouseDown,
            event?.cgEvent?.getIntegerValueField(.mouseEventNumber) == closingMouseEventNumber
        {
            return
        }
        switcherOpenedByKeyboard = event == nil || event?.type == .keyDown || event?.type == .keyUp
        setSwitcherOpen(!isSwitcherOpen)
    }

    private func resignSwitcher(on event: NSEvent?) {
        guard isSwitcherOpen else { return }
        if let event, event.type == .leftMouseDown {
            closingMouseEventNumber = event.cgEvent?.getIntegerValueField(.mouseEventNumber)
        }
        setSwitcherOpen(false)
    }

    private func setSwitcherOpen(_ open: Bool) {
        guard open != isSwitcherOpen else { return }
        isSwitcherOpen = open
    }

    private func chooseInSwitcher(_ item: SidebarProfileSwitcherPanel.Item) {
        guard isSwitcherOpen else { return }
        setSwitcherOpen(false)
        switch item {
        case .account(let id):
            guard id != account.id, let chosen = signedInAccounts.first(where: { $0.id == id }) else { return }
            onSelectAccount(chosen)
        case .addProfile:
            coordinator.beginAddProfile()
        case .settings:
            break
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

/// The profile card, as on iOS: one rounded group on the raised control surface (white in Light)
/// holding the active profile and, under an inset divider that starts at the text column, the
/// profile-management row: Add Profile… while this is the only signed-in profile, Switch Profile
/// once there are others.
private struct SettingsSidebarProfileCard: View {
    let account: AccountItem
    var isPostQuantumReady: Bool = false
    let signedInAccounts: [AccountItem]
    let preferredLocale: Locale
    let switcherFocus: FocusState<Bool>.Binding
    let onOpenSwitcher: (NSEvent?) -> Void
    let onAddProfile: () -> Void

    var body: some View {
        let otherAccounts = signedInAccounts.filter { $0.id != account.id }
        VStack(alignment: .leading, spacing: 0) {
            SettingsSidebarActiveProfileRow(
                account: account,
                isPostQuantumReady: isPostQuantumReady,
                preferredLocale: preferredLocale
            )

            Divider()
                .padding(.leading, SettingsSidebarProfileCardMetrics.textColumnInset)
                .padding(.trailing, SettingsSidebarProfileCardMetrics.inset)

            if otherAccounts.isEmpty {
                SettingsSidebarAddProfileRow(onAddProfile: onAddProfile)
            } else {
                SettingsSidebarSwitchProfileRow(otherAccounts: otherAccounts, onOpen: onOpenSwitcher)
                    .focused(switcherFocus)
            }
        }
        .padding(.vertical, SettingsSidebarProfileCardMetrics.verticalPadding)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: SettingsSidebarProfileCardMetrics.cornerRadius, style: .continuous)
        )
        .listItemTint(.monochrome)
        .listRowInsets(EdgeInsets())
    }
}

/// The profile card's geometry. Its rows share one leading column as wide as the avatar, so the
/// name, Add Profile… and Switch Profile start at the same x as the divider.
private enum SettingsSidebarProfileCardMetrics {
    static let inset: CGFloat = 12
    static let rowVerticalPadding: CGFloat = 8
    /// With each row's own 8 pt, the card's top and bottom insets come to 12 pt.
    static let verticalPadding: CGFloat = 4
    static let columnSpacing: CGFloat = 8
    static let cornerRadius: CGFloat = 12
    static let leadingColumnWidth: CGFloat = MessagesLayout.settingsProfileAvatarSize
    static let textColumnInset: CGFloat = inset + leadingColumnWidth + columnSpacing
    static let stackedAvatarSize: CGFloat = 22
    static let stackedAvatarOverlap: CGFloat = 8
}

private struct SettingsSidebarActiveProfileRow: View {
    @Environment(\.locale) private var locale
    let account: AccountItem
    var isPostQuantumReady: Bool = false
    let preferredLocale: Locale
    @State private var isQRPresented = false

    var body: some View {
        HStack(spacing: SettingsSidebarProfileCardMetrics.columnSpacing) {
            Button {
                isQRPresented = true
            } label: {
                HStack(spacing: SettingsSidebarProfileCardMetrics.columnSpacing) {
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

                        CopyableKeyLabel(accountIdHex: account.accountIdHex, showsCopyButton: false)
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.string("Show npub QR code", locale: locale))
            .accessibilityIdentifier("settings.sidebar.active-profile")

            if isPostQuantumReady {
                SettingsPostQuantumReadyBadge(locale: locale)
            }

            Button {
                isQRPresented = true
            } label: {
                Image(systemName: "qrcode")
                    .font(.body)
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityLabel(L10n.string("Show npub QR code", locale: locale))
            }
            .buttonStyle(.plain)
            .help(L10n.string("Show npub QR code", locale: locale))
        }
        .padding(.vertical, SettingsSidebarProfileCardMetrics.rowVerticalPadding)
        .padding(.horizontal, SettingsSidebarProfileCardMetrics.inset)
        .sheet(isPresented: $isQRPresented) {
            PublicIdentityQRCodeSheet(
                account: account,
                displayName: account.displayName
            )
            .environment(\.locale, preferredLocale)
        }
    }
}

private struct SettingsPostQuantumReadyBadge: View {
    let locale: Locale
    @State private var isPopoverPresented = false

    private var tooltipText: String {
        L10n.string("This device is ready for quantum-safe encrypted chats.", locale: locale)
    }

    var body: some View {
        Button {
            isPopoverPresented.toggle()
        } label: {
            Image(systemName: "checkmark.shield.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WNColor.intentionSuccessContent)
                .frame(width: 22, height: 22)
                .background(WNColor.intentionSuccessBackground, in: Circle())
        }
        .buttonStyle(.plain)
        .help(tooltipText)
        .accessibilityLabel(tooltipText)
        .accessibilityIdentifier("settings.sidebar.pq-ready-badge")
        .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
            Text(tooltipText)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 230, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
    }
}

private struct SettingsSidebarAddProfileRow: View {
    @Environment(\.locale) private var locale
    let onAddProfile: () -> Void

    var body: some View {
        Button(action: onAddProfile) {
            SettingsSidebarRowLabel(
                title: L10n.string("Add Profile…", locale: locale),
                systemImage: SettingsSidebarRowMetrics.addProfileSymbol,
                iconColumnWidth: SettingsSidebarProfileCardMetrics.leadingColumnWidth
            )
            .padding(.vertical, SettingsSidebarProfileCardMetrics.rowVerticalPadding)
            .padding(.horizontal, SettingsSidebarProfileCardMetrics.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.sidebar.add-profile")
    }
}

/// Shows the other profiles’ avatars and opens the chat list’s profile panel beneath the card.
/// Settings offers the signed-in profiles and Add Profile in that panel.
private struct SettingsSidebarSwitchProfileRow: View {
    @Environment(\.locale) private var locale
    let otherAccounts: [AccountItem]
    /// Opens the profile panel under the card (hosted by the sidebar, over the list).
    let onOpen: (NSEvent?) -> Void

    var body: some View {
        Button {
            onOpen(NSApp.currentEvent)
        } label: {
            HStack(spacing: SettingsSidebarProfileCardMetrics.columnSpacing) {
                SettingsSidebarStackedAvatars(accounts: otherAccounts)
                    .frame(width: SettingsSidebarProfileCardMetrics.leadingColumnWidth)

                Text(L10n.string("Switch Profile", locale: locale))
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, SettingsSidebarProfileCardMetrics.rowVerticalPadding)
            .padding(.horizontal, SettingsSidebarProfileCardMetrics.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        // No pressed dimming: the row opens a panel, as a pop-up button does, and stays still.
        .buttonStyle(SettingsSidebarStillButtonStyle())
        .accessibilityAction(.default) { onOpen(nil) }
        .accessibilityIdentifier("settings.sidebar.switch-profile")
    }
}

/// A plain button that does not dim while pressed.
private struct SettingsSidebarStillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// Up to two of the other profiles' avatars, overlapping, each ringed in the card's surface so the
/// overlap reads (as on iOS). Decorative: the row's title says what it does.
private struct SettingsSidebarStackedAvatars: View {
    let accounts: [AccountItem]

    var body: some View {
        HStack(spacing: -SettingsSidebarProfileCardMetrics.stackedAvatarOverlap) {
            ForEach(accounts.prefix(2)) { account in
                ProfileImageAvatarView(
                    seed: account.accountIdHex,
                    initials: account.displayName,
                    sanitizedPictureURL: account.sanitizedPictureURL,
                    size: SettingsSidebarProfileCardMetrics.stackedAvatarSize,
                    isSelected: false
                )
                .overlay {
                    Circle().stroke(Color(nsColor: .controlBackgroundColor), lineWidth: 2)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The one label every sidebar row uses (categories, Delete Profile, Sign Out…, the card's Add
/// Profile…): the symbol centred in a fixed column at one size and weight, so wide and tall symbols
/// line up, then the title at body size, semibold only on the selected row.
private struct SettingsSidebarRowLabel: View {
    let title: String
    let systemImage: String
    var isSelected = false
    var iconColumnWidth: CGFloat = SettingsSidebarRowMetrics.iconColumnWidth

    var body: some View {
        HStack(spacing: SettingsSidebarRowMetrics.iconTitleSpacing) {
            Image(systemName: systemImage)
                .font(SettingsSidebarRowMetrics.symbolFont)
                .imageScale(.medium)
                // Monochrome whatever a symbol prefers: multi-part symbols (Devices' Mac and
                // phone) stay one ink like their neighbours.
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .frame(width: iconColumnWidth, height: SettingsSidebarRowMetrics.iconColumnHeight)
                .accessibilityHidden(true)

            // An explicit weight either way: a row view the list reuses can otherwise keep the
            // bold the list gives a selected row.
            Text(title)
                .font(.body)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every sidebar row sets `.listItemTint(.monochrome)`: the sidebar list style otherwise tints
/// row symbols with the accent. Symbols are template symbols in primary ink (M-22, M-33), and the
/// selected row wears the main sidebar's quiet gray fill with its title semibold, like the App
/// Store sidebar, instead of the list's own highlight.
private struct SettingsSidebarCategoryRow: View {
    let page: SettingsPage
    var badgeCount: Int = 0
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
                    SettingsSidebarCategoryLabel(page: page, badgeCount: badgeCount, isSelected: isSelected)
                        .settingsSidebarRowContent(isSelected: isSelected)
                }
                .buttonStyle(.plain)
            } else {
                SettingsSidebarCategoryLabel(page: page, badgeCount: badgeCount, isSelected: isSelected)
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
    var badgeCount: Int = 0
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 6) {
            SettingsSidebarRowLabel(
                title: page.title(in: locale),
                systemImage: page.systemImage,
                isSelected: isSelected
            )
            if badgeCount > 0 {
                Spacer(minLength: 4)
                UnreadCountBadge(count: badgeCount)
                    .accessibilityLabel(L10n.plural("%lld alerts", Int64(badgeCount), locale: locale))
            }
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
            SettingsSidebarRowLabel(
                title: SettingsPage.deleteProfile.title(in: locale),
                systemImage: SettingsPage.deleteProfile.systemImage,
                isSelected: isDeleteProfileSelected
            )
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
                SettingsSidebarRowLabel(
                    title: L10n.string("Sign Out…", locale: locale),
                    systemImage: "rectangle.portrait.and.arrow.right"
                )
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

/// The app version, the sidebar list's last item. It is not a destination: no tag, no selection
/// and no hover fill, just the caption on the sidebar's own background.
private struct SettingsSidebarVersionFoot: View {
    var body: some View {
        SettingsVersionFooter()
            // The menu's rows are navigation, not text, but the version stays copyable for a bug
            // report, as it was under the list before it moved into it (M-99).
            .textSelection(.enabled)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .selectionDisabled()
    }
}

/// The sidebar rows' geometry: App Store–sized rows, about 36 pt tall at the default text size
/// (a 20 pt symbol column plus 8 pt above and below), with the symbols at title 2 size. The
/// sidebar scrolls rather than the window growing.
private enum SettingsSidebarRowMetrics {
    static let horizontalPadding: CGFloat = 8
    static let verticalPadding: CGFloat = 8
    static let selectionCornerRadius: CGFloat = 10
    static let iconColumnWidth: CGFloat = 24
    static let iconColumnHeight: CGFloat = 20
    static let iconTitleSpacing: CGFloat = 8
    static let symbolFont: Font = .title2.weight(.regular)
    static let addProfileSymbol = "person.crop.circle.badge.plus"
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
    /// Settings search's result rows wear it too, so a chosen result is never the accent highlight.
    func settingsSidebarRowContent(isSelected: Bool) -> some View {
        padding(.vertical, SettingsSidebarRowMetrics.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsSidebarRowMetrics.horizontalPadding)
            .contentShape(Rectangle())
            .background {
                SettingsSidebarSelectionFill(isSelected: isSelected)
                    .background { SettingsSidebarRowHighlightSuppressor() }
            }
    }

    /// The top edge keeps the sidebar's default effect: a hard edge would draw a hairline and a
    /// shaded band under the window controls. The bottom edge is soft, so rows fade where the
    /// sidebar ends. macOS 26 and later only.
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
        preferredLocale: .current,
        signedInAccounts: AccountItem.samples
    )
    .environment(workspace)
    .frame(width: 270, height: 620)
}

#Preview("Settings profile card, one profile") {
    @Previewable @FocusState var switcherFocused: Bool
    SettingsSidebarProfileCard(
        account: AccountItem.samples[0],
        signedInAccounts: [AccountItem.samples[0]],
        preferredLocale: .current,
        switcherFocus: $switcherFocused,
        onOpenSwitcher: { _ in },
        onAddProfile: {}
    )
    .environment(WorkspaceState.preview())
    .padding(12)
    .frame(width: 270)
}

#Preview("Settings profile card, several profiles") {
    @Previewable @FocusState var switcherFocused: Bool
    SettingsSidebarProfileCard(
        account: AccountItem.samples[0],
        signedInAccounts: AccountItem.samples,
        preferredLocale: .current,
        switcherFocus: $switcherFocused,
        onOpenSwitcher: { _ in },
        onAddProfile: {}
    )
    .environment(WorkspaceState.preview())
    .padding(12)
    .frame(width: 270)
}

#Preview("Settings switch profile row") {
    SettingsSidebarSwitchProfileRow(otherAccounts: Array(AccountItem.samples.dropFirst()), onOpen: { _ in })
        .frame(width: 270)
}

#Preview("Settings stacked avatars") {
    SettingsSidebarStackedAvatars(accounts: AccountItem.samples)
        .padding(12)
}

#Preview("Settings sidebar row labels") {
    VStack(alignment: .leading, spacing: 0) {
        SettingsSidebarRowLabel(title: "Profile", systemImage: "person", isSelected: true)
            .settingsSidebarRowContent(isSelected: true)
        SettingsSidebarRowLabel(title: "Developer Tools", systemImage: "wrench.and.screwdriver")
            .settingsSidebarRowContent(isSelected: false)
        SettingsSidebarRowLabel(title: "Sign Out…", systemImage: "rectangle.portrait.and.arrow.right")
            .settingsSidebarRowContent(isSelected: false)
    }
    .padding(12)
    .frame(width: 270)
}
