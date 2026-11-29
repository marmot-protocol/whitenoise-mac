import AppKit
import SwiftUI

/// Unread attention per signed-in profile, for the sidebar profile switcher's panel (S03).
nonisolated struct SidebarProfileAttentionSummary: Equatable, Sendable {
    let backgroundUnreadCount: Int
    let perAccountUnreadCounts: [String: Int]

    static func compute(
        signedInAccounts: [AccountItem],
        activeAccountId: String?,
        unreadCountForAccountIdHex: (String) -> Int?
    ) -> Self {
        var perAccount: [String: Int] = [:]
        var backgroundTotal = 0
        for account in signedInAccounts {
            let count = max(0, unreadCountForAccountIdHex(account.accountIdHex) ?? 0)
            perAccount[account.id] = count
            if account.id != activeAccountId {
                backgroundTotal += count
            }
        }
        return Self(backgroundUnreadCount: backgroundTotal, perAccountUnreadCounts: perAccount)
    }

    func unreadCount(for account: AccountItem) -> Int {
        perAccountUnreadCounts[account.id] ?? 0
    }
}

/// An account's name with its unread count, as VoiceOver reads a profile in the switcher's panel.
nonisolated enum SidebarAccountMenuFormatting {
    static func menuTitle(displayName: String, unreadCount: Int) -> String {
        guard unreadCount > 0 else { return displayName }
        let formattedCount = unreadCount > 99 ? "99+" : "\(unreadCount)"
        return "\(displayName) (\(formattedCount))"
    }
}

/// The active profile at the foot of the chat-list sidebar, opening upward into a panel of every
/// signed-in profile with its unread count, then Add Profile and Settings (S03, N02). On macOS 26
/// and later the bar and the panel are one piece of Liquid Glass that morphs between the two
/// (`glassEffectID`); on macOS 15.6 the panel fades in over a standard material.
///
/// Keeps the exact account-switching, Add Profile and Settings contracts of the menu it replaces.
/// Only lists `signedInAccounts` (never signed-out identities) and carries no unconfirmed
/// destructive account actions. Background-profile unread counts are shown in the panel only.
struct SidebarProfileSwitcherView: View {
    @Environment(\.locale) private var locale
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let signedInAccounts: [AccountItem]
    let activeAccount: AccountItem?
    let isAccountMutationInProgress: Bool
    let attentionModel: AccountAttentionViewModel?
    let onSelectAccount: (AccountItem) -> Void
    let onAddProfile: () -> Void
    let onOpenSettings: () -> Void
    @State private var isOpen = false
    @Namespace private var glassNamespace

    var body: some View {
        // The resting bar keeps the space in the sidebar; the live bar and the panel are drawn
        // over it, so opening grows the glass upward over the list instead of pushing it.
        SidebarProfileSwitcherLabel(activeAccount: activeAccount)
            .hidden()
            .accessibilityHidden(true)
            .overlay(alignment: .bottom) {
                SidebarProfileSwitcherMorph {
                    if isOpen {
                        SidebarProfileSwitcherPanel(
                            entries: panelEntries,
                            activeAccountId: activeAccount?.id,
                            isAccountMutationInProgress: isAccountMutationInProgress,
                            onChoose: choose,
                            onDismiss: { setOpen(false) }
                        )
                        .profileSwitcherGlass(namespace: glassNamespace)
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Button {
                            setOpen(true)
                        } label: {
                            SidebarProfileSwitcherLabel(activeAccount: activeAccount)
                        }
                        .buttonStyle(.plain)
                        .profileSwitcherGlass(namespace: glassNamespace)
                        .help(activeAccount?.displayName ?? L10n.string("Choose a profile", locale: locale))
                        .accessibilityLabel(
                            activeAccount?.displayName ?? L10n.string("Choose a profile", locale: locale)
                        )
                        .accessibilityIdentifier("sidebar.profileSwitcher")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MessagesLayout.sidebarListRowInset)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .onChange(of: appearsActive) { _, isActive in
                if !isActive { setOpen(false) }
            }
    }

    private var panelEntries: [SidebarProfileSwitcherPanel.AccountEntry] {
        let attention = SidebarProfileAttentionSummary.compute(
            signedInAccounts: signedInAccounts,
            activeAccountId: activeAccount?.id,
            unreadCountForAccountIdHex: { accountIdHex in
                attentionModel?.unreadCount(accountIdHex: accountIdHex)
            }
        )
        return signedInAccounts.map {
            SidebarProfileSwitcherPanel.AccountEntry(account: $0, unreadCount: attention.unreadCount(for: $0))
        }
    }

    private func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { isOpen = open }
    }

    private func choose(_ item: SidebarProfileSwitcherPanel.Item) {
        setOpen(false)
        switch item {
        case .account(let id):
            guard id != activeAccount?.id, let account = signedInAccounts.first(where: { $0.id == id })
            else { return }
            onSelectAccount(account)
        case .addProfile:
            onAddProfile()
        case .settings:
            onOpenSettings()
        }
    }
}

/// The bar's contents: the active profile's avatar in the chat rows' avatar column, its name in
/// their text column, and the chevron that says the panel opens upward.
private struct SidebarProfileSwitcherLabel: View {
    @Environment(\.locale) private var locale
    let activeAccount: AccountItem?

