//
//  AttachmentOpenSafety.swift
//  whitenoise-mac
//
//  What opening a received file in another app will really do. The sender picks the file's name
//  and declared type, and MDK keeps both unchecked, while LaunchServices goes by the extension
//  alone: `Invoice.terminal` declared as `application/pdf` reads "PDF" but runs in Terminal. A
//  file whose extension can run code or change the Mac, or that is not the kind the sender said,
//  is opened only after the user confirms, with its real kind named.
//

import Foundation
import MarmotKit
import UniformTypeIdentifiers

nonisolated enum AttachmentOpenRisk: Equatable, Sendable {
    case none
    /// The file can run code, install something, or open an arbitrary location.
    case mayRunCode(actualKind: String)
    /// An archive whose unpacked contents are not vouched for.
    case archive(actualKind: String)
    /// The verified kind or extension names another kind of file than the sender declared.
    case typeMismatch(declaredKind: String, actualKind: String)
}

nonisolated enum AttachmentOpenSafety {
    /// Types whose files run, install, mount or redirect when opened, or render active content
    /// in a browser from a local file.
    private static let hazardousTypes: [UTType] = [
        .executable, .script, .application, .applicationBundle, .diskImage, .internetLocation,
        .internetShortcut, .html, .svg, .webArchive,
    ]

    private static let hazardousTypeIdentifiers: Set<String> = [
        "com.apple.installer-package-archive",
        "com.apple.terminal.settings",
        "com.apple.shortcut",
        "com.apple.mobileconfig",
        "com.apple.configprofile",
        "com.sun.java-archive",
        "com.sun.java-web-start",
        "public.xhtml",
    ]

    /// Extensions the system has no declared type for (or one the checks above miss) that still
    /// launch, install or run something on a Mac or another platform.
    private static let hazardousExtensions: Set<String> = [
        "action", "apk", "app", "appex", "applescript", "bat", "bundle", "cmd", "com", "command",
        "configprofile", "cpl", "dmg", "exe", "fileloc", "inetloc", "ipa", "iso", "jar", "jnlp",
        "kext", "lnk", "mdimporter", "mobileconfig", "mpkg", "msi", "osax", "pkg", "plugin",
        "prefpane", "ps1", "qlgenerator", "saver", "scpt", "scptd", "scr", "sh", "shortcut",
        "terminal", "tool", "url", "vbs", "webloc", "workflow", "xpc",
    ]

    /// Archive extensions warned on when verification metadata is absent (e.g. a legacy disk-cache
    /// entry or host export when MDK handoff is unavailable).
    private static let archiveExtensions: Set<String> = [
        "7z", "ar", "bz2", "cab", "cpio", "gz", "lz", "lzma", "rar", "tar", "tbz2", "tgz", "txz",
        "xar", "xz", "zip", "zst",
    ]

    /// The longest extension shown as a kind; anything longer reads as a plain "File".
    private static let maxKindLength = 12

    /// Assesses open risk using MDK's byte-verified `AttachmentVerificationFfi` when available,
    /// falling back to local extension inspection when no verification metadata exists (e.g. a
    /// locally cached or outgoing host export).
    static func assess(
        verification: AttachmentVerificationFfi?,
        declaredMediaType: String,
        fileName: String
    ) -> AttachmentOpenRisk {
        guard let verification else {
            return assess(declaredMediaType: declaredMediaType, fileName: fileName)
        }
        let actualKind = verifiedKindLabel(for: verification, fileName: fileName)
        switch verification.openClass {
        case .runsCode:
            return .mayRunCode(actualKind: actualKind)
        case .archive:
            return .archive(actualKind: actualKind)
        case .media, .document:
            let ext = normalizedExtension(of: fileName)
            if !ext.isEmpty, isHazardous(extension: ext, type: UTType(filenameExtension: ext)) {
                return .mayRunCode(actualKind: kindName(forExtension: ext))
            }
            if verification.declaredMatch == .differs || verification.declaredMatch == .unrecognized {
                let declared = declaredKindLabel(verification.declaredMediaType)
                return .typeMismatch(declaredKind: declared, actualKind: actualKind)
            }
            return .none
        @unknown default:
            return .mayRunCode(actualKind: actualKind)
        }
    }

    static func assess(declaredMediaType: String, fileName: String) -> AttachmentOpenRisk {
        let ext = normalizedExtension(of: fileName)
        guard !ext.isEmpty else { return .none }
        let actualType = UTType(filenameExtension: ext)
        let actualKind = kindName(forExtension: ext)
        if isHazardous(extension: ext, type: actualType) {
            return .mayRunCode(actualKind: actualKind)
        }
        if archiveExtensions.contains(ext) {
            return .archive(actualKind: actualKind)
        }
        guard let declaredType = declaredType(declaredMediaType) else { return .none }
        if let actualType, !actualType.isDynamic, isConsistent(declaredType, actualType) {
            return .none
        }
        let declaredKind =
            declaredType.preferredFilenameExtension.map { kindName(forExtension: $0) }
            ?? declaredMediaType
        return .typeMismatch(declaredKind: declaredKind, actualKind: actualKind)
    }

    static func isHazardous(fileName: String, openClass: AttachmentOpenClassFfi? = nil) -> Bool {
        if openClass == .runsCode { return true }
        let ext = normalizedExtension(of: fileName)
        guard !ext.isEmpty else { return false }
        return isHazardous(extension: ext, type: UTType(filenameExtension: ext))
    }

    private static func normalizedExtension(of fileName: String) -> String {
        (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func verifiedKindLabel(for verification: AttachmentVerificationFfi, fileName: String) -> String {
        switch verification.kind {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .gif: "GIF"
        case .webp: "WEBP"
        case .heic: "HEIC"
        case .avif: "AVIF"
        case .mp4: "MP4"
        case .m4a: "M4A"
        case .mp3: "MP3"
        case .ogg: "OGG"
        case .wave: "WAV"
        case .pdf: "PDF"
        case .plainText: "TXT"
        case .zip: "ZIP"
        case .apk: "APK"
        case .executable, .unknown:
            {
                let ext = normalizedExtension(of: fileName)
                return ext.isEmpty ? AttachmentContentType.genericKindLabel : kindName(forExtension: ext)
            }()
        @unknown default:
            {
                let ext = normalizedExtension(of: fileName)
                return ext.isEmpty ? AttachmentContentType.genericKindLabel : kindName(forExtension: ext)
            }()
        }
    }

    private static func declaredKindLabel(_ mediaType: String) -> String {
        if let declared = declaredType(mediaType),
            let ext = declared.preferredFilenameExtension
        {
            return kindName(forExtension: ext)
        }
        let canonical = OutgoingMediaAttachmentPolicy.canonicalMediaType(mediaType)
        return canonical.isEmpty ? AttachmentContentType.genericKindLabel : canonical
    }

    private static func isHazardous(extension ext: String, type: UTType?) -> Bool {
        if hazardousExtensions.contains(ext) { return true }
        guard let type else { return false }
        if hazardousTypeIdentifiers.contains(type.identifier) { return true }
        return hazardousTypes.contains { type.conforms(to: $0) }
    }

    /// The declared type, or nil when the sender declared nothing specific.
    private static func declaredType(_ mediaType: String) -> UTType? {
        let canonical = OutgoingMediaAttachmentPolicy.canonicalMediaType(mediaType)
        guard !canonical.isEmpty, canonical != "application/octet-stream",
            let type = UTType(mimeType: canonical), !type.isDynamic
        else { return nil }
        return type
    }

    /// Same kind of file: one type refines the other, or both are images, both audio/video, or
    /// both text (`photo.png` sent as `image/jpeg` opens in the same viewer).
    private static func isConsistent(_ declared: UTType, _ actual: UTType) -> Bool {
        if actual.conforms(to: declared) || declared.conforms(to: actual) { return true }
        return [UTType.image, .audiovisualContent, .text].contains { family in
            declared.conforms(to: family) && actual.conforms(to: family)
        }
    }

    private static func kindName(forExtension ext: String) -> String {
        ext.count <= maxKindLength ? ext.uppercased() : AttachmentContentType.genericKindLabel
    }
}
