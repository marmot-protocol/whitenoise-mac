//
//  ComposerTranslationTests.swift
//  whitenoise-macTests
//
//  Translating the composer's draft: the entities kept out of the translation, the fallback when
//  a translator rewrites placeholders, and the model that ties a preview to the exact draft,
//  destination and language it was made for. Every translation goes through a fake; Apple's
//  framework cannot run in the test host.
//

import Foundation
import Testing
import Translation

@testable import whitenoise_mac

/// A translator that rewrites what it is given with `transform`, for placeholders a real model
/// might drop, double or respace.
@MainActor
private final class TransformingTranslator: MessageTranslating {
    var target: Locale.Language?
    let transform: (String) -> String
    /// Thrown for a call `failsOn` picks, as a piece too short to identify might.
    let failure: MessageTranslatorError?
    let failsOn: (String) -> Bool
    /// The language the framework says each input came from.
    let source: (String) -> Locale.Language
    private(set) var calls: [String] = []

    init(
        target: Locale.Language? = nil,
        failure: MessageTranslatorError? = nil,
        failsOn: @escaping (String) -> Bool = { _ in true },
        source: @escaping (String) -> Locale.Language = { _ in Locale.Language(identifier: "es") },
        transform: @escaping (String) -> String
    ) {
        self.target = target
        self.failure = failure
        self.failsOn = failsOn
        self.source = source
        self.transform = transform
    }

    func dominantLanguage(of text: String) -> Locale.Language? { nil }

    func availability(for text: String, to target: Locale.Language) async throws -> MessageTranslationAvailability {
        .installed
    }

    func translate(_ text: String) async throws -> MessageTranslatorOutput {
        calls.append(text)
        if let failure, failsOn(text) { throw failure }
        return MessageTranslatorOutput(text: transform(text), sourceLanguage: source(text))
    }
}

@MainActor
struct ComposerTranslationTests {
    private static let english = Locale.Language(identifier: "en")
    private static let german = Locale.Language(identifier: "de")
    private static let spanish = Locale.Language(identifier: "es")
    private static let npub = "npub1alice"

    private static func draft(
        _ text: String,
        mentions: [ComposerMentionSelection] = [],
        chatId: String = "chat-1",
        accountId: String = "account-1",
        editing: String? = nil
    ) -> ComposerTranslationDraft {
        ComposerTranslationDraft(
            accountId: accountId, chatId: chatId, editedMessageID: editing, text: text, mentions: mentions)
    }

    private static func mention(_ name: String, in text: String) -> ComposerMentionSelection {
        let range = (text as NSString).range(of: name)
        return ComposerMentionSelection(range: range, displayText: name, npub: npub)
    }

    /// A model whose language detection never answers, so nothing is refused as "already in".
    private static func model(target: Locale.Language? = english) -> ComposerTranslationViewModel {
        ComposerTranslationViewModel(settings: nil, target: target, detectLanguage: { _ in nil })
    }

    // MARK: Entities

