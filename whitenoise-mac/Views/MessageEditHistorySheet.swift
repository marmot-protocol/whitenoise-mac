//
//  MessageEditHistorySheet.swift
//  whitenoise-mac
//
//  The edit-history viewer. Prepared conversations page accepted versions directly from
//  MarmotKit, so history remains complete when its edit rows are outside the visible window.
//

import MarmotKit
import SwiftUI

private struct MessageEditHistoryModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    let model: ConversationViewModel
    @State private var presented: LoadedEditHistory?

    func body(content: Content) -> some View {
        content
            // A sheet window takes its height once, when it opens, so the first page is read before
            // the sheet is shown: opening on a spinner would leave the versions clipped in a sheet
            // sized for the spinner. Changing or clearing the request cancels a read still running.
            .task(id: workspace.messagePendingEditHistory?.id) {
                guard let message = workspace.messagePendingEditHistory else {
                    presented = nil
                    return
                }
                let loaded = await LoadedEditHistory.firstPage(of: message, model: model)
                guard !Task.isCancelled else { return }
                presented = loaded
            }
            .sheet(
                item: $presented,
                onDismiss: { workspace.messagePendingEditHistory = nil }
            ) { loaded in
                MessageEditHistoryView(loaded: loaded, model: model)
            }
    }
}

/// The first page of a message's edit history, read before the sheet opens.
private struct LoadedEditHistory: Identifiable {
    let message: MessageItem
    let versions: [TimelineEditVersionFfi]
    let cursor: TimelineEditVersionFfi?
    let hasMore: Bool
    let errorMessage: String?

    var id: String { message.id }

    @MainActor
    static func firstPage(of message: MessageItem, model: ConversationViewModel) async -> LoadedEditHistory {
        do {
            let page = try await model.editHistory(messageIdHex: message.id, before: nil)
            let cursor = page.versions.first
            return LoadedEditHistory(
                message: message,
                versions: page.versions.reversed(),
                cursor: cursor,
                hasMore: page.hasMoreBefore && cursor != nil,
                errorMessage: nil
            )
        } catch {
            return LoadedEditHistory(
                message: message, versions: [], cursor: nil, hasMore: false,
                errorMessage: UserFacingError.message(for: error)
            )
        }
    }
}

extension View {
    func messageEditHistory(model: ConversationViewModel) -> some View {
        modifier(MessageEditHistoryModifier(model: model))
    }
}

private struct MessageEditHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    let message: MessageItem
    let model: ConversationViewModel
    @State private var versions: [TimelineEditVersionFfi]
    @State private var cursor: TimelineEditVersionFfi?
    @State private var hasMore: Bool
    @State private var isLoading = false
    @State private var errorMessage: String?

    init(loaded: LoadedEditHistory, model: ConversationViewModel) {
        message = loaded.message
        self.model = model
        _versions = State(initialValue: loaded.versions)
        _cursor = State(initialValue: loaded.cursor)
        _hasMore = State(initialValue: loaded.hasMore)
        _errorMessage = State(initialValue: loaded.errorMessage)
    }

    var body: some View {
        MessageEditHistoryContentView(
            versions: versions,
            isLoading: isLoading,
            errorMessage: errorMessage,
            hasMore: hasMore,
            onLoadMore: { Task { await loadNextPage() } },
            onClose: { dismiss() }
        )
    }

    @MainActor
    private func loadNextPage() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await model.editHistory(messageIdHex: message.id, before: cursor)
            try Task.checkCancellation()
            let known = Set(versions.map(\.messageIdHex))
            let next = page.versions.reversed().filter { !known.contains($0.messageIdHex) }
            versions.append(contentsOf: next)
            cursor = page.versions.first
            hasMore = page.hasMoreBefore && cursor != nil
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = UserFacingError.message(for: error)
        }
    }
}

