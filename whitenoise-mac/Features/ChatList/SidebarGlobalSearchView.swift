import SwiftUI

/// The sidebar search's **Messages** section: individual message matches from the same query that
/// lists matching chats above it (M-10, M-16, M-26). It sits in the chat list itself, so the open
/// chat, the filter and the toolbar stay where they are, and clearing the search restores the list.
struct SidebarMessageResultsSection: View {
    @Environment(\.locale) private var locale
    let model: SidebarGlobalSearchViewModel
    /// Whether the result the arrow keys reached is drawn as reached: only while the search field
    /// has focus, so it never stays filled beside the open chat's fill (M-43).
    var showsReachedResult = true
    /// The active profile's account, so its own matches read "You:" (decided by id, not name).
    var selfAccountId: String?
    /// The chat a match belongs to, for its avatar and whether it is a direct chat.
    var chat: (String) -> ChatItem? = { _ in nil }
    let onOpenResult: (GlobalMessageSearchResult) -> Void

    var body: some View {
        Section {
            if model.isSearching, model.visibleResults.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            } else if let error = model.error {
                SidebarMessageSearchFailedRow(message: error, retry: model.retry)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            } else {
                if let openError = model.openResultError, let failedResult = model.failedOpenResult {
                    SidebarMessageSearchFailedRow(
                        message: openError,
                        retry: { model.retryFailedOpen(failedResult, open: onOpenResult) }
                    )
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                }

                ForEach(model.visibleResults) { result in
                    let isSelected = showsReachedResult && result.id == model.selectedResultID
                    // No separators between matches, as between chat rows (M-36).
                    SidebarGlobalSearchRow(
                        result: result,
                        chat: chat(result.groupId),
                        isOwn: selfAccountId.map { !$0.isEmpty && $0 == result.senderId } ?? false,
                        isSelected: isSelected,
                        onOpen: {
                            // A click opens the match without reaching it: the opened chat's fill is
                            // the only one left, as when Return opens a reached chat.
                            model.selectedResultID = nil
                            onOpenResult(result)
                        }
                    )
                    .id(result.id)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    // Matches open on click or Return; they never join the chat list's selection
                    // or a batch of selected chats.
                    .selectionDisabled()
                }

                if let loadMoreError = model.loadMoreError {
                    SidebarMessageResultsLoadMoreFailedRow(
                        detail: loadMoreError,
                        searchesAgain: model.offersSearchAgain,
                        retry: model.offersSearchAgain ? model.retry : model.retryLoadMore
                    )
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                } else if model.hasMoreResults {
                    SidebarMessageResultsLoadMoreRow(model: model)
                        .listRowSeparator(.hidden)
                        .selectionDisabled()
                }
            }
        } header: {
            HStack {
                Text("Messages")
                    .sidebarSearchSectionHeaderStyle()
                // Earlier matches stay listed while a new query runs; this marks them as updating.
                if model.isSearching, !model.visibleResults.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .accessibilityIdentifier("message.search.results")
    }
}

/// The end of the listed matches while MDK holds older ones: reaching it loads the next page. Keyed
/// on the cursor, so a page that left this row in view (every match in it hidden here) loads the
/// one after it too.
private struct SidebarMessageResultsLoadMoreRow: View {
    let model: SidebarGlobalSearchViewModel

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("sidebar.globalSearch.loadMore")
            .task(id: model.nextCursor) {
                model.loadMore()
            }
    }
}

/// The end of the listed matches when the next older page failed: the list is incomplete, not over.
/// Try Again reloads the same page; after it fails again, Search Again starts from the newest matches.
private struct SidebarMessageResultsLoadMoreFailedRow: View {
    @Environment(\.locale) private var locale
    /// Why it failed, on hover; the row itself only says older matches are missing.
    let detail: String
    let searchesAgain: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.string("Couldn't load older messages", locale: locale))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .help(detail)
            Spacer(minLength: 0)
            Button(L10n.string(searchesAgain ? "Search Again" : "Try Again", locale: locale), action: retry)
                .wnSecondaryButtonStyle()
                .controlSize(.small)
                .accessibilityIdentifier("sidebar.globalSearch.loadMoreRetry")
        }
    }
}

/// A message search that failed: the reason and the existing retry, inside the Messages section.
private struct SidebarMessageSearchFailedRow: View {
    @Environment(\.locale) private var locale
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
            Button(L10n.string("Try Again", locale: locale), action: retry)
                .wnSecondaryButtonStyle()
                .controlSize(.small)
                .accessibilityIdentifier("sidebar.globalSearch.retry")
        }
    }
}

