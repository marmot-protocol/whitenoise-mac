//
//  ComposeFlowViews.swift
//  whitenoise-mac
//
//  The drawer's new-chat flow: pick a person to message, or step through
//  New Group (choose members) → Set Up Group to create a group.
//

import AppKit
import SwiftUI

// MARK: - New chat

struct NewChatPanelView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @State private var directChatChooser = DirectChatChooserViewModel()
    /// The row ↑ / ↓ from the field reached; Return runs its action. Cleared when the query changes
    /// or the field loses focus, so the outline shows only while the field has the keyboard.
    @State private var keyboardHighlightID: String?
    @Environment(\.initialComposeHighlight) private var initialHighlight
    @State private var lookupError: String?

    private var chooserSource: DirectChatChooserSource { .workspace(workspace) }

    private var trimmedQuery: String {
        workspace.newChatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        @Bindable var workspace = workspace

        VStack(spacing: 0) {
            // The large field (6.1), 12 pt under the pane's header row. No hint under it
            // (wqml37e): the placeholder already says what it takes.
            MessagesSearchField(
                text: $workspace.newChatQuery,
                accessibilityIdentifier: "compose.search",
                placeholder: L10n.string("Name or npub"),
                autofocus: true,
                onPaste: pasteIntoSearch,
                onEditingChanged: { editing in
                    if !editing { keyboardHighlightID = nil }
                }
            )
            .composeKeyboardKeys { key in
                ComposeKeyboardNavigation.handle(key, entries: keyboardEntries, highlighted: &keyboardHighlightID)
            }
            .debouncedNewChatQueryResolution(for: workspace.newChatQuery) { error in
                lookupError = error
                workspace.lastError = nil
            }
            .userDiscovery(for: workspace.newChatQuery)
            .controlSize(.large)
            .padding(.horizontal, MessagesLayout.sidebarListRowInset)
            .padding(.top, 12)
            .padding(.bottom, 12)

            // Above the list, not inside it: the row that failed can be anywhere in a long
            // contact list, and a prompt appended below the results would land off screen.
            // `visible…` rather than the raw prompt so editing the query hides it immediately,
            // without waiting on the resolution debounce.
            if let prompt = workspace.visibleStartChatInvitePrompt {
                StartChatInviteNotice(prompt: prompt)
                    .padding(.horizontal, MessagesLayout.sidebarListRowInset)
                    .padding(.bottom, 12)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if trimmedQuery.isEmpty {
                            ComposeActionRow(
                                symbol: "person.2",
                                title: L10n.string("New Group"),
                                keyboardID: Self.newGroupKeyboardID
                            ) {
                                workspace.composeShowChooseMembers()
                            }
                            .id(Self.newGroupKeyboardID)
                            .accessibilityIdentifier("compose.newGroup")

                            if !workspace.composeContacts.isEmpty {
                                ComposeSectionHeader(title: L10n.string("Contacts"))
                                contactRows(workspace.composeContacts)
                            }
                            loadingFooter
                        } else if workspace.looksLikeMemberRef(trimmedQuery) {
                            ComposeIdentifierResults(
                                isBusy: { workspace.creatingDirectChatIdHex == $0.accountIdHex },
                                isDisabled: workspace.isCreatingChat,
                                onPaste: pasteIntoSearch
                            ) { recipient in
                                directChatChooser.choose(recipient, from: chooserSource)
                            }
                        } else {
                            let nip05Candidate = NIP05Identifier.explicitLookup(for: trimmedQuery)
                            let resolvedNIP05 =
                                nip05Candidate != nil && !workspace.isResolvingNewChat
                                ? workspace.resolvedNewChatRecipient : nil
                            let results = ComposeNIP05LookupSection.excludingResolvedRecipient(
                                from: workspace.composeSearchResults(matching: trimmedQuery),
                                resolvedAccountIdHex: resolvedNIP05?.accountIdHex
                            )
                            if let nip05Candidate {
                                ComposeNIP05LookupSection(
                                    candidate: nip05Candidate,
                                    isResolving: workspace.isResolvingNewChat,
                                    resolvedRecipient: workspace.resolvedNewChatRecipient,
                                    isBlocked: workspace.resolvedNewChatRecipient.map {
                                        !isAllowed(accountID: $0.accountIdHex)
                                    } ?? false,
                                    lookupError: lookupError,
                                    isBusy: { workspace.creatingDirectChatIdHex == $0.accountIdHex },
                                    isDisabled: workspace.isCreatingChat,
                                    onLookup: runExplicitNIP05Lookup,
                                    onSelect: { recipient in
                                        directChatChooser.choose(recipient, from: chooserSource)
                                    }
                                )
                            }
                            if !results.known.isEmpty {
                                ComposeSectionHeader(title: L10n.string("Contacts"))
                                contactRows(results.known)
                            }
                            if !results.discovered.isEmpty {
                                ComposeSectionHeader(title: L10n.string("People"))
                                discoveredRows(results.discovered)
                            }
                            if nip05Candidate == nil,
                                UserDiscoveryPresentation.showsNoMatches(
                                    results: results,
                                    isSearching: workspace.isSearchingPeople
                                )
                            {
                                ComposeNoMatchesView(onPaste: pasteIntoSearch)
                            }
                            ComposeDiscoveryStatusRow()
                        }

                        if NIP05Identifier.explicitLookup(for: trimmedQuery) == nil,
                            let composeError = lookupError ?? workspace.lastError
                        {
                            Text(composeError)
                                .font(.subheadline)
                                .foregroundStyle(WNColor.intentionErrorContent)
                                .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
                                .padding(.top, 6)
                        } else if NIP05Identifier.explicitLookup(for: trimmedQuery) != nil,
                            let workspaceError = workspace.lastError
                        {
                            Text(workspaceError)
                                .font(.subheadline)
                                .foregroundStyle(WNColor.intentionErrorContent)
                                .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
                                .padding(.top, 6)
                        }
                    }
                    .padding(.horizontal, ComposeLayout.listInset)
                    .padding(.vertical, 8)
                }
                .accessibilityIdentifier("compose.list")
                .environment(\.composeKeyboardHighlightID, keyboardHighlightID)
                .onChange(of: initialHighlight, initial: true) { _, id in
                    if let id { keyboardHighlightID = id }
                }
                .onChange(of: keyboardHighlightID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
        .onChange(of: workspace.newChatQuery) { _, _ in
            keyboardHighlightID = nil
        }
        .onChange(of: keyboardHighlightID == nil || keyboardEntries.contains { $0.id == keyboardHighlightID }) {
            _, highlightIsAvailable in
            if !highlightIsAvailable { keyboardHighlightID = nil }
        }
        .composePaneHeader(title: L10n.string("New Chat")) {
            workspace.composeGoBack()
        }
        .onChange(of: workspace.newChatQuery) {
            lookupError = nil
            workspace.lastError = nil
        }
        .onChange(of: workspace.activeAccountId) { _, _ in
            lookupError = nil
        }
        .onExitCommand {
            Self.handleEscape(in: workspace)
        }
        .task {
            await workspace.refreshComposeContacts()
        }
        .sheet(item: $directChatChooser.presentation) { presentation in
            DirectChatChooserSheet(
                presentation: presentation,
                onOpen: { choice in Task { await directChatChooser.open(choice, from: chooserSource) } },
                onStartNew: { Task { await directChatChooser.startNew(from: chooserSource) } },
                onCancel: { directChatChooser.cancel() }
            )
            // A sheet does not inherit the injected locale.
            .environment(\.locale, workspace.preferredLocale)
        }
    }

    /// Escape clears an active search query through `clearComposeSearch()` first, then navigates
    /// back once the field is already empty — never while chat creation is in flight.
    static func handleEscape(in workspace: WorkspaceState) {
        guard !workspace.isCreatingChat else { return }
        if !workspace.newChatQuery.isEmpty {
            workspace.lastError = nil
            workspace.clearComposeSearch()
        } else {
            workspace.composeGoBack()
        }
    }

    @ViewBuilder
    private func contactRows(_ contacts: [ComposeContact]) -> some View {
        ForEach(contacts.filter { isAllowed(accountID: $0.accountIdHex) }) { contact in
            ComposeContactRow(
                title: contact.title,
                subtitle: contact.subtitle,
                avatarSeed: contact.accountIdHex,
                sanitizedPictureURL: contact.sanitizedPictureURL,
                isBusy: workspace.creatingDirectChatIdHex == contact.accountIdHex
            ) {
                directChatChooser.choose(contact.recipient, from: chooserSource)
            }
            .accessibilityIdentifier("compose.contact.\(contact.accountIdHex)")
            .disabled(workspace.isCreatingChat && workspace.creatingDirectChatIdHex != contact.accountIdHex)
        }
    }

    @ViewBuilder
    private func discoveredRows(_ people: [DiscoveredPerson]) -> some View {
        ForEach(people.filter { isAllowed(accountID: $0.accountIdHex) }) { person in
            DiscoveredPersonRow(
                person: person,
                isBusy: workspace.creatingDirectChatIdHex == person.accountIdHex
            ) {
                directChatChooser.choose(person.recipient, from: chooserSource)
            }
            .accessibilityIdentifier("compose.discovered.\(person.accountIdHex)")
            .disabled(workspace.isCreatingChat && workspace.creatingDirectChatIdHex != person.accountIdHex)
        }
    }

    @ViewBuilder
    private var loadingFooter: some View {
        if workspace.isLoadingComposeContacts {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Finding people from your groups..."))
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, 12)
        }
    }

    private func pasteIntoSearch() {
        guard let value = NSPasteboard.general.string(forType: .string) else { return }
        workspace.newChatQuery = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isAllowed(accountID: String) -> Bool {
        session.accountScope?.blockedUsers.isBlocked(accountID: accountID) != true
    }

    private static let newGroupKeyboardID = "compose.newGroup"

    /// The rows on screen, in order, as the keyboard route walks them; each runs what a click runs.
    private var keyboardEntries: [ComposeKeyboardEntry] {
        if trimmedQuery.isEmpty {
            let newGroup = ComposeKeyboardEntry(id: Self.newGroupKeyboardID) {
                workspace.composeShowChooseMembers()
            }
            return [newGroup]
                + workspace.composeContacts
                .filter { isAllowed(accountID: $0.accountIdHex) }
                .map { chatEntry(id: $0.accountIdHex, recipient: $0.recipient) }
        }
        if workspace.looksLikeMemberRef(trimmedQuery) {
            guard !workspace.isResolvingNewChat, let recipient = workspace.resolvedNewChatRecipient,
                isAllowed(accountID: recipient.accountIdHex)
            else { return [] }
            return [chatEntry(id: recipient.accountIdHex, recipient: recipient)]
        }
        let hasNIP05Candidate = NIP05Identifier.explicitLookup(for: trimmedQuery) != nil
        let resolvedNIP05 =
            hasNIP05Candidate && !workspace.isResolvingNewChat ? workspace.resolvedNewChatRecipient : nil
        let results = ComposeNIP05LookupSection.excludingResolvedRecipient(
            from: workspace.composeSearchResults(matching: trimmedQuery),
            resolvedAccountIdHex: resolvedNIP05?.accountIdHex
        )
        var nip05Entries: [ComposeKeyboardEntry] = []
        if hasNIP05Candidate, !workspace.isResolvingNewChat {
            if let recipient = resolvedNIP05 {
                if isAllowed(accountID: recipient.accountIdHex) {
                    nip05Entries = [chatEntry(id: recipient.accountIdHex, recipient: recipient)]
                }
            } else {
                nip05Entries = [
                    ComposeKeyboardEntry(id: ComposeNIP05LookupSection.lookupKeyboardID) {
                        runExplicitNIP05Lookup()
                    }
                ]
            }
        }
        let known = results.known.filter { isAllowed(accountID: $0.accountIdHex) }
            .map { chatEntry(id: $0.accountIdHex, recipient: $0.recipient) }
        let discovered = results.discovered.filter { isAllowed(accountID: $0.accountIdHex) }
            .map { chatEntry(id: $0.accountIdHex, recipient: $0.recipient) }
        return nip05Entries + known + discovered
    }

    private func runExplicitNIP05Lookup() {
        guard !workspace.isResolvingNewChat else { return }
        lookupError = nil
        Task {
            switch await workspace.resolveNewChatQuery() {
            case .resolved:
                lookupError = nil
            case .invalid(let message):
                lookupError = message
            case .ignored:
                break
            }
        }
    }

    private func chatEntry(id: String, recipient: NewChatRecipient) -> ComposeKeyboardEntry {
        ComposeKeyboardEntry(id: id) {
            // The rows are disabled while a chat is being created; Return honours that too.
            guard !workspace.isCreatingChat else { return }
            directChatChooser.choose(recipient, from: chooserSource)
        }
    }
}

