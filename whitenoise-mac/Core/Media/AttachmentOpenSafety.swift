//
//  AttachmentOpenSafety.swift
//  whitenoise-mac
//
//  What opening a received file in another app will really do. The sender picks the file's name
//  and declared type, while LaunchServices goes by the extension alone: `Invoice.terminal`
//  declared as `application/pdf` reads "PDF" but runs in Terminal. MDK sniffs the bytes it holds
//  and says what the file is (`AttachmentVerificationFfi`): its kind, whether that is what the
//  sender declared, the class of thing opening it does, and the name to write it under. A file
//  that can run code, an archive (whose contents nothing vouches for), or one that is not the
//  kind the sender said is opened only after the user confirms, with its real kind named.
//
//  MDK's verdict decides whenever there is one. Only bytes MDK has not judged (an own send it does
//  not hold yet, a copy cached before verification) fall back to the extension checks below.
//

import Foundation
import MarmotKit
import UniformTypeIdentifiers

nonisolated enum AttachmentOpenRisk: Equatable, Sendable {
    case none
    /// Opening it can run code, install something, change settings or open an arbitrary location.
    case mayRunCode(actualKind: String)
    /// An archive: opening it unpacks contents nothing has checked.
    case archive(actualKind: String)
    /// The file is another kind than the sender declared.
    case typeMismatch(declaredKind: String, actualKind: String)
}

nonisolated enum AttachmentOpenSafety {
    /// MDK's verdict on bytes it holds. The kind named is the written file's extension, which MDK
    /// sets from the verified kind (or keeps when it is the one the user is warned about), so it
    /// is what macOS will open the file as.
    static func assess(_ verification: AttachmentVerificationFfi) -> AttachmentOpenRisk {
        let actualKind = kindName(forFileName: verification.fileName)
        switch verification.openClass {
        case .runsCode:
            return .mayRunCode(actualKind: actualKind)
        case .archive:
            return .archive(actualKind: actualKind)
        case .media, .document:
            break
        }
        guard verification.declaredMatch == .differs else { return .none }
        let declaredKind =
            declaredType(verification.declaredMediaType)?.preferredFilenameExtension
            .map { kindName(forExtension: $0) }
            ?? verification.declaredMediaType.nilIfBlank
            ?? AttachmentContentType.genericKindLabel
        return .typeMismatch(declaredKind: declaredKind, actualKind: actualKind)
    }

    // MARK: Bytes MDK has not judged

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

    /// The longest extension shown as a kind; anything longer reads as a plain "File".
    private static let maxKindLength = 12

    /// The fallback for bytes with no MDK verdict, by the file name's extension.
    static func assess(declaredMediaType: String, fileName: String) -> AttachmentOpenRisk {
        let ext = (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespaces).lowercased()
        guard !ext.isEmpty else { return .none }
        let actualType = UTType(filenameExtension: ext)
        let actualKind = kindName(forExtension: ext)
        if isHazardous(extension: ext, type: actualType) {
            return .mayRunCode(actualKind: actualKind)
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

    static func isHazardous(fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespaces).lowercased()
        guard !ext.isEmpty else { return false }
        return isHazardous(extension: ext, type: UTType(filenameExtension: ext))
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

    private static func kindName(forFileName fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension.trimmingCharacters(in: .whitespaces).lowercased()
        return ext.isEmpty ? AttachmentContentType.genericKindLabel : kindName(forExtension: ext)
    }

    private static func kindName(forExtension ext: String) -> String {
        ext.count <= maxKindLength ? ext.uppercased() : AttachmentContentType.genericKindLabel
    }
}
