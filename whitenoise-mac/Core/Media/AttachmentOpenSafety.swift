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
import UniformTypeIdentifiers

nonisolated enum AttachmentOpenRisk: Equatable, Sendable {
    case none
    /// The extension can run code, install something, or open an arbitrary location.
    case mayRunCode(actualKind: String)
    /// The extension names another kind of file than the sender declared.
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

    /// The longest extension shown as a kind; anything longer reads as a plain "File".
    private static let maxKindLength = 12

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

    private static func kindName(forExtension ext: String) -> String {
        ext.count <= maxKindLength ? ext.uppercased() : AttachmentContentType.genericKindLabel
    }
}
