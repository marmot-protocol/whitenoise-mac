//
//  GroupDraftImagePicker.swift
//  whitenoise-mac
//
//  The New group panel's hero: the picture the group will be founded with.
//

import AppKit
import SwiftUI

/// The group-to-be's avatar over the pill that picks its picture, with Remove beside it once
/// there is one — the same shape as `AccountSetupProfileAvatar`, and what `whitenoise-ios`'s
/// Set Up Group step offers.
///
/// The pill is `GroupImageSourcePicker`, shared with Edit Group Info: a file on this Mac or an
/// image found on the web, through `AvatarCropSheet`. The result stays here, held in `picture`,
/// until Create founds the group with it; nothing is uploaded before then.
struct GroupDraftImagePicker: View {
    let name: String
    /// The chosen picture, and where a failed file pick is reported. A failed load or crop shows in
    /// the crop editor.
    @Binding var picture: GroupDraftPicture
    /// Where **Find image on web** searches.
    let searchClient: any GroupImageSearchClient
    /// What downloads the result picked from the web search into the crop editor.
    let imageSourceLoader: any GroupImageSourceLoading
    var isEnabled = true

    static let avatarSize: CGFloat = 84

    var body: some View {
        VStack(spacing: 10) {
            GroupDraftAvatar(name: name, image: picture.image, size: Self.avatarSize)

            HStack(spacing: 8) {
                GroupImageSourcePicker(
                    hasImage: picture.image != nil,
                    searchClient: searchClient,
                    imageSourceLoader: imageSourceLoader,
                    accessibilityIdentifier: "compose.groupImage",
                    onPick: { picture.choose($0) },
                    onError: { picture.reportPickError($0) }
                ) {
                    GroupDraftAvatar(
                        name: name, image: picture.image, size: GroupImageSourcePickerLayout.searchAvatarSize)
                }

                if picture.image != nil {
                    Button {
                        picture.remove()
                    } label: {
                        Text(L10n.string("Remove photo"))
                    }
                    .accessibilityIdentifier("compose.groupImage.remove")
                }
            }
            .wnSecondaryButtonStyle()
            .controlSize(.small)
            .disabled(!isEnabled)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The circle itself: the chosen picture, else the name's initials, else the group glyph while
/// the group has no name yet.
private struct GroupDraftAvatar: View {
    let name: String
    let image: GroupDraftImage?
    let size: CGFloat

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Group {
            if let image {
                ProfileImageAvatarView(
                    seed: trimmedName,
                    initials: trimmedName,
                    sanitizedPictureURL: nil,
                    localImagePayload: image.preview,
                    size: size,
                    isSelected: false
                )
            } else if trimmedName.isEmpty {
                Image(systemName: "person.2.fill")
                    .wnFont(.custom(size: size * 0.38, weight: .semiBold))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .frame(width: size, height: size)
                    .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
            } else {
                AvatarView(seed: trimmedName, initials: trimmedName, size: size, isSelected: false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.string("Group image"))
    }
}

#Preview("No picture") {
    @Previewable @State var picture = GroupDraftPicture()
    GroupDraftImagePicker(
        name: "Hiking crew", picture: $picture,
        searchClient: OpenverseGroupImageSearchClient(), imageSourceLoader: SecureGroupImageSourceLoader()
    )
    .padding()
    .frame(width: 320)
}

#Preview("Unnamed") {
    @Previewable @State var picture = GroupDraftPicture()
    GroupDraftImagePicker(
        name: "", picture: $picture,
        searchClient: OpenverseGroupImageSearchClient(), imageSourceLoader: SecureGroupImageSourceLoader()
    )
    .padding()
    .frame(width: 320)
}

#Preview("With picture") {
    @Previewable @State var picture: GroupDraftPicture = {
        // A flat 64×64 JPEG drawn inline: the test bundle's image helpers are not reachable here.
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 3,
            hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = bitmap.flatMap(NSGraphicsContext.init(bitmapImageRep:))
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 64, height: 64).fill()
        NSGraphicsContext.restoreGraphicsState()
        var picture = GroupDraftPicture()
        guard let data = bitmap?.representation(using: .jpeg, properties: [:]) else { return picture }
        picture.choose(
            GroupDraftImage(
                attachment: PendingMediaAttachment(
                    fileName: "avatar.jpg", mediaType: "image/jpeg", data: data, dim: "64x64")))
        return picture
    }()
    GroupDraftImagePicker(
        name: "Hiking crew", picture: $picture,
        searchClient: OpenverseGroupImageSearchClient(), imageSourceLoader: SecureGroupImageSourceLoader()
    )
    .padding()
    .frame(width: 320)
}
