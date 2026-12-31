import Foundation
import Testing

@testable import whitenoise_mac

/// Language downloads that go on after Apple's sheet is closed. The sheet, the installed languages
/// and the clock are scripted; nothing reaches the Translation framework.
@MainActor
struct TranslationDownloadsTests {
    private static let spanish = Locale.Language(identifier: "es")
    private static let japanese = Locale.Language(identifier: "ja")
    private static let english = Locale.Language(identifier: "en")
    private static let locale = Locale(identifier: "en")

    /// What the model sees of the Mac. Each `tick()` lets one check run to its end.
    @MainActor
    private final class Mac {
        var installed: Set<Locale.Language>
        var isSheetShown = false
        private(set) var sleeps = 0
        private var sleeper: CheckedContinuation<Void, Never>?
        /// Holds the next language check, which then gives the answer it had when it was asked.
        var holdsNextLanguageCheck = false
        private(set) var heldLanguageCheck: CheckedContinuation<Void, Never>?

        init(installed: Set<Locale.Language>) { self.installed = installed }

        var hooks: TranslationDownloadsViewModel.Hooks {
            .init(
                isInstalled: { [self] language, other in
                    let answer = installed.contains(language) && (other.map(installed.contains) ?? true)
                    if holdsNextLanguageCheck {
                        holdsNextLanguageCheck = false
                        await withCheckedContinuation { heldLanguageCheck = $0 }
                    }
                    return answer
                },
                isSheetShown: { [self] in isSheetShown },
                sleep: { [self] _ in
                    try Task.checkCancellation()
                    await withCheckedContinuation { continuation in
                        sleeper = continuation
                        sleeps += 1
                    }
                    try Task.checkCancellation()
                }
            )
        }

        /// Wakes the pending check. `isLast` when it should end the following, so no other sleep comes.
        func tick(isLast: Bool = false) async {
            _ = await waitFor { self.sleeper != nil }
            let before = sleeps
            wake()
            if !isLast { _ = await waitFor { self.sleeps > before } }
        }

        func wake() {
            let pending = sleeper
            sleeper = nil
            pending?.resume()
        }
    }

    private struct Setup {
        let mac: Mac
        let model: TranslationDownloadsViewModel
        let base: FakeMessageTranslator
        let translation: Task<MessageTranslatorOutput, any Error>
    }

    /// Starts a Spanish message on its way into Japanese, with the download sheet up.
    private func startTranslation() async -> Setup {
        let mac = Mac(installed: [Self.spanish])
        let model = TranslationDownloadsViewModel(hooks: mac.hooks)
        let base = FakeMessageTranslator()
        base.target = Self.japanese
        base.availabilityResult = .supported
        base.detectedLanguages = ["Hola": Self.spanish]
        base.holdsTranslations = true
        mac.isSheetShown = true
        let translator = model.reporting(base)
        let translation = Task { try await translator.translate("Hola") }
        _ = await waitFor { base.heldTranslationCount == 1 }
        return Setup(mac: mac, model: model, base: base, translation: translation)
    }

    private func closeSheet(_ setup: Setup) async {
        await setup.mac.tick()
        setup.mac.isSheetShown = false
        await setup.mac.tick()
        await setup.mac.tick()
    }

    @Test func closingTheSheetShowsProgressThatTurnsIntoReady() async throws {
        let setup = await startTranslation()
        await setup.mac.tick()
        #expect(setup.model.notices.isEmpty)

        setup.mac.isSheetShown = false
        await setup.mac.tick()
        await setup.mac.tick()
        #expect(setup.model.notices.map(\.stage) == [.downloading])
        #expect(setup.model.notices.first?.languages == [Self.japanese])
        let id = try #require(setup.model.notices.first?.id)

        setup.mac.installed.insert(Self.japanese)
        await setup.mac.tick(isLast: true)
        _ = await waitFor { setup.model.notices.first?.stage == .ready }
        #expect(setup.model.notices.map(\.stage) == [.ready])
        #expect(setup.model.notices.first?.id == id)

        setup.base.releaseHeldTranslations()
        #expect(try await setup.translation.value.text == "Translated: Hola")
        #expect(setup.model.notices.map(\.stage) == [.ready])
    }

    @Test func leavingTheChatKeepsFollowingTheDownload() async {
        let setup = await startTranslation()
        await setup.mac.tick()
        setup.mac.isSheetShown = false
        setup.translation.cancel()
        _ = await setup.translation.result
        #expect(setup.model.notices.map(\.stage) == [.downloading])

        await setup.mac.tick()
        #expect(setup.model.notices.map(\.stage) == [.downloading])
        setup.mac.installed.insert(Self.japanese)
        await setup.mac.tick(isLast: true)
        _ = await waitFor { setup.model.notices.first?.stage == .ready }
        #expect(setup.model.notices.map(\.stage) == [.ready])
    }

