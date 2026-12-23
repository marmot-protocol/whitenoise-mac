//
//  MessageTranslationTests.swift
//  whitenoise-macTests
//
//  Manual Translate / Show Original (#1325): the per-conversation model, its stale-result
//  checks, the menu gate and the account's target-language settings. Every translation goes
//  through `FakeMessageTranslator`; Apple's framework cannot run in the test host.
//

import Foundation
import MarmotKit
import Testing
import Translation

@testable import whitenoise_mac

@MainActor
private final class TranslationSources {
    var sources: [String: MessageTranslationSource] = [:]

    func set(_ messageId: String, plaintext: String, isDeleted: Bool = false) {
        sources[messageId] = MessageTranslationSource(plaintext: plaintext, isDeleted: isDeleted)
    }
}

/// Holds `isInstalled` answers while `holds` is set, so a test can look between the list being
/// replaced and the checks landing.
@MainActor
private final class InstallCheckGate {
    var holds = false
    private var waiter: CheckedContinuation<Void, Never>?

    var isHolding: Bool { waiter != nil }

    func answer() async -> Bool {
        if holds {
            await withCheckedContinuation { waiter = $0 }
        }
        return true
    }

    func release() {
        holds = false
        waiter?.resume()
        waiter = nil
    }
}

extension MessageTranslationRequest {
    /// A request built from the revision whose text is `text`, as the menu builds one from a row
    /// whose `wireBody` is that text.
    fileprivate init(messageId: String, text: String) {
        self.init(messageId: messageId, text: text, sourceDigest: MessageTranslationSource.digest(of: text))
    }
}

@MainActor
struct MessageTranslationTests {
    private static let english = Locale.Language(identifier: "en")
    private static let french = Locale.Language(identifier: "fr")
    private static let spanish = Locale.Language(identifier: "es")

    private func makeModel(
        target: Locale.Language = Self.english,
        isAvailable: Bool = true
    ) -> (MessageTranslationViewModel, TranslationSources) {
        let sources = TranslationSources()
        let model = MessageTranslationViewModel(
            target: target,
            isAvailable: { isAvailable },
            source: { sources.sources[$0] }
        )
        return (model, sources)
    }

    private func incomingMessage(
        id: String = "m1",
        body: String = "Hola, ¿cómo estás?",
        isOutgoing: Bool = false,
        isDeleted: Bool = false
    ) -> MessageItem {
        MessageItem(
            id: id,
            groupIdHex: "group",
            senderAccountIdHex: isOutgoing ? "self" : "alice",
            senderName: isOutgoing ? "Me" : "Alice",
            body: body,
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isDeleted: isDeleted,
            isOutgoing: isOutgoing
        )
    }

    /// Starts a drain the way the host's closure does, and waits until the fake holds its call.
    private func startHeldDrain(
        _ model: MessageTranslationViewModel,
        translator: FakeMessageTranslator
    ) async -> Task<Void, Never> {
        translator.holdsTranslations = true
        let drain = Task { await model.drain(using: translator) }
        _ = await waitFor { translator.heldTranslationCount == 1 }
        return drain
    }

    // MARK: Translate, Show Original, Show Translation

    @Test func translateThenShowOriginalThenShowTranslationCallsTheTranslatorOnce() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        let translator = FakeMessageTranslator()

        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        #expect(model.phase(for: "m1") == .queued)
        #expect(model.configuration != nil)
        await model.drain(using: translator)

        #expect(model.phase(for: "m1") == .translated(text: "Translated: Hola", sourceLanguage: Self.spanish))
        model.showOriginal(messageId: "m1")
        #expect(model.phase(for: "m1") == .showingOriginal(text: "Translated: Hola", sourceLanguage: Self.spanish))
        model.showTranslation(messageId: "m1")
        #expect(model.phase(for: "m1") == .translated(text: "Translated: Hola", sourceLanguage: Self.spanish))
        // Translate from the menu again while the original shows also reuses the cached text.
        model.showOriginal(messageId: "m1")
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        await model.drain(using: translator)

