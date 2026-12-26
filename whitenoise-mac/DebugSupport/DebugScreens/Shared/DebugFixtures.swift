// coverage:ignore-file
//
//  DebugFixtures.swift
//
//  The made-up profiles, runtime and workspace every part of Debug Screens builds on. Nothing here
//  touches White Noise Dev's data, keychain, preferences or notifications.
//

#if DEBUG
    import CryptoKit
    import Foundation
    import MarmotKit

    nonisolated enum DebugFixtures {
        static let accountIdHex = String(repeating: "a11c", count: 16)
        static let profileName = "Alice"
        static let otherAccountIdHex = String(repeating: "b0b0", count: 16)
        static let otherProfileName = "Bob"
        /// The chat that is open in the app window.
        static var groupIdHex: String { DebugChats.all[0].id }

        static let privateKey = "nsec1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketestkeyfak"
        static let publicKey = "npub1faketestkeyfaketestkeyfaketestkeyfaketestkeyfaketest"
        static let signerLink =
            "bunker://\(String(repeating: "5e", count: 32))?relay=wss%3A%2F%2Frelay.example.com&secret=token"

        static let account = makeAccount()
        static let otherAccount = makeAccount(label: "debug-bob", id: otherAccountIdHex)
        static let thirdAccount = makeAccount(label: "debug-gina", id: String(repeating: "61a0", count: 16))

        static func makeAccount(
            label: String = "debug-alice", id: String = accountIdHex, external: Bool = false, unlinked: Bool = false
        ) -> AccountSummaryFfi {
            AccountSummaryFfi(
                label: label,
                accountIdHex: id,
                localSigning: !external,
                externalSigning: external,
                signedOut: unlinked,
                running: !unlinked,
                unlinked: unlinked
            )
        }

        static func secondsAgo(_ seconds: TimeInterval) -> UInt64 {
            UInt64(Date.now.timeIntervalSince1970 - seconds)
        }

        static func minutesAgo(_ minutes: Double) -> UInt64 { secondsAgo(minutes * 60) }
        static func daysAgo(_ days: Double) -> UInt64 { secondsAgo(days * 86_400) }

        // MARK: - Runtime

        static func makeRuntime(accounts: [AccountSummaryFfi] = []) -> FakeMarmotRuntime {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("whitenoise-debug-screens-\(UUID().uuidString)", isDirectory: true)
            let runtime = FakeMarmotRuntime(accounts: accounts, createdAccount: account, storageRootPath: root.path)
            for (id, name) in [
                (accountIdHex, profileName), (otherAccountIdHex, otherProfileName), (thirdAccount.accountIdHex, "Gina"),
            ] {
                runtime.installProfile(accountIdHex: id, profile: profile(name))
            }
            // Nothing shared yet. Unset, it reads as shared media that can't be loaded.
            runtime.attachmentHistoryPageResult = .page(
                page: AttachmentPageFfi(
                    entries: [], version: AttachmentHistoryVersion(noPointer: .init()), nextCursor: nil,
                    hasMore: false))
            runtime.accountAttachmentHistoryPageResult = .page(
                page: AccountAttachmentPageFfi(
                    entries: [], version: runtime.accountAttachmentHistoryVersionResult, nextCursor: nil,
                    nextExpiry: nil))
            // Answered, so the diagnostics question never covers a screen.
            runtime.usageSettings.decision = .declined
            for scene in DebugPictures.Scene.allCases {
                runtime.profileImageBytesByURL[scene.profilePictureURL] = DebugPictures.jpeg(
                    scene, width: 192, height: 192)
            }
            // What someone who has changed nothing has: media downloads by itself.
            runtime.attachmentPolicy.automatic = true
            // As every released MarmotKit is.
            runtime.deviceGroupsEnabled = true
            runtime.keepsPublishedProfiles = true
            runtime.revealedPrivateKey = privateKey
            runtime.deviceLinking.announcesLinkChanges = true
            return runtime
        }

        static func profile(_ name: String) -> UserProfileMetadataFfi {
            UserProfileMetadataFfi(name: name, displayName: name, about: nil, picture: nil, nip05: nil, lud16: nil)
        }

        static func group(id: String, name: String) -> AppGroupRecordFfi {
            AppGroupRecordFfi(
                groupIdHex: id,
                endpoint: "",
                name: name,
                description: "",
                admins: [],
                relays: MarmotClient.seedRelays,
                nostrGroupIdHex: "",
                avatarUrl: nil,
                avatarDim: nil,
                avatarThumbhash: nil,
                imageHashHex: nil,
                encryptedMedia: encryptedMediaComponent(),
                disappearingMessageSecs: 0,
                archived: false,
                pendingConfirmation: false,
                selfMembership: .member,
                welcomerAccountIdHex: nil,
                viaWelcomeMessageIdHex: nil
            )
        }

        // MARK: - Workspace

        /// A workspace still to open, on `runtime` or stopped by `failure`, that keeps everything it stores
        /// in throwaway places.
        @MainActor
        static func makeWorkspace(
            runtime: FakeMarmotRuntime, failure: MarmotKitError?, appearance: AppearancePreference,
            language: AppLanguage, imageLoader: (any GroupImageSourceLoading)? = nil
        ) -> WorkspaceState {
            let cacheRoot = URL(fileURLWithPath: runtime.storageRootPath)
                .appendingPathComponent("media-cache", isDirectory: true)
            let downloads = cacheRoot.deletingLastPathComponent().appendingPathComponent("Downloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            let cacheKey = SymmetricKey(size: .bits256)
            let preferences = AppPreferencesStore.makeEphemeral()
            preferences.languagePreference = language
            preferences.appearancePreference = appearance
            return WorkspaceState(
                localNotificationCenter: DebugNotificationCenter(),
                remoteSignerSignIn: RemoteSignerSignInModel(
                    clipboardScrubber: RemoteSignerClipboardScrubber(pasteboard: DebugSignerPasteboard())),
                copyTextHandler: { _, _ in runtime.copiedInDebugWindow = true },
                privateKeyExportDestinationPicker: { _, _ in nil },
                groupImageSearchClient: DebugImageSearch(),
                groupImageSourceLoader: imageLoader,
                nip05Resolver: DebugAddressResolver(),
                mediaDiskCache: MessageMediaDiskCache(
                    directoryResolver: { cacheRoot }, keyProvider: { cacheKey }, keyDeleter: {}
                ),
                preferences: preferences,
                mediaDownloadDestinationStore: UserDefaultsMediaDownloadDestinationStore(
                    defaults: preferences.defaults, downloadsFolder: downloads),
                clientFactory: {
                    if let failure { throw failure }
                    return runtime
                }
            )
        }
    }

    /// Posts nothing, so a debug screen can never show a banner or change the app's notifications.
    final class DebugNotificationCenter: LocalNotificationCenter {
        func authorizationStatus() async -> LocalNotificationAuthorizationStatus { .denied }
        func requestAuthorization() async throws -> LocalNotificationAuthorizationStatus { .denied }
        func post(_ notification: LocalNotificationRequest) async throws {}
        func removeAllNotifications() {}
        func removeNotifications(
            forAccountIdHexes accountIdHexes: Set<String>, includingIdentifiers: [String]
        ) async {}
        // Current app also scopes removal to individual chats. Neither version sends notifications here.
        func removeNotifications(
            forAccountIdHexes accountIdHexes: Set<String>, groupIdHexes: Set<String>?, includingIdentifiers: [String]
        ) async {}
        func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {}
        func setResponseHandler(
            _ handler: @escaping @MainActor (LocalNotificationResponse, @escaping @MainActor () -> Void) -> Void
        ) {}
    }

    /// Keeps Launch at Login to itself.
    final class DebugLaunchAtLoginService: LaunchAtLoginServicing {
        private(set) var status = LaunchAtLoginStatus.notRegistered
        func register() { status = .enabled }
        func unregister() { status = .notRegistered }
        func openSystemSettings() {}
    }

    /// Pastes the made-up signer link, whatever is on the real clipboard.
    @MainActor private final class DebugSignerPasteboard: RemoteSignerPasteboard {
        let changeCount = 0
        func readString() -> String? { DebugFixtures.signerLink }
        func clearContents() {}
    }

    /// Finds the made-up pictures, whatever is searched for.
    nonisolated struct DebugImageSearch: GroupImageSearchClient {
        func searchImages(query: String, page: Int) async throws -> GroupImageSearchPage {
            let results = DebugPictures.Scene.allCases.map { scene in
                let url = "https://pictures.invalid/debug-screens/\(scene.rawValue).jpg"
                return GroupImageSearchResult(
                    id: scene.rawValue, title: scene.rawValue.capitalized, imageURL: url, thumbnailURL: url,
                    creator: "Priya", license: "by", attribution: nil, sourceURL: url, width: 480, height: 360,
                    licenseVersion: "4.0", licenseURL: "https://pictures.invalid/debug-screens/licence")
            }
            return GroupImageSearchPage(results: results, page: page, hasMorePages: false)
        }
    }

    /// Knows nobody, and asks no server.
    private struct DebugAddressResolver: NIP05Resolving {
        func accountReference(for identifier: String) async throws -> String { throw NIP05ResolutionError.notFound }
    }
#endif