    @Test func aSheetStillUpWhenTheChatClosesDoesNotLoseTheDownload() async {
        let setup = await startTranslation()
        await setup.mac.tick()
        setup.translation.cancel()
        _ = await setup.translation.result
        await setup.mac.tick()
        #expect(setup.model.notices.isEmpty)

        setup.mac.installed.insert(Self.japanese)
        await setup.mac.tick(isLast: true)
        _ = await waitFor { !setup.model.notices.isEmpty }
        #expect(setup.model.notices.map(\.stage) == [.ready])
    }

    /// Closes the sheet as Apple's does, by Done or Cancel alike: the translation ends with an error.
    private func closeSheetEndingTranslation(_ setup: Setup) async {
        await setup.mac.tick()
        setup.base.translateError = .other
        setup.base.releaseHeldTranslations()
        await #expect(throws: MessageTranslatorError.other) { try await setup.translation.value }
        setup.mac.isSheetShown = false
    }

    @Test func aSheetClosedWithAnErrorShowsProgressThatTurnsIntoReady() async throws {
        let setup = await startTranslation()
        await closeSheetEndingTranslation(setup)
        #expect(setup.model.notices.map(\.stage) == [.downloading])
        #expect(setup.model.notices.first?.languages == [Self.japanese])
        let id = try #require(setup.model.notices.first?.id)
        await setup.mac.tick()
        #expect(setup.model.notices.map(\.stage) == [.downloading])

        setup.mac.installed.insert(Self.japanese)
        await setup.mac.tick(isLast: true)
        _ = await waitFor { setup.model.notices.first?.stage == .ready }
        #expect(setup.model.notices.map(\.stage) == [.ready])
        #expect(setup.model.notices.first?.id == id)
    }

    @Test func tryingAgainDuringTheDownloadKeepsItsProgress() async {
        let setup = await startTranslation()
        await closeSheetEndingTranslation(setup)
        let pair = TranslationDownloadsViewModel.Pair(source: Self.spanish, target: Self.japanese)
        setup.model.translationDidStart(pair)
        setup.mac.isSheetShown = true
        await setup.mac.tick()
        await setup.model.translationDidEnd(pair, .failed)
        setup.mac.isSheetShown = false
        #expect(setup.model.notices.map(\.stage) == [.downloading])

        setup.model.translationDidStart(pair)
        setup.mac.installed.insert(Self.japanese)
        await setup.model.translationDidEnd(pair, .translated)
        #expect(setup.model.notices.map(\.stage) == [.ready])
        setup.mac.wake()
    }

    @Test func progressAfterADeclinedDownloadGoesAwayButItsArrivalIsAnnounced() async {
        let setup = await startTranslation()
        await closeSheetEndingTranslation(setup)
        for _ in 1..<TranslationDownloadsViewModel.checksShowingUnclearProgress { await setup.mac.tick() }
        #expect(setup.model.notices.map(\.stage) == [.downloading])
        await setup.mac.tick()
        #expect(setup.model.notices.isEmpty)

        setup.mac.installed.insert(Self.japanese)
        await setup.mac.tick(isLast: true)
        _ = await waitFor { !setup.model.notices.isEmpty }
        #expect(setup.model.notices.map(\.stage) == [.ready])
    }

    @Test func aFailureWithoutASheetShowsNoProgress() async {
        let setup = await startTranslation()
        setup.mac.isSheetShown = false
        setup.base.translateError = .other
        setup.base.releaseHeldTranslations()
        _ = await setup.translation.result
        #expect(setup.model.notices.isEmpty)
        setup.model.stop()
        setup.mac.wake()
    }

    @Test func aTranslationFinishedUnderTheSheetIsNotAnnounced() async throws {
        let setup = await startTranslation()
        await setup.mac.tick()
        setup.mac.installed.insert(Self.japanese)
        setup.mac.isSheetShown = false
        setup.base.releaseHeldTranslations()
        _ = try await setup.translation.value
        #expect(setup.model.notices.isEmpty)
        setup.mac.wake()
    }

    @Test func aDownloadThatFailsInTheBackgroundSaysSo() async {
        let setup = await startTranslation()
        await closeSheet(setup)
        setup.base.translateError = .other
        setup.base.releaseHeldTranslations()
        _ = await setup.translation.result
        #expect(setup.model.notices.map(\.stage) == [.failed])
        setup.mac.wake()
    }

