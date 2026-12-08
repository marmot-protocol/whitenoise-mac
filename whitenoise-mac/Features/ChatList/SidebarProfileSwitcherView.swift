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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let signedInAccounts: [AccountItem]
    let activeAccount: AccountItem?
    let isAccountMutationInProgress: Bool
    let attentionModel: AccountAttentionViewModel?
    let onSelectAccount: (AccountItem) -> Void
    let onAddProfile: () -> Void
    let onOpenSettings: () -> Void
    @State private var isOpen = false
    /// Whether the open panel came from the keyboard rather than the pointer.
    @State private var openedByKeyboard = false
    /// The bar's bottom edge in window coordinates: the panel grows up from there, so it may be no
    /// taller than this less the room the toolbar keeps at the top of the sidebar.
    @State private var barBottomY: CGFloat = 0
    /// The open panel's measured height; with the foot's bottom padding it is how far the panel
    /// reaches above the foot's bottom edge (`SidebarFootPanelHeightKey`).
    @State private var panelHeight: CGFloat = 0
    @Namespace private var glassNamespace
    /// The resting bar's keyboard focus, handed back when Escape closes the panel, as a
    /// pop-up button gets it back when its menu closes.
    @FocusState private var isBarFocused: Bool

    var body: some View {
        // The resting bar keeps the space in the sidebar; the live bar and the panel are drawn
        // over it, so opening grows the glass upward over the list instead of pushing it.
        SidebarProfileSwitcherLabel(activeAccount: activeAccount)
            .hidden()
            .accessibilityHidden(true)
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .global).maxY
            } action: {
                barBottomY = $0
            }
            .overlay(alignment: .bottom) {
                SidebarProfileSwitcherMorph {
                    if isOpen {
                        SidebarProfileSwitcherPanel(
                            entries: panelEntries,
                            activeAccountId: activeAccount?.id,
                            isAccountMutationInProgress: isAccountMutationInProgress,
                            highlightsFirstRow: openedByKeyboard,
                            maxHeight: panelMaxHeight,
                            takesWindowEscape: { isOpen },
                            onChoose: choose,
                            onDismiss: dismissPanel,
                            onResign: { _ in setOpen(false) }
                        )
                        .profileSwitcherGlass(namespace: glassNamespace)
                        .fixedSize(horizontal: false, vertical: true)
                        // Lifted off the list like a floating panel, so its top edge reads as an
                        // edge over the rows rather than a cut through them.
                        .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 16, y: 4)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            panelHeight = $0
                        }
                    } else {
                        Button {
                            // As a menu does: opened with the keyboard (Space or Return on the
                            // focused bar), the first row starts highlighted; opened with the
                            // pointer, nothing is highlighted until the pointer or an arrow key moves.
                            openedByKeyboard = [.keyDown, .keyUp].contains(NSApp.currentEvent?.type)
                            setOpen(true)
                        } label: {
                            SidebarProfileSwitcherLabel(activeAccount: activeAccount)
                        }
                        .buttonStyle(.plain)
                        .focused($isBarFocused)
                        .onKeyPress(.return) {
                            openedByKeyboard = true
                            setOpen(true)
                            return .handled
                        }
                        // A true capsule at rest (C15); the panel keeps its radius and the glass
                        // morphs between the two.
                        .profileSwitcherGlass(
                            namespace: glassNamespace, cornerRadius: MessagesLayout.sidebarFootBarHeight / 2
                        )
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
            .padding(.bottom, Self.footBottomPadding)
            // The panel's top above the foot's bottom edge, for the list's foot fade; 0 when closed.
            .preference(key: SidebarFootPanelHeightKey.self, value: isOpen ? panelHeight + Self.footBottomPadding : 0)
            .onChange(of: activeAccount?.id) { setOpen(false) }
    }

    /// The bar and composer stand the same distance above the bottom edge.
    static let footBottomPadding: CGFloat = 16

    /// How tall the open panel may grow: from the bar's bottom edge up to just below the toolbar.
    /// `nil` until the bar has been laid out once.
    private var panelMaxHeight: CGFloat? {
        guard barBottomY > 0 else { return nil }
        return max(0, barBottomY - MessagesLayout.sidebarProfileSwitcherPanelTopClearance)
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
        if open { isBarFocused = false }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { isOpen = open }
    }

    /// Escape returns focus to the bar after SwiftUI has inserted it.
    private func dismissPanel() {
        guard isOpen else { return }
        setOpen(false)
        DispatchQueue.main.async {
            if !isOpen { isBarFocused = true }
        }
    }

    private func choose(_ item: SidebarProfileSwitcherPanel.Item) {
        guard isOpen else { return }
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

/// The switcher's padding (8.1): the resting bar's avatar sits 8 pt in from the glass edge, the
/// open panel's artwork 12 pt, and each label 8 pt after its own artwork, so labels follow their
/// artwork rather than one shared column.
private enum SidebarProfileSwitcherMetrics {
    /// From the glass edge to a row's artwork, and from the trailing slot to the glass edge: a chat
    /// row's padding inside its fill, so the bar's avatar starts on the chat avatars' line, the
    /// traffic lights' leading edge, with the glass reaching past it as a row's fill does.
    static let contentInset: CGFloat = MessagesLayout.chatRowSelectionPadding
    /// From a row's artwork to its label.
    static let artworkLabelSpacing: CGFloat = 8
    /// From the open panel's glass edge to a row's artwork, and from its trailing slot (check,
    /// count) to the glass edge: the panel's own 12 pt, roomier than the resting bar's (owner,
    /// board round 2026-12-03d), so the check and counts do not crowd the panel's edge.
    static let panelContentInset: CGFloat = 12
    /// A panel row's own horizontal padding inside its highlight: the panel's content inset less
    /// its inset to the highlight.
    static let rowHorizontalPadding = panelContentInset - MessagesLayout.sidebarProfileSwitcherPanelInset
}

/// The bar's contents: the active profile's avatar, its name, and the chevron that says the panel
/// opens upward.
private struct SidebarProfileSwitcherLabel: View {
    @Environment(\.locale) private var locale
    let activeAccount: AccountItem?

    var body: some View {
        HStack(spacing: SidebarProfileSwitcherMetrics.artworkLabelSpacing) {
            Group {
                if let account = activeAccount {
                    ProfileImageAvatarView(
                        seed: account.accountIdHex,
                        initials: account.displayName,
                        sanitizedPictureURL: account.sanitizedPictureURL,
                        size: MessagesLayout.sidebarProfileAvatarSize,
                        isSelected: false
                    )
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: MessagesLayout.sidebarProfileAvatarSize)
                }
            }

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

            // The same inset from the trailing edge as the avatar has from the leading one, where
            // the panel's trailing slot sits once it opens.
            Image(systemName: "chevron.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, SidebarProfileSwitcherMetrics.contentInset)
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
    /// Opened from the keyboard: start with the first row highlighted, as a menu does.
    var highlightsFirstRow = false
    /// The tallest the panel may be (the space above the bar, below the toolbar). Past it the
    /// profile rows scroll and Add Profile… and Settings… stay pinned at the panel's foot.
    var maxHeight: CGFloat?
    /// Ends with Settings…; Settings' own copy of the panel leaves it out.
    var showsSettings = true
    /// The panel's corner radius; its row highlights stay concentric with it. Settings' copy
    /// matches its profile card.
    var cornerRadius: CGFloat = MessagesLayout.sidebarProfileSwitcherCornerRadius
    /// In the messenger, the panel has first use of Escape over the window's selection shortcuts.
    /// Read the live owner during event delivery, including while the panel animates out.
    var takesWindowEscape: () -> Bool = { false }
    let onChoose: (Item) -> Void
    let onDismiss: () -> Void
    /// Closes without moving focus. Supplies the mouse-down for an outside click, or nil when
    /// keyboard focus leaves the panel or its window resigns key.
    let onResign: (NSEvent?) -> Void
    @State private var highlighted: Item?
    @State private var accountRowsHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    /// The height the profile rows may take before they scroll; `nil` while they fit.
    private var accountRowsCap: CGFloat? {
        guard let maxHeight else { return nil }
        let available = maxHeight - footerHeight - 2 * MessagesLayout.sidebarProfileSwitcherPanelInset
        return accountRowsHeight > available ? max(0, available) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                Group {
                    if let cap = accountRowsCap {
                        ScrollView {
                            SidebarProfileSwitcherAccountRows(
                                entries: entries,
                                activeAccountId: activeAccountId,
                                highlighted: highlighted,
                                isEnabled: isEnabled,
                                onHover: hover,
                                onChoose: onChoose,
                                onHeightChange: { accountRowsHeight = $0 }
                            )
                        }
                        .scrollIndicators(.automatic)
                        .frame(height: cap)
                    } else {
                        SidebarProfileSwitcherAccountRows(
                            entries: entries,
                            activeAccountId: activeAccountId,
                            highlighted: highlighted,
                            isEnabled: isEnabled,
                            onHover: hover,
                            onChoose: onChoose,
                            onHeightChange: { accountRowsHeight = $0 }
                        )
                    }
                }
                // The row reached with the arrow keys stays in view when the rows scroll.
                .onChange(of: highlighted) { _, item in
                    guard case .account(let id) = item else { return }
                    proxy.scrollTo(id)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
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
                        // Opens a sheet, so the ellipsis (M-13, M-30).
                        title: L10n.string("Add Profile…", locale: locale),
                        systemImage: "person.crop.circle.badge.plus"
                    )
                }

                if showsSettings {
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
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                footerHeight = $0
            }
        }
        .padding(MessagesLayout.sidebarProfileSwitcherPanelInset)
        .environment(\.profileSwitcherPanelCornerRadius, cornerRadius)
        .background {
            ProfilePanelEventMonitor(
                onResign: onResign,
                onWindowEscape: {
                    guard takesWindowEscape() else { return false }
                    onDismiss()
                    return true
                },
                onMove: moveHighlight,
                onReturn: {
                    guard let highlighted, isEnabled(highlighted) else { return false }
                    onChoose(highlighted)
                    return true
                },
                onDismiss: onDismiss
            )
        }
        .onAppear {
            // The active profile is already marked by its checkmark; a highlight on it as well
            // would read as a third signal for the same thing.
            highlighted = highlightsFirstRow ? orderedItems.first(where: isEnabled) : nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("sidebar.profileSwitcher.panel")
    }

    private var orderedItems: [Item] {
        entries.map { Item.account($0.id) } + (showsSettings ? [.addProfile, .settings] : [.addProfile])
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

/// The panel's profile rows, one per signed-in profile. Reports its natural height so the panel
/// knows when to scroll them.
private struct SidebarProfileSwitcherAccountRows: View {
    let entries: [SidebarProfileSwitcherPanel.AccountEntry]
    let activeAccountId: String?
    let highlighted: SidebarProfileSwitcherPanel.Item?
    let isEnabled: (SidebarProfileSwitcherPanel.Item) -> Bool
    let onHover: (SidebarProfileSwitcherPanel.Item, Bool) -> Void
    let onChoose: (SidebarProfileSwitcherPanel.Item) -> Void
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                let item = SidebarProfileSwitcherPanel.Item.account(entry.id)
                SidebarProfileSwitcherRow(
                    isHighlighted: highlighted == item,
                    isEnabled: isEnabled(item),
                    onHover: { hovering in onHover(item, hovering) },
                    action: { onChoose(item) }
                ) {
                    SidebarProfileSwitcherAccountRowContent(
                        entry: entry,
                        isActive: entry.id == activeAccountId
                    )
                }
                .id(entry.id)
                .accessibilityLabel(
                    SidebarAccountMenuFormatting.menuTitle(
                        displayName: entry.account.displayName,
                        unreadCount: entry.unreadCount
                    )
                )
                .accessibilityAddTraits(entry.id == activeAccountId ? .isSelected : [])
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            onHeightChange($0)
        }
    }
}

/// One row of the panel: a whole-row button with the quiet selection fill while highlighted by the
/// pointer or arrow keys. The highlight’s corners follow the panel’s inset curve.
private struct SidebarProfileSwitcherRow<Content: View>: View {
    let isHighlighted: Bool
    @Environment(\.profileSwitcherPanelCornerRadius) private var panelCornerRadius
    let isEnabled: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, SidebarProfileSwitcherMetrics.rowHorizontalPadding)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background {
                    if isHighlighted && isEnabled {
                        RoundedRectangle(
                            cornerRadius: panelCornerRadius - MessagesLayout.sidebarProfileSwitcherPanelInset,
                            style: .continuous
                        )
                        .fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                    }
                }
        }
        .buttonStyle(.plain)
        // The panel holds keyboard focus and moves the highlight with the arrow keys, as a menu
        // does; a row taking focus itself would read as focus leaving the panel and close it.
        .focusable(false)
        .disabled(!isEnabled)
        .onHover(perform: onHover)
    }
}

