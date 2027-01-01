//
//  OnboardingSignUpAvatar.swift
//  whitenoise-mac
//
//  The sign-up pane's hero: the face of the identity being created, and the one
//  control that changes it.
//

import SwiftUI

/// The avatar the new identity will have, over the pill that changes it.
///
/// This stands where the mark stands on the other two panes — see `OnboardingScaffold`.
///
/// **The affordance is a pill under the avatar, not a badge on it.** That is what
/// `wn-ios-prototype`'s `SignUpView` draws: the face is inert, and a capsule beneath it reads
/// `Add Photo` before a picture has been chosen and `Change Photo` after — the label carrying the
/// state, which a camera glyph cannot.
///
/// The same sources as Settings → Profile, with Remove Photo only for a staged picture.
struct OnboardingSignUpAvatar: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @Binding private var photoError: String?

    @Binding private var draftCrop: AvatarCropViewModel?

    init(photoError: Binding<String?> = .constant(nil), draftCrop: Binding<AvatarCropViewModel?> = .constant(nil)) {
        _draftCrop = draftCrop
        _photoError = photoError
    }

    private var isBusy: Bool {
        workspace.isAuthenticating || workspace.isUploadingProfileImage
    }

    private var hasPhoto: Bool {
        workspace.signUpDraft.image != nil
    }

    var body: some View {
        VStack(spacing: OnboardingLayout.signUpAvatarToPickerSpacing) {
            SignUpAvatarView(size: OnboardingLayout.signUpAvatarSize)

            ProfileImageSourceMenu(
                destination: .signUpDraft,
                isEnabled: !isBusy,
                removePhoto: removePhoto,
                draftCrop: $draftCrop,
                draftPhotoError: $photoError
            ) {
                Text(L10n.string(hasPhoto ? "Change Photo" : "Add Photo", locale: locale))
            }
            .accessibilityIdentifier("onboarding.sign-up.photo")
            .modifier(PhotoImportControl())
            .onboardingPhotoControl(error: photoError)
        }
        // The hero is centred by a frame rather than by the scaffold, which lays its children out
        // full-width: without this the avatar sits against the pane's leading edge.
        .frame(maxWidth: .infinity)
    }

    private var removePhoto: (() -> Void)? {
        guard hasPhoto else { return nil }
        return {
            guard workspace.authenticationMode == .signUp, !isBusy else { return }
            workspace.signUpDraft.image = nil
            photoError = nil
        }
    }
}

/// Both draft pickers use the same recovery step for an unreadable file. Keep specific
/// failures, such as missing permission, so the user knows what to fix.
enum OnboardingPhotoImport {
    static func message(for error: Error) -> String {
        switch error {
        case OutgoingMediaDraftProcessor.Failure.unsupportedImage,
            CocoaError.fileReadCorruptFile, CocoaError.fileReadUnknown:
            L10n.string("This photo couldn’t be opened. Choose another photo.")
        default:
            UserFacingError.message(for: error)
        }
    }
}

#Preview {
    OnboardingSignUpAvatar()
        .environment(WorkspaceState.preview())
        .controlSize(.large)
        .wnButtonShape(.capsule)
        .padding(40)
}
