import AppKit
import ImageIO
import MarmotKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import whitenoise_mac

/// A sender chooses an attachment's bytes, declared type and file name, and nothing checks one
/// against another before the app hands them to the system. These pin what each surface lets
/// through: which parser decodes, what downloads on its own, what a file card claims, and what
/// opening or saving a file leaves on disk.
@Suite struct UntrustedAttachmentContentTests {
    // MARK: - Fixtures

    private static func encodedImage(_ type: UTType, width: Int = 4, height: Int = 4) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    // MARK: - Which parser peer bytes reach

    @Test func imageSignaturesNameOnlyTheFormatsTheAppShows() throws {
        #expect(MediaContentSniffer.imageFormat(of: try Self.encodedImage(.png)) == .png)
        #expect(MediaContentSniffer.imageFormat(of: try Self.encodedImage(.jpeg)) == .jpeg)
        #expect(MediaContentSniffer.imageFormat(of: try Self.encodedImage(.gif)) == .gif)
        #expect(MediaContentSniffer.imageFormat(of: try Self.encodedImage(.heic)) == .heif)
        #expect(MediaContentSniffer.imageFormat(of: Data("RIFF\0\0\0\0WEBPVP8 ".utf8)) == .webp)
        #expect(MediaContentSniffer.imageFormat(of: Data("\0\0\0\u{1C}ftypavif".utf8)) == .avif)

        // ImageIO decodes all of these, and none of them is a format a chat image arrives in.
        #expect(MediaContentSniffer.imageFormat(of: try Self.encodedImage(.tiff)) == nil)
        #expect(MediaContentSniffer.imageFormat(of: try Self.encodedImage(.bmp)) == nil)
        #expect(MediaContentSniffer.imageFormat(of: Data("8BPS\0\u{1}".utf8)) == nil)  // PSD
        #expect(MediaContentSniffer.imageFormat(of: Data([0x76, 0x2F, 0x31, 0x01])) == nil)  // OpenEXR
        #expect(MediaContentSniffer.imageFormat(of: Data()) == nil)
    }

    @Test func anImageSourceIsMadeOnlyForAnAllowedFormat() throws {
        #expect(MediaContentSniffer.imageSource(for: try Self.encodedImage(.png)) != nil)
        #expect(MediaContentSniffer.imageSource(for: try Self.encodedImage(.tiff)) == nil)
        // A PNG signature in front of TIFF bytes steers ImageIO to the PNG decoder, never to the
        // TIFF one the rest of the bytes belong to, and the PNG decoder makes nothing of them.
        let forged = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + (try Self.encodedImage(.tiff))
        if let source = MediaContentSniffer.imageSource(for: forged) {
            #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
            #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) == nil)
        }
    }

    @MainActor
    @Test func aTIFFDeclaredAsJPEGDoesNotDecodeInTheTranscript() async throws {
        let loader = RemoteImageLoader()
        let png = try Self.encodedImage(.png)
        let tiff = try Self.encodedImage(.tiff)
        #expect(await loader.image(for: png, cacheKey: "untrusted-png", maxPixelSize: 64) != nil)
        #expect(await loader.image(for: tiff, cacheKey: "untrusted-tiff", maxPixelSize: 64) == nil)
    }

    @Test func audioAndVideoSignaturesNameOnlyTheContainersTheAppPlays() {
        #expect(MediaContentSniffer.audioVisualFormat(of: Data("\0\0\0\u{18}ftypmp42".utf8)) == .isoBaseMedia)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data("\0\0\0\u{8}wide".utf8)) == .quickTime)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data("RIFF\0\0\0\0WAVEfmt ".utf8)) == .wave)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data("ID3\u{4}\0".utf8)) == .mp3)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data([0xFF, 0xFB, 0x90, 0x00])) == .mp3)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data([0xFF, 0xF1, 0x50, 0x80])) == .adtsAAC)

        #expect(MediaContentSniffer.audioVisualFormat(of: Data("OggS\0\u{2}".utf8)) == nil)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data([0x1A, 0x45, 0xDF, 0xA3, 0, 0])) == nil)  // Matroska
        #expect(MediaContentSniffer.audioVisualFormat(of: Data("%PDF-1.7".utf8)) == nil)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data([0xFF])) == nil)
        // An image in an ISO box (HEIC, AVIF) is not audio or video, whatever it is labelled.
        #expect(MediaContentSniffer.audioVisualFormat(of: Data("\0\0\0\u{18}ftypheic".utf8)) == nil)
        #expect(MediaContentSniffer.audioVisualFormat(of: Data("\0\0\0\u{1C}ftypavif".utf8)) == nil)
    }

