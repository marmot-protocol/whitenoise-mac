//
//  WebImageSearchSheet.swift
//  whitenoise-mac
//
//  The one web image search every avatar picker opens: a search, a grid of squares, and one of
//  them, credited.
//

import SwiftUI

/// Search Openverse, hold one result, and hand it to whoever asked with **Next**.
///
/// Profile pictures (Settings → Profile and sign-up), a group's picture in chat info, and the
/// picture a new group is founded with all open this sheet; they differ only in the header, an
/// optional row of other sources under the search, and what **Next** does with the result. The
/// crop editor that follows is the host's, attached to the host's own sheet content, so it stacks
/// over this one.
///
/// Design decisions, against the Mac guide:
/// - **Density (G07).** Four square columns with 4pt gutters: a 143pt tile is plenty to judge a
///   face by, and the first page fits in about two screens instead of four.
/// - **Loading (E02).** The first page shows an indeterminate spinner where the grid will be; later
///   pages load as the end of the grid scrolls into view, with a small spinner under it, so the
///   results already shown never move or blank.
/// - **Empty and error (E01, E03, C13).** Nothing searched, nothing found, and the search failing
///   are three different states. A failed first page offers Try Again in place; a failed later
///   page keeps the results and offers it under them.
/// - **Keyboard (K05, M-31).** Nothing is focused on open; the field is the first stop for Tab.
///   Down Arrow moves into the grid, the arrow keys move the selection a column or a row at a time,
///   Return continues with it, and Escape cancels. Return in the field searches; anywhere else it
///   is Next.
/// - **Chrome (M-4, M-31).** No dividers and no close button: the one way out is Cancel (or
///   Escape), and the footer's pair are matched large capsules.
/// - **Attribution.** The footer names the selected image, its creator and its licence; the title
///   opens the page it was published on and the licence opens the deed.
struct WebImageSearchSheet<Header: View, Sources: View>: View {
    @Bindable var model: WebImageSearchViewModel
    /// True while the host is saving a picture; the sheet holds still until it is done.
    var isCommitting = false
    /// An error the host owns — a file that would not open, a save that failed — shown under the
    /// search. The search's own failures are the model's.
    var hostError: String?
    let onCancel: () -> Void
    let onNext: (GroupImageSearchResult) -> Void
    @ViewBuilder var header: () -> Header
    /// Other places the picture can come from, drawn in a row under the search.
    @ViewBuilder var sources: () -> Sources

    @FocusState private var focus: WebImageSearchFocus?

    static var sheetWidth: CGFloat { 620 }
    static var sheetHeight: CGFloat { 600 }

    var body: some View {
        VStack(spacing: 0) {
            header()

            VStack(alignment: .leading, spacing: 12) {
                WebImageSearchField(
                    model: model,
                    focus: $focus,
                    isDisabled: isCommitting
                )

                sources()

                ProfileImageSearchPrivacyNote()

                SettingsErrorView(error: hostError)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            WebImageSearchResults(
                model: model,
                focus: $focus,
                isDisabled: isCommitting,
                onNext: next
            )

            WebImageSearchFooter(
                selection: model.selection,
                isCommitting: isCommitting,
                claimsReturn: focus != .search,
                onCancel: onCancel,
                onNext: next
            )
        }
        .frame(width: Self.sheetWidth, height: Self.sheetHeight)
        // Nothing is focused on open (M-31); the search field is still the first stop for Tab.
        .opensWithoutFieldFocus()
        .onDisappear { model.cancel() }
    }

    private func next() {
        guard !isCommitting, let selection = model.selection else { return }
        onNext(selection)
    }
}

extension WebImageSearchSheet where Sources == EmptyView {
    init(
        model: WebImageSearchViewModel,
        isCommitting: Bool = false,
        hostError: String? = nil,
        onCancel: @escaping () -> Void,
        onNext: @escaping (GroupImageSearchResult) -> Void,
        @ViewBuilder header: @escaping () -> Header
    ) {
        self.init(
            model: model,
            isCommitting: isCommitting,
            hostError: hostError,
            onCancel: onCancel,
            onNext: onNext,
            header: header,
            sources: { EmptyView() }
        )
    }
}

enum WebImageSearchFocus: Hashable {
    case search
    case grid
}

/// The sheet's title block: what the picture is for, beside the picture it would replace.
struct WebImageSearchHeader<Avatar: View>: View {
    let title: String
    var subtitle: String = L10n.string("Search for a picture, then pick one.")
    @ViewBuilder var avatar: () -> Avatar