// MARK: - New Group (choose members)

struct ChooseMembersPanelView: View {
    @Environment(WorkspaceState.self) private var workspace
    @State private var keyboard = ComposePickerKeyboard()

    var body: some View {
        VStack(spacing: 0) {
            // One chip row sits 8 pt under the search field.
            VStack(spacing: 8) {
                // The large field (6.1), 12 pt under the pane's header row, as in New Chat, with
                // no hint under it (wqml37e).
                MemberSearchField(
                    accessibilityIdentifier: "compose.members.search", keyboard: keyboard, showsPaste: true
                )
                .controlSize(.large)

                if !workspace.newChatRecipients.isEmpty {
                    SelectedMemberChips(members: workspace.newChatRecipients) { member in
                        workspace.removeNewChatRecipient(member)
                    }
                }
            }
            .padding(.horizontal, MessagesLayout.sidebarListRowInset)
            .padding(.top, 12)
            .padding(.bottom, 4)

            MemberSearchResults(
                listAccessibilityIdentifier: "compose.members.list",
                keyboard: keyboard,
                isSelected: { hex in workspace.newChatRecipients.contains { $0.accountIdHex == hex } },
                fadesAboveFooter: true,
                listInset: ComposeLayout.listInset
            ) { recipient in
                workspace.toggleComposeMember(recipient)
            }

            // One way forward (7.1): Back and Escape are the way out. No rule above the footer and
            // no member count: the chips already show who is picked.
            // No Return shortcut: the conversation beside this pane stays mounted, and a
            // window-level default action would win over its focused message field.
            Button {
                workspace.composeShowNameGroup()
            } label: {
                Text(L10n.string("Continue"))
                    .frame(maxWidth: .infinity)
            }
            .wnPrimaryButtonStyle()
            .disabled(workspace.newChatRecipients.isEmpty)
            .accessibilityIdentifier("compose.next")
            .wnButtonShape(.capsule)
            // The field's size, not the button's own `.large` (28 pt on macOS 26): Continue is as
            // tall and as wide as the 36 pt "Name or npub" field above it, on the same 16 pt inset
            // (dkt7a1g). `.extraLarge` is the native push button at that height.
            .controlSize(.extraLarge)
            .padding(.horizontal, MessagesLayout.sidebarListRowInset)
            .padding(.vertical, 12)
        }
        .composePaneHeader(title: L10n.string("New Group")) {
            workspace.composeGoBack()
        }
        .onExitCommand {
            NewChatPanelView.handleEscape(in: workspace)
        }
        .task {
            await workspace.refreshComposeContacts()
        }
    }
}

// MARK: - Member search

// The New Group member picker and the add-members sheet run one people search: known contacts (direct-chat
// peers, group rosters, follows) filtered by name, web-of-trust discovery for strangers, and the
// identifier resolver for a pasted npub / NIP-05 / profile link. Both read the workspace's single
// compose query. They never contend for it: group details belong to a selected chat, and selecting a
// chat closes the composer.

/// The member picker's keyboard route. The "Name or npub" field and its results are sibling views
/// (and the add-members sheet reuses both), so the field hands its ↑ / ↓ / Return here, the results
/// register the rows they show, and both read the reached row from here. Each picker (New Group's
/// pane, the add-members sheet) owns its own, so one can't take over or clear the other's route.
@MainActor
@Observable
final class ComposePickerKeyboard {
    /// The row ↑ / ↓ from the field reached; Return toggles it. Cleared when the query changes or
    /// the field loses focus, so the outline shows only while the field has the keyboard.
    var highlightedID: String?
    /// The rows the results on screen offer, in order; empty while no results are showing.
    @ObservationIgnored private var entries: [ComposeKeyboardEntry] = []