/// One message match: the chat's name and the message's date on the first line, then (in a group)
/// who wrote it, and the message itself as a small bubble of at most three lines, cut around the
/// match with the match in bold. The bubble is left-aligned whoever wrote it; only its fill says
/// whether the match is yours (the transcript's sent bubble) or someone else's (its received one).
/// Drawn like a chat row, with the same quiet monochrome fill for the result the arrow keys have
/// reached (M-22).
struct SidebarGlobalSearchRow: View {
    @Environment(\.locale) private var locale
    @Environment(\.timestampReferenceDate) private var timestampReferenceDate
    let result: GlobalMessageSearchResult
    /// The chat the match belongs to, when the list knows it: its avatar, and whether it is direct.
    var chat: ChatItem?
    /// The active profile wrote the match; it reads "You" and takes the sent bubble's fill.
    var isOwn = false
    let isSelected: Bool
    let onOpen: () -> Void

    /// Whether the row names who wrote the match. A direct chat's name already says so for its
    /// peer, and the bubble's fill says whether it was you, so there only a former member is named
    /// (`ChatLineSenderPrefix`). Without the chat, a sender named like the chat is the proxy for
    /// its peer.
    static func showsSender(of result: GlobalMessageSearchResult, in chat: ChatItem?, isOwn: Bool) -> Bool {
        guard let chat else { return result.senderName != result.chatTitle }
        return ChatLineSenderPrefix.resolve(
            isDirect: chat.isDirect,
            directPeerAccountIdHex: chat.directPeerAccountIdHex,
            senderAccountIdHex: result.senderId,
            isOutgoing: isOwn
        ) == .name
    }

