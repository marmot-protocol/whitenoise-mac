import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// What the views that decode pictures off the main thread draw, from their first frame on.
@MainActor
struct DownsampledImageViewTests {
    /// Rows are made anew each time they scroll back into view. A picture that is still decoded must
    /// not give way to its placeholder first, or every avatar and photo flickers. The load finds nothing
    /// here: on some systems it is through before the first frame.
    @Test func aPictureStillInMemoryIsInTheFirstFrame() async throws {
        let loader = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let payload = DownloadedMediaPayload(id: "photo", data: try #require(DrawnPixels.fixturePNG(side: 40)))
        let photo = try #require(await loader.image(for: payload, maxPixelSize: 40))
        let view = DownsampledImage(
            subject: payload.id, maxPixelSize: 40, wipeSignal: loader.wipeSignal, inMemory: { _ in photo },
            load: { _ in nil }, content: { $0.resizable() }, placeholder: { Color.gray })

        let host = HostedViewWindow(view.frame(width: 40, height: 40), size: CGSize(width: 40, height: 40))
        defer { host.close() }

        #expect(DrawnPixels.fixturePixels(in: try #require(host.snapshot())) > 0)
    }

    /// SwiftUI keeps a view's state when it gets something else to show, and draws it before its task
    /// starts over: the header of the next chat once showed the picture of the last one.
    @Test func aPictureIsNotDrawnForTheNextOneToShow() async throws {
        let loader = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let photo = DownloadedMediaPayload(id: "photo", data: try #require(DrawnPixels.fixturePNG(side: 40)))
        let undecodable = DownloadedMediaPayload(id: "broken", data: Data([0]))
        let shown = Shown(payload: photo)
        let host = HostedViewWindow(ShownPicture(shown: shown, loader: loader), size: CGSize(width: 40, height: 40))
        defer { host.close() }
        try #require(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)

        shown.payload = undecodable

        #expect(DrawnPixels.fixturePixels(in: try #require(host.snapshot())) == 0)
    }

    /// Stretched from the size it was first decoded for, it would be blurry.
    @Test func aPictureThatGetsLargerIsDecodedAgain() async throws {
        let loader = RemoteImageLoader(transport: RemoteMediaFakeHarness().transport)
        let photo = DownloadedMediaPayload(id: "photo", data: try #require(DrawnPixels.fixturePNG(side: 40)))
        let shown = Shown(payload: photo, maxPixelSize: 10)
        let host = HostedViewWindow(ShownPicture(shown: shown, loader: loader), size: CGSize(width: 40, height: 40))
        defer { host.close() }
        try #require(await host.settle { loader.decodedImage(forLocalImageID: "photo", maxPixelSize: 10) != nil })

        shown.maxPixelSize = 40

        #expect(await host.settle { loader.decodedImage(forLocalImageID: "photo", maxPixelSize: 40) != nil })
    }

    @Observable
    final class Shown {
        var payload: DownloadedMediaPayload
        var maxPixelSize: CGFloat

        init(payload: DownloadedMediaPayload, maxPixelSize: CGFloat = 40) {
            self.payload = payload
            self.maxPixelSize = maxPixelSize
        }
    }

    struct ShownPicture: View {
        let shown: Shown
        let loader: RemoteImageLoader

        var body: some View {
            DownsampledImageViewTests.picture(shown.payload, maxPixelSize: shown.maxPixelSize, loader: loader)
        }
    }

    static func picture(
        _ payload: DownloadedMediaPayload, maxPixelSize: CGFloat = 40, loader: RemoteImageLoader
    ) -> some View {
        DownsampledDataImage(payload: payload, maxPixelSize: maxPixelSize, loader: loader) { image in
            image.resizable()
        } placeholder: {
            Color.gray
        }
        .frame(width: 40, height: 40)
    }
}