/// A profile in the panel: avatar, name, and one trailing slot on the far right: the active
/// profile's checkmark (one signal for "current", as in a menu; its unread chats are already the
/// list behind the panel) or another profile's unread count. The slot keeps the same inset from
/// the panel's edge as the avatar does on the leading side.
private struct SidebarProfileSwitcherAccountRowContent: View {
    let entry: SidebarProfileSwitcherPanel.AccountEntry
    let isActive: Bool

    var body: some View {
        HStack(spacing: SidebarProfileSwitcherMetrics.artworkLabelSpacing) {
            ProfileImageAvatarView(
                seed: entry.account.accountIdHex,
                // The display name, as chat rows pass their title: the avatar derives the same
                // two-letter initials the person's rows show ("TA", not "T").
                initials: entry.account.displayName,
                sanitizedPictureURL: entry.account.sanitizedPictureURL,
                size: MessagesLayout.sidebarProfileAvatarSize,
                isSelected: false
            )

            Text(entry.account.displayName)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            // One trailing slot: the active profile's checkmark or another profile's count. The two
            // never appear together, so both sit at the far right (M-35), on one inset.
            if isActive {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            } else if entry.unreadCount > 0 {
                WNBadge(count: entry.unreadCount)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Add Profile or Settings: a template symbol at its natural size, the title 8 pt after it.
private struct SidebarProfileSwitcherActionRowContent: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: SidebarProfileSwitcherMetrics.artworkLabelSpacing) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(.primary)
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

extension View {
    /// The sidebar foot's one surface, shared by the profile switcher and the batch-selection bar so
    /// the slot keeps one material and silhouette whichever holds it: Liquid Glass (macOS 26 and
    /// later) or a thick material (macOS 15.6). Not interactive, and tinted with the window
    /// background so it is about as dense as a system menu: rows scrolling under it must not read
    /// through its labels. `cornerRadius` lets the resting profile-switcher bar be a capsule while
    /// the open panel and the batch-selection bar keep the default.
    @ViewBuilder
    func sidebarFootGlass(cornerRadius: CGFloat = MessagesLayout.sidebarProfileSwitcherCornerRadius) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.6)), in: shape)
        } else {
            background(.thickMaterial, in: shape)
        }
    }
}