    func replaceEntries(_ entries: [ComposeKeyboardEntry]) {
        self.entries = entries
        if let highlightedID, !entries.contains(where: { $0.id == highlightedID }) {
            self.highlightedID = nil
        }
    }

    func handle(_ key: ComposeKeyboardKey) -> Bool {
        ComposeKeyboardNavigation.handle(key, entries: entries, highlighted: &highlightedID)
    }
}

/// The compose search field, wired to identifier resolution and people discovery.
// TODO(arch): reads WorkspaceState from the environment (extracted from ChooseMembersPanelView in
// #951). First candidate to take its inputs through `init` once the compose search gets a view model.
struct MemberSearchField: View {
    @Environment(WorkspaceState.self) private var workspace
    let accessibilityIdentifier: String
    /// The picker's keyboard route, shared with its `MemberSearchResults`.
    let keyboard: ComposePickerKeyboard
    /// The trailing Paste button New Chat's field has, for the same "Name or npub" field in New Group.
    var showsPaste = false
    /// Whether the field takes the keyboard when it appears. On in the New Group pane; off in a
    /// sheet, where opening it does not focus a field (M-31).
    var autofocus = true
    var onSubmitWithoutHighlight: (() -> Void)? = nil
    var onLookupError: @MainActor (String?) -> Void = { _ in }

    var body: some View {
        @Bindable var workspace = workspace

        MessagesSearchField(
            text: $workspace.newChatQuery,
            accessibilityIdentifier: accessibilityIdentifier,
            placeholder: L10n.string("Name or npub"),
            autofocus: autofocus,
            onPaste: showsPaste ? { pasteIntoSearch() } : nil,
            onEditingChanged: { editing in
                if !editing { keyboard.highlightedID = nil }
            }
        )
        .composeKeyboardKeys { key in
            if keyboard.handle(key) { return true }
            guard key == .enter, let onSubmitWithoutHighlight else { return false }
            onSubmitWithoutHighlight()
            return true
        }
        .debouncedNewChatQueryResolution(for: workspace.newChatQuery, onError: onLookupError)
        .userDiscovery(for: workspace.newChatQuery)
    }

    /// The same paste as New Chat's field: the clipboard's text, trimmed, becomes the query.
    private func pasteIntoSearch() {
        guard let value = NSPasteboard.general.string(forType: .string) else { return }
        workspace.newChatQuery = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Contacts while the query is empty; contacts, discovered people, or the resolved identifier once
/// it isn't. Rows toggle selection. A locked row (someone already in the group) is listed after
/// the people who can still be picked, drawn plain with a trailing "Member" and can't be toggled,
/// so a search for them still finds them instead of reading "No matches".
// TODO(arch): reads WorkspaceState from the environment (extracted from ChooseMembersPanelView in
// #951). First candidate to take its inputs through `init` once the compose search gets a view model.
struct MemberSearchResults: View {
    @Environment(\.initialComposeHighlight) private var initialHighlight
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session

    let listAccessibilityIdentifier: String
    /// The picker's keyboard route, shared with its `MemberSearchField`.
    let keyboard: ComposePickerKeyboard
    let isSelected: (String) -> Bool
    var isLocked: (String) -> Bool = { _ in false }
    /// Fades the results out above a footer drawn right under them (New Group's Continue)
    /// instead of cutting them off at its edge.
    var fadesAboveFooter = false
    /// The list's inset from the column edge to a row's fill. New Group passes
    /// `ComposeLayout.listInset` so artwork lines up with its field (6.2).
    var listInset = MessagesLayout.sidebarListRowInset
    let onToggle: (NewChatRecipient) -> Void
    /// How far above the footer the rows fade out.
    private let footerFadeHeight: CGFloat = 24
    @State private var nip05LookupError: String?

    private var trimmedQuery: String {
        workspace.newChatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if trimmedQuery.isEmpty {
                        if !workspace.composeContacts.isEmpty {
                            ComposeSectionHeader(title: L10n.string("Contacts"))
                            contactRows(workspace.composeContacts)
                        }
                    } else if workspace.looksLikeMemberRef(trimmedQuery) {
                        let resolvedIsLocked =
                            workspace.resolvedNewChatRecipient.map { isLocked($0.accountIdHex) } ?? false
                        ComposeIdentifierResults(
                            selection: { isLocked($0.accountIdHex) ? nil : isSelected($0.accountIdHex) },
                            isDisabled: resolvedIsLocked,
                            isLocked: resolvedIsLocked,
                            trailingNote: resolvedIsLocked ? L10n.string("Member") : nil,
                            onSelect: toggle
                        )
                    } else {
                        let nip05Candidate = NIP05Identifier.explicitLookup(for: trimmedQuery)
                        let resolvedNIP05 =
                            nip05Candidate != nil && !workspace.isResolvingNewChat
                            ? workspace.resolvedNewChatRecipient : nil
                        let results = ComposeNIP05LookupSection.excludingResolvedRecipient(
                            from: workspace.composeSearchResults(matching: trimmedQuery),
                            resolvedAccountIdHex: resolvedNIP05?.accountIdHex
                        )
                        if let nip05Candidate {
                            let resolved = workspace.resolvedNewChatRecipient
                            let resolvedIsLocked = resolved.map { isLocked($0.accountIdHex) } ?? false
                            ComposeNIP05LookupSection(
                                candidate: nip05Candidate,
                                isResolving: workspace.isResolvingNewChat,
                                resolvedRecipient: resolved,
                                isBlocked: resolved.map { !isAllowed(accountID: $0.accountIdHex) } ?? false,
                                lookupError: nip05LookupError,
                                selection: { isLocked($0.accountIdHex) ? nil : isSelected($0.accountIdHex) },
                                isDisabled: resolvedIsLocked,
                                isLocked: resolvedIsLocked,
                                trailingNote: resolvedIsLocked ? L10n.string("Member") : nil,
                                onLookup: runExplicitNIP05Lookup,
                                onSelect: toggle
                            )
                        }
                        if !results.known.isEmpty {
                            ComposeSectionHeader(title: L10n.string("Contacts"))
                            contactRows(results.known)
                        }
                        if !results.discovered.isEmpty {
                            ComposeSectionHeader(title: L10n.string("People"))
                            discoveredRows(results.discovered)
                        }
                        if nip05Candidate == nil,
                            UserDiscoveryPresentation.showsNoMatches(
                                results: results,
                                isSearching: workspace.isSearchingPeople
                            )
                        {
                            ComposeNoMatchesView()
                        }
                        ComposeDiscoveryStatusRow()
                    }
                }
                .padding(.horizontal, listInset)
                .padding(.vertical, 8)
            }
            // The last row comes to rest clear of the fade.
            .contentMargins(.bottom, fadesAboveFooter ? footerFadeHeight : 0, for: .scrollContent)
            .composeFooterFade(height: fadesAboveFooter ? footerFadeHeight : nil)
            .accessibilityIdentifier(listAccessibilityIdentifier)
            .environment(\.composeKeyboardHighlightID, keyboard.highlightedID)
            .onChange(of: initialHighlight, initial: true) { _, id in
                if let id { keyboard.highlightedID = id }
            }
            .onChange(of: keyboard.highlightedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .onAppear {
            keyboard.highlightedID = nil
            nip05LookupError = nil
        }
        // Capture the actual pickable recipients. A previously installed lookup must never
        // read newly resolved people through an older roster's membership rules.
        .onChange(of: keyboardEntriesKey, initial: true) { _, _ in
            keyboard.replaceEntries(makeKeyboardEntries())
        }
        .onDisappear {
            keyboard.replaceEntries([])
            nip05LookupError = nil
        }
        .onChange(of: workspace.newChatQuery) { _, _ in
            keyboard.highlightedID = nil
            nip05LookupError = nil
        }
        .onChange(of: workspace.activeAccountId) { _, _ in
            nip05LookupError = nil
        }
    }

    private struct KeyboardEntriesKey: Equatable {
        let recipients: [NewChatRecipient]
        let showsExplicitNIP05Lookup: Bool
    }

    private var showsExplicitNIP05LookupRow: Bool {
        NIP05Identifier.explicitLookup(for: trimmedQuery) != nil
            && !workspace.isResolvingNewChat
            && workspace.resolvedNewChatRecipient == nil
    }

    private var keyboardEntriesKey: KeyboardEntriesKey {
        KeyboardEntriesKey(
            recipients: keyboardRecipients,
            showsExplicitNIP05Lookup: showsExplicitNIP05LookupRow
        )
    }

    private func makeKeyboardEntries() -> [ComposeKeyboardEntry] {
        var entries: [ComposeKeyboardEntry] = []
        if showsExplicitNIP05LookupRow {
            entries.append(
                ComposeKeyboardEntry(id: ComposeNIP05LookupSection.lookupKeyboardID) {
                    runExplicitNIP05Lookup()
                }
            )
        }
        entries.append(
            contentsOf: keyboardRecipients.map { recipient in
                ComposeKeyboardEntry(id: recipient.accountIdHex) { toggle(recipient) }
            }
        )
        return entries
    }

    private func runExplicitNIP05Lookup() {
        guard !workspace.isResolvingNewChat else { return }
        nip05LookupError = nil
        Task {
            switch await workspace.resolveNewChatQuery() {
            case .resolved:
                nip05LookupError = nil
            case .invalid(let message):
                nip05LookupError = message
            case .ignored:
                break
            }
        }
    }

    /// The rows on screen, in order, as the keyboard route walks them; Return toggles the member
    /// as a click does. Locked rows (already in the group) are skipped.
    private var keyboardRecipients: [NewChatRecipient] {
        let recipients: [NewChatRecipient]
        if trimmedQuery.isEmpty {
            recipients = workspace.composeContacts.map(\.recipient)
        } else if workspace.looksLikeMemberRef(trimmedQuery) {
            guard !workspace.isResolvingNewChat, let recipient = workspace.resolvedNewChatRecipient else { return [] }
            recipients = [recipient]
        } else {
            let hasNIP05Candidate = NIP05Identifier.explicitLookup(for: trimmedQuery) != nil
            let resolvedNIP05 =
                hasNIP05Candidate && !workspace.isResolvingNewChat ? workspace.resolvedNewChatRecipient : nil
            let results = ComposeNIP05LookupSection.excludingResolvedRecipient(
                from: workspace.composeSearchResults(matching: trimmedQuery),
                resolvedAccountIdHex: resolvedNIP05?.accountIdHex
            )
            var combined: [NewChatRecipient] = []
            if let resolvedNIP05 {
                combined.append(resolvedNIP05)
            }
            combined.append(contentsOf: results.known.map(\.recipient))
            combined.append(contentsOf: results.discovered.map(\.recipient))
            recipients = combined
        }
        return recipients.filter { isAllowed(accountID: $0.accountIdHex) && !isLocked($0.accountIdHex) }
    }

    /// Pickable people first, in their own order, then the locked ones, in theirs.
    private func invitableFirst<Item>(_ items: [Item], id: (Item) -> String) -> [Item] {
        items.filter { !isLocked(id($0)) } + items.filter { isLocked(id($0)) }
    }

    @ViewBuilder
    private func contactRows(_ contacts: [ComposeContact]) -> some View {
        let allowed = contacts.filter { isAllowed(accountID: $0.accountIdHex) }
        ForEach(invitableFirst(allowed, id: \.accountIdHex)) { contact in
            let locked = isLocked(contact.accountIdHex)
            ComposeContactRow(
                title: contact.title,
                subtitle: contact.subtitle,
                avatarSeed: contact.accountIdHex,
                sanitizedPictureURL: contact.sanitizedPictureURL,
                selection: locked ? nil : isSelected(contact.accountIdHex),
                isLocked: locked,
                trailingNote: locked ? L10n.string("Member") : nil
            ) {
                toggle(contact.recipient)
            }
            .disabled(isLocked(contact.accountIdHex))
            .accessibilityIdentifier("compose.member.\(contact.accountIdHex)")
        }
    }

    @ViewBuilder
    private func discoveredRows(_ people: [DiscoveredPerson]) -> some View {
        let allowed = people.filter { isAllowed(accountID: $0.accountIdHex) }
        ForEach(invitableFirst(allowed, id: \.accountIdHex)) { person in
            let locked = isLocked(person.accountIdHex)
            DiscoveredPersonRow(
                person: person,
                selection: locked ? nil : isSelected(person.accountIdHex),
                isLocked: locked,
                trailingNote: locked ? L10n.string("Member") : nil
            ) {
                toggle(person.recipient)
            }
            .disabled(isLocked(person.accountIdHex))
            .accessibilityIdentifier("compose.member.discovered.\(person.accountIdHex)")
        }
    }

    private func toggle(_ recipient: NewChatRecipient) {
        guard !isLocked(recipient.accountIdHex) else { return }
        onToggle(recipient)
    }

    private func isAllowed(accountID: String) -> Bool {
        session.accountScope?.blockedUsers.isBlocked(accountID: accountID) != true
    }
}

/// The picked members as removable chips, wrapping and scrolling past a few rows.
struct SelectedMemberChips: View {
    let members: [NewChatRecipient]
    /// Members to show dimmed — picked, but refused by the core.
    var isDimmed: (NewChatRecipient) -> Bool = { _ in false }
    let onRemove: (NewChatRecipient) -> Void
    /// The wrapped chips' own height, measured, so the area is exactly that tall (one row of chips
    /// is one chip high) and only scrolls past the cap.
    @State private var contentHeight: CGFloat = 0