    var body: some View {
        Button(action: onOpen) {
            // A chat row's top, then the match: the avatar at a chat row's size, centred on the
            // name and the "By:" line as a chat row's is on its name and preview, with the same
            // spacing, fonts and colours (board round 2026-12-03d). The bubble sits under them,
            // on the text's leading edge.
            let showsSender = Self.showsSender(of: result, in: chat, isOwn: isOwn)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: MessagesLayout.chatRowAvatarTextSpacing) {
                    ProfileImageAvatarView(
                        seed: chat?.avatarSeed ?? result.groupId,
                        initials: chat?.title ?? result.chatTitle,
                        sanitizedPictureURL: chat?.sanitizedPictureURL,
                        localImagePayload: chat?.groupImagePayload,
                        asset: chat?.avatarAsset,
                        size: MessagesLayout.chatRowAvatarSize,
                        isSelected: false
                    )
                    .holdingInviteImages(
                        chatID: chat?.id ?? result.groupId, isPendingInvitation: chat?.pendingConfirmation == true
                    )
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            // Regular name, as the Chats section's titles are while searching: one
                            // weight rule across both sections, with only the match in bold (M-26).
                            Text(result.chatTitle)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                // A truncated name stays readable in full on hover, as in Chats.
                                .help(result.chatTitle)
                            Spacer(minLength: 6)
                            Text(
                                DisplayText.relativeTimestamp(
                                    for: Date(timeIntervalSince1970: TimeInterval(result.timelineAt)),
                                    now: timestampReferenceDate,
                                    locale: locale
                                )
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }

                        // In a chat row's preview style. A group's own matches read "By: You",
                        // decided by account id.
                        if showsSender {
                            Text(
                                String(
                                    format: L10n.string("By: %@", locale: locale),
                                    isOwn ? L10n.string("You", locale: locale) : result.senderName
                                )
                            )
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                    }
                }

                SidebarSearchSnippetBubble(
                    snippet: result.snippet.trimmedToWords(),
                    polarity: MessageBubblePolarity(isOutgoing: isOwn),
                    // An own match in a direct chat shows no sender line, so VoiceOver still hears "You:".
                    spokenPrefix: isOwn && !showsSender
                        ? String(format: L10n.string("You: %@", locale: locale), "") : nil
                )
                .padding(.leading, MessagesLayout.chatRowAvatarSize + MessagesLayout.chatRowAvatarTextSpacing)
            }
            .padding(.vertical, 8)
            .chatRowSelectionChrome(isSelected ? .selected : .unselected)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("message.search.result.\(result.messageId)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A message match as a small bubble: left-aligned and hugging its text, at most three lines, in the
/// transcript's sent or received fill. The snippet is already cut around the match ("…" where text
/// was left out, before and after), so the bold match stays inside the three lines and anything
/// longer ends in the line limit's own "…".
struct SidebarSearchSnippetBubble: View {
    let snippet: GlobalMessageSearchSnippet
    let polarity: MessageBubblePolarity
    /// Spoken before the text when the row shows no sender line for it.
    var spokenPrefix: String?

    var body: some View {
        let text = SearchMatchHighlightStyle.boldMatchText(snippet)
        text
            .font(.callout)
            .foregroundStyle(polarity.content)
            .lineLimit(3)
            .truncationMode(.tail)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(polarity.fill, in: .rect(cornerRadius: 12, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(spokenPrefix.map { Text(verbatim: $0) + text } ?? text)
    }
}

#Preview("Sidebar snippet bubbles") {
    VStack(alignment: .leading, spacing: 12) {
        SidebarSearchSnippetBubble(
            snippet: GlobalMessageSearchSnippet(leading: "Meet for ", match: "lunch", trailing: " at noon?"),
            polarity: .received
        )
        SidebarSearchSnippetBubble(
            snippet: GlobalMessageSearchSnippet(
                leading: "…the second volume and ",
                match: "lunch",
                trailing: " tomorrow, if anyone still wants to borrow it before the club meets again next week…",
                omitsLeadingText: true
            ),
            polarity: .sent
        )
    }
    .frame(width: 220)
    .padding()
}

#Preview("Sidebar message results") {
    let model = SidebarGlobalSearchViewModel(debounce: .zero) { _, _, _ in
        GlobalMessageSearchPage(results: [
            GlobalMessageSearchResult(
                messageId: "m1",
                groupId: "g1",
                chatTitle: "Design Crew",
                senderName: "Ana",
                timelineAt: 1_760_000_000,
                snippet: GlobalMessageSearchSnippet(leading: "Meet for ", match: "lunch", trailing: " at noon?")
            ),
            GlobalMessageSearchResult(
                messageId: "m2",
                groupId: "g2",
                chatTitle: "Book Club",
                senderName: "Ben",
                timelineAt: 1_759_900_000,
                snippet: GlobalMessageSearchSnippet(
                    leading: "Bringing ",
                    match: "lunch",
                    trailing: " tomorrow, and the second volume if anyone still wants to borrow it."
                )
            ),
        ])
    }
    model.activate(initialQuery: "lunch")
    return List {
        SidebarMessageResultsSection(model: model, onOpenResult: { _ in })
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 400)
}

#Preview("Sidebar message results, more to load") {
    let model = SidebarGlobalSearchViewModel(debounce: .zero) { _, cursor, _ in
        // The first page leaves a cursor; the page after it waits, so the load-more row stays.
        if cursor != nil { try await Task.sleep(for: .seconds(3_600)) }
        return GlobalMessageSearchPage(
            results: [
                GlobalMessageSearchResult(
                    messageId: "m1",
                    groupId: "g1",
                    chatTitle: "Design Crew",
                    senderName: "Ana",
                    timelineAt: 1_760_000_000,
                    snippet: GlobalMessageSearchSnippet(leading: "Meet for ", match: "lunch", trailing: " at noon?")
                )
            ],
            nextCursor: MessageSearchCursor(timelineAt: 1_760_000_000, messageIdHex: "m1", groupIdHex: "g1")
        )
    }
    model.activate(initialQuery: "lunch")
    return List {
        SidebarMessageResultsSection(model: model, onOpenResult: { _ in })
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 240)
}

#Preview("Sidebar older messages failed") {
    List {
        SidebarMessageResultsLoadMoreFailedRow(
            detail: "The search couldn't read this account's messages.", searchesAgain: false, retry: {})
        SidebarMessageResultsLoadMoreFailedRow(
            detail: "The search couldn't read this account's messages.", searchesAgain: true, retry: {})
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 160)
}

#Preview("Sidebar message search failed") {
    List {
        SidebarMessageSearchFailedRow(message: "The search couldn't read this account's messages.", retry: {})
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 160)
}

#Preview("Sidebar message result row") {
    SidebarGlobalSearchRow(
        result: GlobalMessageSearchResult(
            messageId: "m1",
            groupId: "g1",
            chatTitle: "River Loop",
            senderName: "Mara",
            timelineAt: 1_760_000_000,
            snippet: GlobalMessageSearchSnippet(leading: "Meet at the ", match: "north", trailing: " entrance")
        ),
        isSelected: true,
        onOpen: {}
    )
    .frame(width: 300)
    .padding()
}
