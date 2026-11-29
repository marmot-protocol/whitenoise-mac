import SwiftUI

/// The row at the top of the chat list in selection mode, its mark over the rows' avatar
/// selection badges. Its one control is the mark and its title together: Select All selects every
/// chat, Deselect All clears them once all are selected. Beside it the count is plain text, and
/// Done, the one prominent action, ends selection mode (M-20, M-47). Escape is Done.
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
                HStack(spacing: 8) {
                    ChatListSelectionMark(isSelected: state == .all, isPartial: state == .partial)
                    Text(toggleTitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            // Centered on the rows' avatar selection badges: this row starts at the avatars' leading
            // edge.
            .padding(.leading, MessagesLayout.chatAvatarSelectionBadgeCenter - ChatListSelectionMark.width / 2)
            // Off until MDK has listed the whole view: selecting only the loaded window would act
            // on fewer chats than "all".
            .disabled(!model.canToggleAll)
            .accessibilityIdentifier("chat.selection.selectAll")

            if state != .empty {
                Text(L10n.plural("%lld selected", Int64(count), locale: locale))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .animation(.default, value: count)
            }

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
