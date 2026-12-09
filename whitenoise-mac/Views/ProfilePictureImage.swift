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
struct ProfilePictureImage<Content: View, Placeholder: View>: View {
    let url: URL
    let maxPixelSize: CGFloat
    var loader: ProfileImageLoader = .shared
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: Image?
    @State private var loadedKey: DownsampledImageTaskKey?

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

    private var taskKey: DownsampledImageTaskKey {
        DownsampledImageTaskKey(url: url, size: DownsampledImageSizing.requestedPixelSize(maxPixelSize))
    }

    private var loadedImage: Image? {
        DownsampledImageGate.value(image, loadedFor: loadedKey, showing: taskKey)
    }

    private var alreadyDecodedImage: Image? {
        guard let loaded = loader.decodedImage(for: url, maxPixelSize: taskKey.size) else { return nil }
        return Image(nsImage: loaded.nsImage)
    }

    @MainActor
    private func loadImage(for taskKey: DownsampledImageTaskKey) async {
        if loadedKey != taskKey {
            loadedKey = nil
            image = nil
        }
        guard let url = taskKey.url,
            let loaded = await loader.image(for: url, maxPixelSize: taskKey.size)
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