    var body: some View {
        HStack(spacing: 12) {
            avatar()

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .lineLimit(1)
            }

            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }
}

/// The query field: the biggest glass search field, searching as you type (M-137). A search starts
/// half a second after typing stops, from two characters, so a word in progress is not sent to
/// Openverse at every keystroke; Return searches at once. There is no Search button.
private struct WebImageSearchField: View {
    @Bindable var model: WebImageSearchViewModel
    var focus: FocusState<WebImageSearchFocus?>.Binding
    let isDisabled: Bool

    /// How long typing has to pause before the query is sent.
    static let typingPause: Duration = .milliseconds(500)
    /// The shortest query sent while typing. Return sends any non-empty one.
    static let minimumTypedLength = 2

    /// The query Return last sent, so the pause after it does not send it again.
    @State private var submittedQuery: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .accessibilityHidden(true)

            TextField(L10n.string("Search images"), text: $model.query)
                .textFieldStyle(.plain)
                .focused(focus, equals: .search)
                .onSubmit(search)
                // Into the grid without reaching for the mouse or tabbing past the buttons.
                .onKeyPress(.downArrow) {
                    guard !model.results.isEmpty else { return .ignored }
                    if model.selection == nil { model.moveSelection(by: 0) }
                    focus.wrappedValue = .grid
                    return .handled
                }
        }
        .padding(.horizontal, WNPillFieldMetrics.horizontalPadding)
        .frame(minHeight: WNPillFieldMetrics.height(for: .extraLarge))
        .contentShape(Capsule(style: .continuous))
        .wnFloatingGlass(in: Capsule(style: .continuous))
        .wnFocusHalo(focus.wrappedValue == .search)
        .disabled(isDisabled)
        // Restarted on every edit, which cancels the pause still running for the previous one.
        .task(id: model.trimmedQuery) {
            await searchAfterTypingPause()
        }
    }

    private func searchAfterTypingPause() async {
        let query = model.trimmedQuery
        guard query != model.answeredQuery, query != submittedQuery else { return }
        // An emptied field clears the results at once; nothing is sent.
        guard !query.isEmpty else {
            await model.search()
            return
        }
        guard query.count >= Self.minimumTypedLength else { return }
        try? await Task.sleep(for: Self.typingPause)
        guard !Task.isCancelled else { return }
        await model.search()
    }

    private func search() {
        guard model.canSearch else { return }
        submittedQuery = model.trimmedQuery
        Task { await model.search() }
    }
}

/// The grid, or whichever of the four states stands in for it.
private struct WebImageSearchResults: View {
    let model: WebImageSearchViewModel
    var focus: FocusState<WebImageSearchFocus?>.Binding
    let isDisabled: Bool
    let onNext: () -> Void

