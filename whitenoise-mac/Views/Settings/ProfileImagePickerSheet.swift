//
//  ProfileImagePickerSheet.swift
//  whitenoise-mac
//
//  Finding a profile picture on the web: the shared web image search, pointed at a profile.
//

import SwiftUI

/// `WebImageSearchSheet` for a profile picture — the active account's in Settings → Profile, or
/// the draft's on the sign-up pane, as `profileImagePickerDestination` says.
///
/// **Next** downloads the held result into the crop editor; committing the crop saves it and
/// closes this sheet through `closeProfileImagePicker()`.
struct ProfileImagePickerSheet: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    @State private var model: WebImageSearchViewModel
    @State private var cropModel: AvatarCropViewModel?

    /// One search model per presentation: the sheet's content is rebuilt each time it opens, so
    /// closing it is what forgets the query, the results and the selection.
    init(searchClient: any GroupImageSearchClient) {
        _model = State(initialValue: WebImageSearchViewModel(client: searchClient))
    }

    var body: some View {
        WebImageSearchSheet(
            model: model,
            isCommitting: workspace.isUploadingProfileImage,
            hostError: workspace.profileImagePickerDestination == .activeAccount
                ? settings?.lastError : workspace.lastError,
            onCancel: { workspace.closeProfileImagePicker() },
            onNext: crop
        ) {
            WebImageSearchHeader(
                title: L10n.string("Find image on web"),
                onClose: { workspace.closeProfileImagePicker() }
            ) {
                ProfileImagePickerAvatar(
                    destination: workspace.profileImagePickerDestination,
                    activeAccount: workspace.activeAccount,
                    sanitizedDraftPictureURL: workspace.profileDraft.sanitizedPictureURL
                )
            }
        }
        .avatarCropSheet($cropModel)
    }

    /// Downloads the selected tile into the crop editor.
    private func crop(_ selected: GroupImageSearchResult) {
        let destination = workspace.profileImagePickerDestination
        let expectedAccountId = destination == .activeAccount ? workspace.activeAccountId : nil
        if destination == .activeAccount, expectedAccountId == nil { return }
        let loader = workspace.groupImageSourceLoader
        cropModel = AvatarCropViewModel(
            loadData: { try await AvatarImageCropSource.data(for: selected, using: loader) },
            commit: { [workspace] data in
                try await workspace.setProfileImage(croppedImageData: data, expectedAccountId: expectedAccountId)
            }
        )
    }
}

/// The picture the search would replace: the account's, or the sign-up draft's.
private struct ProfileImagePickerAvatar: View {
    let destination: WorkspaceState.ProfileImagePickerDestination
    let activeAccount: AccountItem?
    let sanitizedDraftPictureURL: URL?

    var body: some View {
        switch destination {
        case .activeAccount:
            if let account = activeAccount {
                ProfileImageAvatarView(
                    seed: account.accountIdHex,
                    initials: account.displayName,
                    sanitizedPictureURL: sanitizedDraftPictureURL,
                    size: 46,
                    isSelected: false
                )
            }
        case .signUpDraft:
            SignUpAvatarView(size: 46)
        }
    }
}

#Preview("Profile image picker") {
    let workspace = WorkspaceState.preview()
    ProfileImagePickerSheet(searchClient: workspace.groupImageSearchClient)
        .environment(workspace)
}
