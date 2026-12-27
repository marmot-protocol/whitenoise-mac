//
//  StorageRootIsolationTests.swift
//  whitenoise-macTests
//
//  The guarantees `TestStorageRoot` exists to make. This file lives outside
//  `whitenoise_macTests.swift` on purpose: constructing `FakeMarmotRuntime` here at
//  all is half of what is under test.
//

import Foundation
import MarmotKit
import Observation
import Testing
import os

@testable import whitenoise_mac

/// Roots handed out during this run, so a test can assert it did not receive one that
/// another test already holds. Serialized, so the appends do not race.
private nonisolated final class RootLedger: @unchecked Sendable {
    static let shared = RootLedger()
    private let lock = NSLock()
    private var roots: [String: String] = [:]

    /// Records `root` under `owner` and returns the roots every *other* owner holds.
    func claim(_ root: String, owner: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        roots[owner] = root
        return roots.filter { $0.key != owner }.map(\.value)
    }
}

private func account(_ idHex: String) -> AccountSummaryFfi {
    AccountSummaryFfi(
        label: idHex,
        accountIdHex: idHex,
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: false,
        unlinked: false
    )
}

/// A fake built somewhere other than the test body — the case `#function` alone gets
/// wrong, because it would name this helper for every test that called it.
private func runtimeFromASharedHelper() -> FakeMarmotRuntime {
    FakeMarmotRuntime(accounts: [account(String(repeating: "1", count: 64))])
}

@Suite(.serialized)
struct StorageRootIsolationTests {

    @Test func aRuntimeBuiltWithNoArgumentsGetsAnIsolatedRoot() {
        let runtime = FakeMarmotRuntime(accounts: [])

        // The old fixed constant, which every suite shared.
        #expect(runtime.storageRootPath != "/tmp/whitenoise-mac-tests")
        #expect(runtime.storageRootPath.hasPrefix(TestStorageRoot.processRoot.path(percentEncoded: false)))
    }

    @Test func twoRuntimesInOneTestShareARoot() {
        // A relaunch test builds a second runtime and expects it to read what the first
        // one wrote, so isolation is per test, not per instance.
        let first = FakeMarmotRuntime(accounts: [])
        let second = FakeMarmotRuntime(accounts: [account(String(repeating: "b", count: 64))])

        #expect(first.storageRootPath == second.storageRootPath)
    }

    @Test func aRuntimeBuiltInsideAHelperStillLandsInTheCallingTestsRoot() {
        let direct = FakeMarmotRuntime(accounts: [])
        let viaHelper = runtimeFromASharedHelper()

        #expect(direct.storageRootPath == viaHelper.storageRootPath)
    }