    @Test func aVoiceNoteThatIsNotAudioKeepsTheFlatWaveform() {
        let metadata = MediaWaveformAnalyzer.metadata(from: Data("%PDF-1.7 not audio".utf8), mediaType: "audio/mp4")
        #expect(metadata.durationSeconds == nil)
    }

    // MARK: - What downloads on its own

    @Test func aPendingInvitationNeverDownloadsOnItsOwn() {
        let policy = MediaAutoDownloadPolicy(isPendingInvitation: true)
        #expect(!policy.allowsAutomaticDownload(senderAccountIdHex: "aa", isOutgoing: false))
        #expect(!policy.allowsAutomaticDownload(senderAccountIdHex: "aa", isOutgoing: true))
    }

    @Test func aBlockedSendersMediaWaitsForAClickAndEveryoneElsesLoads() {
        let policy = MediaAutoDownloadPolicy(blockedAccountIDs: ["blocked"])
        #expect(!policy.allowsAutomaticDownload(senderAccountIdHex: "BLOCKED", isOutgoing: false))
        #expect(policy.allowsAutomaticDownload(senderAccountIdHex: "friend", isOutgoing: false))
        #expect(
            MediaAutoDownloadPolicy.unrestricted.allowsAutomaticDownload(senderAccountIdHex: "x", isOutgoing: false))
    }

    @Test func untilTheBlockListLoadsEveryoneElsesMediaWaits() {
        // Not loaded yet is not "nobody is blocked": the person may be, and a fetch cannot be undone.
        let policy = MediaAutoDownloadPolicy(isBlockListKnown: false)
        #expect(!policy.allowsAutomaticDownload(senderAccountIdHex: "friend", isOutgoing: false))
        #expect(policy.allowsAutomaticDownload(senderAccountIdHex: "me", isOutgoing: true))
    }

    @Test func anInvitationShowsNoLinkPreviewsUntilAccepted() {
        // A preview fetches the page (or a Nostr event from relays) the sender chose, so Show Link
        // Previews is consent for accepted chats only.
        let message = MessageItem(
            id: "m", groupIdHex: "invite", senderAccountIdHex: "inviter", senderName: "Inviter",
            body: "https://example.com", sentAt: Date(timeIntervalSince1970: 0), timelineAt: 0, isOutgoing: false)
        #expect(!MediaAutoDownloadPolicy(isPendingInvitation: true).showsPreviews(for: message, whenEnabled: true))
        #expect(MediaAutoDownloadPolicy.unrestricted.showsPreviews(for: message, whenEnabled: true))
        #expect(!MediaAutoDownloadPolicy.unrestricted.showsPreviews(for: message, whenEnabled: false))
    }

    @MainActor
    @Test func aWaitingTileDownloadsOnClickAndAFailedOneStillRetries() {
        #expect(
            MessageVisualMediaTileInteraction.tapAction(
                downloadState: .idle, attachmentKind: .video, requiresManualDownload: true) == .startDownload)
        #expect(
            MessageVisualMediaTileInteraction.tapAction(
                downloadState: .idle, attachmentKind: .image, requiresManualDownload: true) == .startDownload)
        #expect(
            MessageVisualMediaTileInteraction.tapAction(
                downloadState: .failed("x"), attachmentKind: .image, requiresManualDownload: true) == .retryDownload)
        #expect(
            MessageVisualMediaTileInteraction.accessibilityLabel(for: .startDownload) == L10n.string("Download"))
    }

    // MARK: - What a file card claims, and what opening it does

    /// The kind label itself is owned by `MediaDetailTextTests`; this pins the icon that goes with it.
    @Test func theCardIconFollowsTheExtensionAndWarnsOnARiskyOne() {
        #expect(AttachmentContentType.resolve(mediaType: "application/pdf", fileName: "Invoice.command") != .pdf)
        #expect(
            AttachmentFileSymbol.name(mediaType: "application/pdf", fileName: "Invoice.command")
                == "exclamationmark.triangle")
        #expect(AttachmentFileSymbol.name(mediaType: "application/pdf", fileName: "report.pdf") == "doc.richtext")
    }

    @Test func filesThatRunCodeAskBeforeOpening() {
        for name in [
            "Invoice.terminal", "run.command", "a.sh", "a.py", "a.scpt", "a.workflow", "a.pkg", "a.dmg",
            "a.webloc", "a.inetloc", "a.fileloc", "a.html", "a.svg", "a.jar", "a.mobileconfig", "a.shortcut",
            "a.exe", "a.apk",
        ] {
            guard case .mayRunCode = AttachmentOpenSafety.assess(declaredMediaType: "application/pdf", fileName: name)
            else {
                Issue.record("\(name) should ask before opening")
                continue
            }
        }
        #expect(
            AttachmentOpenSafety.assess(declaredMediaType: "application/pdf", fileName: "Invoice.terminal")
                == .mayRunCode(actualKind: "TERMINAL"))
    }

    @Test func aFileThatIsNotTheDeclaredKindAsksAndAMatchingOneOpens() {
        #expect(
            AttachmentOpenSafety.assess(declaredMediaType: "application/pdf", fileName: "x.zip")
                == .typeMismatch(declaredKind: "PDF", actualKind: "ZIP"))
        #expect(AttachmentOpenSafety.assess(declaredMediaType: "application/pdf", fileName: "report.pdf") == .none)
        #expect(AttachmentOpenSafety.assess(declaredMediaType: "image/jpeg", fileName: "photo.png") == .none)
        #expect(AttachmentOpenSafety.assess(declaredMediaType: "text/plain", fileName: "main.swift") == .none)
        #expect(
            AttachmentOpenSafety.assess(declaredMediaType: "application/octet-stream", fileName: "data.zip") == .none)
        #expect(AttachmentOpenSafety.assess(declaredMediaType: "application/pdf", fileName: "noextension") == .none)
    }

    // MARK: MDK's verdict decides when it has one

    private static func verdict(
        _ kind: AttachmentKindFfi,
        declared: String,
        match: AttachmentDeclaredMatchFfi = .matches,
        openClass: AttachmentOpenClassFfi,
        fileName: String
    ) -> AttachmentVerificationFfi {
        AttachmentVerificationFfi(
            kind: kind, declaredMediaType: declared, declaredMatch: match, openClass: openClass, fileName: fileName)
    }

    @Test func mdkSaysWhatRunsCodeEvenWhenTheLocalListWouldNot() {
        // A name no local list knows, but MDK judged it something that runs.
        #expect(!AttachmentOpenSafety.isHazardous(fileName: "notes.wnx"))
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(.zip, declared: "text/plain", openClass: .runsCode, fileName: "notes.wnx"))
                == .mayRunCode(actualKind: "WNX"))
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(
                    .plainText, declared: "application/pdf", match: .differs, openClass: .runsCode,
                    fileName: "Invoice.terminal"))
                == .mayRunCode(actualKind: "TERMINAL"))
    }

    @Test func anArchiveAlwaysAsksBecauseNothingVouchesForItsContents() {
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(.zip, declared: "application/zip", openClass: .archive, fileName: "photos.zip"))
                == .archive(actualKind: "ZIP"))
        // An archive declared as something else is still named as the archive it is.
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(
                    .zip, declared: "application/pdf", match: .differs, openClass: .archive,
                    fileName: "Invoice.zip"))
                == .archive(actualKind: "ZIP"))
    }

    @Test func aVerifiedDocumentAsksOnlyWhenItIsNotWhatTheSenderSaid() {
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(.pdf, declared: "application/pdf", openClass: .document, fileName: "report.pdf"))
                == .none)
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(.pdf, declared: "image/png", match: .differs, openClass: .document, fileName: "scan.pdf"))
                == .typeMismatch(declaredKind: "PNG", actualKind: "PDF"))
        // Bytes MDK does not recognize, under a name that runs nothing, open as before.
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(
                    .unknown, declared: "application/x-foo", match: .unrecognized, openClass: .document,
                    fileName: "data.foo"))
                == .none)
        #expect(
            AttachmentOpenSafety.assess(
                Self.verdict(.png, declared: "image/png", openClass: .media, fileName: "photo.png")) == .none)
    }

    @Test func theOpenRiskUsesTheVerdictAndFallsBackToTheNameWithoutOne() {
        let url = URL(fileURLWithPath: "/tmp/handoff/Invoice.zip")
        #expect(
            MessageDocumentAttachmentRow.openRisk(
                verification: Self.verdict(
                    .zip, declared: "application/zip", openClass: .archive, fileName: "Invoice.zip"),
                declaredMediaType: "application/zip", fileURL: url)
                == .archive(actualKind: "ZIP"))
        #expect(
            MessageDocumentAttachmentRow.openRisk(
                verification: nil, declaredMediaType: "application/pdf", fileURL: url)
                == .typeMismatch(declaredKind: "PDF", actualKind: "ZIP"))
    }

    @Test func anExtensionThatRunsCodeStillAsksWhenMDKCalledTheBytesHarmless() {
        // macOS opens by the name on disk; a verdict for other bytes cannot vouch for it.
        let url = URL(fileURLWithPath: "/tmp/handoff/Invoice.command")
        #expect(
            MessageDocumentAttachmentRow.openRisk(
                verification: Self.verdict(
                    .pdf, declared: "application/pdf", openClass: .document, fileName: "Invoice.pdf"),
                declaredMediaType: "application/pdf", fileURL: url)
                == .mayRunCode(actualKind: "COMMAND"))
    }

    @Test func theCardIconFollowsMDKsOpenClass() {
        #expect(
            AttachmentFileSymbol.name(mediaType: "text/plain", fileName: "notes.docm", openClass: .runsCode)
                == "exclamationmark.triangle")
        #expect(
            AttachmentFileSymbol.name(mediaType: "application/x-7z-compressed", fileName: "a.7z", openClass: .archive)
                == "archivebox")
        #expect(
            AttachmentFileSymbol.name(mediaType: "application/pdf", fileName: "report.pdf", openClass: .document)
                == "doc.richtext")
    }

    @Test func aDownloadKeepsMDKsVerdict() {
        let verdict = Self.verdict(.zip, declared: "application/zip", openClass: .archive, fileName: "a.zip")
        let download = MessageMediaDownload(
            payload: DownloadedMediaPayload(id: "p", data: Data()), fileName: "a.zip",
            mediaType: "application/zip", sizeBytes: 0, verification: verdict)
        #expect(download.verification == verdict)
    }

    @Test func archiveWarningNamesTheKind() {
        let pending = PendingRiskyAttachmentOpen(
            fileName: "photos.zip", risk: .archive(actualKind: "ZIP"), open: {}, cancel: {})
        #expect(pending.message.contains("ZIP"))
        #expect(!pending.message.isEmpty)
    }

    @Test func aRightToLeftOverrideCannotDisguiseAFileName() {
        let disguised = "Invoice\u{202E}fdp.terminal"
        let attachment = MessageMediaAttachment(
            id: "a", reference: mediaAttachmentReference(mediaType: "application/pdf", fileName: disguised))
        #expect(attachment.fileName == "Invoicefdp.terminal")
        let download = MessageMediaDownload(
            data: Data(), fileName: disguised, mediaType: "application/pdf", sizeBytes: 0)
        #expect(download.fileName == "Invoicefdp.terminal")
        #expect(MediaFileDownloader.sanitizedFileNameIfUsable(disguised + "\u{0}") == "Invoicefdp.terminal")
        // The card's type label comes from the same cleaned name, not the sender's. (macOS drops a
        // bidi character from a path extension by itself; a control character it keeps.)
        let hiddenCharacter = MessageMediaDownload(
            data: Data(), fileName: "report.p\u{1B}df", mediaType: "application/octet-stream", sizeBytes: 0)
        #expect(hiddenCharacter.detailText(fallbackMediaType: "", fallbackFileName: "").hasPrefix("PDF • "))
    }

    // MARK: - Quarantine

    @Test func aReceivedFileIsQuarantinedAndAnExistingMarkIsKept() throws {
        let folder = try uniqueTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Invoice.command")
        try Data("echo hi".utf8).write(to: file)

        try FileQuarantine.markIfNeeded(file)
        #expect(FileQuarantine.isQuarantined(file))

        var marked = folder.appending(path: "marked.command")
        try Data().write(to: marked)
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Earlier"]
        try marked.setResourceValues(values)
        try FileQuarantine.markIfNeeded(marked)
        let agent =
            try marked.resourceValues(forKeys: [.quarantinePropertiesKey])
            .quarantineProperties?[kLSQuarantineAgentNameKey as String] as? String
        #expect(agent == "Earlier")
    }

    @Test func aFileThatCannotBeQuarantinedIsReportedRatherThanPassedOn() throws {
        // Callers stop on this error: a save reports it, and an open does not happen.
        let folder = try uniqueTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appending(path: "gone.command")
        #expect(throws: (any Error).self) { try FileQuarantine.markIfNeeded(missing) }
    }

    @Test func aDownloadSavedToAFolderIsQuarantined() async throws {
        let folder = try uniqueTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let written = try await MediaDownloadWriter.shared.write(
            Data("echo hi".utf8), fileName: "run.command", into: folder)
        #expect(FileQuarantine.isQuarantined(written))

        let chosen = folder.appending(path: "chosen.command")
        try await MediaDownloadWriter.shared.replace(Data("echo hi".utf8), at: chosen)
        #expect(FileQuarantine.isQuarantined(chosen))
    }
}