    /// Two rows of chips and the gap between them; a third row scrolls (M-48).
    private static let maxHeight: CGFloat =
        MemberChipMetrics.height * 2 + MemberChipMetrics.rowSpacing

    var body: some View {
        ScrollView(.vertical) {
            SelectedMemberChipFlow(members: members, isDimmed: isDimmed, onRemove: onRemove)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    contentHeight = height
                }
        }
        .scrollDisabled(contentHeight <= Self.maxHeight)
        .scrollIndicators(.automatic)
        .frame(height: min(max(contentHeight, 1), Self.maxHeight))
    }
}

/// The chips themselves, wrapping to the available width.
private struct SelectedMemberChipFlow: View {
    let members: [NewChatRecipient]
    let isDimmed: (NewChatRecipient) -> Bool
    let onRemove: (NewChatRecipient) -> Void

    var body: some View {
        ChipFlowLayout(spacing: MemberChipMetrics.rowSpacing) {
            ForEach(members, id: \.accountIdHex) { member in
                MemberChip(member: member, isDimmed: isDimmed(member)) {
                    onRemove(member)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Member chips") {
    let names = ["Ada", "Grace Hopper", "Linus", "Margaret Hamilton", "Ken", "Barbara Liskov", "Dennis"]
    let members = names.enumerated().map { index, name in
        NewChatRecipient(
            sourceQuery: "",
            memberRef: "",
            accountIdHex: String(repeating: String(index), count: 64),
            npub: "",
            displayName: name,
            pictureURL: nil
        )
    }
    VStack(alignment: .leading, spacing: 16) {
        // Every row, as the flow lays them out.
        SelectedMemberChipFlow(members: members, isDimmed: { $0.displayName == "Ken" }, onRemove: { _ in })
        Divider()
        // The same chips capped at two rows.
        SelectedMemberChips(members: members) { _ in }
    }
    .padding(16)
    .frame(width: 300)
}

#Preview("Member search") {
    let keyboard = ComposePickerKeyboard()
    VStack(spacing: 0) {
        MemberSearchField(accessibilityIdentifier: "preview.search", keyboard: keyboard)
            .padding(12)
        MemberSearchResults(
            listAccessibilityIdentifier: "preview.list", keyboard: keyboard, isSelected: { _ in false }
        ) { _ in }
    }
    .frame(width: 320, height: 420)
    .environment(WorkspaceState.preview())
    .environment(SessionState())
}

// MARK: - Set Up Group

extension EnvironmentValues {
    @Entry var initialGroupPicture: GroupDraftPicture? = nil
    @Entry var initialControlHover: String? = nil
    /// The row the field's arrow keys have reached already.
    @Entry var initialComposeHighlight: String? = nil
}

struct NameGroupPanelView: View {
    @Environment(\.initialGroupPicture) private var initialPicture
    @Environment(WorkspaceState.self) private var workspace
    /// The picture Create founds the group with, and why a pick failed. Held by the drawer rather
    /// than here, so going back to change the members keeps the picture, as it keeps the name.
    @Binding var draftPicture: GroupDraftPicture
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String {
        workspace.newChatName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        @Bindable var workspace = workspace

        VStack(spacing: 0) {
            Form {
                // In an empty section's header, the clear row group info gives its hero: a macOS
                // grouped `Form` ignores `listRowBackground`, so a row would draw a card around
                // it (see `GroupDetailsIdentitySection`, including why the empty footer stays).
                Section {
                } header: {
                    GroupDraftImagePicker(
                        name: workspace.newChatName,
                        picture: $draftPicture,
                        searchClient: workspace.groupImageSearchClient,
                        imageSourceLoader: workspace.groupImageSourceLoader,
                        isEnabled: !workspace.isCreatingChat
                    )
                } footer: {
                    Color.clear.frame(height: 1)
                }

                Section {
                    TextField(
                        L10n.string("Group name"),
                        text: $workspace.newChatName,
                        prompt: Text(L10n.string("Group name (required)"))
                    )
                    .labelsHidden()
                    .wnRoundedField()
                    .focused($isNameFocused)
                    .onSubmit {
                        create()
                    }
                    // Create has already read the draft: an edit made now would be lost.
                    .disabled(workspace.isCreatingChat)
                    .accessibilityIdentifier("compose.groupName")

                    Picker(L10n.string("Disappearing messages"), selection: $workspace.groupDraftRetentionSecs) {
                        ForEach(DisappearingMessageOption.presets) { option in
                            Text(option.label).tag(option.seconds)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(workspace.isCreatingChat)
                    .accessibilityIdentifier("compose.disappearing")
                } footer: {
                    // Directly under the picker, read before a timer is chosen (#1370).
                    DisappearingMessagesNotice()
                }

                GroupDraftMembersSection()

                if let pickError = draftPicture.pickError {
                    Section {
                        Text(pickError)
                            .foregroundStyle(WNColor.intentionErrorContent)
                    }
                }

                if let lastError = workspace.lastError {
                    Section {
                        Text(lastError)
                            .foregroundStyle(WNColor.intentionErrorContent)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()

            // Pinned above the button rather than left in the scrolling list: this is the one
            // thing the user must see before pressing Create, and the members list can be
            // scrolled away. It deliberately does *not* live in the button's title — a primary
            // action whose label rewrites itself between presses reads as a different button
            // each time. The first press that meets a refusal fills this in completely and
            // creates nothing, so it is never a partial account of who was left out.
            if !workspace.unreachableDraftMembers.isEmpty || workspace.hasUnnamedGroupDraftRefusal {
                GroupDraftInviteNotice(
                    members: workspace.unreachableDraftMembers,
                    hasUnnamedRefusal: workspace.hasUnnamedGroupDraftRefusal
                )
                .padding(.horizontal, 12)
                .padding(.top, 12)
            }

            HStack {
                Spacer()

                Button(L10n.string("Cancel")) {
                    workspace.closeNewChatComposer()
                }
                .wnSecondaryButtonStyle()
                .disabled(workspace.isCreatingChat)
                .accessibilityIdentifier("compose.cancel")

                Button {
                    create()
                } label: {
                    if workspace.isCreatingChat {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.string("Creating..."))
                        }
                    } else {
                        Text(L10n.string("Create"))
                    }
                }
                .wnPrimaryButtonStyle()
                // No `.defaultAction`: Return creates through the name field's `onSubmit`. The
                // conversation beside this pane stays mounted, and a window-level Return would win
                // over its focused message field.
                .disabled(trimmedName.isEmpty || workspace.isCreatingChat || workspace.reachableDraftMembers.isEmpty)
                .accessibilityIdentifier("compose.create")
            }
            .wnButtonShape(.capsule)
            .controlSize(.regular)
            .padding(.horizontal, MessagesLayout.sidebarListRowInset)
            .padding(.vertical, 12)
        }
        .composePaneHeader(title: L10n.string("Set Up Group")) {
            workspace.composeGoBack()
        }
        // Focus-scoped rather than window-wide `.keyboardShortcut(.cancelAction)`: the adjacent
        // conversation pane stays interactive (e.g., Search messages), so Escape must only affect
        // Set Up Group when focus is inside this pane, and returns to the member picker keeping the draft.
        .onExitCommand {
            workspace.composeGoBack()
        }
        .task {
            if let initialPicture { draftPicture = initialPicture }
            isNameFocused = true
        }
    }

    private func create() {
        draftPicture.clearPickError()
        Task { await workspace.createGroupFromDraft(image: draftPicture.image) }
    }
}

// MARK: - Group draft members

/// The chosen members, split by whether the core will accept them. Everyone stays on screen: a
/// member the core refused is dimmed under its own heading rather than dropped, because "who do I
/// still need to invite" is the whole question this panel has to answer.
private struct GroupDraftMembersSection: View {
    @Environment(WorkspaceState.self) private var workspace

    var body: some View {
        let reachable = workspace.reachableDraftMembers
        let unreachable = workspace.unreachableDraftMembers

        if !reachable.isEmpty {
            Section {
                ForEach(reachable, id: \.accountIdHex) { member in
                    GroupDraftMemberRow(member: member)
                }
            } header: {
                Text(L10n.plural("%lld members", Int64(reachable.count)))
            }
        }

        if !unreachable.isEmpty {
            // The explanation and the invite action live in the pinned footer notice, so this
            // section stays a plain roster and the two never disagree.
            Section {
                ForEach(unreachable, id: \.accountIdHex) { member in
                    GroupDraftMemberRow(member: member, isExcluded: true)
                }
            } header: {
                Text(L10n.string("Not on White Noise yet"))
                    .accessibilityIdentifier("compose.notOnWhiteNoise")
            }
        }
    }
}

private struct GroupDraftMemberRow: View {
    let member: NewChatRecipient
    var isExcluded = false

    var body: some View {
        HStack(spacing: 10) {
            ProfileImageAvatarView(
                seed: member.accountIdHex,
                initials: member.title,
                sanitizedPictureURL: member.sanitizedPictureURL,
                profileID: member.accountIdHex,
                size: 32,
                isSelected: false
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(member.title)
                    .font(.body)
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
                Text(shortKey(npub: member.npub, hex: member.accountIdHex))
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        // Dimming is how the other clients mark an excluded member, and it carries here without
        // a second colour: the row keeps its own tokens, it just recedes.
        .opacity(isExcluded ? 0.55 : 1)
        .help(isExcluded ? L10n.string("Not on White Noise yet — they won't be added to this group.") : "")
    }
}

/// Why the dimmed members can't join, and the one action that changes it. Also the only place the
/// panel speaks about a refusal it could not pin on anyone: two claims in two styles — a red error
/// line over this notice — read as two different answers about the same draft.
private struct GroupDraftInviteNotice: View {
    let members: [NewChatRecipient]
    /// The core refused someone it did not name and no member could be held responsible.
    var hasUnnamedRefusal = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        // Text block over the action, the shape `PendingGroupInviteComposerNotice` already uses:
        // the compose drawer is narrow, and a button parked beside two wrapping lines squeezes
        // both. `.firstTextBaseline` sits the icon on the headline rather than the box.
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "person.badge.plus")
                    .font(.headline)
                    .foregroundStyle(WNColor.intentionInfoContent)

                VStack(alignment: .leading, spacing: 3) {
                    Text(headline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L10n.string("Invite them to White Noise, then add them to the group once they're set up."))
                        .font(.caption)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }

            ShareLink(item: WhiteNoiseInvite.message) {
                Text(L10n.string("Invite"))
            }
            .wnSecondaryButtonStyle()
            .accessibilityIdentifier("compose.invite")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private var headline: String {
        // A refusal nobody owned up to outranks the count. It means there is someone here beyond
        // the rows already dimmed above, so a headline claiming a number would be claiming the
        // wrong one — and a count next to "and also someone else" is the pair of answers that made
        // this panel confusing in the first place.
        guard let first = members.first, !hasUnnamedRefusal else {
            return L10n.string("Someone in this group isn't on White Noise yet, so it can't be created.")
        }
        guard members.count > 1 else {
            return String(
                format: L10n.string("%@ isn't on White Noise yet, so they can't be added."),
                first.title)
        }
        return L10n.plural("%lld people here aren't on White Noise yet, so they can't be added.", Int64(members.count))
    }
}

/// The one-to-one counterpart: nothing to restage, so the panel drops the error and offers the
/// invite directly.
private struct StartChatInviteNotice: View {
    let prompt: StartChatInvitePrompt

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "person.badge.plus")
                    .font(.headline)
                    .foregroundStyle(WNColor.intentionInfoContent)

                Text(prompt.detail)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }

            ShareLink(item: WhiteNoiseInvite.message) {
                Text(L10n.string("Invite"))
            }
            .wnSecondaryButtonStyle()
            .accessibilityIdentifier("compose.invite")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
        .accessibilityIdentifier("compose.startChatInvite")
    }
}

// MARK: - Shared pieces

private func shortKey(npub: String, hex: String) -> String {
    DisplayText.short(npub.isEmpty ? hex : npub, head: 12, tail: 8)
}

private extension View {
    func debouncedNewChatQueryResolution(
        for query: String,
        onError: @escaping @MainActor (String?) -> Void = { _ in }
    ) -> some View {
        modifier(NewChatQueryResolutionModifier(query: query, onError: onError))
    }

    func userDiscovery(for query: String) -> some View {
        modifier(UserDiscoveryModifier(query: query))
    }
}

/// Debounces the *identifier* branch (`npub` / `nprofile` / `marmot:` / 64-hex resolution) only.
/// NIP-05 addresses and bare domains are never auto-resolved on keystrokes — they stay on live
/// local/discovery search and expose an explicit lookup action instead. The people-search branch
/// has its own 300 ms debounce inside `scheduleUserDiscovery()`.
private struct NewChatQueryResolutionModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    let query: String
    let onError: @MainActor (String?) -> Void

    func body(content: Content) -> some View {
        content.task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if workspace.newChatRecipient?.matches(query: trimmed) != true {
                workspace.invalidateNewChatLookup()
                workspace.newChatRecipient = nil
            }
            guard workspace.looksLikeMemberRef(trimmed) else {
                if trimmed.isEmpty {
                    onError(nil)
                }
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            switch await workspace.resolveNewChatQueryIfReady() {
            case .resolved:
                onError(nil)
            case .invalid(let message):
                onError(message)
            case .ignored:
                if trimmed.isEmpty {
                    onError(nil)
                }
            }
        }
    }
}

/// Kicks off the web-of-trust people search on every query change. The 300 ms debounce lives
/// inside `scheduleUserDiscovery()` (which cancels the previous traversal), not here — see the
/// note on `NewChatQueryResolutionModifier` about keeping the two debounces separate.
private struct UserDiscoveryModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    let query: String

    func body(content: Content) -> some View {
        content.task(id: query) {
            workspace.scheduleUserDiscovery()
        }
    }
}

private struct ComposeIdentifierResults: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    private let selection: (NewChatRecipient) -> Bool?
    private let isBusy: (NewChatRecipient) -> Bool
    private let isDisabled: Bool
    /// The resolved person is already in the group: listed, not pickable.
    private let isLocked: Bool
    /// A trailing state for the row, such as "Member" for someone already in the group.
    private let trailingNote: String?
    private let onPaste: (() -> Void)?
    private let onSelect: (NewChatRecipient) -> Void

    init(
        selection: @escaping (NewChatRecipient) -> Bool? = { _ in nil },
        isBusy: @escaping (NewChatRecipient) -> Bool = { _ in false },
        isDisabled: Bool = false,
        isLocked: Bool = false,
        trailingNote: String? = nil,
        onPaste: (() -> Void)? = nil,
        onSelect: @escaping (NewChatRecipient) -> Void
    ) {
        self.selection = selection
        self.isBusy = isBusy
        self.isDisabled = isDisabled
        self.isLocked = isLocked
        self.trailingNote = trailingNote
        self.onPaste = onPaste
        self.onSelect = onSelect
    }

    @ViewBuilder
    var body: some View {
        if workspace.isResolvingNewChat {
            ComposeResolvingRow()
        } else if let recipient = workspace.resolvedNewChatRecipient,
            session.accountScope?.blockedUsers.isBlocked(accountID: recipient.accountIdHex) != true
        {
            ComposeContactRow(
                title: recipient.title,
                subtitle: shortKey(npub: recipient.npub, hex: recipient.accountIdHex),
                avatarSeed: recipient.accountIdHex,
                sanitizedPictureURL: recipient.sanitizedPictureURL,
                isBusy: isBusy(recipient),
                selection: selection(recipient),
                isLocked: isLocked,
                trailingNote: trailingNote
            ) {
                onSelect(recipient)
            }
            .disabled(isDisabled)
        } else {
            ComposeNoMatchesView(onPaste: onPaste)
        }
    }
}

/// Explicit on-demand NIP-05 lookup section shared by New Chat, New Group, and Add Members.
/// Never starts a network request automatically while typing; the user clicks the lookup row
/// (or activates it from the keyboard) to contact the domain for either `name@domain` or a bare
/// domain (`_@domain`).
struct ComposeNIP05LookupSection: View {
    static let lookupKeyboardID = "compose.nip05.lookup"

