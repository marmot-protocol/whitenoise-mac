import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Images draw inside their bubble's media shell (M-197) — with a reply, the quote on top and the
/// media under it — rather than as a detached card. Rasterized, since the test host builds no
/// accessibility tree.
///
/// `.serialized` and `@MainActor` because rasterizing switches `NSAppearance`, which off the main
/// thread takes the test host down.
@Suite(.serialized) @MainActor struct ReplyMediaBubbleRenderTests {
    @Test func photosFormTheAlbumAndGIFsVoiceNotesAndFilesTheirOwnRows() {
        func attachment(_ id: String, _ mediaType: String, _ fileName: String) -> MessageMediaAttachment {
            MessageMediaAttachment(
                id: id, reference: mediaAttachmentReference(mediaType: mediaType, fileName: fileName))
        }
        let media = MessageBubbleMedia([
            attachment("photo", "image/png", "photo.png"),
            attachment("gif", "image/gif", "loop.gif"),
            attachment("video", "video/mp4", "clip.mp4"),
            attachment("doc", "application/pdf", "notes.pdf"),
            attachment("voice", "audio/mp4", "voice.m4a"),
        ])

        #expect(media.album.map(\.id) == ["photo", "video"])
        #expect(media.inline.map(\.id) == ["gif", "doc", "voice"])
        #expect(media.fillsShell)
        #expect(media.shellWidth == MessageVisualMediaGrid.width)
        // A voice-only shell keeps the compact player's width.
        let voiceOnly = MessageBubbleMedia([attachment("voice", "audio/mp4", "voice.m4a")])
        #expect(voiceOnly.shellWidth == 260 - 2 * MessageReplyMediaLayout.outerInset)
        #expect(MessageBubbleMedia([]).shellWidth == nil)
    }

    @Test(arguments: ["loop.gif": "image/gif", "notes.pdf": "application/pdf", "voice.m4a": "audio/mp4"])
    func aLonePhotoIsAsWideAsTheRowsUnderIt(fileName: String, mediaType: String) {
        // The fixture photo is 120 × 80, so alone it is narrower than the album.
        let photo = MessageMediaAttachment(
            id: "photo", reference: mediaAttachmentReference(mediaType: "image/png", fileName: "photo.png"))
        let other = MessageMediaAttachment(
            id: "other", reference: mediaAttachmentReference(mediaType: mediaType, fileName: fileName))

        for attachments in [[photo], [photo, other]] {
            let media = MessageBubbleMedia(attachments)
            let album = MessageVisualMediaGrid.layout(for: media.album, fillsShell: media.albumFillsShell)
            #expect(album.size.width == media.shellWidth)
        }
        #expect(MessageBubbleMedia([photo, other]).shellWidth == MessageVisualMediaGrid.width)
    }

    @Test(arguments: [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua])
    func aReplyWithAnImageWrapsTheImageInItsBubble(appearance: NSAppearance.Name) throws {
        let rep = try Self.rasterize(Self.row(Self.message(reply: true)), in: appearance)
        let swatch = try Self.rasterize(
            Rectangle().fill(MessageBubblePolarity.sent.fill).frame(width: 8, height: 8),
            in: appearance
        )
        let fill = try #require(swatch.colorAt(x: 8, y: 8)?.usingColorSpace(.sRGB))

        // The outgoing bubble's trailing edge sits at the row's trailing padding, less the column
        // kept free for the selection mark; this column is inside the bubble's inset strip, beside
        // the media. Detached, the media card fills it with its own pixels and the bubble's fill
        // covers only the short quote.
        let column = Self.bubbleInsetColumn
        let run = Self.longestRun(of: fill, inColumn: column, of: rep)
        let gridHeight = MessageVisualMediaGrid.layout(for: Self.message(reply: true).contentMediaAttachments)
            .size.height

        #expect(CGFloat(run) > gridHeight * Self.scale)
    }

    @Test func aPlainImageSitsInItsOwnBubbleToo() throws {
        let message = Self.message(reply: false)
        let rep = try Self.rasterize(Self.row(message), in: .aqua)
        let photo = MessageVisualMediaGrid.layout(for: message.contentMediaAttachments).size
        // M-197 gives a photo a 6 pt inset on all four sides. Three points from its
        // trailing edge, the bubble's continuous corners shorten the visible run at both ends.
        let rim: CGFloat = 6
        let reference = try Self.rasterize(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(MessageBubblePolarity.sent.fill)
                .frame(width: photo.width + 2 * rim, height: photo.height + 2 * rim)
                .background(WNColor.backgroundPrimary),
            in: .aqua
        )
        let fill = try #require(
            reference.colorAt(x: reference.pixelsWide / 2, y: reference.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        let columnFromEdge = Int(rim / 2 * Self.scale)
        let expected = Self.longestRun(of: fill, inColumn: reference.pixelsWide - columnFromEdge, of: reference)
        try #require(expected > 0)
        let actual = Self.longestRun(of: fill, inColumn: Self.bubbleInsetColumn, of: rep)
        #expect(abs(actual - expected) <= 1)
    }

    // MARK: - Helpers

    private static let scale: CGFloat = 2
    private static let rowWidth = TranscriptPerformanceRows.width
    private static let rowPadding = TranscriptPerformanceRows.horizontalPadding
    /// A pixel column inside an outgoing bubble's inset strip, beside its media.
    private static let bubbleInsetColumn = Int(
        (rowWidth - rowPadding - MessageSelectionMark.contentClearance(isSelecting: false) - MessageReplyMediaLayout
            .outerInset / 2)
            * scale)

    private static func message(reply: Bool) -> MessageItem {
        MessageItem(
            id: "reply-with-image",
            senderName: "Me",
            body: "",
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: true,
            replyContext: reply
                ? MessageReplyContext(targetMessageId: "parent", senderName: "Alice", body: "Hi")
                : nil,
            mediaAttachments: [
                MessageMediaAttachment(
                    id: "image",
                    reference: mediaAttachmentReference(mediaType: "image/png", fileName: "photo.png")
                )
            ]
        )
    }

    private static func row(_ message: MessageItem) -> some View {
        TranscriptPerformanceRows(messages: [message])
            .background(WNColor.backgroundPrimary)
            .environment(WorkspaceState.preview())
    }

    /// The longest vertical run of pixels within a hair of `color` in one pixel column.
    private static func longestRun(of color: NSColor, inColumn x: Int, of rep: NSBitmapImageRep) -> Int {
        var longest = 0
        var current = 0
        for y in 0..<rep.pixelsHigh {
            guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let matches =
                abs(pixel.redComponent - color.redComponent) < 0.02
                && abs(pixel.greenComponent - color.greenComponent) < 0.02
                && abs(pixel.blueComponent - color.blueComponent) < 0.02
            current = matches ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    private static func rasterize(_ view: some View, in appearance: NSAppearance.Name) throws -> NSBitmapImageRep {
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = scale

        var image: NSImage?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            image = renderer.nsImage
        }
        let tiff = try #require(image?.tiffRepresentation)
        return try #require(NSBitmapImageRep(data: tiff))
    }
}
