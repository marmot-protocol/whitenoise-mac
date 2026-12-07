//
//  SharedMediaLibraryView.swift
//  whitenoise-mac
//
//  Every attachment the group has shared, one step in from group info. Laid out after the iOS
//  client's `SharedMediaLibraryView`: a Media/Files switch, photos and videos as a square grid
//  grouped by month, and paging into older history at the bottom.
//

import SwiftUI

enum SharedMediaLibraryCategory: String, CaseIterable, Identifiable {
    case media
    case files

    var id: String { rawValue }

    func label(locale: Locale) -> String {
        switch self {
        case .media: L10n.string("Media", locale: locale)
        case .files: L10n.string("Files", locale: locale)
        }
    }
}

/// The library page. It shares group info's `AttachmentViewModel`, so pages already loaded for the
/// preview row are not fetched again, and paging here extends the same history.
struct SharedMediaLibraryView: View {
    let model: AttachmentViewModel
    @Binding var category: SharedMediaLibraryCategory
    /// The focused page performs the current Escape action. The Back button always navigates.
    let onEscape: (() -> Void)?
    let isViewerPresented: Bool
    let allowsEntryFocus: Bool
    @FocusState private var pageHasFocus: Bool
    let onBack: () -> Void
    let onOpenMedia: (SharedMediaViewerPresentation) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 0) {
            if model.isLoading && model.items.isEmpty {
                RetainedSharedMediaLoadingRow()
                    .frame(maxHeight: .infinity, alignment: .top)
            } else if let error = model.error, model.items.isEmpty {
                RetainedSharedMediaErrorRow(error: error) {
                    Task { await model.refreshHistory() }
                }
                .padding(.horizontal, 20)
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                if let error = model.error {
                    RetainedSharedMediaErrorRow(error: error) {
                        Task { await model.refreshHistory() }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                }

                switch category {
                case .media:
                    let visualItems = model.items.filter(\.isVisualMedia)
                    SharedMediaLibraryGrid(
                        sections: SharedMediaMonthGrouping.sections(
                            visualItems,
                            timestamp: \.timelineAt,
                            locale: locale
                        ),
                        model: model,
                        onOpen: { item in
                            SharedMediaViewerPresentation(items: visualItems, initial: item).map(onOpenMedia)
                        }
                    )
                case .files:
                    let fileItems = model.items.filter { !$0.isVisualMedia }
                    if fileItems.isEmpty {
                        // Centred in the pane like the Media empty state, not drawn as a form card.
                        SharedMediaLibraryEmptyState(title: L10n.string("No files", locale: locale), systemImage: "doc")
                        {
                            SharedMediaLoadMoreButton(model: model)
                        }
                    } else {
                        Form {
                            Section {
                                RetainedFileList(items: fileItems, model: model)
                                SharedMediaLoadMoreButton(model: model)
                            }
                        }
                        .formStyle(.grouped)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Only the neutral entry target has no ring. Tiles and file controls keep their native focus.
        .background {
            Color.clear
                .focusable(interactions: .edit)
                .focused($pageHasFocus)
                .focusEffectDisabled()
        }
        // One strip under the conversation toolbar, as in Notes' attachments browser: no second
        // title bar and no rule between it and the grid. It sits in the content's safe area, so
        // tiles and rows scroll under it and soften out at its edge instead.
        .safeAreaInset(edge: .top, spacing: 0) {
            SharedMediaLibraryHeader(
                category: $category,
                isLoading: model.isLoading && !model.items.isEmpty,
                onBack: onBack
            )
            .sharedMediaHeaderFallbackBackground()
        }
        .onChange(of: isViewerPresented, initial: true) { _, showingViewer in
            // Opening this page or returning from its own viewer is an intentional focus change.
            // Sidebar selection, searches and draft updates must leave the current responder alone.
            if !showingViewer, allowsEntryFocus { pageHasFocus = true }
        }
        .onExitCommand(perform: onEscape)
        .sharedMediaTopScrollEdgeEffect()
        .task(id: model.groupIdHex) {
            // Group info has normally loaded the first page already; picking it up again only
            // restarts the transfer subscription that group info's disappearance stopped.
            if model.items.isEmpty {
                await model.refreshHistory()
            } else {
                await model.refreshLocalAssets()
            }
        }
        .retainedAttachmentTransferObservation(model)
    }
}

/// Back and the page's name on the leading edge, the Media/Files switch centred in the pane. The
/// two sides take equal flexible widths so the switch stays centred; a narrow pane truncates the
/// title rather than pushing the switch off centre.
private struct SharedMediaLibraryHeader: View {
    @Environment(\.locale) private var locale
    @Binding var category: SharedMediaLibraryCategory
    let isLoading: Bool
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Label(L10n.string("Back", locale: locale), systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(L10n.string("Back", locale: locale))
                .accessibilityLabel(L10n.string("Back", locale: locale))
                .accessibilityIdentifier("details.topbar.back")

                Text(L10n.string("Shared Media", locale: locale))
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            SharedMediaCategoryPicker(category: $category)
                .fixedSize()

            Color.clear
                .frame(maxWidth: .infinity, maxHeight: 1)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

extension View {
    /// A soft top scroll edge effect on macOS 26 and later; nothing earlier.
    @ViewBuilder
    fileprivate func sharedMediaTopScrollEdgeEffect() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// Earlier systems draw no scroll edge effect, so the header takes the pane's background to
    /// keep scrolled tiles from showing through it.
    @ViewBuilder
    fileprivate func sharedMediaHeaderFallbackBackground() -> some View {
        if #available(macOS 26.0, *) {
            self
        } else {
            background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

private struct SharedMediaCategoryPicker: View {
    @Environment(\.locale) private var locale
    @Binding var category: SharedMediaLibraryCategory

    var body: some View {
        Picker(L10n.string("Shared media type", locale: locale), selection: $category) {
            ForEach(SharedMediaLibraryCategory.allCases) { category in
                Text(category.label(locale: locale)).tag(category)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Photos and videos as a square grid, a month header over each run.
private struct SharedMediaLibraryGrid: View {
    @Environment(\.locale) private var locale
    let sections: [SharedMediaMonthSection<RetainedAttachmentItem>]
    let model: AttachmentViewModel
    let onOpen: (RetainedAttachmentItem) -> Void

    var body: some View {
        if sections.isEmpty {
            SharedMediaLibraryEmptyState(
                title: L10n.string("No photos or videos", locale: locale),
                systemImage: "photo.on.rectangle.angled"
            ) {
                SharedMediaLoadMoreButton(model: model)
            }
        } else {
            GeometryReader { viewport in
                let columns = SharedMediaGridLayout.columns(for: viewport.size.width)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 8) {
                                SharedMediaMonthHeader(title: section.title)
                                LazyVGrid(columns: columns, spacing: SharedMediaGridLayout.gap) {
                                    ForEach(section.items) { item in
                                        RetainedMediaTile(item: item, model: model, onOpen: onOpen)
                                    }
                                }
                            }
                        }
                        SharedMediaLoadMoreButton(model: model)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, SharedMediaGridLayout.horizontalInset)
                    .padding(.vertical, 16)
                }
            }
        }
    }
}

/// An empty category, centred in the pane, with paging into older history under it while there is
/// any.
private struct SharedMediaLibraryEmptyState<Footer: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            RetainedSharedMediaEmptyRow(title: title, systemImage: systemImage)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

/// Column count for the gallery, worked out from the gallery's own width (not the window's), so the
/// chat list and the inspector beside it are already accounted for. Columns are added as the pane
/// widens to keep tiles near `maximumTileWidth`: about five or six across a 2,560-pt window, never
/// more than six, so tiles may grow past that width once six columns are reached. Three columns,
/// as on iOS, is the floor with the default pane widths; a pane too narrow to fit three
/// `minimumTileWidth` tiles (a minimum-size window with a widened inspector) drops to two, then one.
private enum SharedMediaGridLayout {
    /// The page's leading and trailing inset.
    static let horizontalInset: CGFloat = 20
    /// The thin gutter between thumbnails, the same as the iOS library grid, so the photos read as
    /// one sheet rather than separate cards.
    static let gap: CGFloat = 3
    static let minimumTileWidth: CGFloat = 72
    static let maximumTileWidth: CGFloat = 340
    static let minimumColumnCount = 3
    static let maximumColumnCount = 6

    static func columnCount(for width: CGFloat) -> Int {
        let contentWidth = max(0, width - 2 * horizontalInset)
        let fittingAtMinimum = max(1, Int((contentWidth + gap) / (minimumTileWidth + gap)))
        let neededForMaximum = Int(ceil((contentWidth + gap) / (maximumTileWidth + gap)))
        let preferred = min(maximumColumnCount, max(minimumColumnCount, neededForMaximum))
        return min(preferred, fittingAtMinimum)
    }

    static func columns(for width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: gap), count: columnCount(for: width))
    }
}

private struct SharedMediaMonthHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(WNColor.backgroundContentPrimary)
    }
}

/// Pages in older history. Absent once the core says there is nothing older.
private struct SharedMediaLoadMoreButton: View {
    @Environment(\.locale) private var locale
    let model: AttachmentViewModel

    var body: some View {
        if model.hasMore {
            HStack(spacing: 8) {
                Button(L10n.string("Load More", locale: locale)) {
                    Task { await model.loadMore() }
                }
                .wnSecondaryButtonStyle()
                .disabled(model.isLoading)
                if model.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.vertical, 8)
        }
    }
}

#Preview("Chrome") {
    @Previewable @State var category = SharedMediaLibraryCategory.media
    VStack(alignment: .leading, spacing: 0) {
        SharedMediaLibraryHeader(category: $category, isLoading: false, onBack: {})
        VStack(alignment: .leading, spacing: 8) {
            SharedMediaMonthHeader(title: "September 2026")
            LazyVGrid(columns: SharedMediaGridLayout.columns(for: 520), spacing: SharedMediaGridLayout.gap) {
                ForEach(0..<7, id: \.self) { _ in
                    WNColor.backgroundTertiary
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
        }
        .padding(.horizontal, SharedMediaGridLayout.horizontalInset)
        Spacer()
    }
    .frame(width: 520, height: 420)
}

#Preview("Empty") {
    SharedMediaLibraryEmptyState(title: "No files", systemImage: "doc") {
        EmptyView()
    }
    .frame(width: 520, height: 420)
}
