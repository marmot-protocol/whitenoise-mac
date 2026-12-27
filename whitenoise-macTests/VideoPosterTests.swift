import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The first frame a video shows before it plays.
@MainActor
struct VideoPosterTests {
    private let loader = RemoteImageLoader()
    private let side: CGFloat = 40
    /// Without a byte of video, so its poster can only come from the cache.
    private let videoWithoutBytes = MessageMediaDownload(
        data: Data(), fileName: "clip.mp4", mediaType: "video/mp4", sizeBytes: 0)

    /// Leaves a still that a drawing can be recognised by in the loader's cache.
    private func keepStill(id: String, maxPixelSize: CGFloat) async throws {
        let png = try #require(DrawnPixels.fixturePNG())
        let frame = try #require(NSBitmapImageRep(data: png)?.cgImage)
        _ = await loader.image(forLocalImageID: id, maxPixelSize: maxPixelSize) { frame }
    }

    private func poster(for video: MessageMediaDownload) -> HostedViewWindow {
        HostedViewWindow(
            MessageVideoPoster(
                download: video,
                attachment: MessageMediaAttachment(
                    id: "clip", reference: mediaAttachmentReference(mediaType: "video/mp4", fileName: "clip.mp4")),
                size: CGSize(width: side, height: side), loader: loader
            )
            .environment(\.displayScale, 2)
            .frame(width: side, height: side),
            size: CGSize(width: 60, height: 60))
    }

    /// A transcript row that scrolls back is built anew. It used to write the whole video to disk
    /// again to read its first frame, and showed a grey box meanwhile.
    @Test func aPosterSeenBeforeIsNotReadFromTheVideoAgain() async throws {
        let video = videoWithoutBytes
        try await keepStill(id: video.payload.id, maxPixelSize: side * 2 * mediaThumbnailOversample)

        let row = poster(for: video)
        defer { row.close() }

        #expect(await row.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
    }

    /// Removing an account wipes the decoded pictures and ends every load that is still running, also
    /// for the account that stays.
    @Test func aPosterTriesAgainAfterAWipeEndedItsLoad() async throws {
        let video = videoWithoutBytes
        let row = poster(for: video)
        defer { row.close() }
        let empty = try #require(await row.steadyDrawing())
        try #require(DrawnPixels.fixturePixels(in: empty) == 0)

        try await keepStill(id: video.payload.id, maxPixelSize: side * 2 * mediaThumbnailOversample)
        loader.wipeSignal.recordWipe()

        #expect(await row.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
    }

    /// A Shared Media tile that scrolled back read the whole video from MarmotKit before it looked
    /// for its still.
    @Test func aSharedMediaTileSeenBeforeReadsNothingFromMarmotKitAgain() async throws {
        try await keepStill(id: "retained:clip", maxPixelSize: side * 2 * 1.5)
        let runtime = FakeMarmotRuntime(accounts: [])
        let reads = AtomicCounter()
        runtime.attachmentAssetReadHook = { _ in reads.increment() }
        let bytes = Data("clip".utf8)
        runtime.attachmentBytesByReference["clip"] = bytes
        runtime.attachmentLocalAssetResults = [.init(reference: "clip", byteCount: UInt64(bytes.count))]
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [
                    AttachmentEntryFfi(
                        messageIdHex: "message", sourceMessageIdHex: "message", sender: "alice", timelineAt: 1,
                        receivedAt: 1, sourceEpoch: 1, category: .video, role: .shared,
                        attachment: .accepted(
                            attachmentIndex: 0,
                            reference: mediaAttachmentReference(mediaType: "video/mp4", fileName: "clip.mp4")))
                ],
                version: AttachmentHistoryVersion(noPointer: .init()), nextCursor: nil, hasMore: false))
        let library = AttachmentViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await library.refreshHistory()
        defer { library.stopTransferObservation() }
        let item = try #require(library.items.first)

        let tile = HostedViewWindow(
            RetainedMediaTile(item: item, model: library, sideLength: side, loader: loader) { _ in }
                .environment(\.displayScale, 2),
            size: CGSize(width: 60, height: 60))
        defer { tile.close() }

        #expect(await tile.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(reads.value == 0)
    }

    @Test func aPosterIsReadOncePerSizeAndWipedWithTheOtherPictures() async throws {
        let png = try #require(DrawnPixels.fixturePNG())
        let frame = try #require(NSBitmapImageRep(data: png)?.cgImage)
        let reads = AtomicCounter()
        func poster(_ size: CGFloat) async -> LoadedImage? {
            await loader.image(forLocalImageID: "clip", maxPixelSize: size) {
                reads.increment()
                return frame
            }
        }
        #expect(await poster(32) != nil)
        #expect(await poster(32) != nil)
        #expect(reads.value == 1)
        #expect(await poster(64) != nil)
        #expect(reads.value == 2)

        loader.clearLocalCache()
        #expect(loader.decodedImage(forLocalImageID: "clip", maxPixelSize: 32) == nil)
    }
}