    @Test func aFailureLeavesTheDownloadToATranslationStillWaiting() async {
        let setup = await startTranslation()
        let pair = TranslationDownloadsViewModel.Pair(source: Self.spanish, target: Self.japanese)
        setup.model.translationDidStart(pair)
        await closeSheet(setup)
        setup.base.translateError = .other
        setup.base.releaseHeldTranslations()
        await #expect(throws: MessageTranslatorError.other) { try await setup.translation.value }
        #expect(setup.model.notices.map(\.stage) == [.downloading])
        await setup.mac.tick()
        #expect(setup.model.notices.map(\.stage) == [.downloading])

        setup.mac.installed.insert(Self.japanese)
        await setup.model.translationDidEnd(pair, .translated)
        #expect(setup.model.notices.map(\.stage) == [.ready])
        setup.mac.wake()
    }

    @Test func aSearchFromAReplacedDownloadDoesNotRenameTheNewOne() async throws {
        let mac = Mac(installed: [])
        mac.isSheetShown = true
        mac.holdsNextLanguageCheck = true
        let model = TranslationDownloadsViewModel(hooks: mac.hooks)
        let pair = TranslationDownloadsViewModel.Pair(source: Self.spanish, target: Self.japanese)
        model.translationDidStart(pair)
        _ = await waitFor { mac.heldLanguageCheck != nil }
        await model.translationDidEnd(pair, .translated)

        mac.installed = [Self.spanish]
        model.translationDidStart(pair)
        await mac.tick()
        try #require(mac.heldLanguageCheck).resume()
        mac.isSheetShown = false
        await mac.tick()
        await mac.tick()
        #expect(model.notices.map(\.stage) == [.downloading])
        #expect(model.notices.first?.languages == [Self.japanese])
        model.stop()
        mac.wake()
    }

    @Test func hiddenProgressStillAnnouncesTheEnd() async throws {
        let setup = await startTranslation()
        await closeSheet(setup)
        setup.model.dismissNotice(try #require(setup.model.notices.first?.id))
        await setup.mac.tick()
        #expect(setup.model.notices.isEmpty)

        setup.base.releaseHeldTranslations()
        _ = try await setup.translation.value
        #expect(setup.model.notices.map(\.stage) == [.ready])
        setup.mac.wake()
    }

    @Test func stoppingTheAccountDropsItsNotices() async {
        let setup = await startTranslation()
        await closeSheet(setup)
        setup.model.stop()
        #expect(setup.model.notices.isEmpty)
        setup.base.releaseHeldTranslations()
        _ = await setup.translation.result
        #expect(setup.model.notices.isEmpty)
        setup.mac.wake()
    }

    @Test func anInstalledPairIsNotFollowed() async throws {
        let mac = Mac(installed: [Self.spanish, Self.japanese])
        let model = TranslationDownloadsViewModel(hooks: mac.hooks)
        let base = FakeMessageTranslator()
        base.target = Self.japanese
        let output = try await model.reporting(base).translate("Hola")
        #expect(output.text == "Translated: Hola")
        #expect(mac.sleeps == 0)
        #expect(model.notices.isEmpty)
    }

    @Test func theNoticeNamesWhatCanNowBeTranslated() {
        func message(_ languages: [Locale.Language], _ stage: TranslationDownloadNotice.Stage) -> String {
            TranslationDownloadToastContent.message(
                for: TranslationDownloadNotice(id: UUID(), languages: languages, stage: stage), locale: Self.locale)
        }
        #expect(message([Self.japanese], .downloading) == "Downloading Japanese…")
        #expect(message([Self.spanish, Self.japanese], .downloading) == "Downloading Spanish and Japanese…")
        #expect(message([Self.japanese], .ready) == "You can now translate into or from Japanese")
        #expect(
            message([Self.spanish, Self.japanese], .ready) == "You can now translate from Spanish into Japanese")
        #expect(message([Self.japanese], .failed) == "Couldn't download Japanese")
    }

    @Test func anInstalledLanguageIsFoundWithoutAnotherPreferredOne() async {
        let settings = MessageTranslationSettingsViewModel(
            accountId: "a",
            store: InMemoryMessageTranslationSettingsStore(),
            catalog: MessageTranslationLanguageCatalog(
                supportedLanguages: { [Self.english, Self.spanish, Self.japanese] },
                isInstalled: { language, other in
                    Set([language, other]) == Set([Self.english, Self.spanish])
                },
                preferredLanguages: { [Self.english] }
            ),
            defaultLanguage: { Self.english }
        )
        #expect(await settings.isInstalled(Self.english, with: nil))
        #expect(await settings.isInstalled(Locale.Language(identifier: "es-CL"), with: Self.english))
        #expect(await settings.isInstalled(Self.japanese, with: nil) == false)
        #expect(await settings.isInstalled(Self.japanese, with: Self.english) == false)
    }
}
