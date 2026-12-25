// coverage:ignore-file
//
//  DebugFixtures.swift
//
//  The made-up profiles, runtime and workspace every part of Debug Screens builds on. Nothing here
//  reads or writes the development app's data, keychain, preferences or notifications.
//

#if DEBUG
    import CryptoKit
    import Foundation
    import MarmotKit

    nonisolated enum DebugFixtures {
        static let accountIdHex = String(repeating: "a11c", count: 16)
        static let profileName = "Alice"
        static let otherAccountIdHex = String(repeating: "b0b0", count: 16)
        static let groupIdHex = String(repeating: "9d", count: 32)

        static let account = makeAccount()
        static let otherAccount = AccountSummaryFfi(
            label: "debug-bob",
            accountIdHex: otherAccountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )

        static func makeAccount(external: Bool = false, unlinked: Bool = false) -> AccountSummaryFfi {
            AccountSummaryFfi(
                label: "debug-alice",
                accountIdHex: accountIdHex,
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
            runtime.installProfile(
                accountIdHex: accountIdHex,
                profile: UserProfileMetadataFfi(
                    name: profileName,
                    displayName: profileName,
                    about: nil,
                    picture: nil,
                    nip05: nil,
                    lud16: nil
                )
            )
            // Answered, so the diagnostics question never covers a screen.
            runtime.usageSettings.decision = .declined
            // As every released MarmotKit is.
            runtime.deviceGroupsEnabled = true
            return runtime
        }

        static func group(id: String = groupIdHex, name: String) -> AppGroupRecordFfi {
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

        /// A workspace on `runtime` that keeps everything it stores in throwaway places.
        @MainActor
        static func makeWorkspace(runtime: FakeMarmotRuntime, signedIn: Bool = false) -> WorkspaceState {
            let cacheRoot = URL(fileURLWithPath: runtime.storageRootPath)
                .appendingPathComponent("media-cache", isDirectory: true)
            let cacheKey = SymmetricKey(size: .bits256)
            let workspace = WorkspaceState(
                accounts: signedIn ? runtime.storedAccounts.map { AccountItem(summary: $0) } : [],
                localNotificationCenter: DebugNotificationCenter(),
                appActivityProvider: { true },
                appActivationHandler: { _ in },
                conversationWindowVisibilityProvider: { false },
                mediaDiskCache: MessageMediaDiskCache(
                    directoryResolver: { cacheRoot }, keyProvider: { cacheKey }, keyDeleter: {}
                ),
                preferences: AppPreferencesStore.makeEphemeral(),
                clientFactory: { runtime }
            )
            return workspace
        }
    }

    /// Posts nothing, so a debug screen can never show a banner or change the app's notifications.
    final class DebugNotificationCenter: LocalNotificationCenter {
        func authorizationStatus() async -> LocalNotificationAuthorizationStatus { .denied }
        func requestAuthorization() async throws -> LocalNotificationAuthorizationStatus { .denied }
        func post(_ notification: LocalNotificationRequest) async throws {}
        func removeNotifications(
            forAccountIdHexes accountIdHexes: Set<String>, includingIdentifiers: [String]
        ) async {}
        func removeDeliveredNotifications(withIdentifiers identifiers: [String]) async {}
        func setResponseHandler(
            _ handler: @escaping @MainActor (LocalNotificationResponse, @escaping @MainActor () -> Void) -> Void
        ) {}
    }

#endif