private extension View {
    /// The foot surface with a shared glass identity, so the bar and the panel morph into each other
    /// on macOS 26 and later; before that the material fades.
    @ViewBuilder
    func profileSwitcherGlass(
        namespace: Namespace.ID,
        cornerRadius: CGFloat = MessagesLayout.sidebarProfileSwitcherCornerRadius
    ) -> some View {
        if #available(macOS 26.0, *) {
            sidebarFootGlass(cornerRadius: cornerRadius)
                .glassEffectID("profileSwitcher", in: namespace)
        } else {
            sidebarFootGlass(cornerRadius: cornerRadius)
                .transition(.opacity)
        }
    }
}

/// How far the open profile-switcher panel reaches above the sidebar foot's bottom edge, so the
/// list's foot fade can cover the rows behind the panel as well as behind the resting bar. `0` while
/// the panel is closed (the foot then fades over its own measured height).
struct SidebarFootPanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Closes the panel on a click anywhere outside it, in its own window or another one, and when its
/// window stops being key (another app or the Settings window comes forward), which a click monitor
/// local to the app cannot see. The click still goes through, so clicking a chat both closes the
/// panel and opens the chat.
private struct ProfilePanelEventMonitor: NSViewRepresentable {
    let onResign: (NSEvent?) -> Void
    let onWindowEscape: () -> Bool
    let onMove: (Int) -> Void
    let onReturn: () -> Bool
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        MonitorView()
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onResign = onResign
        view.onWindowEscape = onWindowEscape
        view.onCancel = onDismiss
        view.onKey = { event in
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
            switch event.keyCode {
            case 125: onMove(1)
            case 126: onMove(-1)
            case 36, 76: return onReturn()
            case 53: onDismiss()
            default: return false
            }
            return true
        }
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.detach()
    }

    final class MonitorView: NSView {
        var onResign: (NSEvent?) -> Void = { _ in }
        var onWindowEscape: () -> Bool = { false }
        var onKey: (NSEvent) -> Bool = { _ in false }
        var onCancel: () -> Void = {}
        private var monitor: Any?
        private var resignKeyObserver: NSObjectProtocol?
        private var escapeOverlayToken: UUID?
        private weak var escapeOverlayWindow: NSWindow?

        // Own the responder directly so even an ancestor removing the panel (New Chat,
        // or scrolling its Settings anchor away) releases it while the view is still alive.
        override var acceptsFirstResponder: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { detach() }
            super.viewWillMove(toWindow: newWindow)
        }

        func detach() {
            stopMonitoring()
            if let window {
                if window.firstResponder === self { window.makeFirstResponder(nil) }
                AppKitResponderTeardown.retainAcrossDisplayCycle(self)
            }
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            if monitor != nil {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.monitor != nil, let window = self.window,
                        window.firstResponder !== self
                    else { return }
                    self.onResign(nil)
                }
            }
            return true
        }

        override func cancelOperation(_ sender: Any?) { onCancel() }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift {
                if modifiers == .shift { window?.selectPreviousKeyView(self) } else { window?.selectNextKeyView(self) }
            } else if !onKey(event) {
                super.keyDown(with: event)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            window.makeFirstResponder(self)
            escapeOverlayToken = WindowEscapeKeyMonitor.registerTransientOverlay(in: window)
            escapeOverlayWindow = window
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onResign(nil) }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) {
                [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown {
                    // A window-wide Cancel shortcut otherwise gets Escape before this panel.
                    guard event.window === self.window, self.window?.isKeyWindow == true,
                        self.window?.attachedSheet == nil, NSApp.modalWindow == nil,
                        event.charactersIgnoringModifiers == "\u{1b}",
                        event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                    else { return event }
                    return self.onWindowEscape() ? nil : event
                }
                let isInside =
                    event.window === self.window
                    && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                if !isInside { self.onResign(event) }
                return event
            }
        }

        func stopMonitoring() {
            WindowEscapeKeyMonitor.unregisterTransientOverlay(escapeOverlayToken, in: escapeOverlayWindow)
            escapeOverlayToken = nil
            escapeOverlayWindow = nil
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
            resignKeyObserver = nil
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
        onDismiss: {},
        onResign: { _ in }
    )
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: MessagesLayout.sidebarProfileSwitcherCornerRadius))
    .environment(workspace)
    .padding(MessagesLayout.sidebarListRowInset)
    .frame(width: MessagesLayout.chatListColumnWidth)
}

#Preview("Profile switcher rows") {
    let workspace = WorkspaceState.preview()
    let accounts = workspace.signedInAccounts
    SidebarProfileSwitcherAccountRows(
        entries: accounts.enumerated().map { index, account in
            .init(account: account, unreadCount: [0, 5, 142][index % 3])
        },
        activeAccountId: workspace.activeAccount?.id,
        highlighted: accounts.dropFirst().first.map { SidebarProfileSwitcherPanel.Item.account($0.id) },
        isEnabled: { _ in true },
        onHover: { _, _ in },
        onChoose: { _ in },
        onHeightChange: { _ in }
    )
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

private extension EnvironmentValues {
    /// The open panel's corner radius, for its rows' highlights.
    @Entry var profileSwitcherPanelCornerRadius: CGFloat = MessagesLayout.sidebarProfileSwitcherCornerRadius
}
