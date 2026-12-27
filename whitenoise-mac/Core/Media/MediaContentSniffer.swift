//
//  MediaContentSniffer.swift
//  whitenoise-mac
//
//  Which system parser a peer's bytes may reach. A sender chooses an attachment's declared media
//  type and file name, and MDK does not check either against the bytes; ImageIO and AVFoundation
//  then pick their parser from the bytes themselves. So any `image/*` attachment would reach
//  every format ImageIO knows (RAW, EXR, PSD, JPEG 2000, …) as soon as it scrolled into view.
//  Everything decoded from a peer passes through here first: the bytes' own signature must name
//  a format the app shows, and for images ImageIO must agree once it has looked.
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum MediaContentSniffer {
    /// Peer bytes whose signature names no format the app decodes.
    struct UnsupportedContent: Error {}

    enum ImageFormat: Equatable, Sendable {
        case jpeg, png, gif, webp, heif, avif

        /// Explicit `kCGImageSourceTypeIdentifierHint` passed to ImageIO so it only consults the
        /// parser matching the bytes' own signature rather than probing arbitrary decoders.
        var typeIdentifierHint: String {
            switch self {
            case .jpeg: UTType.jpeg.identifier
            case .png: UTType.png.identifier
            case .gif: UTType.gif.identifier
            case .webp: UTType.webP.identifier
            case .heif: UTType.heic.identifier
            case .avif: "public.avif"
            }
        }

        /// The ImageIO type identifiers that agree with this sniffed signature family.
        var allowedTypeIdentifiers: Set<String> {
            switch self {
            case .jpeg: [UTType.jpeg.identifier]
            case .png: [UTType.png.identifier]
            case .gif: [UTType.gif.identifier]
            case .webp: [UTType.webP.identifier]
            case .heif: [UTType.heic.identifier, UTType.heif.identifier]
            case .avif: ["public.avif"]
            }
        }
    }

    enum AudioVisualFormat: Equatable, Sendable {
        /// ISO base media (MP4, M4A, MOV with an `ftyp` box, 3GP).
        case isoBaseMedia
        /// A classic QuickTime movie, whose first atom is not `ftyp`.
        case quickTime
        case mp3
        case adtsAAC
        case wave
    }

    /// The ImageIO types a peer image may decode as. Each matches one `ImageFormat`.
    static let allowedImageTypeIdentifiers: Set<String> = [
        UTType.jpeg.identifier,
        UTType.png.identifier,
        UTType.gif.identifier,
        UTType.webP.identifier,
        UTType.heic.identifier,
        UTType.heif.identifier,
        "public.avif",
    ]

    private static let heifBrands: Set<String> = [
        "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1",
    ]
    private static let avifBrands: Set<String> = ["avif", "avis"]
    /// Top-level atoms a QuickTime file without `ftyp` may begin with.
    private static let quickTimeLeadingAtoms: Set<String> = ["moov", "mdat", "wide", "free", "skip", "pnot"]

    // MARK: - Images

    /// The image format the bytes' signature names, or nil for anything else.
    static func imageFormat(of data: Data) -> ImageFormat? {
        let bytes = [UInt8](data.prefix(32))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return .gif }
        if ascii(bytes, 0..<4) == "RIFF", ascii(bytes, 8..<12) == "WEBP" { return .webp }
        if ascii(bytes, 4..<8) == "ftyp", let brand = ascii(bytes, 8..<12) {
            if avifBrands.contains(brand) { return .avif }
            if heifBrands.contains(brand) { return .heif }
        }
        return nil
    }

    /// An image source for peer bytes, or nil unless both the signature and ImageIO's own
    /// detection agree on the same allowed format family. Passes `kCGImageSourceTypeIdentifierHint`
    /// derived from the sniffed signature so ImageIO does not probe arbitrary format plugins.
    static func imageSource(for data: Data, options: CFDictionary? = nil) -> CGImageSource? {
        guard let format = imageFormat(of: data) else { return nil }
        return hintedImageSource(for: data, format: format, options: options)
    }

    /// A GIF-only image source with an explicit GIF type hint and strict GIF type verification.
    static func gifSource(for data: Data, options: CFDictionary? = nil) -> CGImageSource? {
        guard imageFormat(of: data) == .gif else { return nil }
        return hintedImageSource(for: data, format: .gif, options: options)
    }

    private static func hintedImageSource(
        for data: Data,
        format: ImageFormat,
        options: CFDictionary?
    ) -> CGImageSource? {
        var mergedOptions = (options as? [CFString: Any]) ?? [:]
        mergedOptions[kCGImageSourceTypeIdentifierHint] = format.typeIdentifierHint as CFString
        guard
            let source = CGImageSourceCreateWithData(data as CFData, mergedOptions as CFDictionary),
            let type = CGImageSourceGetType(source) as String?,
            allowedImageTypeIdentifiers.contains(type),
            format.allowedTypeIdentifiers.contains(type)
        else { return nil }
        return source
    }

    // MARK: - Audio and video

    /// The container the bytes' signature names, or nil for anything AVFoundation should not
    /// be handed from a peer.
    static func audioVisualFormat(of data: Data) -> AudioVisualFormat? {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 4 else { return nil }
        // HEIF and AVIF images share the ISO box: their brand keeps them away from AVFoundation.
        if ascii(bytes, 4..<8) == "ftyp" { return imageFormat(of: data) == nil ? .isoBaseMedia : nil }
        if let atom = ascii(bytes, 4..<8), quickTimeLeadingAtoms.contains(atom) { return .quickTime }
        if ascii(bytes, 0..<4) == "RIFF", ascii(bytes, 8..<12) == "WAVE" { return .wave }
        if bytes.starts(with: Array("ID3".utf8)) { return .mp3 }
        // ADTS: 12-bit sync, then layer 00. Checked before the MPEG audio sync it overlaps.
        if bytes[0] == 0xFF, bytes[1] & 0xF6 == 0xF0 { return .adtsAAC }
        // MPEG audio frame: 11-bit sync, a defined version and a defined layer.
        if bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0, bytes[1] & 0x18 != 0x08, bytes[1] & 0x06 != 0 {
            return .mp3
        }
        return nil
    }

    private static func ascii(_ bytes: [UInt8], _ range: Range<Int>) -> String? {
        guard bytes.count >= range.upperBound else { return nil }
        return String(bytes: bytes[range], encoding: .ascii)
    }
}