    @Test func noOtherTestInThisRunHoldsThisTestsRoot() {
        let root = FakeMarmotRuntime(accounts: []).storageRootPath
        let othersHold = RootLedger.shared.claim(root, owner: #function)

        #expect(!othersHold.contains(root))
    }

    /// The twin of the test above: two tests claiming, so whichever runs second is
    /// actually comparing against something.
    @Test func noOtherTestInThisRunHoldsThisTestsRootEither() {
        let root = FakeMarmotRuntime(accounts: []).storageRootPath
        let othersHold = RootLedger.shared.claim(root, owner: #function)

        #expect(!othersHold.contains(root))
    }

    @Test func anExplicitRootIsHonouredVerbatim() {
        let shared = "/tmp/whitenoise-mac-tests"
        let runtime = FakeMarmotRuntime(accounts: [], storageRoot: .explicit(shared))

        #expect(runtime.storageRootPath == shared)
    }

    /// What isolation is *for*: a store the test did not inject reads an empty directory
    /// rather than whatever an earlier test left behind.
    @Test func anUninjectedStoreStartsEmptyUnderAnIsolatedRoot() throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let owner = String(repeating: "c", count: 64)

        let contact = String(repeating: "d", count: 64)

        let store = ContactNicknameFileStore(storageRootPath: runtime.storageRootPath)
        #expect(try store.loadAll().isEmpty)

        try store.write([contact: "Mum"], forOwnerAccountIdHex: owner)

        // Written under this test's root, and nowhere near the constant that used to be shared.
        let reread = ContactNicknameFileStore(storageRootPath: runtime.storageRootPath)
        #expect(try reread.loadAll()[owner]?[contact] == "Mum")
    }

    // MARK: - Media cache

    @Test func theSharedMediaCacheNeverResolvesIntoApplicationSupport() throws {
        let resolved = try #require(MessageMediaDiskCache.shared.resolvedDirectoryURL)
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )

        #expect(!resolved.path(percentEncoded: false).hasPrefix(applicationSupport.path(percentEncoded: false)))
        #expect(
            resolved.path(percentEncoded: false)
                .hasPrefix(FileManager.default.temporaryDirectory.path(percentEncoded: false))
        )
    }

    @Test func theSharedLinkPreviewCacheNeverResolvesIntoApplicationSupport() throws {
        let resolved = try #require(LinkPreviewDiskCache.shared.resolvedDirectoryURL)
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )

        #expect(!resolved.path(percentEncoded: false).hasPrefix(applicationSupport.path(percentEncoded: false)))
        #expect(
            resolved.path(percentEncoded: false)
                .hasPrefix(FileManager.default.temporaryDirectory.path(percentEncoded: false))
        )
    }

    // MARK: - Plaintext scratch

    /// Every directory the app keeps plaintext in for its own use.
    private static func scratchDirectories() throws -> [URL] {
        try [
            MediaPlaybackTempStore.directoryURL(), MediaPlaybackTempStore.voiceRecordingsDirectoryURL(),
            OutgoingMediaMetadataTempStore.directoryURL(), PickedMediaFile.defaultDirectory(),
            MediaUploadSourceFiles.defaultDirectory(),
        ]
    }

    @Test func theScratchNeverResolvesIntoApplicationSupport() throws {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        for resolved in try Self.scratchDirectories() {
            #expect(!resolved.path(percentEncoded: false).hasPrefix(applicationSupport.path(percentEncoded: false)))
            #expect(
                resolved.path(percentEncoded: false)
                    .hasPrefix(FileManager.default.temporaryDirectory.path(percentEncoded: false))
            )
        }
    }

    /// Every bootstrapping test runs the launch purge while other suites play and stage attachments
    /// in parallel, so under a test run it must leave the scratch alone.
    @Test func theLaunchPurgeLeavesTheTestScratchAlone() async throws {
        let inFlight = try Self.scratchDirectories().map { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(UUID().uuidString)
            try Data("in flight".utf8).write(to: file)
            return file
        }
        defer { inFlight.forEach { try? FileManager.default.removeItem(at: $0) } }

        let workspace = await WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        await workspace.bootstrap()

        #expect(inFlight.filter { !FileManager.default.fileExists(atPath: $0.path) } == [])
    }

    @Test func purgingScratchDirectoriesRemovesThem() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let picked = root.appendingPathComponent(PickedMediaFile.directoryName, isDirectory: true)
        let uploads = root.appendingPathComponent(MediaUploadSourceFiles.directoryName, isDirectory: true)
        for directory in [picked, uploads] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("leftover".utf8).write(to: directory.appendingPathComponent("clone"))
        }

        MediaUploadScratch.purge(directories: [picked, uploads])

        #expect(!FileManager.default.fileExists(atPath: picked.path))
        #expect(!FileManager.default.fileExists(atPath: uploads.path))
    }

    /// `WorkspaceState` defaults `mediaDiskCache` to `.shared`, which is the parameter
    /// ~500 tests leave alone. That default must be the test-scoped instance.
    @MainActor
    @Test func aWorkspaceBuiltWithNoCacheGetsTheTestScopedOne() throws {
        let state = WorkspaceState()
        let resolved = try #require(state.mediaDiskCache.resolvedDirectoryURL)

        #expect(
            resolved.path(percentEncoded: false)
                .hasPrefix(FileManager.default.temporaryDirectory.path(percentEncoded: false))
        )
    }

    @Test func anIsolatedMediaCacheRoundTripsInsideItsOwnRoot() async throws {
        let root = MessageMediaDiskCache.isolatedDirectoryURL()
        let cache = MessageMediaDiskCache.makeIsolated()
        let plaintext = Data("isolated payload".utf8)
        let key = MessageMediaDiskCacheKey(
            accountId: String(repeating: "e", count: 64),
            groupIdHex: "group",
            reference: MediaAttachmentReferenceFfi(
                locators: [],
                ciphertextSha256: String(repeating: "ab", count: 32),
                // The cache verifies a payload it reads back against this digest, so it has
                // to be the real hash of the bytes, not a placeholder.
                plaintextSha256: MessageMediaDiskCacheKey.plaintextDigest(for: plaintext),
                nonceHex: String(repeating: "00", count: 12),
                fileName: "notes.txt",
                mediaType: "text/plain",
                version: .v1,
                sourceEpoch: 7,
                dim: nil,
                thumbhash: nil
            )
        )

        await cache.store(
            MessageMediaDownload(
                data: plaintext,
                fileName: "notes.txt",
                mediaType: "text/plain",
                sizeBytes: UInt64(plaintext.count),
                payloadId: "isolated-root"
            ),
            for: key
        )

        #expect(await cache.cachedDownload(for: key)?.data == plaintext)
        #expect(FileManager.default.fileExists(atPath: root.path(percentEncoded: false)))
        #expect(root.path(percentEncoded: false).hasPrefix(TestStorageRoot.processRoot.path(percentEncoded: false)))
    }

    // MARK: - App preferences

    @MainActor
    @Test func aWorkspaceBuiltWithNoPreferencesGetsAnIsolatedStore() {
        let standard = UserDefaults.standard
        let appearanceBefore = standard.object(forKey: AppPreferencesStore.Key.appearancePreference) as? String
        let previewBefore = standard.object(forKey: AppPreferencesStore.Key.notificationPreviewMode) as? String

        let first = WorkspaceState()
        let second = WorkspaceState()

        #expect(first.preferences.defaults !== standard)
        #expect(first.preferences.defaults is EphemeralUserDefaults)
        #expect(first.preferences.defaults !== second.preferences.defaults)
        #expect(first.appearancePreference == .system)

        first.appearancePreference = .light
        first.notificationPreviewMode = .hidden

        #expect(second.appearancePreference == .system)
        #expect(second.notificationPreviewMode == .full)
        #expect(standard.object(forKey: AppPreferencesStore.Key.appearancePreference) as? String == appearanceBefore)
        #expect(standard.object(forKey: AppPreferencesStore.Key.notificationPreviewMode) as? String == previewBefore)
    }

    @MainActor
    @Test func anInjectedPreferencesStoreRoundTripsAcrossRelaunches() {
        let defaults = EphemeralUserDefaults()

        let first = WorkspaceState(preferences: AppPreferencesStore(defaults: defaults))
        first.appearancePreference = .dark
        first.languagePreference = .german
        first.notificationPreviewMode = .senderOnly
        first.developerMode = true
        first.streamingDebugMode = true
        first.preferences.savedActiveAccountId = "relaunch-account"
        first.setRestoreLastSelectedChat(true)
        first.replaceQuickReaction(at: 0, with: "🔥")
        first.mediaDownloadDestinationStore.alwaysAsksWhereToSave = true
        first.preferences.remoteGIFLoading.setAutomaticallyLoads(true)
        first.preferences.stickerLoading.setAutomaticallyLoads(true)
        first.preferences.dictation.setEnabled(false)
        first.preferences.linkPreview.setShowsPreviews(true)

        let relaunched = WorkspaceState(preferences: AppPreferencesStore(defaults: defaults))
        #expect(relaunched.appearancePreference == .dark)
        #expect(relaunched.languagePreference == .german)
        #expect(relaunched.notificationPreviewMode == .senderOnly)
        #expect(relaunched.developerMode == true)
        #expect(relaunched.streamingDebugMode == true)
        #expect(relaunched.activeAccountId == "relaunch-account")
        #expect(relaunched.restoreLastSelectedChat == true)
        #expect(relaunched.quickReactions.first == "🔥")
        #expect(relaunched.mediaDownloadDestinationStore.alwaysAsksWhereToSave == true)
        #expect(relaunched.preferences.remoteGIFLoading.automaticallyLoads == true)
        #expect(relaunched.preferences.stickerLoading.automaticallyLoads == true)
        #expect(relaunched.preferences.dictation.isEnabled == false)
        #expect(relaunched.preferences.linkPreview.showsPreviews == true)
    }

    /// A key a shipped release wrote and this build no longer reads (the pre-redesign sidebar
    /// width, the improvements "offered" list) is removed on the next launch rather than left
    /// orphaned in the domain, while live preferences beside it survive.
    @MainActor
    @Test func launchingRemovesRetiredPreferenceKeys() {
        let defaults = EphemeralUserDefaults()
        defaults.set(Double(312), forKey: AppPreferencesStore.Key.legacyChatListWidth)
        defaults.set(["abc"], forKey: AppPreferencesStore.Key.legacyImprovementsPromptOffered)
        defaults.set(AppearancePreference.dark.rawValue, forKey: AppPreferencesStore.Key.appearancePreference)

        let preferences = AppPreferencesStore(defaults: defaults)

        for key in AppPreferencesStore.Key.retired {
            #expect(defaults.object(forKey: key) == nil, "\(key) survived launch")
        }
        #expect(preferences.appearancePreference == .dark)
    }

    @MainActor
    @Test func workspaceStateForwardsObservationFromAppPreferencesStore() {
        let state = WorkspaceState()
        let appearanceObserved = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = state.appearancePreference
        } onChange: {
            appearanceObserved.withLock { $0 = true }
        }
        state.appearancePreference = .dark
        #expect(appearanceObserved.withLock { $0 })

        let developerModeObserved = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = state.developerMode
        } onChange: {
            developerModeObserved.withLock { $0 = true }
        }
        state.developerMode = true
        #expect(developerModeObserved.withLock { $0 })
    }
}
