//
//  GroupImageSourcePicker.swift
//  whitenoise-mac
//
//  The Add photo / Change photo pill a group picture is picked with, before anything is published:
//  the New group panel's and Edit Group Info's.
//

import SwiftUI
import UniformTypeIdentifiers

/// The pill that picks a group's picture, and everything it opens.
///
/// It offers the two sources `ProfileImageSourceMenu` offers a profile picture: a file on this
/// Mac, or an image found on the web through the shared `WebImageSearchSheet`. Either one goes
/// through `AvatarCropSheet`, and the cropped result is handed to `onPick` as a `GroupDraftImage`.
/// Nothing is uploaded here: the host holds the draft until its own Create or Save, so there is no
/// group change to retry and no advisory to host.
struct GroupImageSourcePicker<SearchAvatar: View>: View {
    /// Whether there is a picture already, which turns Add photo into Change photo.
    let hasImage: Bool
    /// Where **Find image on web** searches.
    let searchClient: any GroupImageSearchClient
    /// What downloads the result picked from the web search into the crop editor.
    let imageSourceLoader: any GroupImageSourceLoading
    let accessibilityIdentifier: String
    let onPick: @MainActor (GroupDraftImage) -> Void
    /// Where a failed file pick is reported. A failed load or crop shows in the crop editor.
    let onError: (String) -> Void
    /// The picture drawn in the web search's header, at `GroupImageSourcePickerLayout.searchAvatarSize`.
    let searchAvatar: () -> SearchAvatar

    @State private var isSourceListPresented = false
    @State private var isFileImporterPresented = false
    @State private var isWebSearchPresented = false
    @State private var cropModel: AvatarCropViewModel?

    init(
        hasImage: Bool,
        searchClient: any GroupImageSearchClient,
        imageSourceLoader: any GroupImageSourceLoading,
        accessibilityIdentifier: String,
        onPick: @escaping @MainActor (GroupDraftImage) -> Void,
        onError: @escaping (String) -> Void = { _ in },
        @ViewBuilder searchAvatar: @escaping () -> SearchAvatar
    ) {
        self.hasImage = hasImage
        self.searchClient = searchClient
        self.imageSourceLoader = imageSourceLoader
        self.accessibilityIdentifier = accessibilityIdentifier
        self.onPick = onPick
        self.onError = onError
        self.searchAvatar = searchAvatar
    }

    var body: some View {
        Button {
            isSourceListPresented = true
        } label: {
            Text(L10n.string(hasImage ? "Change photo" : "Add photo"))
        }
        .accessibilityIdentifier(accessibilityIdentifier)
        .popover(isPresented: $isSourceListPresented, arrowEdge: .bottom) {
            ProfileImageSourceList(
                chooseFile: {
                    isSourceListPresented = false
                    isFileImporterPresented = true
                },
                findOnWeb: {
                    isSourceListPresented = false
                    isWebSearchPresented = true
                }
            )
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                cropModel = AvatarCropViewModel(
                    loadData: { try await AvatarImageCropSource.data(fromFileURL: url) },
                    commit: { [onPick] data in
                        onPick(try await GroupDraftImage.prepared(fromCroppedImageData: data))
                    }
                )
            case .failure(let error):
                onError(UserFacingError.message(for: error))
            }
        }
        .avatarCropSheet($cropModel)
        .sheet(isPresented: $isWebSearchPresented) {
            GroupImageWebSearchSheet(
                searchClient: searchClient,
                imageSourceLoader: imageSourceLoader,
                onPick: onPick,
                onClose: { isWebSearchPresented = false },
                avatar: searchAvatar
            )
        }
    }
}

enum GroupImageSourcePickerLayout {
    /// The web search header's avatar size, the one every `WebImageSearchHeader` draws.
    static let searchAvatarSize: CGFloat = 46
}

/// `WebImageSearchSheet` for a group picture that is not published yet. Committing the crop hands
/// the picture to the host and closes the search with it.
private struct GroupImageWebSearchSheet<Avatar: View>: View {
    let imageSourceLoader: any GroupImageSourceLoading
    let onPick: @MainActor (GroupDraftImage) -> Void
    let onClose: () -> Void
    let avatar: () -> Avatar

    @State private var model: WebImageSearchViewModel
    @State private var cropModel: AvatarCropViewModel?

    /// One search model per presentation: the sheet's content is rebuilt each time it opens, so
    /// closing it forgets the query, the results and the selection.
    init(
        searchClient: any GroupImageSearchClient,
        imageSourceLoader: any GroupImageSourceLoading,
        onPick: @escaping @MainActor (GroupDraftImage) -> Void,
        onClose: @escaping () -> Void,
        avatar: @escaping () -> Avatar
    ) {
        self.imageSourceLoader = imageSourceLoader
        self.onPick = onPick
        self.onClose = onClose
        self.avatar = avatar
        _model = State(initialValue: WebImageSearchViewModel(client: searchClient))
    }

    var body: some View {
        WebImageSearchSheet(
            model: model,
            onCancel: onClose,
            onNext: crop
        ) {
            WebImageSearchHeader(title: L10n.string("Find image on web"), onClose: onClose) {
                avatar()
            }
        }
        .avatarCropSheet($cropModel)
    }

    private func crop(_ result: GroupImageSearchResult) {
        let loader = imageSourceLoader
        cropModel = AvatarCropViewModel(
            loadData: { try await AvatarImageCropSource.data(for: result, using: loader) },
            commit: { [onPick, onClose] data in
                onPick(try await GroupDraftImage.prepared(fromCroppedImageData: data))
                onClose()
            }
        )
    }
}

#Preview("Add photo") {
    GroupImageSourcePicker(
        hasImage: false,
        searchClient: OpenverseGroupImageSearchClient(),
        imageSourceLoader: SecureGroupImageSourceLoader(),
        accessibilityIdentifier: "preview.groupImage",
        onPick: { _ in }
    ) {
        AvatarView(
            seed: "preview", initials: "Hiking crew", size: GroupImageSourcePickerLayout.searchAvatarSize,
            isSelected: false)
    }
    .wnSecondaryButtonStyle()
    .controlSize(.small)
    .padding()
}