    /// Excludes an explicitly resolved NIP-05 account (case-insensitively) from remaining
    /// `Contacts` and `People` search results so the same person is never drawn twice or
    /// duplicated in `ComposeKeyboardNavigation` entries.
    static func excludingResolvedRecipient(
        from results: MergedComposeResults,
        resolvedAccountIdHex: String?
    ) -> MergedComposeResults {
        guard let excluded = resolvedAccountIdHex?.lowercased(), !excluded.isEmpty else {
            return results
        }
        return MergedComposeResults(
            known: results.known.filter { $0.accountIdHex.lowercased() != excluded },
            discovered: results.discovered.filter { $0.accountIdHex.lowercased() != excluded }
        )
    }

    let candidate: NIP05Identifier.LookupCandidate
    let isResolving: Bool
    let resolvedRecipient: NewChatRecipient?
    let isBlocked: Bool
    let lookupError: String?
    var selection: (NewChatRecipient) -> Bool? = { _ in nil }
    var isBusy: (NewChatRecipient) -> Bool = { _ in false }
    var isDisabled = false
    var isLocked = false
    var trailingNote: String? = nil
    let onLookup: () -> Void
    let onSelect: (NewChatRecipient) -> Void

    var body: some View {
        ComposeSectionHeader(title: L10n.string("Nostr Address"))
        if isResolving {
            ComposeResolvingRow()
        } else if let recipient = resolvedRecipient, !isBlocked {
            ComposeContactRow(
                title: recipient.title,
                subtitle: shortKey(npub: recipient.npub, hex: recipient.accountIdHex),
                avatarSeed: recipient.accountIdHex,
                sanitizedPictureURL: recipient.sanitizedPictureURL,
                isBusy: isBusy(recipient),
                selection: selection(recipient),
                isLocked: isLocked,
                trailingNote: trailingNote
            ) {
                onSelect(recipient)
            }
            .id(recipient.accountIdHex)
            .disabled(isDisabled)
            .accessibilityIdentifier("compose.nip05.result")
        } else if resolvedRecipient != nil, isBlocked {
            Text(L10n.string("This person is blocked."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
                .padding(.vertical, 4)
                .accessibilityIdentifier("compose.nip05.blocked")
        } else {
            ComposeActionRow(
                symbol: "globe",
                title: String(format: L10n.string("Look up %@"), candidate.displayAddress),
                keyboardID: Self.lookupKeyboardID,
                action: onLookup
            )
            .id(Self.lookupKeyboardID)
            .accessibilityIdentifier("compose.nip05.lookup")

            if let lookupError {
                Text(lookupError)
                    .font(.caption)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("compose.nip05.error")
            }
        }
    }
}

#Preview("Explicit NIP-05 lookup") {
    VStack(alignment: .leading, spacing: 6) {
        if let bare = NIP05Identifier.explicitLookup(for: "example.com") {
            ComposeNIP05LookupSection(
                candidate: bare,
                isResolving: false,
                resolvedRecipient: nil,
                isBlocked: false,
                lookupError: nil,
                onLookup: {},
                onSelect: { _ in }
            )
        }
        if let address = NIP05Identifier.explicitLookup(for: "alice@example.com") {
            ComposeNIP05LookupSection(
                candidate: address,
                isResolving: false,
                resolvedRecipient: nil,
                isBlocked: false,
                lookupError: "No Nostr address found for alice@example.com.",
                onLookup: {},
                onSelect: { _ in }
            )
        }
    }
    .padding()
    .frame(width: 320)
}

/// The pane's back route and title on a row of their own under the toolbar, aligned to the field's
/// leading edge (6.3), which is the traffic lights' leading edge (40jghhz). Back is the same large
/// round glass button as the sidebar's New Chat (ff60kdx), at the field's height.
private struct ComposePaneHeader: View {
    let title: String
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ComposeBackButton(action: onBack)
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MessagesLayout.sidebarListRowInset)
        .padding(.top, 8)
    }
}

