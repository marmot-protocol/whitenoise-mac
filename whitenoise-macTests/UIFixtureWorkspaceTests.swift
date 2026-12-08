import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// The `-uiFixture heavy-chat` launch is what every UI test starts from, so it has to reach the
/// heavy chat's transcript through the same steps the app shell takes: bootstrap, activate the
/// account's scope, open the selected chat's conversation window.
@MainActor
struct UIFixtureWorkspaceTests: WorkspaceTestSupport {
    /// Runs `body` on the fixture workspace with the heavy chat's conversation window open, as the
    /// shell opens it, then closes the account scope, so its subscriptions end with the test even
    /// when `body` throws.
    static func withHeavyChat(
        _ body: (WorkspaceState, AccountItem, ConversationViewModel) async throws -> Void
    ) async throws {
        let state = WorkspaceState.uiFixture(named: "heavy-chat")
        await state.bootstrap()
        let account = try #require(state.activeAccount)
        let chat = try #require(state.selectedChat)

        let session = SessionState()
        await session.activate(
            account: account,
            runtime: state.client,
            connectivityAvailable: true,
            preferences: state.preferences
        )
        do {
            let scope = try #require(session.accountScope)
            let model = scope.selectConversation(groupIdHex: chat.id)
            await waitUntil { model.snapshot != nil }
            try await body(state, account, model)
        } catch {
            await session.deactivate()
            throw error
        }
        await session.deactivate()
    }

    @Test func heavyChatFixtureOpensItsConversation() async throws {
        try await Self.withHeavyChat { state, _, model in
            #expect(state.phase == .ready)
            #expect(state.selectedChat?.id == "ui-fixture-heavy-chat")
            #expect(state.activeChats.count > 200)
            let messages = try #require(model.snapshot?.messages)
            #expect(messages.count == WorkspaceState.timelineWindowLimit)
            #expect(messages.contains { !$0.timeline.media.isEmpty })
            #expect(messages.contains { $0.references.reactions.totalCount > 0 })
        }
    }

    /// The search performance test types chat names; the fixture has to find them, or it measures
    /// five empty result lists.
    @Test func heavyChatFixtureSearchFindsChatsByName() async throws {
        try await Self.withHeavyChat { state, account, _ in
            let client = try #require(state.client)
            let query = try #require(ChatListSearchQuery.matches(text: "Launch", view: .chats))

            let ids = try await client.chatListQueryIds(accountRef: account.accountRef, query: query)

            let titles = state.activeChats.filter { ids.contains($0.id) }.map(\.title)
            #expect(titles.count == ids.count)
            #expect(titles.count == 44)
            #expect(titles.allSatisfy { $0.hasPrefix("Launch Review") })
        }
    }

    /// A fixture launch is the same app as a normal Debug one, so the shared media cache would be the
    /// development app's Application Support directory and keychain item. Its images go in its own.
    @Test func heavyChatFixtureCachesMediaInItsOwnDirectory() async throws {
        try await Self.withHeavyChat { state, _, _ in
            let cacheDirectory = try #require(state.mediaDiskCache.resolvedDirectoryURL)
            let fixtureRoot = URL(fileURLWithPath: state.storageRootPath, isDirectory: true)
            #expect(cacheDirectory.standardizedFileURL.path.hasPrefix(fixtureRoot.standardizedFileURL.path + "/"))
        }
    }

