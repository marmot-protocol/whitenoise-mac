//
//  SharedMediaLibraryView.swift
//  whitenoise-mac
//
//  Every attachment the group has shared, a page pushed inside Chat Info. Laid out after the iOS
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

/// The library page, pushed over Chat Info in the inspector. It shares Chat Info's
/// `AttachmentViewModel`, so pages already loaded for the preview row are not fetched again, and
/// paging here extends the same history.
struct SharedMediaLibraryView: View {
    let model: AttachmentViewModel
    @Binding var category: SharedMediaLibraryCategory
    /// The focused page performs the current Escape action. The Back button always navigates.
    let onEscape: (() -> Void)?
    let viewerOrigin: SharedMediaViewerPresentation.Origin?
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
                            SharedMediaViewerPresentation(items: visualItems, initial: item, origin: .library).map(
                                onOpenMedia)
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
        // The inspector's pushed-page bar, as a member's profile has: tiles and rows scroll on
        // beneath it and fade out under the soft edge.
        .inspectorTopBar {
            SharedMediaLibraryHeader(
                category: $category,
                isLoading: model.isLoading && !model.items.isEmpty,
                onBack: onBack
            )
        }
        .onChange(of: viewerOrigin, initial: true) { previous, current in
            // Entering this page or returning from its own viewer moves focus here. A viewer
            // opened from the transcript returns focus to the control that opened it.
            if current == nil, previous == nil || previous == .library, allowsEntryFocus {
                pageHasFocus = true
            }
        }
        .onExitCommand(perform: onEscape)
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

/// Back, the page's name centred, and the Media/Files switch under them.
private struct SharedMediaLibraryHeader: View {
    @Environment(\.locale) private var locale
    @Binding var category: SharedMediaLibraryCategory
    let isLoading: Bool
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            GroupDetailsTopBar(
                title: L10n.string("Shared Media", locale: locale),
                isLoading: isLoading,
                backHelp: "Back",
                onBack: onBack,
                onEdit: nil
            )
            SharedMediaCategoryPicker(category: $category)
                .fixedSize()
                .padding(.bottom, 8)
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            SharedMediaMonthHeader(title: section.title)
                            LazyVGrid(columns: SharedMediaGridLayout.columns, spacing: SharedMediaGridLayout.gap) {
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

/// The gallery inside the inspector column: three square columns across, as on iOS, with thin
/// gutters so the photos read as one sheet rather than separate cards.
private enum SharedMediaGridLayout {
    /// The page's leading and trailing inset, the inspector form's own.
    static let horizontalInset: CGFloat = 20
    static let gap: CGFloat = 4
    static let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: gap), count: 3)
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
            LazyVGrid(columns: SharedMediaGridLayout.columns, spacing: SharedMediaGridLayout.gap) {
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
    .frame(width: 380, height: 420)
}

#Preview("Empty") {
    SharedMediaLibraryEmptyState(title: "No files", systemImage: "doc") {
        EmptyView()
    }
    .frame(width: 380, height: 420)
}