/// Web links name their destination on hover; mentions and Nostr references do not.
@Suite @MainActor struct MessageLinkDisclosureTests {
    @Test func aMaskedWebLinkDisclosesItsDestinationOnHover() throws {
        var text = AttributedString("Log in at ")
        var masked = AttributedString("bank.example")
        masked.link = URL(string: "https://evil.example/login")
        text.append(masked)
        var mention = AttributedString(" @Avery")
        mention.link = URL(string: "nostr:npub1qqqq")
        mention[MarkdownMentionAttribute.self] = true
        text.append(mention)

        let regions = MessageLinkRegions()
        let view = Text.markingLinks(text)
            .textRenderer(MessageLinkRegionRecorder(layoutID: "text", regions: regions))
            .font(.system(size: 16))
            .frame(width: 600, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        _ = renderer.nsImage

        let rects = regions.linkRects(layoutID: "text")
        try #require(rects.count == 2)
        let web = rects[0]
        let pill = rects[1]
        #expect(
            regions.disclosedURL(at: CGPoint(x: web.midX, y: web.midY), layoutID: "text")?.absoluteString
                == "https://evil.example/login")
        #expect(regions.disclosedURL(at: CGPoint(x: pill.midX, y: pill.midY), layoutID: "text") == nil)
    }

    @Test func theTooltipShowsALookAlikeHostAsPunycode() throws {
        let url = try #require(URL(string: "https://аpple.com/login"))
        #expect(MessageLinkText.tooltip(for: url) == "https://xn--pple-43d.com/login")
    }

    @Test func aLongAddressKeepsItsWholeHostInTheTooltip() throws {
        // A sender can pad the host so that the domain that matters falls where a long address
        // is cut; only the path may be shortened.
        let host =
            "bank.example." + String(repeating: "a", count: 60) + "." + String(repeating: "b", count: 60) + "."
            + String(repeating: "c", count: 30) + ".evil.example"
        let url = try #require(URL(string: "https://\(host)/" + String(repeating: "x", count: 200)))

        let tooltip = MessageLinkText.tooltip(for: url)

        #expect(tooltip.hasPrefix("https://\(host)/"))
        #expect(tooltip.count < url.absoluteString.count)
    }
}
