//
//  FileQuarantine.swift
//  whitenoise-mac
//
//  Marks a file that came from a peer as downloaded, so Gatekeeper checks it the first time it is
//  opened. The App Sandbox quarantines what a sandboxed build writes, but an unsandboxed build
//  (`just run`) does not, and a copy made with `copyItem` only keeps whatever its source had.
//  Setting it here makes the protection not depend on how the app was built.
//

import CoreServices
import Foundation
import os

nonisolated enum FileQuarantine {
    private static let log = Logger(subsystem: "com.whitenoise.media", category: "FileQuarantine")

    /// Adds the quarantine attribute to `url` unless it already carries one: an existing mark (the
    /// sandbox's own) is kept as it is, never replaced by a weaker one. Throws when the mark cannot
    /// be set, so the caller neither publishes nor opens a file Gatekeeper would not check.
    static func markIfNeeded(_ url: URL) throws {
        let existing = try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        guard existing == nil else { return }
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: agentName,
        ]
        var target = url
        do {
            try target.setResourceValues(values)
        } catch {
            log.error("Could not quarantine a received file: \(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
    }

    static func isQuarantined(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties) != nil
    }

    private static var agentName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "White Noise"
    }
}
