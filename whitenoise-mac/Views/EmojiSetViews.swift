import MarmotKit
import SwiftUI

// MARK: - Custom emoji in the emoji picker

/// What an emoji picker offers beyond Unicode: the conversation's sendable custom emoji, and the
/// account's emoji sets for browsing more. A pick hands the picker's `onPick` the emoji's
/// `:shortcode:` token, which the composer inserts and a reaction sends with its image.
@MainActor
struct CustomEmojiPickerContent {
    let emojiSets: EmojiSetLibrary?
    /// Draws emoji received in this chat.
    let chatImages: CustomEmojiImageStore?
    /// Read only when the picker draws, so building the content for a row costs nothing.
    private let provideSendables: @MainActor () -> [CustomEmojiSendable]

    init(
        sendables: @escaping @MainActor () -> [CustomEmojiSendable],
        emojiSets: EmojiSetLibrary?,
        chatImages: CustomEmojiImageStore?
    ) {
        provideSendables = sendables
        self.emojiSets = emojiSets
        self.chatImages = chatImages
    }

    static func conversation(_ model: ConversationViewModel) -> CustomEmojiPickerContent {
        CustomEmojiPickerContent(
            sendables: { [model] in model.customEmojiSendables }, emojiSets: model.emojiSets,
            chatImages: model.customEmojiImages)
    }

    var sendables: [CustomEmojiSendable] { provideSendables() }

    /// The sendables whose shortcode contains every term of `query`.
    func matching(_ query: String) -> [CustomEmojiSendable] {
        let sendables = sendables
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return sendables }
        return sendables.filter { sendable in
            let name = sendable.shortcode.lowercased()
            return terms.allSatisfy { name.contains($0.trimmingCharacters(in: CharacterSet(charactersIn: ":"))) }
        }
    }
}

/// One picker section of custom emoji.
struct CustomEmojiPickerSection: View {
    let title: String
    let emoji: [CustomEmojiSendable]
    let content: CustomEmojiPickerContent
    let disabledEmoji: Set<String>
    let onPick: (CustomEmojiSendable) -> Void

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 4), count: ChatEmojiPickerMetrics.columnCount)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            EmojiPickerSectionHeader(title: title)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(emoji) { sendable in
                    CustomEmojiPickerCell(
                        sendable: sendable,
                        content: content,
                        isDisabled: disabledEmoji.contains(sendable.token),
                        onPick: { onPick(sendable) }
                    )
                }
            }
        }
    }
}

private struct CustomEmojiPickerCell: View {
    let sendable: CustomEmojiSendable
    let content: CustomEmojiPickerContent
    let isDisabled: Bool
    let onPick: () -> Void
    @Environment(\.locale) private var locale
    @State private var isHovering = false

    var body: some View {
        Button(action: onPick) {
            CustomEmojiPickerImage(sendable: sendable, content: content, pointSize: 26)
                .frame(maxWidth: .infinity, minHeight: ChatEmojiPickerMetrics.cellHeight)
                .background(
                    isHovering && !isDisabled ? WNColor.fillSecondaryHover : .clear,
                    in: Circle()
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.28 : 1)
        .onHover { isHovering = $0 }
        .help(sendable.token)
        .accessibilityLabel(Text(verbatim: sendable.spokenName(locale: locale)))
    }
}

/// A custom emoji's image from wherever it lives, or its literal `:shortcode:` until it loads.
struct CustomEmojiPickerImage: View {
    let sendable: CustomEmojiSendable
    let content: CustomEmojiPickerContent
    let pointSize: CGFloat

    var body: some View {
        switch sendable.artwork {
        case .builtin(let builtin):
            CustomEmojiImageOrLiteral(
                image: CustomEmojiBuiltinImages.image(for: builtin.shortcode), token: sendable.token,
                pointSize: pointSize)
        case .chat(let reference, let messageIdHex):
            CustomEmojiImageOrLiteral(
                image: content.chatImages?.image(for: reference), token: sendable.token, pointSize: pointSize
            )
            .task(id: reference.plaintextSha256) {
                content.chatImages?.load(reference, messageIdHex: messageIdHex)
            }
        case .installed(let emoji):
            let source = EmojiSetImageStore.Source.installed(emoji)
            CustomEmojiImageOrLiteral(
                image: content.emojiSets?.images.image(for: source), token: sendable.token, pointSize: pointSize
            )
            .task(id: source) { content.emojiSets?.images.load(source) }
        }
    }
}

private struct CustomEmojiImageOrLiteral: View {
    let image: NSImage?
    let token: String
    let pointSize: CGFloat

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: pointSize, height: pointSize)
        } else {
            Text(verbatim: token)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(minHeight: pointSize)
        }
    }
}

