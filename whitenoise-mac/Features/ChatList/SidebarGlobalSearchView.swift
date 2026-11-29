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
            if model.isSearching, model.results.isEmpty {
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
                ForEach(model.results) { result in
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

                if model.isTruncated {
                    Text(
                        L10n.string(
                            "Results include the newest 50 matches from your visible chats.",
                            locale: locale
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                    .accessibilityIdentifier("sidebar.globalSearch.truncated")
                }
            }
        } header: {
            HStack {
                Text(L10n.string("Messages", locale: locale))
                    // On the avatar's leading edge, like the Chats header.
                    .padding(.leading, MessagesLayout.sidebarSectionHeaderInset)
                // Earlier matches stay listed while a new query runs; this marks them as updating.
                if model.isSearching, !model.results.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .accessibilityIdentifier("message.search.results")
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

/// One message match: the chat's name and the message's date on the first line, then the sender
/// and up to two lines of the message with the match in bold (M-26). Drawn like a chat row, with
/// the same quiet monochrome fill for the result the arrow keys have reached (M-22).
struct SidebarGlobalSearchRow: View {
    @Environment(\.locale) private var locale
    @Environment(\.timestampReferenceDate) private var timestampReferenceDate
    let result: GlobalMessageSearchResult
    /// The chat the match belongs to, when the list knows it: its avatar, and whether it is direct.
    var chat: ChatItem?
    /// The active profile wrote the match; it reads "You:", as the chat rows' previews do.
    var isOwn = false
    let isSelected: Bool
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            // The chat's avatar in the rows' avatar column, smaller than a chat row's, so a match is
            // identifiable at a glance and both sections share one silhouette. Centered on the text
            // block, as a chat row's avatar is (M-21).
            HStack(alignment: .center, spacing: MessagesLayout.chatRowAvatarTextSpacing) {
                ProfileImageAvatarView(
                    seed: chat?.avatarSeed ?? result.groupId,
                    initials: chat?.title ?? result.chatTitle,
                    sanitizedPictureURL: chat?.sanitizedPictureURL,
                    localImagePayload: chat?.groupImagePayload,
                    size: MessagesLayout.sidebarProfileAvatarSize,
                    isSelected: false
                )
                .frame(width: MessagesLayout.chatRowAvatarSize)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        // Regular name, as the Chats section's titles are while searching: one weight
                        // rule across both sections, with only the match in bold (M-26).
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

                    // A direct chat's name already says who wrote it: no "June Calder:" under "June
                    // Calder". The match is bold primary text, the rest secondary (M-26), and the context
                    // starts at a whole word. Your own matches read "You:", the chat rows' own localized
                    // prefix. Direct chats skip the incoming sender's name, known from the chat itself;
                    // without the chat, a sender named like the chat is the proxy. The prefix is regular
                    // secondary text, so only the match is bold.
                    let isDirect = chat?.isDirect ?? (result.senderName == result.chatTitle)
                    let prefix: Text =
                        isOwn
                        ? Text(String(format: L10n.string("You: %@", locale: locale), ""))
                        : isDirect
                            ? Text(verbatim: "")
                            : Text(verbatim: "\(result.senderName): ")
                    (prefix + SearchMatchHighlightStyle.sidebarText(result.snippet.trimmedToWords()))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 8)
            .chatRowSelectionChrome(isSelected ? .unemphasized : .unselected)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("message.search.result.\(result.messageId)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview("Sidebar message results") {
    let model = SidebarGlobalSearchViewModel(debounce: .zero) { _, _ in
        [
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
        ]
    }
    model.activate(initialQuery: "lunch")
    return List {
        SidebarMessageResultsSection(model: model, onOpenResult: { _ in })
    }
    .listStyle(.sidebar)
    .frame(width: 300, height: 400)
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