    var body: some View {
        HStack(spacing: MessagesLayout.chatRowAvatarTextSpacing) {
            Group {
                if let account = activeAccount {
                    ProfileImageAvatarView(
                        seed: account.accountIdHex,
                        initials: account.initials,
                        sanitizedPictureURL: account.sanitizedPictureURL,
                        size: MessagesLayout.sidebarProfileAvatarSize,
                        isSelected: false
                    )
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: MessagesLayout.chatRowAvatarSize)

            Group {
                if let account = activeAccount {
                    Text(account.displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                } else {
                    Text(L10n.string("No account", locale: locale))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)

            Spacer(minLength: 4)

            Image(systemName: "chevron.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The open switcher: every signed-in profile with its unread count on the far right, then Add
/// Profile and Settings. Arrow keys move the highlight, Return chooses, Escape or a click anywhere
/// outside closes it.
struct SidebarProfileSwitcherPanel: View {
    nonisolated struct AccountEntry: Identifiable, Equatable {
        let account: AccountItem
        let unreadCount: Int
        var id: String { account.id }
    }

    nonisolated enum Item: Hashable {
        case account(String)
        case addProfile
        case settings
    }

    @Environment(\.locale) private var locale
    let entries: [AccountEntry]
    let activeAccountId: String?
    let isAccountMutationInProgress: Bool
    let onChoose: (Item) -> Void
    let onDismiss: () -> Void
    @State private var highlighted: Item?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                let item = Item.account(entry.id)
                SidebarProfileSwitcherRow(
                    isHighlighted: highlighted == item,
                    isEnabled: isEnabled(item),
                    onHover: { hovering in hover(item, hovering) },
                    action: { onChoose(item) }
                ) {
                    SidebarProfileSwitcherAccountRowContent(
                        entry: entry,
                        isActive: entry.id == activeAccountId
                    )
                }
                .accessibilityLabel(
                    SidebarAccountMenuFormatting.menuTitle(
                        displayName: entry.account.displayName,
                        unreadCount: entry.unreadCount
                    )
                )
                .accessibilityAddTraits(entry.id == activeAccountId ? .isSelected : [])
            }

            Divider()
                .padding(.vertical, 4)
                .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)

            SidebarProfileSwitcherRow(
                isHighlighted: highlighted == .addProfile,
                isEnabled: isEnabled(.addProfile),
                onHover: { hover(.addProfile, $0) },
                action: { onChoose(.addProfile) }
            ) {
                SidebarProfileSwitcherActionRowContent(
                    title: L10n.string("Add Profile", locale: locale),
                    systemImage: "person.crop.circle.badge.plus"
                )
            }

            SidebarProfileSwitcherRow(
                isHighlighted: highlighted == .settings,
                isEnabled: true,
                onHover: { hover(.settings, $0) },
                action: { onChoose(.settings) }
            ) {
                SidebarProfileSwitcherActionRowContent(
                    title: L10n.string("Settings…", locale: locale),
                    systemImage: "gearshape"
                )
            }
        }
        .padding(4)
        .background { OutsideClickMonitor(onOutsideClick: onDismiss) }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.downArrow) {
            moveHighlight(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveHighlight(by: -1)
            return .handled
        }
        .onKeyPress(.return) {
            guard let highlighted, isEnabled(highlighted) else { return .ignored }
            onChoose(highlighted)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .onExitCommand(perform: onDismiss)
        .onAppear {
            highlighted = activeAccountId.map(Item.account) ?? orderedItems.first
            isFocused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("sidebar.profileSwitcher.panel")
    }

    private var orderedItems: [Item] {
        entries.map { Item.account($0.id) } + [.addProfile, .settings]
    }

    private func isEnabled(_ item: Item) -> Bool {
        switch item {
        case .account, .addProfile: !isAccountMutationInProgress
        case .settings: true
        }
    }

    private func hover(_ item: Item, _ hovering: Bool) {
        if hovering {
            highlighted = item
        } else if highlighted == item {
            highlighted = nil
        }
    }

    private func moveHighlight(by step: Int) {
        let enabled = orderedItems.filter(isEnabled)
        guard !enabled.isEmpty else { return }
        guard let highlighted, let index = enabled.firstIndex(of: highlighted) else {
            self.highlighted = step > 0 ? enabled.first : enabled.last
            return
        }
        self.highlighted = enabled[(index + step + enabled.count) % enabled.count]
    }
}

/// One row of the panel: a whole-row button with the quiet selection fill while highlighted by the
/// pointer or the arrow keys.
private struct SidebarProfileSwitcherRow<Content: View>: View {
    let isHighlighted: Bool
    let isEnabled: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background {
                    if isHighlighted && isEnabled {
                        RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
                            .fill(Color(nsColor: .quaternarySystemFill))
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover(perform: onHover)
    }
}

/// A profile in the panel: avatar, name (with a checkmark on the active one) and its unread count.
private struct SidebarProfileSwitcherAccountRowContent: View {
    let entry: SidebarProfileSwitcherPanel.AccountEntry
    let isActive: Bool

    var body: some View {
        HStack(spacing: MessagesLayout.chatRowAvatarTextSpacing) {
            ProfileImageAvatarView(
                seed: entry.account.accountIdHex,
                initials: entry.account.initials,
                sanitizedPictureURL: entry.account.sanitizedPictureURL,
                size: MessagesLayout.sidebarProfileAvatarSize,
                isSelected: false
            )
            .frame(width: MessagesLayout.chatRowAvatarSize)

            Text(entry.account.displayName)
                .font(isActive ? .body.weight(.semibold) : .body)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if isActive {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            Spacer(minLength: 4)

            if entry.unreadCount > 0 {
                WNBadge(count: entry.unreadCount)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Add Profile or Settings: a template symbol in the avatar column, the title in the text column.
private struct SidebarProfileSwitcherActionRowContent: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: MessagesLayout.chatRowAvatarTextSpacing) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(.primary)
                .frame(width: MessagesLayout.chatRowAvatarSize)
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

/// Groups the bar and the panel so their glass morphs into each other on macOS 26 and later.
private struct SidebarProfileSwitcherMorph<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer { content }
        } else {
            ZStack(alignment: .bottom) { content }
        }
    }
}

private extension View {
    /// The switcher's one surface: Liquid Glass with a shared identity so the bar and the panel
    /// morph into each other (macOS 26 and later), or a standard material that fades (macOS 15.6).
    @ViewBuilder
    func profileSwitcherGlass(namespace: Namespace.ID) -> some View {
        let shape = RoundedRectangle(cornerRadius: MessagesLayout.sidebarProfileSwitcherCornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
                .glassEffectID("profileSwitcher", in: namespace)
        } else {
            background(.regularMaterial, in: shape)
                .transition(.opacity)
        }
    }
}

/// Closes the panel on a click anywhere outside it, in its own window or another one. The click
/// still goes through, so clicking a chat both closes the panel and opens the chat.
private struct OutsideClickMonitor: NSViewRepresentable {
    let onOutsideClick: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onOutsideClick = onOutsideClick
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onOutsideClick = onOutsideClick
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var onOutsideClick: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] event in
                guard let self else { return event }
                let isInside =
                    event.window === self.window
                    && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                if !isInside { self.onOutsideClick() }
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

#Preview("Sidebar profile switcher") {
    let workspace = WorkspaceState.preview()
    SidebarProfileSwitcherView(
        signedInAccounts: workspace.signedInAccounts,
        activeAccount: workspace.activeAccount,
        isAccountMutationInProgress: false,
        attentionModel: nil,
        onSelectAccount: { _ in },
        onAddProfile: {},
        onOpenSettings: {}
    )
    .environment(workspace)
    .frame(width: MessagesLayout.chatListColumnWidth)
}

#Preview("Profile switcher panel") {
    let workspace = WorkspaceState.preview()
    let accounts = workspace.signedInAccounts
    SidebarProfileSwitcherPanel(
        entries: accounts.enumerated().map { index, account in
            .init(account: account, unreadCount: [0, 5, 142][index % 3])
        },
        activeAccountId: workspace.activeAccount?.id,
        isAccountMutationInProgress: false,
        onChoose: { _ in },
        onDismiss: {}
    )
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: MessagesLayout.sidebarProfileSwitcherCornerRadius))
    .environment(workspace)
    .padding(MessagesLayout.sidebarListRowInset)
    .frame(width: MessagesLayout.chatListColumnWidth)
}

#Preview("Profile switcher bar") {
    SidebarProfileSwitcherLabel(activeAccount: WorkspaceState.preview().activeAccount)
        .environment(WorkspaceState.preview())
        .padding(MessagesLayout.sidebarListRowInset)
        .frame(width: MessagesLayout.chatListColumnWidth)
}