    /// The media cache keeps only bytes whose digest matches the reference, so a fixture image whose
    /// reference names other bytes is never cached and the warm-cache path goes unexercised.
    @Test func heavyChatFixtureMediaMatchesItsReferences() async throws {
        try await Self.withHeavyChat { state, account, model in
            let client = try #require(state.client)
            let references = try #require(model.snapshot?.messages).flatMap { message in
                message.timeline.media.compactMap { outcome -> MediaAttachmentReferenceFfi? in
                    if case .accepted(_, let reference) = outcome { return reference }
                    return nil
                }
            }
            #expect(!references.isEmpty)
            for reference in references.prefix(3) {
                let download = try await client.downloadMedia(
                    accountRef: account.accountRef, groupIdHex: model.groupIdHex, reference: reference)
                #expect(MessageMediaDiskCacheKey.plaintextDigest(for: download.plaintext) == reference.plaintextSha256)
            }
        }
    }

    /// A fixture launch gets its own in-memory throwaway preferences across core, feature, and
    /// account-scope stores: it starts from clean defaults, writes only to its ephemeral domain,
    /// and never reads or mutates `UserDefaults.standard` (issue #1029).
    @Test func heavyChatFixtureUsesThrowawayPreferencesAndLeavesStandardDefaultsUntouched() async throws {
        let standard = UserDefaults.standard
        let watchedKeys = [
            WorkspaceState.activeAccountKey,
            WorkspaceState.appearancePreferenceKey,
            AppLanguage.storageKey,
            WorkspaceState.chatListWidthKey,
            WorkspaceState.notificationPreviewModeKey,
            WorkspaceState.developerModeKey,
            WorkspaceState.streamingDebugModeKey,
            "whitenoise.mac.restoreLastSelectedChat",
            "whitenoise.mac.lastSelectedChatByAccountIdHex",
            UserDefaultsQuickReactionStore.storageKey,
            "whitenoise.mac.mediaDownloadAlwaysAsksWhereToSave",
            RemoteGIFLoadingPreference.storageKey,
            StickerLoadingPreference.storageKey,
            DictationPreference.storageKey,
            LinkPreviewPreference.storageKey,
            ChatEmojiRecents.key,
        ]
        let standardBefore: [String: String] = Dictionary(
            uniqueKeysWithValues: watchedKeys.map { ($0, String(describing: standard.object(forKey: $0))) }
        )

        try await Self.withHeavyChat { state, account, model in
            let fixtureDefaults = state.preferences.defaults
            #expect(fixtureDefaults !== standard)
            #expect(fixtureDefaults is EphemeralUserDefaults)

            // The fixture must start from clean defaults regardless of `UserDefaults.standard`.
            #expect(state.activeAccount != nil)
            #expect(state.appearancePreference == .system)
            #expect(state.languagePreference == .system)
            #expect(state.chatListWidth == ChatListWidthPolicy.defaultWidth)
            #expect(state.notificationPreviewMode == .full)
            #expect(!state.developerMode)
            #expect(!state.streamingDebugMode)
            #expect(!state.restoreLastSelectedChat)
            #expect(state.quickReactions == ChatReactionDefaults.quick)
            #expect(!state.mediaDownloadDestinationStore.alwaysAsksWhereToSave)
            #expect(!state.preferences.remoteGIFLoading.automaticallyLoads)
            #expect(!state.preferences.stickerLoading.automaticallyLoads)
            #expect(state.preferences.dictation.isEnabled)
            #expect(!state.preferences.linkPreview.showsPreviews)

            // Mutate every preference and verify all writes land in the fixture's ephemeral domain.
            state.appearancePreference = .light
            state.languagePreference = .german
            state.chatListWidth = ChatListWidthPolicy.minimumExpandedWidth
            state.notificationPreviewMode = .senderOnly
            state.developerMode = true
            state.streamingDebugMode = true
            state.setRestoreLastSelectedChat(true)
            state.selection = .chat("ui-fixture-chat-1")
            state.replaceQuickReaction(at: 0, with: "🎯")
            state.mediaDownloadDestinationStore.alwaysAsksWhereToSave = true
            state.preferences.remoteGIFLoading.setAutomaticallyLoads(true)
            state.preferences.stickerLoading.setAutomaticallyLoads(true)
            state.preferences.dictation.setEnabled(false)
            state.preferences.linkPreview.setShowsPreviews(true)
            ChatEmojiRecents.record("🎯", defaults: fixtureDefaults)
            StickerDefaultPackLedger(defaults: fixtureDefaults).record(
                ["30078:pubkey:pack"], accountRef: account.accountRef)
            await model.stickers?.loadInstalledIfNeeded()

            #expect(
                fixtureDefaults.string(forKey: WorkspaceState.appearancePreferenceKey)
                    == AppearancePreference.light.rawValue)
            #expect(fixtureDefaults.string(forKey: AppLanguage.storageKey) == AppLanguage.german.rawValue)
            #expect(
                fixtureDefaults.object(forKey: WorkspaceState.chatListWidthKey) as? Double
                    == Double(ChatListWidthPolicy.minimumExpandedWidth))
            #expect(
                fixtureDefaults.string(forKey: WorkspaceState.notificationPreviewModeKey)
                    == NotificationPreviewMode.senderOnly.rawValue)
            #expect(fixtureDefaults.bool(forKey: WorkspaceState.developerModeKey) == true)
            #expect(fixtureDefaults.bool(forKey: WorkspaceState.streamingDebugModeKey) == true)
            #expect(fixtureDefaults.bool(forKey: "whitenoise.mac.restoreLastSelectedChat") == true)
            #expect(fixtureDefaults.stringArray(forKey: UserDefaultsQuickReactionStore.storageKey)?.first == "🎯")
            #expect(fixtureDefaults.bool(forKey: "whitenoise.mac.mediaDownloadAlwaysAsksWhereToSave") == true)
            #expect(fixtureDefaults.bool(forKey: RemoteGIFLoadingPreference.storageKey) == true)
            #expect(fixtureDefaults.bool(forKey: StickerLoadingPreference.storageKey) == true)
            #expect(fixtureDefaults.object(forKey: DictationPreference.storageKey) as? Bool == false)
            #expect(fixtureDefaults.bool(forKey: LinkPreviewPreference.storageKey) == true)
            #expect(fixtureDefaults.stringArray(forKey: ChatEmojiRecents.key)?.first == "🎯")
            #expect(
                StickerDefaultPackLedger(defaults: fixtureDefaults).offered(accountRef: account.accountRef)
                    .contains("30078:pubkey:pack")
            )

            // Erasing app data on the fixture resets its own domain and still never touches `.standard`.
            state.resetToNewInstallState(storageRootPath: state.storageRootPath)
            #expect(!state.preferences.remoteGIFLoading.automaticallyLoads)
            #expect(!state.preferences.stickerLoading.automaticallyLoads)
            #expect(state.preferences.dictation.isEnabled)
            #expect(!state.preferences.linkPreview.showsPreviews)
            #expect(StickerDefaultPackLedger(defaults: fixtureDefaults).offered(accountRef: account.accountRef).isEmpty)

            for key in watchedKeys {
                #expect(String(describing: standard.object(forKey: key)) == standardBefore[key])
            }
            #expect(
                standard.object(forKey: StickerDefaultPackLedger.keyPrefix + account.accountRef) == nil
            )
        }
    }
}
