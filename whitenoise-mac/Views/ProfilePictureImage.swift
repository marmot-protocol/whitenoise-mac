//
//  ProfilePictureImage.swift
//  whitenoise-mac
//

import SwiftUI

/// Draws a kind:0 profile picture fetched through MDK (`ProfileImageLoader`), downsampled to the
/// size it is shown at. While it loads, and whenever MDK cannot serve it, `placeholder` draws:
/// there is deliberately no other way to fetch the URL.
///
/// The `DownsampledAsyncImage` shape — same task key, same gate against drawing the previous
/// subject after a rebind, same synchronous warm-cache read on the first frame — over a different
/// fetcher.
private nonisolated struct ProfilePictureTaskKey: Equatable, Hashable, Sendable {
    let url: URL
    let profileAccountIdHex: String
    let accountRef: String?
    let size: CGFloat
}

struct ProfilePictureImage<Content: View, Placeholder: View>: View {
    let url: URL
    let profileAccountIdHex: String
    var accountRef: String?
    let maxPixelSize: CGFloat
    var loader: ProfileImageLoader = .shared
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: Image?
    @State private var loadedKey: ProfilePictureTaskKey?

    var body: some View {
        ZStack {
            if let image = loadedImage ?? alreadyDecodedImage {
                content(image)
            } else {
                placeholder()
            }
        }
        .task(id: taskKey) {
            await loadImage(for: taskKey)
        }
    }

    private var taskKey: ProfilePictureTaskKey {
        ProfilePictureTaskKey(
            url: url,
            profileAccountIdHex: profileAccountIdHex,
            accountRef: accountRef,
            size: DownsampledImageSizing.requestedPixelSize(maxPixelSize)
        )
    }

    private var loadedImage: Image? {
        loadedKey == taskKey ? image : nil
    }

    private var alreadyDecodedImage: Image? {
        guard
            let loaded = loader.decodedImage(
                for: url,
                profileAccountIdHex: profileAccountIdHex,
                accountRef: accountRef,
                maxPixelSize: taskKey.size
            )
        else { return nil }
        return Image(nsImage: loaded.nsImage)
    }

    @MainActor
    private func loadImage(for taskKey: ProfilePictureTaskKey) async {
        if loadedKey != taskKey {
            loadedKey = nil
            image = nil
        }
        guard
            let loaded = await loader.image(
                for: taskKey.url,
                profileAccountIdHex: taskKey.profileAccountIdHex,
                accountRef: taskKey.accountRef,
                maxPixelSize: taskKey.size
            )
        else { return }
        guard !Task.isCancelled else { return }
        loadedKey = taskKey
        image = Image(nsImage: loaded.nsImage)
    }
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
