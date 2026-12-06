import SwiftUI

/// The in-conversation Find bar pinned under the conversation header (M-26): Close Find, one search
/// field with the match count inside it, and joined previous/next arrows.
///
/// The three sit on the transcript's leading 16 pt line, in that order, as floating glass controls of
/// one 36 pt height: a round ✕ that closes Find, the glass field, and one capsule holding both
/// arrows. The field is bounded so the count stays beside the query instead of a window's width
/// away from it, and it gives up width first as the pane narrows, down to `minFieldWidth`.
///
/// The ✕ circle closes Find; the small ✕ inside the field only clears the query. Return and
/// `⇧⌘G` / ↑ step to the previous (older / higher) match, `⌘G` / ↓ steps to the next (newer /
/// lower) match, both disabling at their boundaries (and with no matches), and the ✕ circle or
/// Escape closes.
struct ConversationSearchBar: View {
    @Environment(\.locale) private var locale
    @Bindable var model: ConversationSearchViewModel
    let onClose: () -> Void

    /// The field's widest; it narrows with the pane below this.
    static let maxFieldWidth: CGFloat = 340
    /// The field's narrowest, which still keeps the bar inside the transcript's narrowest width.
    static let minFieldWidth: CGFloat = 140

    var body: some View {
        HStack(spacing: 8) {
            ConversationSearchCloseButton(onClose: onClose)

            MessagesSearchField(
                text: $model.query,
                accessibilityIdentifier: "conversation.search.field",
                placeholder: L10n.string("Search messages", locale: locale),
                autofocus: true,
                focusRequest: model.focusRequest,
                chrome: .floatingGlass
            ) {
                ConversationSearchStatus(model: model)
            }
            // The caret in ink, as everywhere else that takes typing (M-22).
            .tint(WNColor.fillPrimary)
            .frame(minWidth: Self.minFieldWidth, maxWidth: Self.maxFieldWidth)
            // Ahead of the spacer, so the field reaches its width before any space is left over.
            .layoutPriority(1)
            .onSubmit(submitSearch)
            // ↑ / ↓ step like the chevrons beside the field. The field is one line, so the caret
            // loses nothing; at boundaries or with no matches the keys fall through to it.
            .onKeyPress(.upArrow) { step(canStep: model.canGoToOlderMatch, model.goToOlderMatch) }
            .onKeyPress(.downArrow) { step(canStep: model.canGoToNewerMatch, model.goToNewerMatch) }
            .onExitCommand(perform: onClose)

            ConversationSearchStepControls(model: model)

            Spacer(minLength: 0)
        }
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

/// Closes Find: a 36 pt glass circle, the size of the composer's glass controls, so it reads as the
/// bar's own control rather than the field's clear button.
private struct ConversationSearchCloseButton: View {
    @Environment(\.locale) private var locale
    let onClose: () -> Void

    var body: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: ConversationSearchStepControls.height, height: ConversationSearchStepControls.height)
                .contentShape(Circle())
                .wnFloatingGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .help(L10n.string("Close Find", locale: locale))
        .accessibilityLabel(L10n.string("Close Find", locale: locale))
        .accessibilityIdentifier("conversation.search.close")
    }
}

/// Previous and next match as one glass capsule at the field's height, split by a hairline; each
/// half disables at its boundary, so both are off when there are no matches.
private struct ConversationSearchStepControls: View {
    @Environment(\.locale) private var locale
    let model: ConversationSearchViewModel

    /// The field's and the ✕ circle's height.
    static let height: CGFloat = MessagesSearchField<EmptyView>.floatingGlassHeight

    var body: some View {
        HStack(spacing: 0) {
            ConversationSearchStepButton(
                title: L10n.string("Previous match", locale: locale),
                systemImage: "chevron.up",
                isEnabled: model.canGoToOlderMatch,
                action: model.goToOlderMatch
            )
            .accessibilityIdentifier("conversation.search.previous")

            Divider()
                .frame(height: 18)

            ConversationSearchStepButton(
                title: L10n.string("Next match", locale: locale),
                systemImage: "chevron.down",
                isEnabled: model.canGoToNewerMatch,
                action: model.goToNewerMatch
            )
            .accessibilityIdentifier("conversation.search.next")
        }
        .frame(height: Self.height)
        .wnFloatingGlass(in: Capsule(style: .continuous), interactive: true)
        .fixedSize()
    }
}

/// One half of the step capsule: an icon-only button with its own hit area, dimmed when disabled.
private struct ConversationSearchStepButton: View {
    let title: String
    let systemImage: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.callout.weight(.semibold))
                .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .frame(width: 34, height: ConversationSearchStepControls.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(title)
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

#Preview("No matches, narrowest transcript") {
    let model = ConversationSearchViewModel { _ in [] }
    model.activate()
    model.query = "nothing"
    return ConversationSearchBar(model: model, onClose: {})
        .frame(width: 300)
}
