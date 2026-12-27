import CryptoKit
import Foundation

/// Manages on-disk scratch files used to hand attachment plaintext to macOS APIs
/// (`AVPlayer`, `NSWorkspace.open`, `AVAudioRecorder`) that require a file URL.
///
/// For an E2EE messenger, decrypted media must not linger on disk after it has been
/// viewed. The previous implementation wrote plaintext into the shared OS temp
/// directory (`FileManager.temporaryDirectory/WhiteNoiseMediaPlayback`) and never
/// removed it, leaving decrypted media in a predictable, world-adjacent path
/// indefinitely. This store fixes that by:
///
/// - Keeping scratch files inside the app's Application Support container (the same
///   durable, sandbox-friendly location as Marmot storage) rather than the shared
///   temp dir, and excluding that scratch directory from backups.
/// - Applying `.completeFileProtection` so the bytes stay encrypted at rest when the
///   platform supports it.
/// - Giving each consumer its own scratch file so one cleanup timer/teardown cannot
///   delete a file still in use by a later open/playback of the same attachment.
/// - Exposing explicit `remove(at:)` and `purge()` entry points so callers can delete
///   a file as soon as the consuming action finishes and so launch/"Delete All Local
///   Data" can wipe the whole directory.
///
/// All file-system inputs are injectable to keep the logic unit-testable without real
/// playback/recording APIs.
nonisolated enum MediaPlaybackTempStore {
    private static let directoryName = "WhiteNoiseMediaPlayback"
    private static let voiceRecordingsDirectoryName = "WhiteNoiseVoiceRecordings"

    /// Resolves the playback scratch directory inside the app container.
    ///
    /// Mirrors `MarmotStorageRoot`'s Application Support location but lives in a
    /// sibling playback scratch directory so purges never touch Marmot storage.
    static func directoryURL(
        fileManager: FileManager = .default,
        applicationSupportDirectory: (FileManager) throws -> URL = MediaProtectedTempDirectory.applicationSupport
    ) throws -> URL {
        try MediaProtectedTempDirectory.directoryURL(
            directoryName: directoryName,
            fileManager: fileManager,
            applicationSupportDirectory: applicationSupportDirectory
        )
    }

    static func directoryURL(baseURL: URL) -> URL {
        MediaProtectedTempDirectory.directoryURL(baseURL: baseURL, directoryName: directoryName)
    }

    /// Resolves the outgoing voice-recording scratch directory inside the app container.
    static func voiceRecordingsDirectoryURL(
        fileManager: FileManager = .default,
        applicationSupportDirectory: (FileManager) throws -> URL = MediaProtectedTempDirectory.applicationSupport
    ) throws -> URL {
        try MediaProtectedTempDirectory.directoryURL(
            directoryName: voiceRecordingsDirectoryName,
            fileManager: fileManager,
            applicationSupportDirectory: applicationSupportDirectory
        )
    }

    static func voiceRecordingsDirectoryURL(baseURL: URL) -> URL {
        MediaProtectedTempDirectory.directoryURL(baseURL: baseURL, directoryName: voiceRecordingsDirectoryName)
    }

    /// The legacy pre-fix location that used the shared OS temp directory. Purges keep
    /// deleting it so already-leaked plaintext from older app versions does not survive
    /// a launch or "Delete All Local Data".
    static func legacySharedTemporaryDirectory(fileManager: FileManager = .default) -> URL {
        MediaProtectedTempDirectory.legacySharedTemporaryDirectory(
            directoryName: directoryName,
            fileManager: fileManager
        )
    }

    /// The legacy outgoing voice-recording location that used the shared OS temp
    /// directory. Purges keep deleting it so already-orphaned microphone plaintext
    /// from older app versions does not survive launch or "Delete All Local Data".
    static func legacySharedVoiceRecordingsDirectory(fileManager: FileManager = .default) -> URL {
        MediaProtectedTempDirectory.legacySharedTemporaryDirectory(
            directoryName: voiceRecordingsDirectoryName,
            fileManager: fileManager
        )
    }

    /// Reserves a protected file for `AVAudioRecorder` to write an outgoing voice note.
    static func prepareVoiceRecordingFile(
        in directory: URL,
        uniqueID: UUID = UUID(),
        fileManager: FileManager = .default
    ) throws -> URL {
        try MediaProtectedTempDirectory.prepareDirectory(directory, fileManager: fileManager)
        let url = directory.appendingPathComponent("voice-\(uniqueID.uuidString).m4a")
        try MediaProtectedTempDirectory.writeProtectedData(Data(), to: url, fileManager: fileManager)
        return url
    }

    /// Writes `data` to a per-consumer scratch file for `id` and returns its URL.
    ///
    /// The attachment id contributes a deterministic, collision-resistant stem while
    /// `uniqueID` makes each handoff/playback own an independent file. That prevents a
    /// delayed cleanup from an earlier open from deleting the file a later consumer is
    /// still reading. The path component contains only the stable attachment stem, UUID,
    /// and an app-controlled canonical type suffix derived from `mediaType` (with
    /// allowlisted or supported-document extension inference for generic MIME types); peer
    /// basenames are never embedded because directory entries are not covered by
    /// `.completeFileProtection`.
    static func materialize(
        data: Data,
        id: String,
        mediaType: String,
        fileName: String? = nil,
        directory: URL,
        uniqueID: UUID = UUID(),
        fileManager: FileManager = .default
    ) throws -> URL {
        try MediaProtectedTempDirectory.prepareDirectory(directory, fileManager: fileManager)
        let stem = "\(stableStem(for: id))-\(uniqueID.uuidString)"
        let suffix = OutgoingMediaAttachmentPolicy.scratchFileExtension(for: mediaType, fileName: fileName)
        let url = directory.appendingPathComponent(stem).appendingPathExtension(suffix)
        try MediaProtectedTempDirectory.writeProtectedData(data, to: url, fileManager: fileManager)
        return url
    }

    /// Removes a single scratch file. Missing files are treated as success.
    static func remove(at url: URL, fileManager: FileManager = .default) {
        MediaProtectedTempDirectory.remove(at: url, fileManager: fileManager)
    }

    private static let handoffDirectoryPrefix = "handoff-"

    /// Writes a scratch file for another app (`NSWorkspace.open`) inside a directory of
    /// its own, and returns the file's URL.
    ///
    /// The receiving app may write next to the file it was handed: Archive Utility expands
    /// a `.zip` beside the archive. Removing only the file would leave that expanded
    /// plaintext in the playback directory until the next purge, so the whole handoff
    /// directory is removed instead (`removeHandoff(at:)`).
    static func materializeHandoff(
        data: Data,
        id: String,
        mediaType: String,
        fileName: String? = nil,
        directory: URL,
        uniqueID: UUID = UUID(),
        fileManager: FileManager = .default
    ) throws -> URL {
        try MediaProtectedTempDirectory.prepareDirectory(directory, fileManager: fileManager)
        let handoffDirectory = directory.appendingPathComponent(
            "\(handoffDirectoryPrefix)\(uniqueID.uuidString)",
            isDirectory: true
        )
        do {
            return try materialize(
                data: data,
                id: id,
                mediaType: mediaType,
                fileName: fileName,
                directory: handoffDirectory,
                uniqueID: uniqueID,
                fileManager: fileManager
            )
        } catch {
            // No caller will ever hold a URL to remove, so drop the directory now.
            MediaProtectedTempDirectory.remove(at: handoffDirectory, fileManager: fileManager)
            throw error
        }
    }

    /// Removes a file from `materializeHandoff` together with its handoff directory and
    /// anything the receiving app wrote into it. A URL that is not inside a handoff
    /// directory only removes the file itself, so a stray caller can never delete the
    /// shared playback directory. Missing items are treated as success.
    static func removeHandoff(at url: URL, fileManager: FileManager = .default) {
        let parent = url.deletingLastPathComponent()
        guard parent.lastPathComponent.hasPrefix(handoffDirectoryPrefix) else {
            remove(at: url, fileManager: fileManager)
            return
        }
        MediaProtectedTempDirectory.remove(at: parent, fileManager: fileManager)
    }

    /// Removes playback and voice-recording scratch directories. Used on launch and
    /// when the user deletes all local data. Missing directories are treated as success.
    static func purge(
        fileManager: FileManager = .default,
        applicationSupportDirectory: (FileManager) throws -> URL = MediaProtectedTempDirectory.applicationSupport,
        legacyPlaybackDirectory: (FileManager) -> URL = { fileManager in
            MediaPlaybackTempStore.legacySharedTemporaryDirectory(fileManager: fileManager)
        },
        legacyVoiceRecordingsDirectory: (FileManager) -> URL = { fileManager in
            MediaPlaybackTempStore.legacySharedVoiceRecordingsDirectory(fileManager: fileManager)
        }
    ) {
        let legacyDirectories = [
            legacyPlaybackDirectory(fileManager),
            legacyVoiceRecordingsDirectory(fileManager),
        ]
        guard let base = try? applicationSupportDirectory(fileManager) else {
            MediaProtectedTempDirectory.purge(directories: legacyDirectories, fileManager: fileManager)
            return
        }
        MediaProtectedTempDirectory.purge(
            directories: [
                directoryURL(baseURL: base),
                voiceRecordingsDirectoryURL(baseURL: base),
            ] + legacyDirectories,
            fileManager: fileManager
        )
    }

    static func purge(directory: URL, legacyDirectory: URL? = nil, fileManager: FileManager = .default) {
        MediaProtectedTempDirectory.purge(
            directory: directory,
            legacyDirectory: legacyDirectory,
            fileManager: fileManager
        )
    }

    static func stableStem(for id: String) -> String {
        let sanitizedPrefix = id.unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : "-"
        }
        .joined()
        .prefix(32)

        let digest = SHA256.hash(data: Data(id.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
            .prefix(16)

        let prefix = sanitizedPrefix.isEmpty ? "attachment" : String(sanitizedPrefix)
        return "\(prefix)-\(digest)"
    }
}

/// Scratch store for outgoing attachment metadata extraction.
///
/// Image/video/audio metadata APIs need a file URL even though the attachment is still
/// only being prepared for send. These plaintext work files must follow the same privacy
/// rules as playback scratch: app-container location, backup exclusion, complete file
/// protection, best-effort removal after use, and whole-directory purges on launch / data
/// deletion. The legacy shared-temp directory is still purged so files leaked by older
/// builds do not survive an upgrade.
nonisolated enum OutgoingMediaMetadataTempStore {
    private static let directoryName = "WhiteNoiseMediaWork"

    static func directoryURL(
        fileManager: FileManager = .default,
        applicationSupportDirectory: (FileManager) throws -> URL = MediaProtectedTempDirectory.applicationSupport
    ) throws -> URL {
        try MediaProtectedTempDirectory.directoryURL(
            directoryName: directoryName,
            fileManager: fileManager,
            applicationSupportDirectory: applicationSupportDirectory
        )
    }

    static func directoryURL(baseURL: URL) -> URL {
        MediaProtectedTempDirectory.directoryURL(baseURL: baseURL, directoryName: directoryName)
    }

    static func legacySharedTemporaryDirectory(fileManager: FileManager = .default) -> URL {
        MediaProtectedTempDirectory.legacySharedTemporaryDirectory(
            directoryName: directoryName,
            fileManager: fileManager
        )
    }

    static func materialize(
        data: Data,
        fileExtension: String,
        directory: URL,
        uniqueID: UUID = UUID(),
        fileManager: FileManager = .default
    ) throws -> URL {
        try MediaProtectedTempDirectory.prepareDirectory(directory, fileManager: fileManager)
        let url =
            directory
            .appendingPathComponent("metadata-\(uniqueID.uuidString)")
            .appendingPathExtension(sanitizedFileExtension(fileExtension))
        try MediaProtectedTempDirectory.writeProtectedData(data, to: url, fileManager: fileManager)
        return url
    }

    static func remove(at url: URL, fileManager: FileManager = .default) {
        MediaProtectedTempDirectory.remove(at: url, fileManager: fileManager)
    }

    static func purge(
        fileManager: FileManager = .default,
        applicationSupportDirectory: (FileManager) throws -> URL = MediaProtectedTempDirectory.applicationSupport
    ) {
        guard
            let directory = try? directoryURL(
                fileManager: fileManager,
                applicationSupportDirectory: applicationSupportDirectory
            )
        else {
            purge(directory: legacySharedTemporaryDirectory(fileManager: fileManager), fileManager: fileManager)
            return
        }
        purge(
            directory: directory,
            legacyDirectory: legacySharedTemporaryDirectory(fileManager: fileManager),
            fileManager: fileManager
        )
    }

    static func purge(directory: URL, legacyDirectory: URL? = nil, fileManager: FileManager = .default) {
        MediaProtectedTempDirectory.purge(
            directory: directory,
            legacyDirectory: legacyDirectory,
            fileManager: fileManager
        )
    }

    static func sanitizedFileExtension(_ fileExtension: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let sanitized =
            fileExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .unicodeScalars
            .map { scalar in allowed.contains(scalar) ? String(scalar) : "-" }
            .joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
            .lowercased()
        return sanitized.isEmpty ? "bin" : sanitized
    }
}

nonisolated enum MediaProtectedTempDirectory {
    #if DEBUG
        static var isRunningUnderTest: Bool { AppLaunchConfiguration.isRunningUnderTest }

        private static let testProcessRoot = FileManager.default.temporaryDirectory
            .appending(path: "whitenoise-mac-tests", directoryHint: .isDirectory)
            .appending(
                path: "media-scratch-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
    #else
        static let isRunningUnderTest = false
    #endif

    /// Where every scratch directory lives. Under a test run that is a temporary root no other
    /// process can name, never the host's Application Support directory.
    static func applicationSupport(_ fileManager: FileManager) throws -> URL {
        #if DEBUG
            if isRunningUnderTest { return testProcessRoot }
        #endif
        return try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
    }

    static func directoryURL(
        directoryName: String,
        fileManager: FileManager,
        applicationSupportDirectory: (FileManager) throws -> URL
    ) throws -> URL {
        let base = try applicationSupportDirectory(fileManager)
        return directoryURL(baseURL: base, directoryName: directoryName)
    }

    static func directoryURL(baseURL: URL, directoryName: String) -> URL {
        baseURL
            .appendingPathComponent(AppFlavor.current.applicationSupportDirectoryName, isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    static func legacySharedTemporaryDirectory(directoryName: String, fileManager: FileManager) -> URL {
        fileManager.temporaryDirectory.appendingPathComponent(directoryName, isDirectory: true)
    }

    static func prepareDirectory(_ directory: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var directoryURL = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directoryURL.setResourceValues(values)
    }

    static func writeProtectedData(_ data: Data, to url: URL, fileManager: FileManager) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        // Some macOS volumes downgrade or reject explicit protection changes; keep the
        // scratch write usable, but request the strongest class when the volume accepts it.
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path
        )
    }

    static func remove(at url: URL, fileManager: FileManager) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try? fileManager.removeItem(at: url)
    }

    static func purge(directory: URL, legacyDirectory: URL? = nil, fileManager: FileManager) {
        purge(directories: [directory] + [legacyDirectory].compactMap { $0 }, fileManager: fileManager)
    }

    static func purge(directories: [URL], fileManager: FileManager) {
        for directory in directories {
            purgeSingleDirectory(directory, fileManager: fileManager)
        }
    }

    private static func purgeSingleDirectory(_ directory: URL, fileManager: FileManager) {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try? fileManager.removeItem(at: directory)
    }
}

/// Everything the app writes in plain text for its own use: playback and voice recordings, the work
/// files of outgoing attachments, and the attachments themselves.
nonisolated enum MediaScratch {
    /// Wipes it all, at launch and for Erase App Data.
    ///
    /// Does nothing under a test run: every test that bootstraps a workspace calls this, while suites
    /// running in parallel are using the same directories.
    static func purge() {
        guard !MediaProtectedTempDirectory.isRunningUnderTest else { return }
        MediaPlaybackTempStore.purge()
        OutgoingMediaMetadataTempStore.purge()
        MediaUploadScratch.purge()
    }
}