#Preview("Compose pane header") {
    VStack(spacing: 0) {
        ComposePaneHeader(title: L10n.string("New Group")) {}
        Spacer()
    }
    .frame(width: 300, height: 80)
}

/// Back as a round glass button: the sidebar toolbar's New Chat circle (`SidebarToolbarNewChatButton`)
/// with its glyph treatment and size, which is the large field's height. Interactive Liquid Glass on
/// macOS 26, a material disc on macOS 15.6.
private struct ComposeBackButton: View {
    let action: () -> Void

    var body: some View {
        // Plain, like the New Chat circle: a borderless button draws its glyph dimmer at rest. The
        // interactive glass gives the press feedback.
        Button(action: action) {
            Label(L10n.string("Back"), systemImage: "chevron.backward")
                .labelStyle(.iconOnly)
                .imageScale(.large)
                .fontWeight(.regular)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .frame(width: ComposeLayout.backButtonSize, height: ComposeLayout.backButtonSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .composeGlassCircle()
        .help(L10n.string("Back"))
        .accessibilityIdentifier("compose.back")
    }
}

#Preview("Compose back button") {
    ComposeBackButton {}
        .padding()
}

extension View {
    /// Interactive Liquid Glass in a circle on macOS 26, a material disc before it, as the sidebar
    /// toolbar's glass controls draw.
    @ViewBuilder
    fileprivate func composeGlassCircle() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Circle())
        } else {
            background(.regularMaterial, in: Circle())
        }
    }
}