/// The edit-history sheet layout, taking plain state so it previews and tests without a workspace.
struct MessageEditHistoryContentView: View {
    let versions: [TimelineEditVersionFfi]
    let isLoading: Bool
    let errorMessage: String?
    let hasMore: Bool
    let onLoadMore: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Edit History"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20)
                .padding(.top, 20)

            FittedSheetScrollView(maximumHeight: FittedSheetSize.editHistoryMaximumScrollHeight) {
                VStack(alignment: .leading, spacing: 14) {
                    if versions.isEmpty, !isLoading, errorMessage == nil {
                        // The row is marked Edited, so "no earlier versions" would contradict it: the
                        // versions exist, this Mac just holds none of them.
                        Text(L10n.string("Earlier versions aren’t available on this Mac."))
                            .font(.subheadline)
                            .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                            .padding(.top, 8)
                    }
                    ForEach(Array(versions.enumerated()), id: \.element.messageIdHex) { index, version in
                        MessageEditHistoryVersionRow(version: version, isLatest: index == 0)
                    }
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(WNColor.intentionErrorContent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if errorMessage != nil || hasMore {
                        Button(
                            errorMessage != nil ? L10n.string("Retry") : L10n.string("Load More"), action: onLoadMore
                        )
                        .wnSecondaryButtonStyle()
                        .disabled(isLoading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }

            ReadOnlySheetFooter(onDone: onClose)
        }
        .frame(width: FittedSheetSize.editHistoryWidth)
        .presentationSizing(.fitted)
        .onExitCommand(perform: onClose)
    }
}

private struct MessageEditHistoryVersionRow: View {
    let version: TimelineEditVersionFfi
    let isLatest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(isLatest ? L10n.string("Current") : L10n.string("Edited"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isLatest ? WNColor.textPrimary : WNColor.messageReceivedSecondaryContent)
                Spacer()
                Text(DisplayText.messageTimestamp(for: Date(timeIntervalSince1970: TimeInterval(version.editedAt))))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
            }
            Text(version.plaintext)
                .font(.body)
                .foregroundStyle(WNColor.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(WNColor.fillSecondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(WNColor.borderTertiary, lineWidth: 1)
                }
        }
    }
}

/// A read-only sheet's footer (M-9, M-31): one Done, the large primary capsule and the default
/// action. The sheet adds `.onExitCommand` so Escape still closes it.
struct ReadOnlySheetFooter: View {
    let onDone: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(L10n.string("Done"), action: onDone)
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
        }
        .wnSheetFooterButtons()
        // The content above ends in its own 20 pt padding, so the button sits 20 pt from it and
        // from the sheet's bottom edge, as it does from the sides.
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}

#Preview("Read-only sheet footer") {
    ReadOnlySheetFooter(onDone: {})
        .frame(width: 420)
}

#if DEBUG
    #Preview("Edit history") {
        MessageEditHistoryContentView(
            versions: [
                TimelineEditVersionFfi(
                    messageIdHex: "v2",
                    editedAt: 1_760_003_600,
                    plaintext: "Meeting moved to 3pm in the north room."
                ),
                TimelineEditVersionFfi(
                    messageIdHex: "v1",
                    editedAt: 1_760_000_000,
                    plaintext: "Meeting moved to 2pm."
                ),
            ],
            isLoading: false,
            errorMessage: nil,
            hasMore: false,
            onLoadMore: {},
            onClose: {}
        )
    }

    #Preview("Edit history – none on this Mac") {
        MessageEditHistoryContentView(
            versions: [],
            isLoading: false,
            errorMessage: nil,
            hasMore: false,
            onLoadMore: {},
            onClose: {}
        )
    }

    #Preview("Edit history – error") {
        MessageEditHistoryContentView(
            versions: [],
            isLoading: false,
            errorMessage: "Storage is temporarily busy. Try again.",
            hasMore: false,
            onLoadMore: {},
            onClose: {}
        )
    }
#endif
