//
//  ProfilePictureImage.swift
//  whitenoise-mac
//

import SwiftUI

/// Draws a kind:0 profile picture fetched through MDK (`ProfileImageLoader`), downsampled to the
/// size it is shown at. While it loads, and whenever MDK cannot serve it, `placeholder` draws:
/// there is deliberately no other way to fetch the URL.
struct ProfilePictureImage<Content: View, Placeholder: View>: View {
    let url: URL
    let profileAccountIdHex: String
    var accountRef: String?
    let maxPixelSize: CGFloat
    var loader: ProfileImageLoader = .shared
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    var body: some View {
        DownsampledImage(
            subject: ProfilePictureSubject(url: url, profileAccountIdHex: profileAccountIdHex, accountRef: accountRef),
            maxPixelSize: maxPixelSize,
            wipeSignal: loader.wipeSignal,
            inMemory: {
                loader.decodedImage(
                    for: url, profileAccountIdHex: profileAccountIdHex, accountRef: accountRef, maxPixelSize: $0)
            },
            load: {
                await loader.image(
                    for: url, profileAccountIdHex: profileAccountIdHex, accountRef: accountRef, maxPixelSize: $0)
            },
            content: content,
            placeholder: placeholder
        )
    }
}

private struct ProfilePictureSubject: Equatable {
    let url: URL
    let profileAccountIdHex: String
    let accountRef: String?
}

#Preview("No runtime: initials") {
    // A preview has no MDK runtime, so the picture never loads and the placeholder stays.
    ProfilePictureImage(
        url: URL(string: "https://example.com/avatar.png")!,
        profileAccountIdHex: String(repeating: "a", count: 64),
        maxPixelSize: 96,
        loader: ProfileImageLoader(decoder: RemoteImageLoader())
    ) { image in
        image.resizable().scaledToFill()
    } placeholder: {
        AvatarView(seed: "preview", initials: "Pepi", size: 48, isSelected: false, drawsChrome: false)
    }
    .frame(width: 48, height: 48)
    .clipShape(Circle())
    .padding()
}
