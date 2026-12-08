import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// The `-uiFixture heavy-chat` launch is what every UI test starts from, so it has to reach the
/// heavy chat's transcript through the same steps the app shell takes: bootstrap, activate the
/// account's scope, open the selected chat's conversation window.
@Suite(.serialized)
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
        await session.activate(account: account, runtime: state.client, connectivityAvailable: true)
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

    /// A fixture launch gets its own throwaway preferences: it must not inherit custom appearance,
    /// language, layout, notification, chat-restoration, quick-reaction, or download preferences
    /// from `UserDefaults.standard`, and changing them on the fixture must leave `UserDefaults.standard`
    /// untouched (issue #1029).
    @Test func heavyChatFixtureUsesThrowawayPreferencesAndLeavesStandardDefaultsUntouched() async throws {
        let standard = UserDefaults.standard
        let keysToRestore = [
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
        ]
        let saved: [String: Any?] = Dictionary(
            uniqueKeysWithValues: keysToRestore.map { ($0, standard.object(forKey: $0)) }
        )
        defer {
            for (key, value) in saved {
                restoreDefault(value, forKey: key)
            }
        }

        // Seed `UserDefaults.standard` with non-default developer preferences across every store.
        standard.set("a-real-account", forKey: WorkspaceState.activeAccountKey)
        standard.set(AppearancePreference.dark.rawValue, forKey: WorkspaceState.appearancePreferenceKey)
        standard.set(AppLanguage.spanish.rawValue, forKey: AppLanguage.storageKey)
        standard.set(Double(ChatListWidthPolicy.collapsedWidth), forKey: WorkspaceState.chatListWidthKey)
        standard.set(NotificationPreviewMode.hidden.rawValue, forKey: WorkspaceState.notificationPreviewModeKey)
        standard.set(true, forKey: WorkspaceState.developerModeKey)
        standard.set(true, forKey: WorkspaceState.streamingDebugModeKey)
        standard.set(true, forKey: "whitenoise.mac.restoreLastSelectedChat")
        standard.set(["a-real-account": "real-chat"], forKey: "whitenoise.mac.lastSelectedChatByAccountIdHex")
        standard.set(["🔥", "🎉", "🚀", "👀", "🙏", "💯"], forKey: UserDefaultsQuickReactionStore.storageKey)
        standard.set(true, forKey: "whitenoise.mac.mediaDownloadAlwaysAsksWhereToSave")

        try await Self.withHeavyChat { state, _, _ in
            // The fixture must start from clean defaults rather than inheriting the dev app's settings.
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

            // Mutating every preference on the fixture must leave `UserDefaults.standard` untouched.
            state.appearancePreference = .light
            state.languagePreference = .german
            state.chatListWidth = ChatListWidthPolicy.minimumExpandedWidth
            state.notificationPreviewMode = .senderOnly
            state.developerMode = true
            state.streamingDebugMode = false
            state.setRestoreLastSelectedChat(true)
            state.selection = .chat("ui-fixture-chat-1")
            state.replaceQuickReaction(at: 0, with: "🎯")
            state.mediaDownloadDestinationStore.alwaysAsksWhereToSave = false

            #expect(standard.string(forKey: WorkspaceState.activeAccountKey) == "a-real-account")
            #expect(
                standard.string(forKey: WorkspaceState.appearancePreferenceKey) == AppearancePreference.dark.rawValue
            )
            #expect(standard.string(forKey: AppLanguage.storageKey) == AppLanguage.spanish.rawValue)
            #expect(
                standard.object(forKey: WorkspaceState.chatListWidthKey) as? Double
                    == Double(ChatListWidthPolicy.collapsedWidth)
            )
            #expect(
                standard.string(forKey: WorkspaceState.notificationPreviewModeKey)
                    == NotificationPreviewMode.hidden.rawValue
            )
            #expect(standard.bool(forKey: WorkspaceState.developerModeKey) == true)
            #expect(standard.bool(forKey: WorkspaceState.streamingDebugModeKey) == true)
            #expect(standard.bool(forKey: "whitenoise.mac.restoreLastSelectedChat") == true)
            #expect(
                standard.dictionary(forKey: "whitenoise.mac.lastSelectedChatByAccountIdHex") as? [String: String]
                    == ["a-real-account": "real-chat"]
            )
            #expect(
                standard.stringArray(forKey: UserDefaultsQuickReactionStore.storageKey)
                    == ["🔥", "🎉", "🚀", "👀", "🙏", "💯"]
            )
            #expect(standard.bool(forKey: "whitenoise.mac.mediaDownloadAlwaysAsksWhereToSave") == true)
        }
    }

    /// Launching `-uiFixture` through `AppLaunchConfiguration.makeWorkspace()` must switch
    /// `AppLanguage` onto the fixture's throwaway defaults so `L10n.string(_:)` and
    /// `state.preferredLocale` never inherit a non-English language from `UserDefaults.standard`,
    /// and changing the language inside the fixture leaves `UserDefaults.standard` untouched.
    @Test func uiFixtureLaunchDoesNotInheritLanguageFromStandardDefaults() throws {
        let standard = UserDefaults.standard
        let previousLanguage = standard.object(forKey: AppLanguage.storageKey)
        let previousAppLanguageDefaults = AppLanguage.setDefaults(standard)
        defer {
            restoreDefault(previousLanguage, forKey: AppLanguage.storageKey)
            AppLanguage.setDefaults(previousAppLanguageDefaults)
        }

        standard.set(AppLanguage.spanish.rawValue, forKey: AppLanguage.storageKey)
        AppLanguage.refreshCachedLocale()
        #expect(L10n.string("Save") == "Guardar")

        AppLanguage.$systemLocaleOverride.withValue(Locale(identifier: AppLanguage.english.rawValue)) {
            let state = AppLaunchConfiguration(uiFixtureName: "heavy-chat", isUnitTestHost: false).makeWorkspace()

            #expect(state.languagePreference == .system)
            #expect(state.preferredLocale.identifier == AppLanguage.english.rawValue)
            #expect(L10n.string("Save") == "Save")

            state.languagePreference = .german
            #expect(L10n.string("Save") == "Speichern")
            #expect(standard.string(forKey: AppLanguage.storageKey) == AppLanguage.spanish.rawValue)
        }
    }
}
