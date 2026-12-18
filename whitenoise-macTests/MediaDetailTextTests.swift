//
//  MediaDetailTextTests.swift
//  whitenoise-macTests
//

import Foundation
import Testing

@testable import whitenoise_mac

struct MediaDetailTextTests {
    private func download(fileName: String, mediaType: String) -> MessageMediaDownload {
        MessageMediaDownload(
            data: Data(count: 2048),
            fileName: fileName,
            mediaType: mediaType,
            sizeBytes: 2048,
            payloadId: "detail"
        )
    }

    @Test func documentDetailNamesTheExtensionNotTheMIMEType() {
        let detail = download(fileName: "report.pdf", mediaType: "application/pdf")
            .detailText(fallbackMediaType: "application/octet-stream", fallbackFileName: "report.pdf")

        #expect(detail.hasPrefix("PDF • "))
        #expect(!detail.contains("application/pdf"))
    }

    @Test func blankMediaTypeUsesTheFallbackMIMEType() {
        let detail = download(fileName: "notes", mediaType: "  ")
            .detailText(fallbackMediaType: "application/pdf", fallbackFileName: "notes")

        #expect(detail.hasPrefix("PDF • "))
    }

    @Test func blankFileNameUsesTheFallbackFileName() {
        // The card's title falls back to the attachment's name; the label must read the same file.
        let detail = download(fileName: " ", mediaType: "application/x-wn-unknown")
            .detailText(fallbackMediaType: "application/octet-stream", fallbackFileName: "report.xyz")

        #expect(detail.hasPrefix("XYZ • "))
    }

    @Test func kindLabelUsesTheTypesExtensionOnlyForANameWithout() {
        #expect(AttachmentContentType.kindLabel(mediaType: "image/png", fileName: "x") == "PNG")
    }

    @Test func kindLabelPrefersTheNamesExtensionWhenItRefinesTheType() {
        #expect(AttachmentContentType.kindLabel(mediaType: "text/plain", fileName: "main.swift") == "SWIFT")
        #expect(AttachmentContentType.kindLabel(mediaType: "text/plain", fileName: "notes.md") == "MD")
        #expect(AttachmentContentType.kindLabel(mediaType: "image/jpeg", fileName: "photo.jpg") == "JPG")
        #expect(
            AttachmentContentType.kindLabel(mediaType: "application/octet-stream", fileName: "report.pdf") == "PDF")
    }

    @Test func kindLabelNamesTheExtensionWhenTheNameContradictsTheType() {
        // macOS opens a file by its extension, whatever type the sender declared, so the card
        // says what will open: `Invoice.terminal` sent as `application/pdf` is not a PDF.
        #expect(AttachmentContentType.kindLabel(mediaType: "application/pdf", fileName: "report.txt") == "TXT")
        #expect(AttachmentContentType.kindLabel(mediaType: "application/pdf", fileName: "x.bin") == "BIN")
        #expect(AttachmentContentType.kindLabel(mediaType: "image/png", fileName: "photo.jpg") == "JPG")
        #expect(
            AttachmentContentType.kindLabel(mediaType: "application/pdf", fileName: "Invoice.terminal") == "TERMINAL")
    }

    @Test func kindLabelFallsBackToTheFileExtension() {
        #expect(
            AttachmentContentType.kindLabel(mediaType: "application/x-wn-unknown", fileName: "archive.tar.zst")
                == "ZST")
    }

    @Test func octetStreamNamesTheFilesOwnExtension() {
        // The type most senders use for a file they cannot classify.
        #expect(
            AttachmentContentType.kindLabel(mediaType: "application/octet-stream", fileName: "design.sketch")
                == "SKETCH")
    }

    @Test func downloadingCardNamesTheKindNotTheMIMEType() {
        // The still-downloading card reads its detail straight from the attachment, before any
        // download exists; it must say what the loaded card will, never the raw MIME type.
        let attachment = MessageMediaAttachment(
            id: "loading",
            reference: mediaAttachmentReference(mediaType: "application/octet-stream", fileName: "x.sketch")
        )
        let loadingDetail = AttachmentContentType.kindLabel(
            mediaType: attachment.mediaType,
            fileName: attachment.fileName
        )
        let loadedDetail = download(fileName: "x.sketch", mediaType: "application/octet-stream")
            .detailText(fallbackMediaType: attachment.mediaType, fallbackFileName: attachment.fileName)

        #expect(loadingDetail == "SKETCH")
        #expect(loadedDetail.hasPrefix(loadingDetail + " • "))
    }

    @Test func mimeTypeWithParametersFallsBackToTheFileExtension() {
        #expect(AttachmentContentType.kindLabel(mediaType: "text/plain; charset=utf-8", fileName: "log.txt") == "TXT")
    }

    @Test func overlongExtensionReadsAsTheGenericFileWord() {
        #expect(
            AttachmentContentType.kindLabel(mediaType: "", fileName: "backup.verylongcustomextension")
                == L10n.string("File"))
        #expect(AttachmentContentType.kindLabel(mediaType: "", fileName: "save.wnabcdef") == "WNABCDEF")
    }

    @Test func kindLabelFallsBackToTheGenericFileWordLast() {
        #expect(
            AttachmentContentType.kindLabel(mediaType: "application/x-wn-unknown", fileName: "README")
                == L10n.string("File"))
    }

    @Test func blankTypeAndNameNeverStartWithTheSeparator() {
        let detail = download(fileName: "", mediaType: "")
            .detailText(fallbackMediaType: " ", fallbackFileName: "")

        #expect(detail.hasPrefix(L10n.string("File") + " • "))
    }
}