    var body: some View {
        Group {
            if !model.results.isEmpty {
                WebImageSearchGrid(model: model, focus: focus, isDisabled: isDisabled, onNext: onNext)
            } else {
                WebImageSearchEmptyState(
                    phase: model.phase,
                    hasAnsweredCurrentQuery: model.hasAnsweredCurrentQuery,
                    onRetry: { Task { await model.retry() } }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct WebImageSearchGrid: View {
    let model: WebImageSearchViewModel
    var focus: FocusState<WebImageSearchFocus?>.Binding
    let isDisabled: Bool
    let onNext: () -> Void

    private static let spacing: CGFloat = 4

    private static var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: spacing),
            count: WebImageSearchViewModel.columnCount
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    LazyVGrid(columns: Self.columns, spacing: Self.spacing) {
                        ForEach(model.results) { result in
                            WebImageSearchResultButton(
                                result: result,
                                isSelected: model.selection == result,
                                isDisabled: isDisabled,
                                onSelect: { model.select(result) }
                            )
                            .id(result.id)
                        }
                    }

                    WebImageSearchPagingFooter(model: model)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 12)
            }
            .focusable()
            .focused(focus, equals: .grid)
            .onMoveCommand { direction in
                guard !isDisabled else { return }
                switch direction {
                case .left: model.moveSelection(by: -1)
                case .right: model.moveSelection(by: 1)
                case .up: model.moveSelection(by: -WebImageSearchViewModel.columnCount)
                case .down: model.moveSelection(by: WebImageSearchViewModel.columnCount)
                @unknown default: break
                }
            }
            .onKeyPress(.return) {
                guard model.selection != nil, !isDisabled else { return .ignored }
                onNext()
                return .handled
            }
            .onChange(of: model.selection) { _, selection in
                guard let selection else { return }
                proxy.scrollTo(selection.id)
            }
        }
    }
}