    @Test func planKeepsMentionsLinksEmojiAndCodeOutOfTheTranslation() {
        let text = "Hola @Alice, mira https://example.com/a?b=1 y nostr:nevent1abc :marmot: con `git pull` hoy"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])

        #expect(
            plan.entities.map(\.text) == [
                "@Alice", "https://example.com/a?b=1", "nostr:nevent1abc", ":marmot:", "`git pull`",
            ])
        #expect(plan.maskedText == "Hola {0}, mira {1} y {2} {3} con {4} hoy")
        #expect(plan.hasTranslatableText)
        #expect(!plan.detectionText.contains("example.com"))
        // A time is not a shortcode.
        #expect(ComposerTranslationPlan(text: "Nos vemos a las 10:30:00", mentions: []).entities.isEmpty)
    }

    @Test func digitShortcodesAreKeptButTimesAndRatiosStayProse() {
        let plan = ComposerTranslationPlan(text: "Genial :100: y :1st_place: a las 10:30:00, 1:2:3", mentions: [])
        #expect(plan.entities.map(\.text) == [":100:", ":1st_place:"])
    }

    @Test func aCodeSpanStaysWholeAroundALinkAndKeepsAPickedMentionInside() {
        let linked = ComposerTranslationPlan(text: "Corre `curl https://example.com/a` ahora", mentions: [])
        #expect(linked.entities.map(\.text) == ["`curl https://example.com/a`"])

        let text = "Escribe `ping @Alice` ya"
        let mentioned = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])
        // One placeholder for the whole span, so the translator cannot split or reorder its code.
        #expect(mentioned.entities.map(\.text) == ["`ping @Alice`"])
        #expect(mentioned.maskedText == "Escribe {0} ya")
        #expect(mentioned.textPieces == ["Escribe ", " ya"])
    }

    @Test func aDoubleBacktickSpanKeepsItsSingleBackticksAndAMentionInside() {
        let text = "Escribe ``ping `@Alice` ahora`` ya"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])

        #expect(plan.entities.map(\.text) == ["``ping `@Alice` ahora``"])
        #expect(plan.entities.first?.mentions.map(\.range) == [NSRange(location: 8, length: 6)])
        #expect(plan.textPieces == ["Escribe ", " ya"])
    }

    @Test func aFencedCodeBlockComesBackByteIdentical() async {
        let block = "```swift\nlet saludo = \"hola mundo\" // `ok` https://example.com\nprint(saludo)\n```"
        let text = "Prueba esto:\n\(block)\nGracias"
        let plan = ComposerTranslationPlan(text: text, mentions: [])
        #expect(plan.entities.map(\.text) == [block])

        let translator = TransformingTranslator { $0.uppercased() }
        let outcome = await ComposerDraftTranslator.translate(
            plan, into: Self.english, sourceLanguage: Self.spanish, using: translator)

        guard case .translated(let result) = outcome else {
            Issue.record("Expected a translation, got \(String(describing: outcome))")
            return
        }
        #expect(result.text == "PRUEBA ESTO:\n\(block)\nGRACIAS")
        #expect(translator.calls.allSatisfy { !$0.contains("saludo") })
    }

    @Test func aCodeSpanHoldingAMentionMovesAsOneAndKeepsTheMentionMarked() throws {
        let text = "Escribe `ping @Alice` y mira https://example.com"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])

        let result = try #require(plan.restore("Look at {1} and type {0}", sourceLanguage: nil))

        #expect(result.text == "Look at https://example.com and type `ping @Alice`")
        #expect(result.mentions.map { (result.text as NSString).substring(with: $0.range) } == ["@Alice"])
        #expect(result.mentions.first?.npub == Self.npub)
    }

    @Test func restorePutsEntitiesBackAndMarksMentionsAtTheirNewRanges() throws {
        let text = "Hola @Alice, mira https://example.com"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])

        // A translation that moves the mention after the link.
        let result = try #require(plan.restore("Look at {1}, {0}!", sourceLanguage: Self.spanish))

        #expect(result.text == "Look at https://example.com, @Alice!")
        #expect(result.mentions.count == 1)
        let mention = try #require(result.mentions.first)
        #expect((result.text as NSString).substring(with: mention.range) == "@Alice")
        #expect(mention.npub == Self.npub)
    }

    @Test func restoreRefusesPlaceholdersTheTranslatorLostDoubledOrRewrote() {
        let text = "Hola @Alice, mira https://example.com"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])

        #expect(plan.restore("Hello, look at {1}", sourceLanguage: nil) == nil)
        #expect(plan.restore("Hello {0} {0}, look at {1}", sourceLanguage: nil) == nil)
        #expect(plan.restore("Hello { 0 }, look at {1}", sourceLanguage: nil) == nil)
        #expect(plan.restore("Hello {0}, look at {7}", sourceLanguage: nil) == nil)
    }

    @Test func aDraftThatAlreadyHasBracesIsNotMasked() {
        let plan = ComposerTranslationPlan(text: "usa {nombre} en https://example.com", mentions: [])
        #expect(plan.maskedText == nil)
    }

    @Test func aMentionWhoseRangeNoLongerHoldsItsNameIsProse() {
        let stale = ComposerMentionSelection(range: NSRange(location: 0, length: 6), displayText: "@Alice", npub: "n")
        let plan = ComposerTranslationPlan(text: "Hola amigo", mentions: [stale])
        #expect(plan.entities.isEmpty)
    }

    @Test func aDraftOfOnlyEntitiesHasNothingToTranslate() {
        let plan = ComposerTranslationPlan(text: "https://example.com :marmot:", mentions: [])
        #expect(!plan.hasTranslatableText)
    }

    @Test func relocateFollowsEditsAndDropsAMentionThePersonRemoved() {
        let mentions = [
            ComposerMentionSelection(range: NSRange(location: 6, length: 6), displayText: "@Alice", npub: "a"),
            ComposerMentionSelection(range: NSRange(location: 17, length: 4), displayText: "@Bob", npub: "b"),
        ]
        let edited = "Hi there @Alice, and goodbye"
        let relocated = ComposerTranslationPlan.relocate(mentions, in: edited)

        #expect(relocated.count == 1)
        #expect(relocated.first?.npub == "a")
        #expect(relocated.first.map { (edited as NSString).substring(with: $0.range) } == "@Alice")
    }

    @Test func relocateKeepsMentionsThePersonReorderedWithoutOverlapping() {
        let mentions = [
            ComposerMentionSelection(range: NSRange(location: 3, length: 6), displayText: "@Alice", npub: "a"),
            ComposerMentionSelection(range: NSRange(location: 14, length: 4), displayText: "@Bob", npub: "b"),
            ComposerMentionSelection(range: NSRange(location: 23, length: 6), displayText: "@Alice", npub: "c"),
        ]
        // Bob moved in front, and only one "@Alice" is left for the two Alice mentions.
        let edited = "Hi @Bob and @Alice"
        let relocated = ComposerTranslationPlan.relocate(mentions, in: edited)

        #expect(relocated.map(\.npub) == ["b", "a"])
        #expect(relocated.map { (edited as NSString).substring(with: $0.range) } == ["@Bob", "@Alice"])
    }

    // MARK: Translating

    @Test func wholeDraftTranslationKeepsEntitiesExactly() async throws {
        let text = "Hola @Alice, mira https://example.com"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])
        let translator = TransformingTranslator {
            $0.replacingOccurrences(of: "Hola", with: "Hello")
                .replacingOccurrences(of: "mira", with: "look at")
        }

        let outcome = await ComposerDraftTranslator.translate(
            plan, into: Self.english, sourceLanguage: Self.spanish, using: translator)

        guard case .translated(let result) = outcome else {
            Issue.record("Expected a translation, got \(String(describing: outcome))")
            return
        }
        #expect(result.text == "Hello @Alice, look at https://example.com")
        #expect(translator.calls == ["Hola {0}, mira {1}"])
        #expect(result.mentions.map { (result.text as NSString).substring(with: $0.range) } == ["@Alice"])
    }

    @Test func aTranslatorThatDropsPlaceholdersFallsBackToPieceByPiece() async throws {
        let text = "Hola @Alice, mira https://example.com ahora"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])
        // Strips every placeholder, as a model rewriting "{0}" might.
        let translator = TransformingTranslator { input in
            input.replacingOccurrences(of: #"\{\d+\}"#, with: "", options: .regularExpression).uppercased()
        }

        let outcome = await ComposerDraftTranslator.translate(
            plan, into: Self.english, sourceLanguage: Self.spanish, using: translator)

        guard case .translated(let result) = outcome else {
            Issue.record("Expected a translation, got \(String(describing: outcome))")
            return
        }
        // The pieces are translated alone, the whitespace around each kept as written.
        #expect(result.text == "HOLA @Alice, MIRA https://example.com AHORA")
        #expect(Array(translator.calls.dropFirst()) == ["Hola", ", mira", "ahora"])
        #expect(result.mentions.map { (result.text as NSString).substring(with: $0.range) } == ["@Alice"])
    }

    @Test func aPieceByPieceFallbackThatTranslatesNothingIsAFailureNotAPreview() async {
        let text = "Hola @Alice, mira https://example.com"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])
        // The whole draft loses its placeholders, and no piece alone can be identified.
        let translator = TransformingTranslator(
            failure: .unableToIdentifyLanguage, failsOn: { !$0.contains("{") },
            transform: { $0.replacingOccurrences(of: #"\{\d+\}"#, with: "", options: .regularExpression) })

        let outcome = await ComposerDraftTranslator.translate(
            plan, into: Self.english, sourceLanguage: Self.spanish, using: translator)

        #expect(outcome == .failed(.unidentifiedLanguage))
        #expect(translator.calls.count == 3)
    }

    @Test func aPieceAlreadyInTheTargetStaysAsWrittenAndIsNotTheSource() async {
        let text = "Hola @Alice, see you at https://example.com"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])
        // Loses the placeholders, so each piece goes alone; the English one comes back as English.
        let translator = TransformingTranslator(
            source: {
                $0.contains("see") && !$0.contains("{")
                    ? Locale.Language(identifier: "en") : Locale.Language(identifier: "es")
            },
            transform: { $0.replacingOccurrences(of: #"\{\d+\}"#, with: "", options: .regularExpression).uppercased() })

        let outcome = await ComposerDraftTranslator.translate(
            plan, into: Self.english, sourceLanguage: nil, using: translator)

        guard case .translated(let result) = outcome else {
            Issue.record("Expected a translation, got \(String(describing: outcome))")
            return
        }
        #expect(result.text == "HOLA @Alice, see you at https://example.com")
        #expect(result.sourceLanguage?.minimalIdentifier == "es")
    }

    @Test func aPieceByPieceFallbackWhollyInTheTargetIsAFailure() async {
        let text = "Hello @Alice, see you at https://example.com"
        let plan = ComposerTranslationPlan(text: text, mentions: [Self.mention("@Alice", in: text)])
        let translator = TransformingTranslator(
            // The whole draft reads as Spanish to the framework; each piece alone, as English.
            source: { Locale.Language(identifier: $0.contains("{") ? "es" : "en") },
            transform: { $0.replacingOccurrences(of: #"\{\d+\}"#, with: "", options: .regularExpression) })

        let outcome = await ComposerDraftTranslator.translate(
            plan, into: Self.english, sourceLanguage: nil, using: translator)

        #expect(outcome == .failed(.unidentifiedLanguage))
    }

    // MARK: The model

    @Test func translateWithoutALanguageAsksForOneThenTranslatesOnceChosen() async throws {
        let model = Self.model(target: nil)
        let draft = Self.draft("Nos vemos mañana")

        model.translate(draft)
        #expect(model.phase == .choosingLanguage)
        #expect(model.configuration == nil)

        model.selectTarget(Self.english, for: draft)
        #expect(model.phase == .translating)
        #expect(model.request?.draft == draft)
        #expect(model.configuration?.target?.minimalIdentifier == "en")

        let translator = FakeMessageTranslator()
        await model.run(using: translator)
        #expect(
            model.phase
                == .preview(
                    ComposerTranslationResult(
                        text: "Translated: Nos vemos mañana", mentions: [],
                        sourceLanguage: Locale.Language(identifier: "es"))))
        #expect(model.reviewedText == "Translated: Nos vemos mañana")
    }

    @Test func theReviewedEditedTextIsWhatIsUsedWithItsMentions() async throws {
        let text = "Hola @Alice"
        let draft = Self.draft(text, mentions: [Self.mention("@Alice", in: text)])
        let model = Self.model()
        model.translate(draft)
        await model.run(using: FakeMessageTranslator())

        model.reviewedText = "Hi @Alice, see you tomorrow"
        let application = try #require(model.useTranslation(for: draft))

        #expect(application.text == "Hi @Alice, see you tomorrow")
        #expect(application.draft == draft)
        #expect(application.mentions.map { (application.text as NSString).substring(with: $0.range) } == ["@Alice"])
        #expect(application.mentions.first?.npub == Self.npub)
        // Used once: the card closes and nothing is left to use again.
        #expect(model.phase == nil)
        #expect(model.useTranslation(for: draft) == nil)
    }

    @Test func editingTheOriginalWhileTranslatingRetiresTheRequestAndNeverAppliesIt() async throws {
        let model = Self.model()
        let draft = Self.draft("Nos vemos mañana")
        let translator = FakeMessageTranslator()
        translator.holdsTranslations = true
        model.translate(draft)

        let run = Task { await model.run(using: translator) }
        try await waitUntil { translator.heldTranslationCount == 1 }

        let edited = Self.draft("Nos vemos mañana a las nueve")
        model.draftDidChange(edited)
        #expect(model.phase == .stale)
        #expect(model.request == nil)

        translator.releaseHeldTranslations()
        await run.value
        // The late result went nowhere; a fresh preview needs a fresh request.
        #expect(model.phase == .stale)
        #expect(model.reviewedText.isEmpty)
        #expect(model.useTranslation(for: edited) == nil)

        model.retry(edited)
        #expect(model.phase == .translating)
        #expect(model.request?.draft == edited)
    }

    @Test func editingTheOriginalUnderAPreviewRetiresThePreview() async throws {
        let model = Self.model()
        let draft = Self.draft("Nos vemos mañana")
        model.translate(draft)
        await model.run(using: FakeMessageTranslator())
        guard case .preview = model.phase else {
            Issue.record("Expected a preview")
            return
        }

        let edited = Self.draft("Nos vemos el lunes")
        model.draftDidChange(edited)
        #expect(model.phase == .stale)
        #expect(model.useTranslation(for: edited) == nil)
        #expect(model.useTranslation(for: draft) == nil)
    }

    @Test func theStaleNoticeStaysThroughEditsAndGoesForAnotherDestination() async {
        let model = Self.model()
        model.translate(Self.draft("Nos vemos mañana"))
        await model.run(using: FakeMessageTranslator())

        model.draftDidChange(Self.draft("Nos vemos el lunes"))
        #expect(model.phase == .stale)
        model.draftDidChange(Self.draft("Nos vemos el lunes a las 9"))
        #expect(model.phase == .stale)

        // Starting to edit a sent message is another destination.
        model.draftDidChange(Self.draft("Hola", editing: "message-1"))
        #expect(model.phase == nil)
    }

    @Test func pickingAMentionInTheOriginalRetiresTheTranslation() async {
        let model = Self.model()
        let text = "Hola @Alice"
        let draft = Self.draft(text)
        model.translate(draft)
        await model.run(using: FakeMessageTranslator())

        model.draftDidChange(Self.draft(text, mentions: [Self.mention("@Alice", in: text)]))
        #expect(model.phase == .stale)
    }

    @Test func changingTheLanguageWhileTranslatingRetiresTheRequestForAFreshOne() async throws {
        let model = Self.model()
        let draft = Self.draft("Nos vemos mañana")
        let translator = FakeMessageTranslator()
        translator.holdsTranslations = true
        model.translate(draft)
        let first = try #require(model.request)

        let run = Task { await model.run(using: translator) }
        try await waitUntil { translator.heldTranslationCount == 1 }

        model.selectTarget(Self.german, for: draft)
        let second = try #require(model.request)
        #expect(second.id != first.id)
        #expect(second.target.minimalIdentifier == "de")
        #expect(model.phase == .translating)
        #expect(model.configuration?.target?.minimalIdentifier == "de")

        translator.releaseHeldTranslations()
        await run.value
        // The English result belonged to the retired request.
        #expect(model.phase == .translating)
        #expect(model.request?.id == second.id)

        // A session for the old language takes no part in the new request.
        let oldSession = FakeMessageTranslator()
        oldSession.target = Self.english
        await model.run(using: oldSession)
        #expect(oldSession.translateCalls.isEmpty)
        #expect(model.phase == .translating)
    }

    @Test func anotherChatsDraftDropsTheTranslationWithoutANotice() async {
        let model = Self.model()
        model.translate(Self.draft("Nos vemos mañana"))
        model.draftDidChange(Self.draft("Nos vemos mañana", chatId: "chat-2"))
        #expect(model.phase == nil)
        #expect(model.request == nil)
    }

    @Test func anotherAccountsDraftDropsTheTranslation() async {
        let model = Self.model()
        model.translate(Self.draft("Nos vemos mañana"))
        model.draftDidChange(Self.draft("Nos vemos mañana", accountId: "account-2"))
        #expect(model.phase == nil)
    }

    @Test func useTranslationRefusesAPreviewForAnotherDestination() async {
        let model = Self.model()
        let draft = Self.draft("Nos vemos mañana")
        model.translate(draft)
        await model.run(using: FakeMessageTranslator())

        #expect(model.useTranslation(for: Self.draft("Nos vemos mañana", editing: "message-1")) == nil)
        #expect(model.phase == nil)
    }

    @Test func stoppingWhileTranslatingAppliesNothing() async throws {
        let model = Self.model()
        let translator = FakeMessageTranslator()
        translator.holdsTranslations = true
        model.translate(Self.draft("Nos vemos mañana"))
        let run = Task { await model.run(using: translator) }
        try await waitUntil { translator.heldTranslationCount == 1 }

        model.stop()
        translator.releaseHeldTranslations()
        await run.value

        #expect(model.phase == nil)
        #expect(model.configuration == nil)
        #expect(model.reviewedText.isEmpty)
    }

    @Test func aDraftAlreadyInTheLanguageIsNotSentToTheTranslator() {
        let model = ComposerTranslationViewModel(
            settings: nil, target: Self.english, detectLanguage: { _ in Locale.Language(identifier: "en") })
        model.translate(Self.draft("See you tomorrow"))
        #expect(model.phase == .failed(.alreadyInTarget))
        #expect(model.configuration == nil)
    }

    @Test func aDraftOfOnlyALinkCannotBeTranslated() {
        let model = Self.model()
        model.translate(Self.draft("https://example.com"))
        #expect(model.phase == .failed(.unidentifiedLanguage))
        #expect(model.configuration == nil)

        // Words typed after it retire the failure, as with any other.
        model.draftDidChange(Self.draft("https://example.com hola"))
        #expect(model.phase == nil)
    }

    @Test func sendingOrClosingKeepsTheOriginal() async {
        let model = Self.model()
        let draft = Self.draft("Nos vemos mañana")
        model.translate(draft)
        await model.run(using: FakeMessageTranslator())
        model.dismiss()
        #expect(model.phase == nil)
        #expect(model.useTranslation(for: draft) == nil)
    }

    // MARK: Choosing a language

    private static func option(_ identifier: String, installed: Bool?) -> MessageTranslationLanguageOption {
        MessageTranslationLanguageOption(language: Locale.Language(identifier: identifier), isInstalled: installed)
    }

    private static func languageList(
        _ languages: [MessageTranslationLanguageOption], isChecked: Bool = true, query: String = ""
    ) -> ComposerTranslationLanguageList {
        ComposerTranslationLanguageList(
            languages: languages, isChecked: isChecked, query: query, locale: Locale(identifier: "en"))
    }

    @Test func returnTakesTheFirstMatchOnlyWhileSearching() {
        let languages = [
            Self.option("ar", installed: false), Self.option("de", installed: false),
            Self.option("en", installed: true), Self.option("es", installed: true),
        ]

        #expect(Self.languageList(languages).bestMatchID == nil)
        #expect(Self.languageList(languages, query: " ").bestMatchID == nil)
        // Typed before the languages load, then again once they have.
        #expect(Self.languageList([], query: "span").bestMatchID == nil)
        #expect(Self.languageList(languages, query: "span").bestMatchID == "es")
        // The first row shown, not the first language.
        #expect(Self.languageList(languages, query: "a").bestMatchID == "es")
        #expect(Self.languageList(languages, query: "klingon").bestMatchID == nil)
    }

    @Test func languagesOnThisMacComeFirstAndTheOnesToDownloadApart() {
        let list = Self.languageList([
            Self.option("ar", installed: false), Self.option("en", installed: true),
            Self.option("de", installed: false), Self.option("es", installed: true),
        ])

        #expect(list.sections.map(\.group) == [.installed, .needsDownload])
        #expect(list.sections.map { $0.options.map(\.id) } == [["en", "es"], ["ar", "de"]])
        #expect(list.options.map(\.id) == ["en", "es", "ar", "de"])
    }

    @Test func languagesAreNotGroupedUntilEveryOneIsChecked() {
        let list = Self.languageList(
            [
                Self.option("ar", installed: false), Self.option("en", installed: true),
                Self.option("de", installed: nil),
            ], isChecked: false)

        #expect(!list.isGrouped)
        #expect(list.sections.map(\.group) == [.unknown])
        #expect(list.options.map(\.id) == ["ar", "en", "de"])
    }

    @Test func aLanguageTheCheckCouldNotSettleLeavesTheOthersGrouped() {
        let list = Self.languageList([
            Self.option("ar", installed: false), Self.option("en", installed: nil), Self.option("es", installed: true),
        ])

        #expect(list.isGrouped)
        #expect(list.sections.map(\.group) == [.unknown, .installed, .needsDownload])
        #expect(list.options.map(\.id) == ["en", "es", "ar"])
    }

    @Test func aLanguageIsFoundByItsNameInTheAppsLanguageOrItsOwn() {
        let languages = [
            Self.option("en", installed: true), Self.option("de", installed: false),
            Self.option("es", installed: true), Self.option("fr", installed: false),
        ]

        #expect(Self.languageList(languages, query: " germ ").options.map(\.id) == ["de"])
        #expect(Self.languageList(languages, query: "DEUTSCH").options.map(\.id) == ["de"])
        // Accents are optional.
        #expect(Self.languageList(languages, query: "espanol").options.map(\.id) == ["es"])
        // A group with no match has no heading.
        #expect(Self.languageList(languages, query: "french").sections.map(\.group) == [.needsDownload])
        #expect(Self.languageList(languages, query: "klingon").sections.isEmpty)
    }

    @Test func theLanguageButtonNamesTheChoiceEvenBeforeTheListLoads() {
        let picker = ComposerTranslationLanguagePicker.self
        let locale = Locale(identifier: "en")
        let offered = [Self.option("en", installed: true), Self.option("es-ES", installed: true)]

        #expect(picker.title(languages: [], target: Self.german, locale: locale) == "German")
        #expect(
            picker.title(languages: offered, target: nil, locale: locale)
                == L10n.string("Choose a Language", locale: locale))
        #expect(picker.selectedOption(in: offered, target: Self.spanish) == offered[1])
        #expect(picker.selectedOption(in: offered, target: Self.german) == nil)
    }

    @Test func theChosenLanguageIsRememberedAcrossChatsOfTheAccount() {
        let settings = MessageTranslationSettingsViewModel(
            accountId: "account-1", store: InMemoryMessageTranslationSettingsStore(), catalog: .fixed,
            defaultLanguage: { Locale.Language(identifier: "en") })
        let first = ComposerTranslationViewModel(settings: settings, detectLanguage: { _ in nil })
        let second = ComposerTranslationViewModel(settings: settings, detectLanguage: { _ in nil })
        #expect(second.target == nil)

        first.selectTarget(Self.german, for: Self.draft("Hola"))
        #expect(second.target?.minimalIdentifier == "de")
        // Reading messages keeps its own language.
        #expect(settings.targetLanguage.minimalIdentifier == "en")
    }

    @Test func anotherChatChoosingALanguageLeavesThisChatsTranslationAndItsLabelAlone() async {
        let settings = MessageTranslationSettingsViewModel(
            accountId: "account-1", store: InMemoryMessageTranslationSettingsStore(), catalog: .fixed,
            defaultLanguage: { Locale.Language(identifier: "en") })
        let here = ComposerTranslationViewModel(settings: settings, detectLanguage: { _ in nil })
        let elsewhere = ComposerTranslationViewModel(settings: settings, detectLanguage: { _ in nil })
        let draft = Self.draft("Nos vemos mañana")
        here.selectTarget(Self.german, for: draft)
        here.translate(draft)
        await here.run(using: FakeMessageTranslator())

        elsewhere.selectTarget(Self.english, for: Self.draft("Hola", chatId: "chat-2"))
        #expect(here.displayedTarget?.minimalIdentifier == "de")

        // Choosing the account's new default here still translates afresh into it.
        here.selectTarget(Self.english, for: draft)
        #expect(here.phase == .translating)
        #expect(here.request?.target.minimalIdentifier == "en")
    }

    @Test func tryAgainTranslatesIntoTheLanguageTheCardShows() async {
        let settings = MessageTranslationSettingsViewModel(
            accountId: "account-1", store: InMemoryMessageTranslationSettingsStore(), catalog: .fixed,
            defaultLanguage: { Locale.Language(identifier: "en") })
        let here = ComposerTranslationViewModel(settings: settings, detectLanguage: { _ in nil })
        let elsewhere = ComposerTranslationViewModel(settings: settings, detectLanguage: { _ in nil })
        let draft = Self.draft("Nos vemos mañana")
        here.selectTarget(Self.german, for: draft)
        here.translate(draft)
        let failing = TransformingTranslator(failure: .other, transform: { $0 })
        await here.run(using: failing)
        #expect(here.phase == .failed(.failed))

        elsewhere.selectTarget(Self.english, for: Self.draft("Hola", chatId: "chat-2"))
        #expect(here.displayedTarget?.minimalIdentifier == "de")

        here.retry(draft)
        #expect(here.phase == .translating)
        #expect(here.request?.target.minimalIdentifier == "de")
    }

    @Test func theConversationGoingAwayStopsItsComposerTranslation() {
        let model = ConversationViewModel(
            account: AccountItem.samples[0], groupIdHex: "group-1",
            runtime: FakeMarmotRuntime(accounts: []))
        model.composerTranslation.selectTarget(Self.english, for: nil)
        model.composerTranslation.translate(Self.draft("Nos vemos mañana"))
        #expect(model.composerTranslation.phase == .translating)

        model.stop()
        #expect(model.composerTranslation.phase == nil)
        #expect(model.composerTranslation.configuration == nil)
    }

    @Test func translateIsTheLastEntryOfThePlusMenuOnlyWhenOffered() {
        #expect(!ComposerAttachmentOption.available(gifsAvailable: true, pollsAvailable: true).contains(.translate))
        #expect(
            ComposerAttachmentOption.available(
                gifsAvailable: true, stickersAvailable: true, customEmojiAvailable: true, pollsAvailable: true,
                translateAvailable: true
            ).last == .translate)
        #expect(
            ComposerAttachmentOption.available(gifsAvailable: false, translateAvailable: true) == [.files, .translate])
        #expect(ComposerAttachmentOption.translate.titleKey == "Translate")
    }

    private struct WaitTimedOut: Error {}

    /// Throws when the deadline passes, so a test stops before awaiting a run still held.
    private func waitUntil(
        timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WaitTimedOut() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
