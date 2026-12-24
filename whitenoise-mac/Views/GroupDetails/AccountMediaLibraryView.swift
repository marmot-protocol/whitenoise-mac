//
//  AccountMediaLibraryView.swift
//  whitenoise-mac
//
//  Account-wide media and files browser, secondary window host, and View-menu command.
//

import AppKit
import MarmotKit
import SwiftUI

/// Account-wide retained media and files browser backed by `AccountAttachmentLibraryViewModel`.
struct AccountMediaLibraryView: View {
    let model: AccountAttachmentLibraryViewModel
    var chatTitles: [String: String] = [:]
    var senders: [String: SharedMediaViewerSender] = [:]
    var onOpenMedia: ((SharedMediaViewerPresentation) -> Void)? = nil
    var onEscape: () -> Void = {}

    @Environment(\.locale) private var locale
    @State private var category: SharedMediaLibraryCategory = .media
    @State private var selectedVisualItemID: String?
    @State private var localViewerPresentation: SharedMediaViewerPresentation?

    private var visualItems: [RetainedAttachmentItem] {
        model.items.filter(\.isVisualMedia)
    }

    private var fileItems: [RetainedAttachmentItem] {
        model.items.filter { !$0.isVisualMedia }
    }

    private var sortedChatOptions: [(groupIdHex: String, title: String)] {
        chatTitles
            .map { (groupIdHex: $0.key, title: $0.value) }
            .sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.groupIdHex < $1.groupIdHex : order == .orderedAscending
            }
    }

    private var groupFilterBinding: Binding<String?> {
        Binding(
            get: { model.query.groups.first },
            set: { newGroupId in
                let nextQuery = AccountAttachmentQueryFfi(
                    groups: newGroupId.map { [$0] } ?? [],
                    senders: model.query.senders,
                    minTimelineAt: model.query.minTimelineAt,
                    maxTimelineAt: model.query.maxTimelineAt
                )
                Task { await model.updateQuery(nextQuery) }
            }
        )
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                AccountMediaLibraryHeader(
                    category: $category,
                    selectedGroupFilter: groupFilterBinding,
                    chatOptions: sortedChatOptions,
                    isLoading: model.isLoading && !model.items.isEmpty
                )

                if model.hasNewerAdditions {
                    AccountMediaAdditionsBanner {
                        Task { await model.refreshHistory() }
                    }
                    .padding(.horizontal, SharedMediaGridLayout.horizontalInset)
                    .padding(.bottom, 8)
                }

                if model.isLoading && model.items.isEmpty {
                    RetainedSharedMediaLoadingRow()
                        .frame(maxHeight: .infinity, alignment: .top)
                } else if let error = model.error, model.items.isEmpty {
                    RetainedSharedMediaErrorRow(error: error) {
                        Task { await model.refreshHistory() }
                    }
                    .padding(.horizontal, SharedMediaGridLayout.horizontalInset)
                    .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    if let error = model.error {
                        RetainedSharedMediaErrorRow(error: error) {
                            Task { await model.refreshHistory() }
                        }
                        .padding(.horizontal, SharedMediaGridLayout.horizontalInset)
                        .padding(.bottom, 8)
                    }

                    AccountMediaLibraryContent(
                        category: category,
                        visualItems: visualItems,
                        fileItems: fileItems,
                        selectedVisualItemID: selectedVisualItemID,
                        chatTitles: chatTitles,
                        model: model,
                        onShowInChat: showInChatAction,
                        onOpenMedia: openViewer
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .focusable(localViewerPresentation == nil)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return], phases: .down) { press in
                handleKeyPress(press)
            }
            .onExitCommand {
                if localViewerPresentation != nil {
                    localViewerPresentation = nil
                } else {
                    onEscape()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Media Library", locale: locale))
            .accessibilityIdentifier("account.mediaLibrary")

            if let presentation = localViewerPresentation {
                SharedMediaViewerOverlay(
                    presentation: presentation,
                    model: model,
                    senders: senders,
                    onShowInChat: showInChatAction,
                    onClose: { localViewerPresentation = nil }
                )
            }
        }
        .onChange(of: visualItems.map(\.id)) { _, ids in
            reconcileVisualSelection(ids: ids)
        }
        .task(id: sortedChatOptions.map(\.groupIdHex)) {
            if let filteredGroup = model.query.groups.first,
                !sortedChatOptions.isEmpty,
                chatTitles[filteredGroup] == nil
            {
                let nextQuery = AccountAttachmentQueryFfi(
                    groups: [],
                    senders: model.query.senders,
                    minTimelineAt: model.query.minTimelineAt,
                    maxTimelineAt: model.query.maxTimelineAt
                )
                await model.updateQuery(nextQuery)
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.observeHistoryUpdates()
        }
        .retainedAttachmentTransferObservation(model)
    }

    private var showInChatAction: (RetainedAttachmentItem) -> Void {
        { item in
            localViewerPresentation = nil
            Task { await model.showInChat(item) }
        }
    }

    private func openViewer(_ item: RetainedAttachmentItem) {
        selectedVisualItemID = item.id
        guard
            let presentation = SharedMediaViewerPresentation(
                items: visualItems,
                initial: item,
                origin: .library
            )
        else { return }
        if let onOpenMedia {
            onOpenMedia(presentation)
        } else {
            localViewerPresentation = presentation
        }
    }

    private func reconcileVisualSelection(ids: [String]) {
        guard !ids.isEmpty else {
            selectedVisualItemID = nil
            return
        }
        if let selectedVisualItemID, ids.contains(selectedVisualItemID) {
            return
        }
        selectedVisualItemID = ids.first
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard localViewerPresentation == nil, category == .media, !visualItems.isEmpty else {
            return .ignored
        }
        switch press.key {
        case .leftArrow:
            moveVisualSelection(delta: -1)
            return .handled
        case .rightArrow:
            moveVisualSelection(delta: 1)
            return .handled
        case .upArrow:
            moveVisualSelection(delta: -SharedMediaGridLayout.columns.count)
            return .handled
        case .downArrow:
            moveVisualSelection(delta: SharedMediaGridLayout.columns.count)
            return .handled
        case .return:
            let item =
                visualItems.first { $0.id == selectedVisualItemID }
                ?? visualItems.first
            guard let item else { return .ignored }
            openViewer(item)
            return .handled
        default:
            return .ignored
        }
    }

    private func moveVisualSelection(delta: Int) {
        guard !visualItems.isEmpty else { return }
        let currentIndex =
            selectedVisualItemID.flatMap { id in visualItems.firstIndex { $0.id == id } }
            ?? 0
        let nextIndex = min(max(0, currentIndex + delta), visualItems.count - 1)
        selectedVisualItemID = visualItems[nextIndex].id
    }
}

private struct AccountMediaLibraryContent: View {
    @Environment(\.locale) private var locale
    let category: SharedMediaLibraryCategory
    let visualItems: [RetainedAttachmentItem]
    let fileItems: [RetainedAttachmentItem]
    let selectedVisualItemID: String?
    let chatTitles: [String: String]
    let model: any RetainedAttachmentProviding
    let onShowInChat: (RetainedAttachmentItem) -> Void
    let onOpenMedia: (RetainedAttachmentItem) -> Void

    var body: some View {
        switch category {
        case .media:
            SharedMediaLibraryGrid(
                sections: SharedMediaMonthGrouping.sections(
                    visualItems,
                    timestamp: \.timelineAt,
                    locale: locale
                ),
                model: model,
                selectedItemID: selectedVisualItemID,
                onShowInChat: onShowInChat,
                onOpen: onOpenMedia
            )
        case .files:
            if fileItems.isEmpty {
                SharedMediaLibraryEmptyState(
                    title: L10n.string("No files", locale: locale),
                    systemImage: "doc"
                ) {
                    SharedMediaLoadMoreButton(model: model)
                }
            } else {
                Form {
                    Section {
                        RetainedFileList(
                            items: fileItems,
                            model: model,
                            chatTitle: { item in
                                item.groupIdHex.flatMap { chatTitles[$0] }
                            },
                            onShowInChat: onShowInChat
                        )
                        SharedMediaLoadMoreButton(model: model)
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
        }
    }
}

private struct AccountMediaLibraryHeader: View {
    @Environment(\.locale) private var locale
    @Binding var category: SharedMediaLibraryCategory
    @Binding var selectedGroupFilter: String?
    let chatOptions: [(groupIdHex: String, title: String)]
    let isLoading: Bool

    var body: some View {
        VStack(spacing: 6) {
            SharedMediaLibraryHeader(category: $category, isLoading: isLoading)
                .accessibilityIdentifier("account.mediaLibrary.categoryPicker")

            if !chatOptions.isEmpty {
                HStack {
                    Picker(L10n.string("All Chats", locale: locale), selection: $selectedGroupFilter) {
                        Text(L10n.string("All Chats", locale: locale))
                            .tag(Optional<String>.none)
                        ForEach(chatOptions, id: \.groupIdHex) { option in
                            Text(option.title)
                                .tag(Optional(option.groupIdHex))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .accessibilityLabel(L10n.string("All Chats", locale: locale))
                    .accessibilityIdentifier("account.mediaLibrary.chatFilter")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, SharedMediaGridLayout.horizontalInset)
                .padding(.bottom, 4)
            }
        }
    }
}

private struct AccountMediaAdditionsBanner: View {
    @Environment(\.locale) private var locale
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.string("New media available", locale: locale))
                .font(.caption)
                .foregroundStyle(WNColor.backgroundContentSecondary)
            Spacer(minLength: 8)
            Button(L10n.string("Refresh", locale: locale), action: onRefresh)
                .wnSecondaryButtonStyle()
                .controlSize(.small)
                .accessibilityIdentifier("account.mediaLibrary.refresh")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(WNColor.backgroundSecondary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("account.mediaLibrary.newMediaBanner")
    }
}

/// Secondary window host for the active account's `Media & Files` library.
struct AccountMediaLibraryWindowView: View {
    let workspace: WorkspaceState
    let session: SessionState
    let coordinator: MediaLibraryWindowCoordinator
    var appLock: (any AppLockPresenting)? = nil
    @Environment(\.locale) private var locale
    @State private var viewerHost = SharedMediaViewerHost()

    private var isAppLocked: Bool {
        appLock?.isLocked == true
    }

    var body: some View {
        ZStack {
            Color.clear
            if !isAppLocked,
                workspace.showsMessengerChrome,
                let scope = session.accountScope,
                workspace.activeAccountId == scope.account.id
            {
                let chats = workspace.activeChats + workspace.archivedChats
                let chatTitles = Dictionary(
                    chats.map { ($0.id, $0.title) },
                    uniquingKeysWith: { first, _ in first }
                )
                let senders = knownSenders(scope: scope)

                AccountMediaLibraryView(
                    model: scope.attachmentLibrary,
                    chatTitles: chatTitles,
                    senders: senders,
                    onOpenMedia: { presentation in
                        viewerHost.present(
                            presentation,
                            model: scope.attachmentLibrary,
                            senders: senders,
                            onShowInChat: { item in
                                viewerHost.dismiss()
                                Task { await scope.attachmentLibrary.showInChat(item) }
                            }
                        )
                    },
                    onEscape: { coordinator.close() }
                )
                .id(scope.account.id)
                .disabled(viewerHost.content != nil)
                .overlay { SharedMediaViewerLayer(host: viewerHost) }
                .sharedMediaViewerWindowChrome(viewerHost)
                // Enforce the account's block-list / media policy across both the library and
                // fullscreen viewer captions (mirroring `ContentView` and `SettingsWindowView`).
                .environment(\.mediaAutoDownloadPolicy, scope.blockedUsers.mediaPolicy)
                .navigationTitle(L10n.string("Media & Files", locale: locale))
            } else if !isAppLocked {
                ContentUnavailableView(
                    L10n.string("Media & Files", locale: locale),
                    systemImage: "photo.on.rectangle"
                )
                .navigationTitle(L10n.string("Media & Files", locale: locale))
            }

            if let appLock, appLock.isLocked {
                AppLockScreenView(controller: appLock, compact: true)
                    .navigationTitle(L10n.string("Locked", locale: locale))
                    .toolbarVisibility(.hidden, for: .windowToolbar)
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .preferredColorScheme(workspace.preferredColorScheme)
        .background { MediaLibraryWindowRegistration(coordinator: coordinator) }
        .onChange(of: isAppLocked) { _, locked in
            if locked {
                viewerHost.dismiss()
            }
        }
        .onChange(of: workspace.activeAccountId) { _, _ in
            viewerHost.dismiss()
        }
        .onChange(of: workspace.showsMessengerChrome) { _, showsChrome in
            if !showsChrome {
                viewerHost.dismiss()
            }
        }
        .onAppear {
            session.accountScope?.selectedConversationModel?.dictation.cancel(restoringDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            let focusedWindow = notification.object as? NSWindow
            coordinator.cancelChatDictation(
                session.accountScope?.selectedConversationModel?.dictation,
                whenFocused: focusedWindow
            )
            if !isAppLocked, coordinator.isFocusedWindow(focusedWindow), let scope = session.accountScope {
                Task { await scope.attachmentLibrary.handleAccountHistoryInvalidation() }
            }
        }
    }

    private func knownSenders(scope: AccountScope) -> [String: SharedMediaViewerSender] {
        var senders: [String: SharedMediaViewerSender] = [:]
        for (accountID, cached) in workspace.peerProfileFFICache {
            let key = accountID.lowercased()
            let nickname = workspace.activeContactNicknames.nickname(forContactAccountIdHex: key)
            let resolvedName = [
                cached.resolved.profileDisplayName,
                cached.resolved.profileName,
                cached.resolved.directoryDisplayName,
            ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
            let displayName = nickname ?? resolvedName ?? key
            senders[key] = SharedMediaViewerSender(
                accountIdHex: accountID,
                displayName: displayName,
                pictureURL: RemoteImageURLPolicy.sanitizedURL(from: cached.resolved.profilePicture)
            )
        }
        let selfKey = scope.account.accountIdHex.lowercased()
        senders[selfKey] = SharedMediaViewerSender(
            accountIdHex: scope.account.accountIdHex,
            displayName: scope.account.displayName,
            pictureURL: scope.account.sanitizedPictureURL
        )
        return senders
    }
}

/// View-menu entry opening the account-wide Media & Files window.
struct MediaLibraryCommandButton: View {
    let isEnabled: Bool
    let locale: Locale
    let coordinator: MediaLibraryWindowCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(L10n.string("Media & Files", locale: locale)) {
            coordinator.open {
                openWindow(id: whitenoise_macApp.mediaLibraryWindowID)
            }
        }
        .keyboardShortcut("m", modifiers: [.command, .shift])
        .disabled(!isEnabled)
    }
}

private struct MediaLibraryWindowRegistration: NSViewRepresentable {
    let coordinator: MediaLibraryWindowCoordinator

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(coordinator: coordinator)
    }

    func updateNSView(_ nsView: RegistrationView, context: Context) {
        nsView.coordinator = coordinator
    }

    final class RegistrationView: NSView {
        weak var coordinator: MediaLibraryWindowCoordinator?

        init(coordinator: MediaLibraryWindowCoordinator) {
            self.coordinator = coordinator
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                coordinator?.register(window)
            }
        }
    }
}

#if DEBUG
    #Preview("Library") {
        let runtime = FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
        let model = AccountAttachmentLibraryViewModel(accountRef: "preview", runtime: runtime)
        AccountMediaLibraryView(
            model: model,
            chatTitles: ["g1": "General", "g2": "Design"]
        )
        .frame(width: 560, height: 420)
    }

    #Preview("Content - Files") {
        let runtime = FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
        let model = AccountAttachmentLibraryViewModel(accountRef: "preview", runtime: runtime)
        AccountMediaLibraryContent(
            category: .files,
            visualItems: [],
            fileItems: [],
            selectedVisualItemID: nil,
            chatTitles: ["g1": "General"],
            model: model,
            onShowInChat: { _ in },
            onOpenMedia: { _ in }
        )
        .frame(width: 520, height: 320)
    }
#endif

#Preview("Header") {
    @Previewable @State var category = SharedMediaLibraryCategory.media
    @Previewable @State var selectedGroup: String? = "g1"
    AccountMediaLibraryHeader(
        category: $category,
        selectedGroupFilter: $selectedGroup,
        chatOptions: [(groupIdHex: "g1", title: "General"), (groupIdHex: "g2", title: "Design")],
        isLoading: false
    )
    .frame(width: 480)
}

#Preview("Additions Banner") {
    AccountMediaAdditionsBanner {}
        .padding()
        .frame(width: 480)
}

#Preview("Window") {
    let workspace = WorkspaceState.preview()
    AccountMediaLibraryWindowView(
        workspace: workspace,
        session: SessionState(),
        coordinator: MediaLibraryWindowCoordinator(workspace: workspace)
    )
}

#Preview("Command Button") {
    let workspace = WorkspaceState.preview()
    MediaLibraryCommandButton(
        isEnabled: true,
        locale: Locale(identifier: "en"),
        coordinator: MediaLibraryWindowCoordinator(workspace: workspace)
    )
}