/// One tile, as a button that takes the selection.
private struct WebImageSearchResultButton: View {
    let result: GroupImageSearchResult
    let isSelected: Bool
    let isDisabled: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            ProfileImageResultTile(result: result, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        // The grid holds keyboard focus and moves the selection itself; tiles that also took Tab
        // would make it twenty-odd stops to get from the field to Next.
        .focusable(false)
        .disabled(isDisabled)
        .help(result.title)
        .accessibilityLabel(result.title)
        .accessibilityValue(
            isSelected ? "\(L10n.string("Selected")), \(result.creditLine)" : result.creditLine
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Under the grid: the next page loading, the next page failing, or the trigger that asks for it
/// once the end of the grid scrolls into view.
private struct WebImageSearchPagingFooter: View {
    let model: WebImageSearchViewModel

    var body: some View {
        Group {
            if model.isLoadingMorePages {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else if let pagingError = model.pagingError {
                HStack(spacing: 8) {
                    Text(pagingError)
                        .font(.caption)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .lineLimit(2)

                    Button(L10n.string("Try Again")) {
                        Task { await model.retry() }
                    }
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else if model.hasMorePages {
                Color.clear
                    .frame(height: 1)
                    .onAppear {
                        Task { await model.loadNextPage() }
                    }
            }
        }
    }
}

private struct WebImageSearchEmptyState: View {
    let phase: WebImageSearchViewModel.Phase
    let hasAnsweredCurrentQuery: Bool
    let onRetry: () -> Void

    var body: some View {
        switch phase {
        case .searching:
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Searching"))
                    .font(.subheadline)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        case .failed(let message):
            ContentUnavailableView {
                Label(L10n.string("Search failed"), systemImage: "exclamationmark.magnifyingglass")
            } description: {
                Text(message)
            } actions: {
                Button(L10n.string("Try Again"), action: onRetry)
                    .wnSecondaryButtonStyle()
            }
        case .loaded where hasAnsweredCurrentQuery:
            ContentUnavailableView(
                L10n.string("No images"),
                systemImage: "photo.on.rectangle.angled",
                description: Text(L10n.string("Check the spelling or try a different search."))
            )
        case .idle, .loaded:
            ContentUnavailableView(
                L10n.string("Search images"),
                systemImage: "photo.on.rectangle.angled",
                description: Text(L10n.string("Enter a search to find an image."))
            )
        }
    }
}

/// The selected image's credit beside Cancel and Next.
private struct WebImageSearchFooter: View {
    let selection: GroupImageSearchResult?
    let isCommitting: Bool
    /// False while the search field has focus, so Return there still runs the search.
    let claimsReturn: Bool
    let onCancel: () -> Void
    let onNext: () -> Void

    private var canContinue: Bool {
        selection != nil && !isCommitting
    }

    var body: some View {
        HStack(spacing: 12) {
            if let selection {
                WebImageSearchAttribution(result: selection)
            }

            Spacer(minLength: 0)

            if isCommitting {
                ProgressView()
                    .controlSize(.small)
            }

            // The sheet's one way out is Cancel (or Esc); one minimum for both, so the pair reads as
            // matched capsules (M-4, M-31).
            Button(action: onCancel) {
                Text(L10n.string("Cancel")).frame(minWidth: 72)
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)
            .disabled(isCommitting)

            Button(action: onNext) {
                Text(L10n.string("Next")).frame(minWidth: 72)
            }
            .wnPrimaryButtonStyle()
            .keyboardShortcut(canContinue && claimsReturn ? .defaultAction : nil)
            .disabled(!canContinue)
            .accessibilityIdentifier("profile-image-picker.done")
        }
        // Sheet footer capsules (M-4, M-31): one large capsule height for the pair.
        .wnButtonShape(.capsule)
        .controlSize(.large)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

/// Title, creator and licence, each opening where it came from when the record says where.
///
/// Openverse's own `attribution` sentence is the complete credit, but at three lines it does not
/// fit a footer; it rides along as the tooltip instead, and the pieces of it are the links.
struct WebImageSearchAttribution: View {
    let result: GroupImageSearchResult

    private var creator: String? {
        result.creator?.nilIfBlank
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            WebImageSearchCreditLink(text: result.title, url: result.sourceLink)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.backgroundContentPrimary)

            HStack(spacing: 4) {
                if let creator {
                    Text(String(format: L10n.string("By %@"), creator))
                        .lineLimit(1)
                }
                if creator != nil, result.licenseLabel != nil {
                    Text(verbatim: "·")
                        .accessibilityHidden(true)
                }
                if let licenseLabel = result.licenseLabel {
                    WebImageSearchCreditLink(text: licenseLabel, url: result.licenseLink)
                        .fixedSize()
                }
                if creator == nil, result.licenseLabel == nil {
                    Text(result.creditLine)
                }
            }
            .font(.caption)
            .foregroundStyle(WNColor.backgroundContentSecondary)
        }
        .help(result.attribution ?? result.creditLine)
    }
}

/// A piece of the credit that opens a page, drawn in the credit's own colour and underlined so a
/// monochrome footer still reads as a link.
private struct WebImageSearchCreditLink: View {
    let text: String
    let url: URL?

    var body: some View {
        if let url {
            Link(destination: url) {
                Text(text)
                    .underline()
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
        } else {
            Text(text)
                .lineLimit(1)
        }
    }
}

// MARK: - Previews

/// Answers every query with the same handful of squares, without the network.
private struct PreviewImageSearchClient: GroupImageSearchClient {
    func searchImages(query: String, page: Int) async throws -> GroupImageSearchPage {
        let results = (1...8).map { index in
            GroupImageSearchResult(
                id: "\(page)-\(index)",
                title: "\(query.capitalized) \(index)",
                imageURL: "https://example.com/\(index).jpg",
                thumbnailURL: nil,
                creator: "A Photographer",
                license: "by-sa",
                attribution: nil,
                sourceURL: "https://example.com/\(index)",
                width: 640,
                height: 640,
                licenseVersion: "4.0",
                licenseURL: "https://creativecommons.org/licenses/by-sa/4.0/"
            )
        }
        return GroupImageSearchPage(results: results, page: page, hasMorePages: page < 2)
    }
}

#Preview("Web image search") {
    @Previewable @State var model = WebImageSearchViewModel(client: PreviewImageSearchClient())
    WebImageSearchSheet(
        model: model,
        onCancel: {},
        onNext: { _ in },
        header: {
            WebImageSearchHeader(title: L10n.string("Find Image on Web")) {
                AvatarView(seed: "preview", initials: "Preview", size: 46, isSelected: false)
            }
        }
    )
    .task {
        model.query = "marmot"
        await model.search()
    }
}