// MARK: - Browsing and installing sets

/// The emoji-set browser and one set's page, navigated inside the emoji picker.
struct EmojiSetBrowser: View {
    let library: EmojiSetLibrary
    let onBack: () -> Void

    @State private var opened: EmojiSetFfi?

    var body: some View {
        if let opened {
            EmojiSetDetailPage(library: library, initialSet: opened, onBack: { self.opened = nil })
                .id(opened.coordinate)
        } else {
            EmojiSetBrowserPage(library: library, onOpen: { opened = $0 }, onBack: onBack)
        }
    }
}

private struct EmojiSetEgressDisclosure: View {
    var body: some View {
        Text(
            L10n.string(
                "Emoji sets are public and aren’t reviewed by White Noise. Opening or installing a set downloads its images from servers its author chose, which can see your IP address. Installing doesn’t change your public emoji list."
            )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct EmojiSetDiscoverRequest: Equatable {
    let search: String
    let reload: Int
}

private struct EmojiSetBrowserPage: View {
    let library: EmojiSetLibrary
    let onOpen: (EmojiSetFfi) -> Void
    let onBack: () -> Void

    @State private var search = ""
    @State private var searchClearRequest: UUID?
    @State private var link = ""
    @State private var discovered: [EmojiSetFfi] = []
    @State private var suggestions: [EmojiSetFfi] = []
    @State private var isLoading = false
    @State private var syncError: String?
    @State private var lookupRequest: EmojiSetLookupRequest?
    @State private var errorMessage: String?
    @State private var reloadRequest = 0

    var body: some View {
        VStack(spacing: 0) {
            StickerPageHeader(title: L10n.string("Emoji Sets"), onBack: leaveBrowser) {
                if library.isSyncing { ProgressView().controlSize(.small) }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    StickerBrowserSection(
                        title: L10n.string("Add by Link"),
                        footer: L10n.string("Paste an emoji set’s naddr or address.")
                    ) {
                        HStack(spacing: 8) {
                            TextField(L10n.string("Emoji set address"), text: $link)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(lookUp)
                                .accessibilityIdentifier("emojiSets.link")
                            Button(L10n.string("Open Link"), action: lookUp)
                                .wnSecondaryButtonStyle()
                                .controlSize(.small)
                                .disabled(EmojiSetPresentation.lookupInput(link) == nil || lookupRequest != nil)
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(WNColor.intentionErrorContent)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !library.installedSets.isEmpty {
                        StickerBrowserSection(title: L10n.string("Installed")) {
                            ForEach(library.installedSets, id: \.coordinate) { set in
                                EmojiSetRow(set: set, progress: library.installProgress[set.coordinate]) {
                                    openSet(set)
                                }
                            }
                        }
                    }

                    let pendingSuggestions = suggestions.filter { !library.isInstalled($0.coordinate) }
                    if !pendingSuggestions.isEmpty {
                        StickerBrowserSection(
                            title: L10n.string("From Your Emoji List"),
                            footer: L10n.string("Sets your public Nostr emoji list includes.")
                        ) {
                            ForEach(pendingSuggestions, id: \.coordinate) { set in
                                EmojiSetRow(set: set, progress: library.installProgress[set.coordinate]) {
                                    openSet(set)
                                }
                            }
                        }
                    }

                    StickerBrowserSection(title: L10n.string("Discover")) {
                        PickerSearchField(
                            prompt: L10n.string("Search emoji sets or paste an npub"),
                            text: $search,
                            clearRequest: searchClearRequest
                        )
                        EmojiSetDiscoverList(
                            state: StickerPackPresentation.discoveryState(
                                isLoading: isLoading, packCount: shownDiscovered.count, search: search,
                                syncError: syncError),
                            sets: shownDiscovered,
                            library: library,
                            onOpen: openSet,
                            onRetry: { reloadRequest += 1 }
                        )
                        EmojiSetEgressDisclosure()
                    }
                }
                .padding(14)
            }
            // The page's 14 pt padding sits under the fade at rest; scrolled rows dissolve at the header.
            .pickerScrollEdgeFade(top: 6, bottom: 6, reservesMargins: false)
        }
        .pickerEscapeHandler {
            if !search.isEmpty {
                search = ""
                searchClearRequest = UUID()
            } else {
                leaveBrowser()
            }
        }
        .task { await library.loadInstalledIfNeeded() }
        .task { await loadSuggestions() }
        .task(id: EmojiSetDiscoverRequest(search: search, reload: reloadRequest)) {
            await reloadDiscovered(debounce: !search.isEmpty, forceSync: reloadRequest > 0)
        }
        .task(id: lookupRequest) {
            guard let request = lookupRequest else { return }
            await performLookup(request)
        }
    }

    private var shownDiscovered: [EmojiSetFfi] {
        discovered.filter { !library.isInstalled($0.coordinate) }
    }

    /// Text only. A failure leaves the section hidden; Discover still works.
    private func loadSuggestions() async {
        guard let sets = try? await library.suggestions() else { return }
        suggestions = sets
    }

    private func reloadDiscovered(debounce: Bool, forceSync: Bool) async {
        if debounce {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        isLoading = true
        defer { isLoading = false }
        do {
            do {
                try await library.sync(force: forceSync, search: search)
                syncError = nil
            } catch is CancellationError {
                return
            } catch {
                syncError = UserFacingError.message(for: error)
            }
            let sets = try await library.discover(search: search)
            guard !Task.isCancelled else { return }
            discovered = sets
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = UserFacingError.message(for: error)
        }
    }

    private func leaveBrowser() {
        lookupRequest = nil
        onBack()
    }

    private func openSet(_ set: EmojiSetFfi) {
        lookupRequest = nil
        onOpen(set)
    }

    private func lookUp() {
        guard let input = EmojiSetPresentation.lookupInput(link), lookupRequest == nil else { return }
        errorMessage = nil
        lookupRequest = EmojiSetLookupRequest(input: input)
    }

    private func performLookup(_ request: EmojiSetLookupRequest) async {
        defer {
            if lookupRequest == request {
                lookupRequest = nil
            }
        }
        do {
            let set = try await library.lookUp(request.input)
            guard !Task.isCancelled, lookupRequest == request else { return }
            link = ""
            onOpen(set)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, lookupRequest == request else { return }
            errorMessage = UserFacingError.message(for: error)
        }
    }
}

private struct EmojiSetLookupRequest: Equatable {
    let id = UUID()
    let input: String
}

private struct EmojiSetDiscoverList: View {
    let state: StickerPackPresentation.DiscoveryState
    let sets: [EmojiSetFfi]
    let library: EmojiSetLibrary
    let onOpen: (EmojiSetFfi) -> Void
    let onRetry: () -> Void

    var body: some View {
        switch state {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
        case .packs:
            ForEach(sets, id: \.coordinate) { set in
                EmojiSetRow(set: set, progress: library.installProgress[set.coordinate]) { onOpen(set) }
            }
        case .noneOnRelays:
            StickerBrowserNote(
                text: L10n.string(
                    "Your relays don’t have any emoji sets yet. Paste a set’s address above to add one."))
        case .noMatches:
            StickerBrowserNote(text: L10n.string("No emoji sets match your search."))
        case .unreachable(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.string("Couldn’t check your relays for emoji sets."))
                    .font(.subheadline.weight(.medium))
                StickerBrowserNote(text: message)
                Button(L10n.string("Try Again"), action: onRetry)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
            }
        }
    }
}

/// A set as text only: its images load once the set is opened.
private struct EmojiSetRow: View {
    let set: EmojiSetFfi
    let progress: EmojiSetInstallProgressFfi?
    let onOpen: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: EmojiSetPresentation.title(set))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WNColor.textPrimary)
                        .lineLimit(1)
                    Text(EmojiSetPresentation.summary(set))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let progress {
                        ProgressView(value: EmojiSetPresentation.fraction(progress) ?? 0)
                            .controlSize(.small)
                            .tint(WNColor.fillPrimary)
                            .accessibilityLabel(L10n.string("Installing"))
                    } else if set.installed?.updateAvailable == true {
                        Text(L10n.string("Update available"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(WNColor.textPrimary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isHovering ? WNColor.fillSecondaryHover : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

struct EmojiSetDetailPage: View {
    let library: EmojiSetLibrary
    let onBack: () -> Void

    @State private var set: EmojiSetFfi
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var confirmingRemove = false
    @State private var actionTask: Task<Void, Never>?

    init(library: EmojiSetLibrary, initialSet: EmojiSetFfi, onBack: @escaping () -> Void) {
        self.library = library
        self.onBack = onBack
        _set = State(initialValue: initialSet)
    }

    var body: some View {
        let isInstalled = library.isInstalled(set.coordinate)
        let progress = library.installProgress[set.coordinate]
        let action = EmojiSetPresentation.action(for: set, isInstalled: isInstalled)
        VStack(spacing: 0) {
            StickerPageHeader(title: EmojiSetPresentation.title(set), onBack: onBack) {
                EmojiSetActionControl(
                    action: action,
                    isBusy: isWorking || progress != nil,
                    perform: perform,
                    confirmRemove: { confirmingRemove = true }
                )
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(EmojiSetPresentation.summary(set))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(String(format: L10n.string("By %@"), library.authorLabel(set)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let description = EmojiSetPresentation.description(set) {
                        Text(verbatim: description)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    EmojiSetNotes(set: set)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(WNColor.intentionErrorContent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let progress {
                        EmojiSetInstallProgressView(progress: progress) {
                            library.cancelInstall(set.coordinate)
                        }
                    }
                    EmojiSetGrid(
                        set: set, store: library.images,
                        installed: installedShortcodes(isInstalled: isInstalled))
                    EmojiSetEgressDisclosure()
                    if isInstalled, action == .update {
                        Button(L10n.string("Remove Set"), role: .destructive) { confirmingRemove = true }
                            .wnSecondaryButtonStyle()
                            .controlSize(.small)
                            .disabled(isWorking || progress != nil)
                    }
                }
                .padding(14)
            }
            // The page's 14 pt padding sits under the fade at rest; scrolled rows dissolve at the header.
            .pickerScrollEdgeFade(top: 6, bottom: 6, reservesMargins: false)
        }
        .confirmationDialog(
            EmojiSetPresentation.removalTitle(set), isPresented: $confirmingRemove, titleVisibility: .visible
        ) {
            Button(L10n.string("Remove"), role: .destructive) { perform(.remove) }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("Its emoji leave your picker. Messages you already sent keep them."))
        }
        // Escape steps back to the set browser, like the Back button, rather than closing the picker.
        .pickerEscapeHandler(onBack)
        .onDisappear {
            actionTask?.cancel()
            actionTask = nil
            isWorking = false
        }
    }

    /// Emoji this device already stored, by shortcode, read locally instead of contacting the
    /// image host.
    private func installedShortcodes(isInstalled: Bool) -> [String: InstalledCustomEmojiFfi] {
        guard isInstalled, set.installed?.updateAvailable != true else { return [:] }
        return Dictionary(
            library.installedEmoji.filter { $0.setCoordinate == set.coordinate }.map { ($0.shortcode, $0) },
            uniquingKeysWith: { first, _ in first })
    }

    private func perform(_ action: EmojiSetPresentation.Action) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        let shown = set
        actionTask?.cancel()
        actionTask = Task {
            defer {
                if !Task.isCancelled {
                    isWorking = false
                    actionTask = nil
                }
            }
            do {
                switch action {
                case .install, .update:
                    // The install's own progress drives the header from here.
                    isWorking = false
                    let result = try await library.install(shown)
                    guard !Task.isCancelled else { return }
                    set = result.set
                    if !result.skipped.isEmpty {
                        errorMessage = L10n.plural("%lld emoji couldn’t be installed.", Int64(result.skipped.count))
                    }
                case .remove:
                    try await library.uninstall(shown.coordinate)
                    guard !Task.isCancelled else { return }
                    if let current = try? await library.current(shown.coordinate), !Task.isCancelled {
                        set = current
                    }
                }
            } catch {
                if Task.isCancelled || EmojiSetPresentation.isCancellation(error) { return }
                if EmojiSetPresentation.changedVersion(error) != nil,
                    let current = try? await library.current(shown.coordinate),
                    !Task.isCancelled
                {
                    set = current
                }
                errorMessage = UserFacingError.message(for: error)
            }
        }
    }
}

private struct EmojiSetActionControl: View {
    let action: EmojiSetPresentation.Action
    let isBusy: Bool
    let perform: (EmojiSetPresentation.Action) -> Void
    let confirmRemove: () -> Void

    var body: some View {
        if isBusy {
            ProgressView().controlSize(.small)
        } else {
            switch action {
            case .install:
                Button(L10n.string("Install")) { perform(.install) }
                    .wnPrimaryButtonStyle()
                    .controlSize(.small)
                    .accessibilityIdentifier("emojiSets.install")
            case .update:
                Button(L10n.string("Update")) { perform(.update) }
                    .wnPrimaryButtonStyle()
                    .controlSize(.small)
            case .remove:
                Button(L10n.string("Remove"), role: .destructive, action: confirmRemove)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
            }
        }
    }
}

private struct EmojiSetNotes: View {
    let set: EmojiSetFfi

    var body: some View {
        if let skipped = EmojiSetPresentation.skippedNote(set) {
            Label(skipped, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        let unsendable = EmojiSetPresentation.unsendableCount(set)
        if unsendable > 0 {
            Label(
                L10n.plural(
                    "%lld emoji have names chats can’t send, so they won’t appear in your picker.", Int64(unsendable)),
                systemImage: "info.circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private struct EmojiSetInstallProgressView: View {
    let progress: EmojiSetInstallProgressFfi
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction = EmojiSetPresentation.fraction(progress) {
                ProgressView(value: fraction)
                    .tint(WNColor.fillPrimary)
            } else {
                ProgressView().controlSize(.small)
            }
            HStack {
                Text(
                    String(
                        format: L10n.string("Installing %lld of %lld"), Int64(progress.completedEmoji),
                        Int64(progress.totalEmoji))
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.string("Cancel"), action: onCancel)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct EmojiSetGrid: View {
    let set: EmojiSetFfi
    let store: EmojiSetImageStore
    let installed: [String: InstalledCustomEmojiFfi]

    private let columns = [GridItem(.adaptive(minimum: 56), spacing: 8)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(set.emoji, id: \.shortcode) { entry in
                EmojiSetGridCell(source: source(for: entry), store: store, shortcode: entry.shortcode)
            }
        }
    }

    private func source(for entry: EmojiSetEmojiFfi) -> EmojiSetImageStore.Source {
        if let stored = installed[entry.shortcode] { return .installed(stored) }
        return .preview(coordinate: set.coordinate, eventIdHex: set.eventIdHex, shortcode: entry.shortcode)
    }
}

private struct EmojiSetGridCell: View {
    let source: EmojiSetImageStore.Source
    let store: EmojiSetImageStore
    let shortcode: String

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let image = store.image(for: source) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else if store.hasFailed(source) {
                    Button {
                        store.retry(source)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(L10n.string("Try Again"))
                    .accessibilityLabel(L10n.string("Try Again"))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 36, height: 36)
            Text(verbatim: shortcode)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .task(id: source) { store.load(source) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: shortcode))
    }
}

// MARK: - Previews

private enum EmojiSetPreviewData {
    static let set = EmojiSetFfi(
        coordinate: "30030:author:blobs",
        kind: 30030,
        authorPubkeyHex: String(repeating: "a", count: 64),
        identifier: "blobs",
        eventIdHex: String(repeating: "b", count: 64),
        createdAt: 0,
        title: "Blob Friends",
        description: "Round friends for every mood.",
        imageUrl: nil,
        emoji: (1...8).map { EmojiSetEmojiFfi(shortcode: "blob\($0)", url: "https://example.invalid/\($0).png") },
        skipped: [],
        skippedCount: 1,
        installed: nil
    )
}

#Preview("Emoji sets") {
    EmojiSetBrowser(library: .preview(installed: [EmojiSetPreviewData.set]), onBack: {})
        .frame(width: ChatEmojiPickerMetrics.width, height: ChatEmojiPickerMetrics.height)
}

#Preview("Emoji set") {
    EmojiSetDetailPage(library: .preview(), initialSet: EmojiSetPreviewData.set, onBack: {})
        .frame(width: ChatEmojiPickerMetrics.width, height: ChatEmojiPickerMetrics.height)
}

#Preview("Custom emoji in the picker") {
    ScrollView {
        CustomEmojiPickerSection(
            title: L10n.string("Custom Emoji"),
            emoji: CustomEmojiBuiltins.all.map(CustomEmojiSendable.init(builtin:)),
            content: CustomEmojiPickerContent(
                sendables: { CustomEmojiBuiltins.all.map(CustomEmojiSendable.init(builtin:)) }, emojiSets: nil,
                chatImages: nil),
            disabledEmoji: [],
            onPick: { _ in }
        )
    }
    .padding(10)
    .frame(width: ChatEmojiPickerMetrics.width, height: 200)
}
