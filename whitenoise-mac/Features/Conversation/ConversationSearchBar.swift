import SwiftUI

/// The in-conversation Find bar pinned under the conversation header (M-26): one search field with
/// the match count inside it, joined previous/next arrows, and Done.
///
/// The three sit together at the trailing edge, under the toolbar's Find button, with the field
/// bounded so the count stays beside the query instead of a window's width away from it; the field
/// gives up width first as the pane narrows. The arrows and Done take the field's capsule shape
/// and height.
///
/// Return and `⇧⌘G` / ↑ step to the previous (older / higher) match, `⌘G` / ↓ steps to the next (newer /
/// lower) match, both disabling at their boundaries (and with no matches), and Done or Escape
/// closes.
struct ConversationSearchBar: View {
    @Environment(\.locale) private var locale
    @Bindable var model: ConversationSearchViewModel
    let onClose: () -> Void

    /// The field's widest; it narrows with the pane below this.
    static let maxFieldWidth: CGFloat = 340

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)

            MessagesSearchField(
                text: $model.query,
                accessibilityIdentifier: "conversation.search.field",
                placeholder: L10n.string("Search messages", locale: locale),
                autofocus: true,
                focusRequest: model.focusRequest
            ) {
                ConversationSearchStatus(model: model)
            }
            // The caret in ink, as everywhere else that takes typing (M-22).
            .tint(WNColor.fillPrimary)
            .frame(maxWidth: Self.maxFieldWidth)
            // Ahead of the spacer, so the field reaches its width before any space is left over.
            .layoutPriority(1)
            .onSubmit(submitSearch)
            // ↑ / ↓ step like the chevrons beside the field. The field is one line, so the caret
            // loses nothing; at boundaries or with no matches the keys fall through to it.
            .onKeyPress(.upArrow) { step(canStep: model.canGoToOlderMatch, model.goToOlderMatch) }
            .onKeyPress(.downArrow) { step(canStep: model.canGoToNewerMatch, model.goToNewerMatch) }
            .onExitCommand(perform: onClose)

            ConversationSearchStepControls(model: model)

            Button(L10n.string("Done", locale: locale), action: onClose)
                .wnSecondaryButtonStyle()
                .accessibilityIdentifier("conversation.search.close")
        }
        // The capsule field is a large control's height; the buttons beside it match it in size
        // and shape.
        .controlSize(.large)
        .buttonBorderShape(.capsule)
        .wnButtonShape(.capsule)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityIdentifier("conversation.search")
    }

    /// Return keeps walking back through history, as the up arrow does, and stops at the oldest
    /// match rather than turning around; the next arrow and `⌘G` go newer.
    private func submitSearch() {
        guard model.canGoToOlderMatch else { return }
        model.goToOlderMatch()
    }

    private func step(canStep: Bool, _ move: () -> Void) -> KeyPress.Result {
        guard canStep else { return .ignored }
        move()
        return .handled
    }
}

/// "3 of 17", or why there is no position to show, inside the field after the query.
///
/// It is not fixed-size: sharing the row with the query at equal priority, it is offered at most
/// half the space and truncates (full text in the tooltip) rather than squeezing what the user
/// typed. A higher-priority field would take every point, since a text field accepts any width.
private struct ConversationSearchStatus: View {
    @Environment(\.locale) private var locale
    let model: ConversationSearchViewModel

    private var status: String? {
        if let position = model.displayPosition {
            return String(
                format: L10n.string("%1$lld of %2$lld", locale: locale),
                Int64(position),
                Int64(model.matches.count)
            )
        } else if model.isSearching {
            return L10n.string("Searching…", locale: locale)
        } else if model.didFail {
            return L10n.string("Search failed", locale: locale)
        } else if !model.matches.isEmpty {
            // A recount left no cursor: the total, with no claim about where the reader is.
            return L10n.plural("%lld matches", Int64(model.matches.count), locale: locale)
        } else if model.hasQuery {
            return L10n.string("No matches", locale: locale)
        }
        return nil
    }

    var body: some View {
        if let status {
            Text(status)
                .font(.subheadline)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .help(status)
        }
    }
}

/// Previous and next match as one joined native control; each side disables at its boundary,
/// so both are off when there are no matches.
private struct ConversationSearchStepControls: View {
    @Environment(\.locale) private var locale
    let model: ConversationSearchViewModel

    var body: some View {
        ControlGroup {
            Button(action: model.goToOlderMatch) {
                Label(L10n.string("Previous match", locale: locale), systemImage: "chevron.up")
            }
            .disabled(!model.canGoToOlderMatch)
            .help(L10n.string("Previous match", locale: locale))
            .accessibilityIdentifier("conversation.search.previous")

            Button(action: model.goToNewerMatch) {
                Label(L10n.string("Next match", locale: locale), systemImage: "chevron.down")
            }
            .disabled(!model.canGoToNewerMatch)
            .help(L10n.string("Next match", locale: locale))
            .accessibilityIdentifier("conversation.search.next")
        }
        .labelStyle(.iconOnly)
        .fixedSize()
    }
}

#Preview("Stepping through matches") {
    let model = ConversationSearchViewModel { _ in
        ["alpha", "beta", "gamma"].map {
            ConversationSearchEntry(messageId: $0, sender: "peer", searchableText: "lunch at \($0)")
        }
    }
    model.activate()
    model.query = "lunch"
    return ConversationSearchBar(model: model, onClose: {})
        .frame(width: 560)
}

#Preview("Previous and next, no matches") {
    let model = ConversationSearchViewModel { _ in [] }
    model.activate()
    model.query = "nothing"
    return ConversationSearchStepControls(model: model)
        .padding()
}