/// Keeps the window's toolbar while a compose pane replaces the chat list (40jghhz). The list carries
/// the sidebar's `.toolbar`; without one here the window drops its toolbar on New Chat and New Group,
/// and macOS moves the traffic lights up and left, off the line the pane's content is aligned to.
/// The item draws nothing and has no shared glass behind it: it is there only so the toolbar stays.
private struct ComposeToolbarAnchor: View {
    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityHidden(true)
    }
}

#Preview("Compose toolbar anchor") {
    ComposeToolbarAnchor()
        .padding()
}

/// Puts `ComposePaneHeader` above the pane's content, and keeps the window's toolbar.
private struct ComposePaneHeaderModifier: ViewModifier {
    let title: String
    let onBack: () -> Void

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            ComposePaneHeader(title: title, onBack: onBack)
            content
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                ComposeToolbarAnchor()
            }
            .sharedBackgroundVisibilityIfAvailable(.hidden)
        }
    }
}

extension View {
    /// Back and the pane's title on their own row above the pane.
    fileprivate func composePaneHeader(title: String, onBack: @escaping () -> Void) -> some View {
        modifier(ComposePaneHeaderModifier(title: title, onBack: onBack))
    }
}

/// Compose geometry, the chat list's lines (M-113): Back, the field and Continue span the width
/// of the chat rows' fills, from `MessagesLayout.sidebarListRowInset`; the list's rows fill from the
/// same edge, so with a row's own 8 pt inside its fill, row artwork and section titles start on
/// the traffic lights' leading edge, where the chat avatars do.
private enum ComposeLayout {
    static let listInset = MessagesLayout.sidebarListRowInset
    /// Back's circle: the large field's height, as the sidebar's New Chat circle is its capsule's.
    static let backButtonSize = WNPillFieldMetrics.height(for: .large)
    /// From a picker row's selection circle to its avatar.
    static let selectionCircleAvatarSpacing: CGFloat = 12
    /// The selection circle's column, the same for both marks so toggling never shifts the row.
    static let selectionCircleSize: CGFloat = 20
}

/// A picker row's leading selection circle: an empty ring until the person is picked, the ink
/// check once they are, and a dimmed check for someone already in the group, who cannot be picked.
private struct ComposeSelectionCircle: View {
    enum Mark {
        case unpicked
        case picked
        case locked
    }

    let mark: Mark

    var body: some View {
        Group {
            switch mark {
            case .unpicked:
                Image(systemName: "circle")
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            case .picked:
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(WNColor.fillContentPrimary, WNColor.fillPrimary)
            case .locked:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
            }
        }
        .font(.title3)
        .frame(width: ComposeLayout.selectionCircleSize, height: ComposeLayout.selectionCircleSize)
        .accessibilityHidden(true)
    }
}

#Preview("Compose selection circle") {
    HStack(spacing: 16) {
        ComposeSelectionCircle(mark: .unpicked)
        ComposeSelectionCircle(mark: .picked)
        ComposeSelectionCircle(mark: .locked)
    }
    .padding(16)
}

private struct ComposeSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            // Primary label colour: in secondary gray the section titles all but disappeared.
            // Black in light mode, white in dark.
            .foregroundStyle(Color(nsColor: .labelColor))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    @ViewBuilder
    fileprivate func composeFooterFade(height: CGFloat?) -> some View {
        if let height {
            mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: height)
                }
            }
        } else {
            self
        }
    }
}

private struct ComposeActionRow: View {
    @Environment(\.initialControlHover) private var initialControlHover
    let symbol: String
    let title: String
    /// The id the compose field's keyboard route knows this row by.
    var keyboardID: String?
    let action: () -> Void
    @Environment(\.composeKeyboardHighlightID) private var keyboardHighlightID
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: MessagesLayout.chatRowAvatarTextSpacing) {
                // A plain symbol in the avatar column, no disc (8a03aq1, as on iOS): an action, not
                // a person, so it does not dress up as an avatar. The column keeps the avatars'
                // width so the title lines up with the names below.
                Image(systemName: symbol)
                    .font(.title3)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .frame(width: MessagesLayout.chatRowAvatarSize, height: MessagesLayout.chatRowAvatarSize)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body)
                    .foregroundStyle(Color(nsColor: .labelColor))
                Spacer(minLength: 0)
                // It opens the next step.
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, 6)
            .background {
                ComposeRowBackground(
                    isKeyboardHighlighted: keyboardID != nil && keyboardID == keyboardHighlightID,
                    isHovered: isHovered
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onAppear { if let initialControlHover, initialControlHover == keyboardID { isHovered = true } }
        .onHover { isHovered = $0 }
    }
}

/// A compose row's background. A picked person wears the system's quiet selection gray, the
/// neutral fill an open chat wears in the chat list (M-22). The row the keyboard reached from the
/// field gets a thin secondary outline on the same shape, so a picked row that is also reached
/// shows both and arrowing between picked rows stays visible. The hover tint shows only on a row
/// that is neither.
private struct ComposeRowBackground: View {
    var isPicked = false
    let isKeyboardHighlighted: Bool
    let isHovered: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
        ZStack {
            if isPicked {
                shape.fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
            } else if isHovered {
                shape.fill(WNColor.fillTertiaryHover)
            }
            if isKeyboardHighlighted {
                shape.strokeBorder(.secondary, lineWidth: MessagesLayout.composeKeyboardOutlineWidth)
            }
        }
    }
}

