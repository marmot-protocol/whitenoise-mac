import SwiftUI

/// The row at the top of the chat list in selection mode, its mark over the rows' avatar
/// selection badges. Its one control is the mark over that column: it selects every chat, or clears them
/// once all are selected. Beside it the count is plain text, and Done, the one prominent action,
/// ends selection mode (M-20). Escape is Done.
struct ChatListSelectAllRow: View {
    @Environment(\.locale) private var locale
    let model: ChatListSelectionViewModel

    var body: some View {
        let state = model.selectAllState
        let count = model.orderedSelection.count
        let toggleTitle =
            state == .all
            ? L10n.string("Deselect All", locale: locale)
            : L10n.string("Select All", locale: locale)

        HStack(spacing: 8) {
            Button {
                model.toggleAll()
            } label: {
                ChatListSelectionMark(isSelected: state == .all, isPartial: state == .partial)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Centered on the rows' avatar selection badges: this row starts at the avatars' leading
            // edge, and the mark is 20 pt wide.
            .padding(.leading, MessagesLayout.chatAvatarSelectionBadgeCenter - 10)
            // Off until MDK has listed the whole view: selecting only the loaded window would act
            // on fewer chats than "all".
            .disabled(!model.canToggleAll)
            .help(toggleTitle)
            .accessibilityLabel(toggleTitle)
            .accessibilityIdentifier("chat.selection.selectAll")

            Text(
                state == .empty
                    ? L10n.string("Select All", locale: locale)
                    : L10n.plural("%lld selected", Int64(count), locale: locale)
            )
            .font(.subheadline.weight(.medium))
            .foregroundStyle(state == .empty ? .secondary : .primary)
            .monospacedDigit()
            .contentTransition(.numericText())
            .lineLimit(1)
            .animation(.default, value: count)
            // The mark already speaks for itself; the count is read with the list's selection.
            .accessibilityHidden(state == .empty)

            if model.isBusy {
                ProgressView()
                    .controlSize(.small)
            }

            Spacer(minLength: 8)

            Button(L10n.string("Done", locale: locale)) {
                model.end()
            }
            .wnPrimaryButtonStyle()
            // A pill, like the batch bar's actions below it (M-4).
            .wnButtonShape(.capsule)
            .controlSize(.regular)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("chat.selection.done")
        }
        // The drawer insets this row by the selection fill's padding (8 pt); this adds the list's
        // own row inset, so the mark sits over the rows' checkmarks and Done ends at the rows' time
        // column.
        .padding(.horizontal, MessagesLayout.sidebarListRowInset)
        .disabled(model.isBusy)
    }
}

#Preview("ChatListSelectAllRow — none selected") {
    let model = ChatListSelectionViewModel(accountRef: "preview", runtime: nil)
    model.updateVisibleChats(["a", "b", "c"])
    model.extend(to: "a")
    model.deselectAll()
    return ChatListSelectAllRow(model: model)
        .padding()
        .frame(width: 300)
}

#Preview("ChatListSelectAllRow — some selected") {
    let model = ChatListSelectionViewModel(accountRef: "preview", runtime: nil)
    model.updateVisibleChats(["a", "b", "c"])
    model.begin(with: "a")
    model.toggle("b")
    return ChatListSelectAllRow(model: model)
        .padding()
        .frame(width: 300)
}
