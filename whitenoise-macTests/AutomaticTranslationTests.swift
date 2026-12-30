//
//  AutomaticTranslationTests.swift
//  whitenoise-macTests
//
//  Automatic translation of received messages (#1325): off by default, one choice per chat, quiet
//  about what it cannot translate, and always behind an explicit Translate.
//

import CryptoKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct AutomaticTranslationTests {
    private static let english = Locale.Language(identifier: "en")
    private static let french = Locale.Language(identifier: "fr")
    private static let spanish = Locale.Language(identifier: "es")

    /// One chat's model with its window and its automatic choice, which a test changes directly.
    @MainActor
    private final class Chat {
        var isAutomatic: Bool
        var visible: Set<String> = []
        var messages: [MessageItem] = []
        let translator = FakeMessageTranslator()
        private(set) var model: MessageTranslationViewModel!

        init(isAutomatic: Bool = true) {
            self.isAutomatic = isAutomatic
            model = MessageTranslationViewModel(
                target: AutomaticTranslationTests.english,
                isAutomatic: { [unowned self] in self.isAutomatic },
                visibleMessageIds: { [unowned self] in self.visible },
                source: { [unowned self] id in
                    self.messages.first { $0.id == id }.map {
                        MessageTranslationSource(plaintext: $0.body, isDeleted: $0.isDeleted)
                    }
                }
            )
        }

        /// Shows a window as the app does: the model's snapshot first, then the transcript's rows.
        func show(_ messages: [MessageItem], detectedAs language: Locale.Language? = spanish) {
            self.messages = messages
            for message in messages { translator.detectedLanguages[message.body] = language }
            model.reconcile()
            model.messagesDidLoad(messages)
        }

        func drain() async { await model.drain(using: translator) }

        /// Starts a drain and waits until the translator holds its call.
        func startHeldDrain() async -> Task<Void, Never> {
            translator.holdsTranslations = true
            let drain = Task { await self.drain() }
            #expect(await waitFor { self.translator.heldTranslationCount == 1 })
            return drain
        }

        func release() {
            translator.holdsTranslations = false
            translator.releaseHeldTranslations()
        }

        func shows(_ id: String) -> String? {
            if case .translated(let text, _) = model.phase(for: id) { text } else { nil }
        }
    }

    private static func message(
        _ id: String, _ body: String, isOutgoing: Bool = false, isDeleted: Bool = false
    ) -> MessageItem {
        MessageItem(
            id: id, groupIdHex: "group", senderAccountIdHex: isOutgoing ? "self" : "alice",
            senderName: isOutgoing ? "Me" : "Alice", body: body,
            sentAt: Date(timeIntervalSince1970: 1_800_000_000), isDeleted: isDeleted, isOutgoing: isOutgoing)
    }

    // MARK: What is translated

    @Test func nothingHappensWhileItIsOff() async {
        let chat = Chat(isAutomatic: false)

        chat.show([Self.message("m1", "Hola")])
        await chat.drain()

        #expect(chat.model.configuration == nil)
        #expect(chat.translator.translateCalls.isEmpty)
    }

    @Test func onlyReceivedMessagesWithWordsAreTranslated() async {
        let chat = Chat()

        chat.show([
            Self.message("own", "Mío", isOutgoing: true),
            Self.message("deleted", "Borrado", isDeleted: true),
            Self.message("link", "https://example.com"),
            Self.message("long", String(repeating: "Hola mundo ", count: 200)),
            Self.message("m1", "Hola"),
        ])
        #expect(chat.model.configuration != nil)
        await chat.drain()

        #expect(chat.translator.translateCalls == ["Hola"])
        #expect(chat.shows("m1") == "Translated: Hola")
    }

    @Test func whatIsOnScreenComesFirstThenTheNewest() async {
        let chat = Chat()
        chat.visible = ["m2"]

        chat.show([Self.message("m1", "uno"), Self.message("m2", "dos"), Self.message("m3", "tres")])
        await chat.drain()

        #expect(chat.translator.translateCalls == ["dos", "tres", "uno"])
    }

    /// The transcript hands the same messages over on every update.
    @Test func aMessageIsTranslatedOncePerRevision() async {
        let chat = Chat()
        chat.show([Self.message("m1", "Hola")])
        await chat.drain()
        chat.show([Self.message("m1", "Hola")])
        await chat.drain()
        #expect(chat.translator.translateCalls == ["Hola"])

        chat.show([Self.message("m1", "Adiós")])
        #expect(chat.model.phase(for: "m1") == nil)
        await chat.drain()

        #expect(chat.shows("m1") == "Translated: Adiós")
    }

    @Test func aMessageItCannotTranslateStaysQuietlyAsItIs() async {
        let chat = Chat()

        chat.show([Self.message("same", "Hello")], detectedAs: Self.english)
        await chat.drain()
        chat.show([Self.message("unknown", "jaja ok")], detectedAs: nil)
        await chat.drain()
        chat.translator.availabilityResult = .unsupported
        chat.show([Self.message("unsupported", "Hola")])
        await chat.drain()
        #expect(chat.translator.translateCalls.isEmpty)
        chat.translator.availabilityResult = .installed
        chat.translator.translateError = .other
        chat.show([Self.message("failed", "Adiós")])
        await chat.drain()

        #expect(chat.model.entries.isEmpty)
    }

    // MARK: Languages not on this Mac

    /// It never prompts for a download; once a manual Translate brought the language, the messages
    /// that waited for it follow.
    @Test func aMissingLanguageWaitsForAManualDownload() async {
        let chat = Chat()
        chat.translator.availabilityResult = .supported
        let messages = [Self.message("m1", "uno"), Self.message("m2", "dos")]
        chat.show(messages)
        await chat.drain()
        #expect(chat.translator.translateCalls.isEmpty)
        #expect(chat.model.entries.isEmpty)

        chat.model.request(MessageTranslationRequest(messages[0])!)
        chat.translator.translatedText = { [translator = chat.translator] text in
            translator.availabilityResult = .installed
            return "Translated: \(text)"
        }
        await chat.drain()

        #expect(chat.translator.translateCalls == ["uno", "dos"])
        #expect(chat.shows("m2") == "Translated: dos")
    }

    @Test func aLanguageInstalledElsewhereIsPickedUpWhenTheAppComesBack() async {
        let chat = Chat()
        chat.translator.availabilityResult = .supported
        chat.show([Self.message("m1", "Hola")])
        await chat.drain()

        chat.translator.availabilityResult = .installed
        chat.model.retryMissingLanguages()
        await chat.drain()

        #expect(chat.shows("m1") == "Translated: Hola")
    }

    // MARK: Room for an explicit Translate

    @Test func aManualRequestGoesAheadOfTheBacklog() async throws {
        let chat = Chat()
        let messages = (1...5).map { Self.message("m\($0)", "texto \($0)") }
        chat.show(messages)
        let drain = await chat.startHeldDrain()
        #expect(chat.translator.translateCalls == ["texto 5"])
        #expect(chat.model.phase(for: "m1") == nil)

        let action = try #require(MessageRowAction.translateAction(for: messages[0], translation: chat.model))
        #expect(action.title == L10n.string("Translate"))
        action.run()
        #expect(chat.model.phase(for: "m1") == .queued)
        chat.release()
        await drain.value

        #expect(chat.translator.translateCalls == ["texto 5", "texto 1", "texto 4", "texto 3", "texto 2"])
    }

    /// Asking for the very message being translated is answered by that translation.
    @Test func aManualRequestForTheMessageInFlightIsAnsweredOnce() async {
        let chat = Chat()
        let message = Self.message("m1", "Hola")
        chat.show([message])
        let drain = await chat.startHeldDrain()

        chat.model.request(MessageTranslationRequest(message)!)
        chat.release()
        await drain.value

        #expect(chat.shows("m1") == "Translated: Hola")
        #expect(chat.translator.translateCalls == ["Hola"])
        // It was asked for, so it outlives automatic mode.
        chat.isAutomatic = false
        chat.model.automaticModeDidChange()
        #expect(chat.shows("m1") == "Translated: Hola")
    }

    // MARK: Late results

    @Test func anEditOrDeleteWhileTranslatingDropsTheResult() async {
        for replacement in [Self.message("m1", "Adiós"), Self.message("m1", "Hola", isDeleted: true)] {
            let chat = Chat()
            chat.show([Self.message("m1", "Hola")])
            let drain = await chat.startHeldDrain()

            chat.translator.translateError = nil
            chat.messages = [replacement]
            chat.model.reconcile()
            chat.release()
            await drain.value

            #expect(chat.model.phase(for: "m1") == nil)
        }
    }

    @Test func aNewTargetDropsTheResultAndStartsOver() async {
        let chat = Chat()
        chat.show([Self.message("m1", "Hola")])
        let drain = await chat.startHeldDrain()

        chat.model.setTarget(Self.french)
        chat.release()
        await drain.value
        #expect(chat.model.phase(for: "m1") == nil)
        await chat.drain()

        #expect(chat.shows("m1") == "Translated: Hola")
        #expect(chat.model.entries["m1"]?.key.target == "fr")
    }

    @Test func leavingTheChatDropsTheResult() async {
        let chat = Chat()
        chat.show([Self.message("m1", "Hola"), Self.message("m2", "Adiós")])
        let drain = await chat.startHeldDrain()

        chat.model.stop()
        chat.release()
        await drain.value

        #expect(chat.model.entries.isEmpty)
        #expect(chat.translator.translateCalls == ["Adiós"])
    }

    @Test func aCancelledSessionLeavesTheMessageForTheNextOne() async {
        let chat = Chat()
        chat.show([Self.message("m1", "Hola")])
        let drain = await chat.startHeldDrain()
        drain.cancel()
        await drain.value
        #expect(chat.model.phase(for: "m1") == nil)

        chat.translator.holdsTranslations = false
        await chat.drain()

        #expect(chat.shows("m1") == "Translated: Hola")
    }

    // MARK: Turning it on and off

    @Test func turningItOnTranslatesWhatIsLoadedAndOffPutsTheOriginalsBack() async {
        let chat = Chat(isAutomatic: false)
        let messages = [Self.message("m1", "uno"), Self.message("m2", "dos"), Self.message("m3", "tres")]
        chat.show(messages)
        chat.model.request(MessageTranslationRequest(messages[0])!)
        await chat.drain()

        chat.isAutomatic = true
        chat.model.automaticModeDidChange()
        await chat.drain()
        #expect(messages.allSatisfy { chat.shows($0.id) != nil })
        chat.model.showOriginal(messageId: "m3")

        chat.isAutomatic = false
        chat.model.automaticModeDidChange()

        #expect(chat.shows("m1") == "Translated: uno")
        #expect(chat.model.phase(for: "m2") == nil)
        #expect(
            chat.model.phase(for: "m3") == .showingOriginal(text: "Translated: tres", sourceLanguage: Self.spanish))
    }

    @Test func showOriginalIsNotUndoneByTheNextUpdate() async {
        let chat = Chat()
        chat.show([Self.message("m1", "Hola")])
        await chat.drain()
        chat.model.showOriginal(messageId: "m1")

        chat.show([Self.message("m1", "Hola"), Self.message("m2", "Adiós")])
        await chat.drain()

        #expect(chat.shows("m1") == nil)
        #expect(chat.shows("m2") == "Translated: Adiós")
    }

    @Test func aTranslationGoesWithItsMessageAndComesBackWithIt() async {
        let chat = Chat()
        chat.show([Self.message("m1", "Hola")])
        await chat.drain()

        chat.show([Self.message("m2", "Adiós")])
        #expect(chat.model.entries["m1"] == nil)
        chat.show([Self.message("m1", "Hola"), Self.message("m2", "Adiós")])
        await chat.drain()

        #expect(chat.shows("m1") == "Translated: Hola")
    }

    // MARK: Settings

    @Test func itIsOffByDefaultAndAChatCanDiffer() {
        let store = InMemoryMessageTranslationSettingsStore()
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice", store: store, defaultLanguage: { Self.english })
        var changes = 0
        settings.automaticDidChange = { changes += 1 }
        #expect(!settings.isAutomatic(inChat: "a"))
        #expect(settings.automaticMode(forChat: "a") == .accountDefault)

        settings.setAutomaticMode(.on, forChat: "a")
        #expect(settings.isAutomatic(inChat: "a"))
        #expect(!settings.isAutomatic(inChat: "b"))
        settings.setAutomatic(true)
        settings.setAutomaticMode(.off, forChat: "a")
        settings.setTargetLanguage(Self.french)
        settings.setTargetLanguage(nil)

        let reopened = MessageTranslationSettingsViewModel(
            accountId: "alice", store: store, defaultLanguage: { Self.english })
        #expect(!reopened.isAutomatic(inChat: "a"))
        #expect(reopened.isAutomatic(inChat: "b"))
        #expect(changes == 3)

        settings.setAutomatic(false)
        settings.setAutomaticMode(.accountDefault, forChat: "a")
        #expect(store.records["alice"] == nil)
    }

    @Test func aChoiceThatCannotBeSavedDoesNotTakeEffect() {
        let store = InMemoryMessageTranslationSettingsStore()
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice", store: store, defaultLanguage: { Self.english })
        store.failsWrites = true

        settings.setAutomatic(true)
        settings.setAutomaticMode(.on, forChat: "a")
        #expect(!settings.isAutomatic(inChat: "a"))
        #expect(!settings.isAutomatic)
        #expect(settings.automaticSaveFailed)

        store.failsWrites = false
        settings.setAutomatic(true)
        #expect(settings.isAutomatic)
        #expect(!settings.automaticSaveFailed)
    }

    @Test func theFileKeepsTheChoicesAndReadsRecordsFromBeforeThem() throws {
        let root = TestStorageRoot.isolated.resolvedPath()
        let store = MessageTranslationSettingsFileStore(storageRootPath: root)
        let record = MessageTranslationSettingsRecord(
            targetLanguage: "fr", isAutomatic: true, automaticByChat: ["a": false, "b": true])
        try store.write(record, forAccountId: "alice")
        #expect(try store.load(forAccountId: "alice") == record)

        try Data(#"{"version":1,"accountId":"old","targetLanguage":"de"}"#.utf8)
            .write(to: Self.settingsFile(ofAccount: "old", under: root))
        #expect(try store.load(forAccountId: "old") == MessageTranslationSettingsRecord(targetLanguage: "de"))
    }

    @Test func eachAccountReadsOnlyItsOwnFile() throws {
        let root = TestStorageRoot.isolated.resolvedPath()
        let store = MessageTranslationSettingsFileStore(storageRootPath: root)
        let alice = MessageTranslationSettingsRecord(targetLanguage: "fr", automaticByChat: ["a": true])
        let bob = MessageTranslationSettingsRecord(targetLanguage: "de", automaticByChat: ["b": false])
        try store.write(alice, forAccountId: "alice")
        try store.write(bob, forAccountId: "bob")
        #expect(try store.load(forAccountId: "alice") == alice)
        #expect(try store.load(forAccountId: "bob") == bob)

        // Bob's record in Alice's file is not hers, and Bob still has his own.
        let aliceFile = Self.settingsFile(ofAccount: "alice", under: root)
        try Data(contentsOf: Self.settingsFile(ofAccount: "bob", under: root)).write(to: aliceFile)
        #expect(try store.load(forAccountId: "alice") == nil)
        #expect(try store.load(forAccountId: "bob") == bob)

        // A damaged file reads as no choices, and the next save replaces it.
        try Data("damaged".utf8).write(to: aliceFile)
        #expect(try store.load(forAccountId: "alice") == nil)
        try store.update(forAccountId: "alice") { $0.targetLanguage = "es" }
        #expect(try store.load(forAccountId: "alice")?.targetLanguage == "es")
        #expect(try store.load(forAccountId: "bob") == bob)
    }

    /// Where the store keeps an account's record: the file is named by the digest of the account id.
    private static func settingsFile(ofAccount accountId: String, under root: String) -> URL {
        let digest = SHA256.hash(data: Data(accountId.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL(fileURLWithPath: root).appendingPathComponent("Message Translation")
            .appendingPathComponent(digest).appendingPathExtension("json")
    }

    @Test func aDeletedChatsChoiceIsForgotten() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let accountId = try #require(workspace.activeAccount?.id)
        let store = MessageTranslationSettingsFileStore(storageRootPath: runtime.storageRootPath)
        let settings = MessageTranslationSettingsViewModel(accountId: accountId, store: store)
        settings.setAutomaticMode(.on, forChat: "group")
        settings.setAutomaticMode(.on, forChat: "other")

        await workspace.deleteGroupLocally(groupIdHex: "group")
        #expect(try store.load(forAccountId: accountId)?.automaticByChat == ["other": true])
        // The open settings still remember it; their next save does not write it back.
        settings.setAutomatic(true)

        #expect(try store.load(forAccountId: accountId)?.automaticByChat == ["other": true])
    }

    @Test func aReplacedChatsChoiceGoesToItsSuccessorUnlessThatHasItsOwn() throws {
        let root = TestStorageRoot.isolated.resolvedPath()
        let store = MessageTranslationSettingsFileStore(storageRootPath: root)
        try store.write(
            MessageTranslationSettingsRecord(automaticByChat: ["a": false, "b": true, "c": false]),
            forAccountId: "alice")

        for (old, new) in [("a", "a2"), ("b", "c"), ("unknown", "d")] {
            MessageTranslationSettingsFileStore.moveChat(
                from: old, to: new, accountId: "alice", storageRootPath: root)
        }

        #expect(try store.load(forAccountId: "alice")?.automaticByChat == ["a2": false, "c": false])
    }

    /// The account's default is On and the chat is Off: it must not start translating.
    @Test func anUpgradedChatKeepsItsChoiceInTheOpenAccount() async throws {
        let (workspace, account, runtime) = try await launchWithAChatTurnedOff()
        let scope = AccountScope(account: account, runtime: runtime)
        var changes = 0
        scope.translationSettings.automaticDidChange = { changes += 1 }

        replaceChat(in: runtime)
        await workspace.reloadChats(forceFreshSnapshot: true)

        let stored = try MessageTranslationSettingsFileStore(storageRootPath: runtime.storageRootPath)
            .load(forAccountId: account.id)
        #expect(stored?.automaticByChat == ["new": false])
        #expect(scope.translationSettings.automaticMode(forChat: "new") == .off)
        #expect(scope.translationSettings.automaticMode(forChat: "group") == .accountDefault)
        #expect(changes == 1)
        await scope.cancelAll()
    }

    /// The upgrade came in before this launch, so only the settings file still names the old chat.
    @Test func aChatUpgradedBeforeLaunchKeepsItsChoice() async throws {
        let (_, account, runtime) = try await launchWithAChatTurnedOff()
        replaceChat(in: runtime)

        let relaunched = WorkspaceState(clientFactory: { runtime })
        await relaunched.bootstrap()

        let stored = try MessageTranslationSettingsFileStore(storageRootPath: runtime.storageRootPath)
            .load(forAccountId: account.id)
        #expect(stored?.automaticByChat == ["new": false])
    }

    private func launchWithAChatTurnedOff() async throws -> (WorkspaceState, AccountItem, FakeMarmotRuntime) {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installGroup(messageGroup())
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let account = try #require(workspace.activeAccount)
        try MessageTranslationSettingsFileStore(storageRootPath: runtime.storageRootPath).write(
            MessageTranslationSettingsRecord(isAutomatic: true, automaticByChat: ["group": false]),
            forAccountId: account.id)
        return (workspace, account, runtime)
    }

    /// From here on MDK lists "new" in place of "group", and answers for the old id with the new chat.
    private func replaceChat(in runtime: FakeMarmotRuntime) {
        var successor = messageGroup()
        successor.groupIdHex = "new"
        runtime.groups = [successor]
        runtime.reinitSuccessorIds = ["group": "new"]
    }

    // MARK: Wiring

    @Test func theAccountsAndTheChatsChoicesReachAnOpenConversation() async {
        let account = desktopAccount()
        let scope = AccountScope(
            account: AccountItem(summary: account), runtime: FakeMarmotRuntime(accounts: [account]),
            translationSettingsStore: InMemoryMessageTranslationSettingsStore())
        let translation = scope.conversationModel(groupIdHex: "group").translation
        translation.messagesDidLoad([Self.message("m1", "Hola")])
        #expect(translation.configuration == nil)

        scope.translationSettings.setAutomaticMode(.off, forChat: "group")
        scope.translationSettings.setAutomatic(true)
        #expect(translation.configuration == nil)
        scope.translationSettings.setAutomaticMode(.accountDefault, forChat: "group")

        #expect(translation.configuration != nil)
        await scope.cancelAll()
    }
}
