//
//  MessageForwardSheet.swift
//  whitenoise-mac
//

import SwiftUI

/// The "Forward To" picker. Takes its chat list as plain rows so it depends on nothing it is not
/// handed; the presenting pane projects them from the account's chat list.
struct MessageForwardSheet: View {
    let model: MessageForwardViewModel
    let chats: [ChatItem]
    let onClose: () -> Void
    @State private var query = ""
    @State private var showsSkipped = true

    /// The chats a message can be forwarded to: ones whose composer is usable, minus direct chats
    /// with a blocked peer, filtered by the search query.
    static func targets(in chats: [ChatItem], matching query: String) -> [ChatItem] {
        chats.filter { chat in
            let searchMatches = query.isEmpty || chat.title.localizedStandardContains(query)
            return chat.canUseComposer && !chat.isBlockedDirectPeer && searchMatches
        }
    }

    var body: some View {
        let deadline = model.nextDeliveryDeadline
        let targets = Self.targets(in: chats, matching: query)

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.string("Forward To"))
                    .font(.headline)
                    .foregroundStyle(WNColor.textPrimary)

                if !model.skippedMessages.isEmpty {
                    DisclosureGroup(L10n.string("Skipped"), isExpanded: $showsSkipped) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(model.skippedMessages) { message in
                                    LabeledContent {
                                        Text(message.sentAt, style: .time)
                                    } label: {
                                        switch message.preview {
                                        case .deleted: Text(L10n.string("Message deleted")).lineLimit(1)
                                        case .text(let text): Text(text).lineLimit(1)
                                        case nil: EmptyView()
                                        }
                                        Text(message.senderName)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 88)
                    }
                }

                MessagesSearchField(
                    text: $query,
                    placeholder: L10n.string("Search chats")
                )
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            if targets.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? L10n.string("No chats") : L10n.string("No matching chats"),
                    systemImage: query.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(targets) { chat in
                            MessageForwardTargetRow(
                                chat: chat,
                                isBusy: model.busyChatId == chat.id,
                                isDisabled: model.isBusy || model.messages.isEmpty,
                                action: { model.forward(to: chat) }
                            )
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button(L10n.string("Cancel")) {
                    guard !model.isSending else { return }
                    model.cancel()
                    onClose()
                }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                .disabled(model.isSending)
            }
            .wnSheetFooterButtons()
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 420, height: 520)
        .opensWithoutFieldFocus()
        .interactiveDismissDisabled(model.isSending)
        .onChange(of: model.selectionChange, initial: true) { _, change in
            if change != nil { model.refreshPresentedSelection() }
        }
        .task(id: deadline) {
            guard let deadline else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            } catch {
                return
            }
            model.refreshPresentedSelection()
        }
        .alert(
            L10n.string("Files unavailable"),
            isPresented: Binding(
                get: { model.unavailableFiles != nil },
                set: { isPresented in
                    if !isPresented { model.dismissUnavailableFiles() }
                }
            ),
            presenting: model.unavailableFiles
        ) { files in
            if files.canForwardRemainder {
                Button(L10n.string("Forward Anyway")) {
                    model.forwardAvailableFiles()
                }
                Button(L10n.string("Cancel"), role: .cancel) {
                    model.dismissUnavailableFiles()
                }
            } else {
                Button(L10n.string("OK"), role: .cancel) {
                    model.dismissUnavailableFiles()
                }
            }
        } message: { files in
            Text(files.message)
        }
        .alert(
            L10n.string("Not Everything Was Sent"),
            isPresented: Binding(
                get: { model.chatWithUnsentMessages != nil },
                set: { isPresented in
                    if !isPresented { model.finishPartlySent(openingChat: false) }
                }
            ),
            presenting: model.chatWithUnsentMessages
        ) { _ in
            Button(L10n.string("Open Chat")) {
                model.finishPartlySent(openingChat: true)
            }
            Button(L10n.string("OK"), role: .cancel) {
                model.finishPartlySent(openingChat: false)
            }
        } message: { chat in
            Text(
                String(
                    format: L10n.string("What couldn’t be sent is in “%@”. You can try again there."),
                    chat.title))
        }
    }
}

private struct MessageForwardTargetRow: View {
    @State private var isHovering = false
    let chat: ChatItem
    let isBusy: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ProfileImageAvatarView(
                    seed: chat.avatarSeed,
                    initials: chat.title,
                    sanitizedPictureURL: chat.sanitizedPictureURL,
                    localImagePayload: chat.groupImagePayload,
                    asset: chat.avatarAsset,
                    size: 32,
                    isSelected: false
                )
                // Another chat, shown inside an open one (perhaps an invitation): held by its own state.
                .holdingInviteImages(chatID: chat.id, isPendingInvitation: chat.pendingConfirmation)
                Text(chat.title)
                    .font(.body)
                    .foregroundStyle(WNColor.textPrimary)
                    .lineLimit(1)
                Spacer()
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrowshape.turn.up.right")
                        .font(.subheadline)
                        .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovering && !isDisabled ? WNColor.fillTertiaryHover : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
    }
}

#Preview("Forward To – Light") {
    MessageForwardSheet(
        model: MessageForwardViewModel(messages: [], dependencies: .inert),
        chats: ChatItem.samples,
        onClose: {}
    )
    .environment(\.colorScheme, .light)
}

#Preview("Forward To – Dark") {
    MessageForwardSheet(
        model: MessageForwardViewModel(messages: [], dependencies: .inert),
        chats: ChatItem.samples,
        onClose: {}
    )
    .environment(\.colorScheme, .dark)
}
