//
//  DownsampledImages.swift
//  whitenoise-mac
//

import SwiftUI

/// Draws a picture that is decoded off the main thread at the size it is shown, and `placeholder`
/// until there is one.
///
/// A picture its loader still holds is in the first frame. The task alone would be a frame late, and
/// rows are made anew each time they scroll back into view, so every avatar and photo would flicker.
///
/// What was loaded is drawn only while the view shows the subject and size it was loaded for. SwiftUI
/// keeps the state of a view that gets something else to show, and draws it once before the task
/// starts over.
struct DownsampledImage<Subject: Equatable, Content: View, Placeholder: View>: View {
    let subject: Subject
    let maxPixelSize: CGFloat
    let wipeSignal: ImageCacheWipeSignal
    let inMemory: (_ pixelSize: CGFloat) -> LoadedImage?
    let load: (_ pixelSize: CGFloat) async -> LoadedImage?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var loaded: Loaded?
    /// The cache wipe this view last started over for. Cancelling cannot do this job: the wipe has
    /// cancelled the load already, and only another task id makes SwiftUI start a new one.
    @State private var wipeGeneration: UInt64 = 0

    private struct Key: Equatable {
        let subject: Subject
        let pixelSize: CGFloat
    }

    private struct TaskID: Equatable {
        let key: Key
        let wipeGeneration: UInt64
    }

    private struct Loaded {
        let key: Key
        let image: Image
    }

    var body: some View {
        let key = key
        ZStack {
            if let image = loadedImage ?? inMemory(key.pixelSize).map({ Image(nsImage: $0.nsImage) }) {
                content(image)
            } else {
                placeholder()
            }
        }
        .task(id: TaskID(key: key, wipeGeneration: wipeGeneration)) {
            if loaded?.key != key { loaded = nil }
            guard let image = await load(key.pixelSize), !Task.isCancelled else { return }
            loaded = Loaded(key: key, image: Image(nsImage: image.nsImage))
        }
        // A wipe cancels the loads that are running. One that this view still waits for starts over;
        // a picture that is already drawn stays.
        .onChange(of: wipeSignal.generation) { _, generation in
            if loadedImage == nil { wipeGeneration = generation }
        }
    }

    private var key: Key {
        Key(subject: subject, pixelSize: DownsampledImageSizing.requestedPixelSize(maxPixelSize))
    }

    private var loadedImage: Image? {
        loaded?.key == key ? loaded?.image : nil
    }
}

/// A picture the app fetches from the web itself: a result of the group image search. Profile pictures
/// go through MDK (`ProfilePictureImage`).
struct DownsampledAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let maxPixelSize: CGFloat
    var loader: RemoteImageLoader = .shared
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    var body: some View {
        DownsampledImage(
            subject: url,
            maxPixelSize: maxPixelSize,
            wipeSignal: loader.wipeSignal,
            inMemory: { pixelSize in url.flatMap { loader.decodedImage(for: $0, maxPixelSize: pixelSize) } },
            load: { pixelSize in
                guard let url else { return nil }
                return await loader.image(for: url, maxPixelSize: pixelSize)
            },
            content: content,
            placeholder: placeholder
        )
    }
}

/// A picture whose bytes are already here, such as a decrypted attachment. `NSImage(data:)` in a `body`
/// would decode it in full, on the main thread, each time the view is evaluated.
struct DownsampledDataImage<Content: View, Placeholder: View>: View {
    let payload: DownloadedMediaPayload
    let maxPixelSize: CGFloat
    var loader: RemoteImageLoader = .shared
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    var body: some View {
        DownsampledImage(
            subject: payload.id,
            maxPixelSize: maxPixelSize,
            wipeSignal: loader.wipeSignal,
            inMemory: { loader.decodedImage(forLocalImageID: payload.id, maxPixelSize: $0) },
            load: { await loader.image(for: payload, maxPixelSize: $0) },
            content: content,
            placeholder: placeholder
        )
    }
}

#Preview("A picture, and one that cannot be decoded") {
    let marmot = DownloadedMediaPayload(id: "marmot", data: NSDataAsset(name: "BuiltinEmojiMarmot")?.data ?? Data())
    let broken = DownloadedMediaPayload(id: "broken", data: Data([0]))
    HStack {
        ForEach([marmot, broken], id: \.id) { payload in
            DownsampledDataImage(payload: payload, maxPixelSize: 96) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "photo")
            }
            .frame(width: 48, height: 48)
        }
    }
    .padding()
}