#Preview("Compose row backgrounds") {
    VStack(spacing: 4) {
        ComposeRowBackground(isKeyboardHighlighted: false, isHovered: true)
        ComposeRowBackground(isPicked: true, isKeyboardHighlighted: false, isHovered: false)
        ComposeRowBackground(isKeyboardHighlighted: true, isHovered: false)
        ComposeRowBackground(isPicked: true, isKeyboardHighlighted: true, isHovered: false)
    }
    .frame(width: 280, height: 200)
    .padding(16)
}

private struct ComposeContactRow: View {
    let title: String
    let subtitle: String
    let avatarSeed: String
    let sanitizedPictureURL: URL?
    /// Third line describing where this person came from. Only discovery rows set it.
    var provenance: String?
    var isBusy = false
    /// `nil` hides the selection circle (tap opens a chat instead of toggling).
    var selection: Bool?
    /// Someone a picker lists but cannot pick (already in the group): the row keeps the picker's
    /// circle column, drawn as a dimmed check, so its avatar lines up with the pickable rows.
    var isLocked = false
    /// A short trailing state in secondary text, such as "Member" for someone already in the group.
    var trailingNote: String?
    let action: () -> Void
    @Environment(\.composeKeyboardHighlightID) private var keyboardHighlightID
    @State private var isHovered = false

    private var selectionCircleState: ComposeSelectionCircle.Mark? {
        if isLocked { return .locked }
        return selection.map { $0 ? .picked : .unpicked }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: MessagesLayout.chatRowAvatarTextSpacing) {
                // In a picker every row leads with a selection circle, empty or checked, left of
                // the avatar, so what a click does is visible before it is done.
                HStack(spacing: ComposeLayout.selectionCircleAvatarSpacing) {
                    if let selectionCircleState {
                        ComposeSelectionCircle(mark: selectionCircleState)
                    }
                    ProfileImageAvatarView(
                        seed: avatarSeed,
                        initials: title,
                        sanitizedPictureURL: sanitizedPictureURL,
                        profileID: avatarSeed,
                        size: MessagesLayout.chatRowAvatarSize,
                        isSelected: false
                    )
                }
                // The chat list row's type and spacing (name, then the npub where a chat shows its
                // preview), so a person looks the same here as in the sidebar.
                VStack(alignment: .leading, spacing: MessagesLayout.chatRowTextLineSpacing) {
                    Text(title)
                        .font(MessagesRowFont.title)
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(MessagesRowFont.secondary)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let provenance {
                        Text(provenance)
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else if let trailingNote {
                    Text(trailingNote)
                        .font(.callout)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            }
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, MessagesLayout.chatRowVerticalPadding)
            // Rows are known to the keyboard route by account id, the seed their avatar uses.
            .background {
                // A picked person wears the one selection fill, as a picked chat does.
                ComposeRowBackground(
                    isPicked: selection == true,
                    isKeyboardHighlighted: !isLocked && keyboardHighlightID == avatarSeed,
                    isHovered: isHovered
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .id(avatarSeed)
        // The leading circle is hidden from Accessibility; the row says whether it is picked.
        .accessibilityAddTraits(selection == true ? .isSelected : [])
    }
}

/// A stranger found by the web-of-trust search. Same metrics as `ComposeContactRow` plus a
/// provenance line, because a search result must be visibly distinguishable from a contact.
private struct DiscoveredPersonRow: View {
    let person: DiscoveredPerson
    var isBusy = false
    var selection: Bool?
    var isLocked = false
    var trailingNote: String?
    let action: () -> Void

    var body: some View {
        ComposeContactRow(
            title: person.title,
            subtitle: person.subtitle,
            avatarSeed: person.accountIdHex,
            sanitizedPictureURL: person.sanitizedPictureURL,
            provenance: UserDiscoveryPresentation.provenanceLabel(radius: person.radius),
            isBusy: isBusy,
            selection: selection,
            isLocked: isLocked,
            trailingNote: trailingNote,
            action: action
        )
    }
}

/// Searching / partial / failed, never two at once — the resolution lives in
/// `UserDiscoveryPresentation.status` so it is testable without a view.
private struct ComposeDiscoveryStatusRow: View {
    @Environment(WorkspaceState.self) private var workspace

    @ViewBuilder
    var body: some View {
        switch workspace.userDiscoveryStatus {
        case .none:
            EmptyView()
        case .searching:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Searching your network..."))
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, 12)
        case .failed:
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                Text(L10n.string("Search couldn't be completed."))
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                Button(L10n.string("Retry")) {
                    workspace.scheduleUserDiscovery()
                }
                .buttonStyle(.link)
            }
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, 12)
        case .partial:
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                Text(L10n.string("Some results may be missing."))
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
            .padding(.vertical, 12)
        }
    }
}

private struct ComposeResolvingRow: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(L10n.string("Resolving..."))
                .font(.subheadline)
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        }
        .padding(.horizontal, MessagesLayout.chatRowSelectionPadding)
        .padding(.vertical, 12)
    }
}

private struct ComposeNoMatchesView: View {
    var onPaste: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(L10n.string("No matches"), systemImage: "magnifyingglass")
        } description: {
            EmptyView()
        } actions: {
            if let onPaste {
                Button(L10n.string("Paste npub"), action: onPaste)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 16)
    }
}

/// A member chip's fixed measures, shared by the chip and the area that caps how many rows show.
private enum MemberChipMetrics {
    static let avatarSize: CGFloat = 18
    static let verticalPadding: CGFloat = 4
    /// Between chips, across a row and between rows.
    static let rowSpacing: CGFloat = 6
    /// The avatar sets the chip's height; its name and ✕ are shorter.
    static let height = avatarSize + verticalPadding * 2
}

private struct MemberChip: View {
    let member: NewChatRecipient
    var isDimmed = false
    let onRemove: () -> Void

    var body: some View {
        // A capsule, the same shape as the search field above it and the footer buttons (M-4).
        let shape = Capsule(style: .continuous)
        Button(action: onRemove) {
            HStack(spacing: 5) {
                ProfileImageAvatarView(
                    seed: member.accountIdHex,
                    initials: member.title,
                    sanitizedPictureURL: member.sanitizedPictureURL,
                    profileID: member.accountIdHex,
                    size: MemberChipMetrics.avatarSize,
                    isSelected: false
                )
                Text(member.title)
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .padding(.vertical, MemberChipMetrics.verticalPadding)
            // The darker system fill: the quaternary one all but vanished on the sidebar's gray
            // (board round 2026-12-03d).
            .background(Color(nsColor: .secondarySystemFill), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        // Dimmed rather than dropped, the way the group draft marks them: "who do I still need to
        // invite" is the question the picker has to answer.
        .opacity(isDimmed ? 0.55 : 1)
        .help(
            isDimmed
                ? L10n.string("Not on White Noise yet — they won't be added to this group.")
                : L10n.string("Remove member"))
    }
}

/// Left-aligned wrapping layout for the selected-member chips.
nonisolated private struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 6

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

    /// A chip at its natural width, or at most one row wide: a long name truncates inside the chip
    /// (its avatar and ✕ keep their size) instead of pushing the ✕ past the sidebar's edge.
    private static func chipSize(_ subview: LayoutSubview, maxWidth: CGFloat) -> CGSize {
        let natural = subview.sizeThatFits(.unspecified)
        guard maxWidth.isFinite, natural.width > maxWidth else { return natural }
        return subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
    }
}

#Preview("New Chat") {
    NewChatPanelView()
        .frame(width: 320, height: 520)
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}

#Preview("New Group") {
    ChooseMembersPanelView()
        .frame(width: 320, height: 520)
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}

#Preview("Set Up Group") {
    @Previewable @State var draftPicture = GroupDraftPicture()
    NameGroupPanelView(draftPicture: $draftPicture)
        .frame(width: 320, height: 520)
        .environment(WorkspaceState.preview())
        .environment(SessionState())
}