        #expect(model.phase(for: "m1") == .translated(text: "Translated: Hola", sourceLanguage: Self.spanish))
        #expect(translator.translateCalls == ["Hola"])
    }

    @Test func aRequestWhileDrainingJoinsTheQueueWithoutRestartingTheSession() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Uno")
        sources.set("m2", plaintext: "Dos")
        let translator = FakeMessageTranslator()
        model.request(MessageTranslationRequest(messageId: "m1", text: "Uno"))
        let drain = await startHeldDrain(model, translator: translator)
        let configuration = model.configuration

        model.request(MessageTranslationRequest(messageId: "m2", text: "Dos"))
        #expect(model.configuration == configuration)
        translator.holdsTranslations = false
        translator.releaseHeldTranslations()
        await drain.value

        #expect(translator.translateCalls == ["Uno", "Dos"])
        #expect(model.phase(for: "m2") == .translated(text: "Translated: Dos", sourceLanguage: Self.spanish))
    }

    @Test func aRequestAfterTheQueueEmptiedRestartsTheSession() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Uno")
        sources.set("m2", plaintext: "Dos")
        model.request(MessageTranslationRequest(messageId: "m1", text: "Uno"))
        await model.drain(using: FakeMessageTranslator())
        let configuration = model.configuration

        model.request(MessageTranslationRequest(messageId: "m2", text: "Dos"))

        #expect(model.configuration != configuration)
    }

    // MARK: Stale results

    @Test func anEditWhileTranslatingDiscardsTheResult() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        let translator = FakeMessageTranslator()
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        let drain = await startHeldDrain(model, translator: translator)

        sources.set("m1", plaintext: "Hola, editado")
        model.reconcile()
        translator.releaseHeldTranslations()
        await drain.value

        #expect(model.phase(for: "m1") == nil)
        #expect(model.entries.isEmpty)
    }

    @Test func anEditAfterTranslatingPutsTheOriginalBack() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        await model.drain(using: FakeMessageTranslator())
        #expect(model.phase(for: "m1") != nil)

        sources.set("m1", plaintext: "Adiós")
        model.reconcile()

        #expect(model.phase(for: "m1") == nil)
    }

    @Test func aDeleteWhileTranslatingDropsTheEntry() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        let translator = FakeMessageTranslator()
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        let drain = await startHeldDrain(model, translator: translator)

        sources.set("m1", plaintext: "Hola", isDeleted: true)
        model.reconcile()
        translator.releaseHeldTranslations()
        await drain.value

        #expect(model.entries.isEmpty)
    }

    @Test func aMessageTheWindowNoLongerHoldsKeepsItsTranslation() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        await model.drain(using: FakeMessageTranslator())

        sources.sources["m1"] = nil
        model.reconcile()

        #expect(model.phase(for: "m1") == .translated(text: "Translated: Hola", sourceLanguage: Self.spanish))
    }

    @Test func aDeletedMessageIsNotTranslated() {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola", isDeleted: true)

        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))

        #expect(model.entries.isEmpty)
        #expect(model.configuration == nil)
    }

    @Test func aTargetChangeWhileTranslatingDiscardsTheLateResultAndUsesTheNewTarget() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        let translator = FakeMessageTranslator()
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        let drain = await startHeldDrain(model, translator: translator)
        let oldConfiguration = model.configuration

        model.setTarget(Self.french)
        #expect(model.configuration != oldConfiguration)
        #expect(model.configuration?.target?.minimalIdentifier == "fr")
        translator.releaseHeldTranslations()
        await drain.value
        #expect(model.entries.isEmpty)

        translator.holdsTranslations = false
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        await model.drain(using: translator)

        #expect(model.entries["m1"]?.key.target == "fr")
        #expect(translator.availabilityCalls.last?.minimalIdentifier == "fr")
        #expect(model.phase(for: "m1") == .translated(text: "Translated: Hola", sourceLanguage: Self.spanish))
    }

    /// SwiftUI cancels the old session's task only after the configuration changes, so the old
    /// drain can still be running when a request for the new target arrives. It must leave that
    /// request to the new session rather than translate it into the old language.
    @Test func theOldTargetsDrainLeavesANewTargetRequestToTheNewSession() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        sources.set("m2", plaintext: "Adiós")
        let oldSession = FakeMessageTranslator()
        oldSession.target = Self.english
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        let oldDrain = await startHeldDrain(model, translator: oldSession)

        model.setTarget(Self.french)
        model.request(MessageTranslationRequest(messageId: "m2", text: "Adiós"))
        #expect(!model.isDraining)
        oldSession.releaseHeldTranslations()
        await oldDrain.value

        #expect(oldSession.translateCalls == ["Hola"])
        #expect(model.phase(for: "m2") == .queued)
        let newSession = FakeMessageTranslator()
        newSession.target = Self.french
        await model.drain(using: newSession)
        #expect(newSession.translateCalls == ["Adiós"])
        #expect(newSession.availabilityCalls.map(\.minimalIdentifier) == ["fr"])
        #expect(model.phase(for: "m2") == .translated(text: "Translated: Adiós", sourceLanguage: Self.spanish))
    }

    @Test func tearingDownCancelsThePendingCallAndAppliesNothing() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        let translator = FakeMessageTranslator()
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        let drain = await startHeldDrain(model, translator: translator)

        // Leaving the chat or switching accounts: the model stops and the host view goes, which
        // cancels the closure's task.
        model.stop()
        drain.cancel()
        await drain.value

        #expect(model.entries.isEmpty)
        #expect(model.configuration == nil)
        #expect(translator.heldTranslationCount == 0)
    }

    @Test func aCancelledDrainRequeuesTheTranslationForTheNextSession() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        let translator = FakeMessageTranslator()
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        let drain = await startHeldDrain(model, translator: translator)

        // The host view went away while the model stayed (Settings replaced the conversation).
        drain.cancel()
        await drain.value
        #expect(model.phase(for: "m1") == .queued)

        translator.holdsTranslations = false
        await model.drain(using: translator)

        #expect(model.phase(for: "m1") == .translated(text: "Translated: Hola", sourceLanguage: Self.spanish))
    }

    // MARK: Recovery

    @Test func aDeclinedDownloadCanBeTriedAgainOnceTheLanguageIsInstalled() async {
        let (model, sources) = makeModel()
        sources.set("m1", plaintext: "Hola")
        let translator = FakeMessageTranslator()
        translator.availabilityResult = .supported
        translator.translateError = .other
        model.request(MessageTranslationRequest(messageId: "m1", text: "Hola"))
        await model.drain(using: translator)
        #expect(model.phase(for: "m1") == .failed(.downloadCancelled))

        translator.availabilityResult = .installed
        translator.translateError = nil
        model.retry(messageId: "m1")
        #expect(model.phase(for: "m1") == .queued)
        await model.drain(using: translator)

        #expect(model.phase(for: "m1") == .translated(text: "Translated: Hola", sourceLanguage: Self.spanish))
    }

    @Test func anUnsupportedPairNamesTheDetectedSource() async {
        let japanese = Locale.Language(identifier: "ja")
        let translator = FakeMessageTranslator()
        translator.detectedLanguages["こんにちは"] = japanese
        translator.availabilityResult = .unsupported

        let phase = await MessageTranslationViewModel.translate("こんにちは", into: Self.english, using: translator)

        #expect(phase == .failed(.unsupportedPair(source: japanese)))
        #expect(translator.translateCalls.isEmpty)
    }

    @Test func anUnsupportedPairingErrorFromTheSessionIsAnUnsupportedPair() async {
        let translator = FakeMessageTranslator()
        translator.translateError = .unsupportedLanguagePairing

        let phase = await MessageTranslationViewModel.translate("Hola", into: Self.english, using: translator)

        #expect(phase == .failed(.unsupportedPair(source: nil)))
    }

    @Test func anUnidentifiedLanguageMapsToItsOwnFailure() async {
        let translator = FakeMessageTranslator()
        translator.availabilityError = .unableToIdentifyLanguage

        let phase = await MessageTranslationViewModel.translate("hmm", into: Self.english, using: translator)

        #expect(phase == .failed(.unidentifiedLanguage))
    }

    @Test func aMessageAlreadyInTheTargetIsNotSentToTheTranslator() async {
        let translator = FakeMessageTranslator()
        translator.detectedLanguages["Good morning everyone"] = Locale.Language(identifier: "en")

        let phase = await MessageTranslationViewModel.translate(
            "Good morning everyone", into: Locale.Language(identifier: "en-GB"), using: translator)

        #expect(phase == .failed(.alreadyInTarget))
        #expect(translator.translateCalls.isEmpty)
    }

    @Test func anInstalledPairThatStillFailsIsAPlainFailure() async {
        let translator = FakeMessageTranslator()
        translator.translateError = .other

        let phase = await MessageTranslationViewModel.translate("Hola", into: Self.english, using: translator)

        #expect(phase == .failed(.failed))
    }

    // MARK: Menu gate

    @Test func translateIsOfferedOnAReceivedTextMessage() {
        let (model, sources) = makeModel()
        let message = incomingMessage()
        sources.set(message.id, plaintext: message.body)

        let action = MessageRowAction.translateAction(for: message, translation: model)

        #expect(action?.kind == .translate)
        #expect(action?.title == L10n.string("Translate"))
        #expect(action?.menuSection == .compose)
        action?.run()
        #expect(model.phase(for: message.id) == .queued)
        #expect(model.entries[message.id]?.request.text == message.trimmedBody)
    }

    /// The menu was built from one revision and the message was edited before the click: the
    /// old text must not be translated and stored under the new revision's digest.
    @Test func aRequestFromAnOlderRevisionIsIgnored() {
        let (model, sources) = makeModel()
        let message = incomingMessage(body: "Hola")
        let action = MessageRowAction.translateAction(for: message, translation: model)
        sources.set(message.id, plaintext: "Hola, editado")

        action?.run()

        #expect(action != nil)
        #expect(model.entries.isEmpty)
        #expect(model.configuration == nil)
    }

    /// The window's record holds npub tokens where the bubble shows names; the digest is taken from
    /// the row's `wireBody`, so a mention does not make every request look stale.
    @Test func aMessageWithAMentionIsTranslatedWithItsNamesShown() {
        let (model, sources) = makeModel()
        let wire = "Hola nostr:npub1alice"
        let message = MessageItem(
            id: "m1",
            groupIdHex: "group",
            senderAccountIdHex: "alice",
            senderName: "Alice",
            body: "Hola @Alice",
            wireBody: wire,
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: false
        )
        sources.set(message.id, plaintext: wire + "\n")

        MessageRowAction.translateAction(for: message, translation: model)?.run()

        #expect(model.phase(for: message.id) == .queued)
        #expect(model.entries[message.id]?.request.text == "Hola @Alice")
    }

    @Test func translateIsNotOfferedOnOwnDeletedOrMediaOnlyMessages() {
        let (model, _) = makeModel()

        #expect(MessageRowAction.translateAction(for: incomingMessage(isOutgoing: true), translation: model) == nil)
        #expect(MessageRowAction.translateAction(for: incomingMessage(isDeleted: true), translation: model) == nil)
        #expect(MessageRowAction.translateAction(for: incomingMessage(body: "   "), translation: model) == nil)
    }

    /// A GIF's body is its Giphy envelope, an emoji has no language, and a bare link or mention is
    /// not words: each would end in "Couldn't detect the language" or a translated URL.
    @Test func translateIsNotOfferedOnGifsEmojiOrBareLinks() {
        let (model, sources) = makeModel()
        let npub = "npub1alyce"
        let gif = incomingMessage(
            id: "gif", body: "https://media1.giphy.com/media/abc123/giphy.gif\nvia GIPHY · Hola amigos")
        #expect(gif.remoteGiphyMedia != nil)
        let emoji = incomingMessage(id: "emoji", body: "🎉")
        let emojiOnly = incomingMessage(id: "emojis", body: "🎉🎉 👍")
        let link = incomingMessage(id: "link", body: "https://example.com/path nostr:npub1alyce")
        let mention = MessageItem(
            id: "mention",
            groupIdHex: "group",
            senderAccountIdHex: "alice",
            senderName: "Alice",
            body: "@Alice",
            contentMarkdown: MarkdownDocumentFfi(
                blocks: [
                    .paragraph(inlines: [.nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: npub))])
                ],
                truncated: false
            ),
            mentionNames: [npub: "Alice"],
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: false
        )
        for message in [gif, emoji, emojiOnly, link, mention] {
            sources.set(message.id, plaintext: message.wireBody)
            #expect(
                MessageRowAction.translateAction(for: message, translation: model) == nil,
                "\(message.id) offered Translate")
        }
    }

    /// The translation is drawn as plain text, so the translator gets the rendered words: no
    /// emphasis or code markers, a link's label without its URL, a mention's name, no code block.
    @Test func markdownIsSentAsTheTextTheBubbleShows() {
        let (model, sources) = makeModel()
        let npub = "npub1alyce"
        let wire = "**Hola** [mira esto](https://example.com) nostr:\(npub)\n\n```\nlet x = 1\n```"
        let message = MessageItem(
            id: "m1",
            groupIdHex: "group",
            senderAccountIdHex: "alice",
            senderName: "Alice",
            body: wire,
            contentMarkdown: MarkdownDocumentFfi(
                blocks: [
                    .paragraph(inlines: [
                        .strong(children: [.text(content: "Hola")]),
                        .text(content: " "),
                        .link(
                            dest: "https://example.com",
                            title: nil,
                            children: [.text(content: "mira esto")],
                            classification: .web,
                            verdict: .inert
                        ),
                        .text(content: " "),
                        .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: npub)),
                    ]),
                    .codeBlock(kind: .fenced, info: "", content: "let x = 1\n"),
                ],
                truncated: false
            ),
            mentionNames: [npub: "Alice"],
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: false
        )
        sources.set(message.id, plaintext: wire)

        MessageRowAction.translateAction(for: message, translation: model)?.run()

        let text = model.entries[message.id]?.request.text
        #expect(text?.hasPrefix("Hola mira esto ") == true)
        #expect(text?.contains("Alice") == true)
        #expect(text?.contains("*") == false)
        #expect(text?.contains("https://") == false)
        #expect(text?.contains("let x") == false)
    }

    @Test func translateIsNotOfferedWhereTranslationIsUnavailable() {
        let (model, _) = makeModel(isAvailable: false)

        #expect(MessageRowAction.translateAction(for: incomingMessage(), translation: model) == nil)
    }

    @Test func theMenuItemFollowsTheTranslationPhase() async {
        let (model, sources) = makeModel()
        let message = incomingMessage()
        sources.set(message.id, plaintext: message.body)
        let translator = FakeMessageTranslator()
        model.request(MessageTranslationRequest(messageId: message.id, text: message.trimmedBody))
        // On its way: the bubble shows the progress, the menu offers nothing.
        #expect(MessageRowAction.translateAction(for: message, translation: model) == nil)

        await model.drain(using: translator)
        let showOriginal = MessageRowAction.translateAction(for: message, translation: model)
        #expect(showOriginal?.title == L10n.string("Show Original"))
        showOriginal?.run()

        let showTranslation = MessageRowAction.translateAction(for: message, translation: model)
        #expect(showTranslation?.title == L10n.string("Show Translation"))
        showTranslation?.run()
        #expect(model.phase(for: message.id)?.isInFlight == false)
        #expect(translator.translateCalls.count == 1)
    }

    @Test func translateSitsAfterCopyTextInTheMessageMenu() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        let (model, _) = makeModel()

        let kinds = MessageRowAction.all(for: incomingMessage(), workspace: state, translation: model).map(\.kind)

        let copy = kinds.firstIndex(of: .copy)
        let translate = kinds.firstIndex(of: .translate)
        #expect(copy != nil && translate != nil)
        if let copy, let translate { #expect(translate == copy + 1) }
    }

    // MARK: Bubble content

    @Test func theBubbleShowsNothingExtraForAnUntranslatedMessage() {
        #expect(MessageTranslationContent(phase: nil, target: Self.english) == nil)
        #expect(MessageTranslationContent(phase: .translating, target: Self.english) == .translating)
    }

    /// Show Original must not lose the translation: the original comes back with a link under it
    /// that returns to the translation already made.
    @Test func showOriginalKeepsAWayBackToTheTranslation() {
        #expect(
            MessageTranslationContent(
                phase: .showingOriginal(text: "Hi", sourceLanguage: Self.spanish), target: Self.english) == .original)
        #expect(
            MessageTranslationContent(
                phase: .showingOriginal(text: "Hi", sourceLanguage: nil), target: Self.english) == .original)
    }

    @Test func failuresOfferTheirOneWayForward() {
        let english = Locale(identifier: "en")
        let declined = MessageTranslationContent(
            phase: .failed(.downloadCancelled), target: Self.english, locale: english)
        let unsupported = MessageTranslationContent(
            phase: .failed(.unsupportedPair(source: Self.spanish)), target: Self.english, locale: english)
        let unidentified = MessageTranslationContent(
            phase: .failed(.unidentifiedLanguage), target: Self.english, locale: english)

        guard case .failure(_, let declinedRecovery) = declined,
            case .failure(_, let unsupportedRecovery) = unsupported,
            case .failure(_, let unidentifiedRecovery) = unidentified
        else {
            Issue.record("expected failure content")
            return
        }
        #expect(declinedRecovery == .tryAgain)
        #expect(unsupportedRecovery == .openSettings)
        #expect(unidentifiedRecovery == nil)
    }

    /// The status lines follow the locale the bubble is drawn in (the app language from the
    /// environment), not only the cached process-wide one, so a language switch re-renders them.
    @Test func statusLinesAreWrittenInTheGivenLocale() {
        let spanish = Locale(identifier: "es")
        let content = MessageTranslationContent(
            phase: .failed(.alreadyInTarget), target: Self.english, locale: spanish)

        let expected = String(
            format: L10n.string("Already in %@", locale: spanish),
            MessageTranslationSettingsViewModel.displayName(for: Self.english, locale: spanish))
        #expect(content == .failure(message: expected, recovery: nil))
        #expect(expected.contains("inglés"))
    }

    // MARK: Settings

    @Test func theSettingsStoreRoundTripsAndKeepsAccountsApart() throws {
        let root = TestStorageRoot.isolated.resolvedPath()
        let store = MessageTranslationSettingsFileStore(storageRootPath: root)

        try store.write(MessageTranslationSettingsRecord(targetLanguage: "fr"), forAccountId: "alice")
        try store.write(MessageTranslationSettingsRecord(targetLanguage: "de"), forAccountId: "bob")
        let reopened = MessageTranslationSettingsFileStore(storageRootPath: root)

        #expect(try reopened.load(forAccountId: "alice")?.targetLanguage == "fr")
        #expect(try reopened.load(forAccountId: "bob")?.targetLanguage == "de")
        #expect(try reopened.load(forAccountId: "carol") == nil)
        try reopened.remove(forAccountId: "alice")
        #expect(try reopened.load(forAccountId: "alice") == nil)
        #expect(try reopened.load(forAccountId: "bob")?.targetLanguage == "de")
        #expect(root.hasPrefix(TestStorageRoot.isolated.resolvedPath()))
    }

    @Test func theSettingsModelPersistsTheChosenTargetAndNotifiesConversations() {
        let store = InMemoryMessageTranslationSettingsStore()
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice", store: store, defaultLanguage: { Self.english })
        var notified: [String] = []
        settings.targetDidChange = { notified.append($0.minimalIdentifier) }
        #expect(settings.targetLanguage.minimalIdentifier == "en")
        #expect(settings.chosenLanguage == nil)

        settings.setTargetLanguage(Self.french)

        #expect(store.records["alice"]?.targetLanguage == "fr")
        #expect(notified == ["fr"])
        let reopened = MessageTranslationSettingsViewModel(
            accountId: "alice", store: store, defaultLanguage: { Self.english })
        #expect(reopened.targetLanguage.minimalIdentifier == "fr")

        settings.setTargetLanguage(nil)
        #expect(store.records["alice"] == nil)
        #expect(notified == ["fr", "en"])
    }

    /// With no explicit choice the target follows the app language, also when it changes while
    /// the account is open; an explicit choice does not move.
    @Test func aFollowedTargetMovesWithTheAppLanguage() {
        var appLanguage = Self.spanish
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice", store: InMemoryMessageTranslationSettingsStore(), defaultLanguage: { appLanguage })
        var notified: [String] = []
        settings.targetDidChange = { notified.append($0.minimalIdentifier) }
        #expect(settings.targetLanguage.minimalIdentifier == "es")

        appLanguage = Self.english
        settings.appLanguageDidChange()

        #expect(settings.targetLanguage.minimalIdentifier == "en")
        #expect(notified == ["en"])

        settings.setTargetLanguage(Self.french)
        appLanguage = Self.spanish
        settings.appLanguageDidChange()

        #expect(settings.targetLanguage.minimalIdentifier == "fr")
        #expect(notified == ["en", "fr"])
    }

    @Test func aChoiceThatCannotBeSavedDoesNotTakeEffect() {
        let store = InMemoryMessageTranslationSettingsStore()
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice", store: store, defaultLanguage: { Self.english })
        var notified: [String] = []
        settings.targetDidChange = { notified.append($0.minimalIdentifier) }
        store.failsWrites = true

        settings.setTargetLanguage(Self.french)

        #expect(settings.saveFailed)
        #expect(settings.chosenLanguage == nil)
        #expect(settings.targetLanguage.minimalIdentifier == "en")
        #expect(notified.isEmpty)

        store.failsWrites = false
        settings.setTargetLanguage(Self.french)

        #expect(!settings.saveFailed)
        #expect(settings.targetLanguage.minimalIdentifier == "fr")
        #expect(notified == ["fr"])
    }

    @Test func theTargetMatchesAPickerLanguageOfTheSameLanguage() async {
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice",
            store: InMemoryMessageTranslationSettingsStore(),
            catalog: MessageTranslationLanguageCatalog(
                supportedLanguages: { ["en-US", "es-ES", "fr-FR"].map(Locale.Language.init(identifier:)) },
                isInstalled: { language, _ in language.languageCode?.identifier == "en" }
            ),
            defaultLanguage: { Self.spanish }
        )

        await settings.loadLanguages(locale: Locale(identifier: "en"))

        #expect(settings.isAvailable)
        #expect(settings.languages.count == 3)
        #expect(settings.selectedOptionID == Locale.Language(identifier: "es-ES").minimalIdentifier)
        #expect(settings.languages.first { $0.language.languageCode?.identifier == "en" }?.isInstalled == true)
        #expect(settings.languages.first { $0.language.languageCode?.identifier == "fr" }?.isInstalled == false)
    }

    @Test func thePickerOffersTheWayBackToTheAppLanguage() async {
        let store = InMemoryMessageTranslationSettingsStore()
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice",
            store: store,
            catalog: MessageTranslationLanguageCatalog(
                supportedLanguages: { ["en", "fr"].map(Locale.Language.init(identifier:)) },
                isInstalled: { _, _ in true }
            ),
            defaultLanguage: { Self.english }
        )
        await settings.loadLanguages(locale: Locale(identifier: "en"))
        let section = MessageTranslationSettingsSection.self
        #expect(section.selectedTag(in: settings) == section.followsAppLanguageTag)

        section.select("fr", in: settings)
        #expect(section.selectedTag(in: settings) == "fr")
        #expect(store.records["alice"]?.targetLanguage == "fr")

        section.select(section.followsAppLanguageTag, in: settings)
        #expect(settings.chosenLanguage == nil)
        #expect(settings.targetLanguage.minimalIdentifier == "en")
        #expect(store.records["alice"] == nil)
        #expect(section.selectedTag(in: settings) == section.followsAppLanguageTag)
    }

    @Test func reloadingTheLanguagesKeepsWhatIsKnownAboutInstalls() async {
        let gate = InstallCheckGate()
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice",
            store: InMemoryMessageTranslationSettingsStore(),
            catalog: MessageTranslationLanguageCatalog(
                supportedLanguages: { ["en", "fr"].map(Locale.Language.init(identifier:)) },
                isInstalled: { _, _ in await gate.answer() }
            ),
            defaultLanguage: { Self.english }
        )
        #expect(!settings.hasCheckedInstalls)
        await settings.loadLanguages(locale: Locale(identifier: "en"))
        #expect(settings.languages.allSatisfy { $0.isInstalled == true })
        #expect(settings.hasCheckedInstalls)

        gate.holds = true
        let reload = Task { await settings.loadLanguages(locale: Locale(identifier: "en")) }
        _ = await waitFor { gate.isHolding }
        // The list was replaced and its first check is held: the earlier answers still show.
        #expect(settings.languages.count == 2)
        #expect(settings.languages.allSatisfy { $0.isInstalled == true })
        #expect(settings.hasCheckedInstalls)
        gate.release()
        await reload.value
    }

    /// Settings whose Mac has `installed` downloaded and answers as Apple does: a pair is installed
    /// only when both its languages are, by their exact identifiers.
    private static func settings(
        appLanguage: String, preferred: [String], offered: [String], installed: Set<String>
    ) -> MessageTranslationSettingsViewModel {
        MessageTranslationSettingsViewModel(
            accountId: "alice",
            store: InMemoryMessageTranslationSettingsStore(),
            catalog: MessageTranslationLanguageCatalog(
                supportedLanguages: { offered.map(Locale.Language.init(identifier:)) },
                isInstalled: { language, reference in
                    #expect(!MessageLanguageDetection.isSameLanguage(language, reference))
                    return installed.isSuperset(of: [language.minimalIdentifier, reference.minimalIdentifier])
                },
                preferredLanguages: { preferred.map(Locale.Language.init(identifier:)) }
            ),
            defaultLanguage: { Locale.Language(identifier: appLanguage) }
        )
    }

    @Test(arguments: [
        // Apple Translation has no Finnish.
        ("fi", ["fi-FI"]),
        // Offered, but not downloaded.
        ("de", ["de-DE"]),
        // Every reference is English, which cannot be asked about itself.
        ("en", ["en-US"]),
        // A region Apple does not list stands for the language it does.
        ("es-CL", ["es-CL", "en-CL"]),
    ])
    func downloadedLanguagesAreFoundWhateverTheAppLanguage(appLanguage: String, preferred: [String]) async {
        let settings = Self.settings(
            appLanguage: appLanguage, preferred: preferred,
            offered: ["de", "en", "en-GB", "es", "es-MX", "fr"], installed: ["en", "es"])

        await settings.loadLanguages(locale: Locale(identifier: "en"))

        #expect(settings.languages.allSatisfy { $0.isInstalled != nil })
        #expect(Set(settings.languages.filter { $0.isInstalled == true }.map(\.id)) == ["en", "es"])
    }

    /// English is not on this Mac, so only the person's own languages can tell.
    @Test func aPreferredRegionFindsTheLanguagesDownloadedWithoutEnglish() async {
        let settings = Self.settings(
            appLanguage: "fi", preferred: ["es-CL"], offered: ["en", "es", "fr"], installed: ["es", "fr"])

        await settings.loadLanguages(locale: Locale(identifier: "en"))

        #expect(Set(settings.languages.filter { $0.isInstalled == true }.map(\.id)) == ["es", "fr"])
    }

    /// Apple answers for pairs only, so nothing can tell English alone on this Mac from no language
    /// at all. The others are known not to be here either way.
    @Test(arguments: [["en"], []])
    func englishStaysUnresolvedWithNoOtherLanguageDownloaded(installed: Set<String>) async {
        let settings = Self.settings(
            appLanguage: "en", preferred: ["en-US"], offered: ["de", "en", "es"], installed: installed)

        await settings.loadLanguages(locale: Locale(identifier: "en"))

        #expect(settings.hasCheckedInstalls)
        #expect(settings.languages.filter { $0.isInstalled == nil }.map(\.id) == ["en"])
        #expect(settings.languages.filter { $0.isInstalled == false }.map(\.id) == ["de", "es"])
        let list = ComposerTranslationLanguageList(
            languages: settings.languages, isChecked: settings.hasCheckedInstalls, query: "",
            locale: Locale(identifier: "en"))
        #expect(list.sections.map(\.group) == [.unknown, .needsDownload])
    }

    @Test func aScriptlessChineseTargetIsSimplified() {
        let plain = Locale.Language(identifier: "zh")
        #expect(MessageLanguageDetection.isSameLanguage(plain, Locale.Language(identifier: "zh-Hans")))
        #expect(!MessageLanguageDetection.isSameLanguage(plain, Locale.Language(identifier: "zh-Hant")))
        #expect(MessageLanguageDetection.isSameLanguage(Self.english, Locale.Language(identifier: "en-GB")))
    }

    @Test func noSupportedLanguagesMeansTranslationIsUnavailable() async {
        let settings = MessageTranslationSettingsViewModel(
            accountId: "alice",
            store: InMemoryMessageTranslationSettingsStore(),
            catalog: MessageTranslationLanguageCatalog(supportedLanguages: { [] }, isInstalled: { _, _ in false }),
            defaultLanguage: { Self.english }
        )

        await settings.loadLanguages()

        #expect(!settings.isAvailable)
    }

    @Test func removingAnAccountForgetsItsTranslationSettings() async throws {
        let primary = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [primary, signedOutBackupAccount()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let account = try #require(state.accounts.first { $0.id == primary.label })
        let store = MessageTranslationSettingsFileStore(storageRootPath: runtime.storageRootPath)
        try store.write(MessageTranslationSettingsRecord(targetLanguage: "fr"), forAccountId: account.id)
        try store.write(MessageTranslationSettingsRecord(targetLanguage: "de"), forAccountId: "someone-else")

        await state.removeAccount(account)

        #expect(runtime.removedAccountRefs == [primary.label])
        #expect(try store.load(forAccountId: account.id) == nil)
        #expect(try store.load(forAccountId: "someone-else")?.targetLanguage == "de")
    }

    /// A scope takes its catalog through `init`, so a test never reaches Apple's framework.
    @Test func theAccountScopeAsksTheCatalogItIsGiven() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var asked = 0
        let scope = AccountScope(
            account: AccountItem(summary: account),
            runtime: runtime,
            translationSettingsStore: InMemoryMessageTranslationSettingsStore(),
            translationCatalog: MessageTranslationLanguageCatalog(
                supportedLanguages: {
                    asked += 1
                    return []
                },
                isInstalled: { _, _ in false }
            )
        )

        scope.start(connectivityAvailable: false)
        _ = await waitFor { !scope.translationSettings.isAvailable }

        #expect(asked == 1)
        #expect(!scope.translationSettings.isAvailable)
        await scope.cancelAll()
    }

    @Test func aTargetChangeReachesTheAccountsOpenConversations() async {
        let accountIdHex = desktopAccount().accountIdHex
        let account = AccountItem(
            id: accountIdHex, accountRef: accountIdHex, displayName: "Desktop", accountIdHex: accountIdHex)
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let store = InMemoryMessageTranslationSettingsStore()
        store.records[account.id] = MessageTranslationSettingsRecord(targetLanguage: "de")
        let scope = AccountScope(account: account, runtime: runtime, translationSettingsStore: store)
        let conversation = scope.conversationModel(groupIdHex: messageGroup().groupIdHex)
        #expect(conversation.translation.target.minimalIdentifier == "de")

        scope.translationSettings.setTargetLanguage(Self.french)

        #expect(conversation.translation.target.minimalIdentifier == "fr")
        await scope.cancelAll()
    }

    @Test func translatableTextCollectsDetailsSummaryAndNestedBlocks() {
        let message = MessageItem(
            id: "details-1",
            groupIdHex: "group",
            senderAccountIdHex: "alice",
            senderName: "Alice",
            body: "<details><summary>Resumen</summary>\n\nHola mundo\n</details>",
            contentMarkdown: MarkdownDocumentFfi(
                blocks: [
                    .details(
                        summary: [.text(content: "Resumen")],
                        open: false,
                        body: [
                            .paragraph(inlines: [.text(content: "Hola mundo")]),
                            .codeBlock(kind: .fenced, info: "", content: "let x = 1"),
                        ],
                        blankLinesBefore: Data([0])
                    )
                ],
                truncated: false
            ),
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isDeleted: false,
            isOutgoing: false
        )

        #expect(MessageTranslationText.translatable(message) == "Resumen\n\nHola mundo")
    }
}
