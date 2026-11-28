import SwiftUI

/// The sidebar search's **Messages** section: individual message matches from the same query that
/// lists matching chats above it (M-10, M-16, M-26). It sits in the chat list itself, so the open
/// chat, the filter and the toolbar stay where they are, and clearing the search restores the list.
struct SidebarMessageResultsSection: View {
    @Environment(\.locale) private var locale
    let model: SidebarGlobalSearchViewModel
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
                    let isSelected = result.id == model.selectedResultID
                    SidebarGlobalSearchRow(
                        result: result,
                        isSelected: isSelected,
                        // A separator never touches the keyboard-selected row's fill, and the last
                        // row has no neighbour to separate it from (M-21).
                        showsSeparator: !isSelected
                            && result.id != model.results.last?.id
                            && !isRow(result, above: model.selectedResultID),
                        onOpen: {
                            model.selectedResultID = result.id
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
                // Earlier matches stay listed while a new query runs; this marks them as updating.
                if model.isSearching, !model.results.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .accessibilityIdentifier("message.search.results")
    }

    private func isRow(_ result: GlobalMessageSearchResult, above selectedID: String?) -> Bool {
        guard let selectedID, let index = model.results.firstIndex(where: { $0.id == selectedID }), index > 0
        else { return false }
        return model.results[index - 1].id == result.id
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
    let isSelected: Bool
    var showsSeparator = false
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(result.chatTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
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

                (Text(verbatim: "\(result.senderName): ").font(.callout.weight(.semibold))
                    + Text(result.snippet.leading)
                    + Text(result.snippet.match).bold()
                    + Text(result.snippet.trailing))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                if showsSeparator {
                    GlassSeparator(axis: .horizontal)
                }
            }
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
