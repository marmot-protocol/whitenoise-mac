import AppKit
import Foundation
import Observation

/// A language download running on after Apple's download sheet was closed, or how it ended.
/// Rendered by `TranslationDownloadToast`.
///
/// It carries the languages rather than a sentence, so the toast localizes through the injected
/// `\.locale`.
nonisolated struct TranslationDownloadNotice: Identifiable, Equatable {
    enum Stage: Equatable {
        case downloading
        case ready
        case failed
    }

    let id: UUID
    /// What had to be downloaded: the source, the target, or both, in that order.
    let languages: [Locale.Language]
    var stage: Stage
}

/// Follows the languages Apple Translation downloads for this account's translations, so the
/// person can close Apple's download sheet, do other things, and be told when they can translate.
///
/// The download itself is the system's: `TranslationSession.translate` shows Apple's sheet, and a
/// download agreed to there goes on after the sheet closes. The framework publishes neither its
/// progress nor the person's answer, so both are inferred. Closing the sheet with Done while the
/// download runs ends the translation with the very error Cancel gives, so progress shows after
/// either. A translation still waiting once the sheet has closed is waiting for the download.
/// `LanguageAvailability` says when it is over.
/// `reporting(_:)` tells this model when such a translation starts and ends.
///
/// Owned by `AccountScope` rather than the conversation, whose own translation ends when the
/// person opens another chat while the download goes on.
@MainActor
@Observable
final class TranslationDownloadsViewModel {
    struct Hooks {
        /// Whether `language` is on this Mac, asked together with the other language of the pair
        /// when that is known.
        var isInstalled: @MainActor (_ language: Locale.Language, _ other: Locale.Language?) async -> Bool
        /// Whether a sheet covers the conversation window, whose views run the translations, so
        /// that is where Apple's download sheet opens. The framework does not say which sheet is
        /// its own: one of the app's on that window counts too.
        var isSheetShown: @MainActor () -> Bool = { ConversationWindowIdentity.window?.attachedSheet != nil }
        var sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    }

    /// What one translation needs: its languages. The source is nil when it could not be told.
    struct Pair: Hashable {
        let source: Locale.Language?
        let target: Locale.Language
    }

    enum Outcome {
        case translated
        /// The chat was closed or the request replaced; that does not stop the system's download.
        case cancelled
        /// Declined in the sheet, or the download failed.
        case failed
    }

    private struct Download {
        let id = UUID()
        /// Translations waiting for these languages.
        var waiting = 0
        var hasSeenSheet = false
        /// Checks in a row, while a translation waited, that found no sheet up.
        var checksWithoutSheet = 0
        /// Known once the first check has asked which languages are missing.
        var languages: [Locale.Language] = []
        /// The download is known to go on without the sheet, so its progress is worth showing.
        var isInBackground = false
        /// Progress was shown, so the end is announced, even if the person hid it meanwhile.
        var hasShownProgress = false
        /// Checks since a sheet closed with an error, with no translation waiting any more.
        var checksSinceUnclearEnd = 0
        var task: Task<Void, Never>?
    }

    static let displayDuration: Duration = .seconds(6)
    /// While the sheet may be up, and once there is only the download to wait for.
    private static let sheetCheckInterval: Duration = .seconds(1)
    private static let downloadCheckInterval: Duration = .seconds(3)
    /// The sheet's Cancel closes it just before the translation fails, so one check without a
    /// sheet proves nothing.
    private static let checksAfterSheet = 2
    /// With languages already downloading, Apple shows no sheet at all.
    private static let checksWithNoSheetAtAll = 4
    /// The system says nothing of a download it gave up on, so following one ends at some point.
    private static let maximumChecks = 600
    /// About five minutes. After a sheet closed with an error there may be no download at all, so
    /// its progress is not shown for as long as one known to run. Its end is still announced.
    static let checksShowingUnclearProgress = 100

    private(set) var notices: [TranslationDownloadNotice] = []

    @ObservationIgnored private var downloads: [Pair: Download] = [:]
    @ObservationIgnored private let hooks: Hooks

    init(hooks: Hooks) {
        self.hooks = hooks
    }

    /// `translator`, telling this model about every translation that needs a download first.
    func reporting<Translator: MessageTranslating>(
        _ translator: Translator
    ) -> DownloadReportingTranslator<Translator> {
        DownloadReportingTranslator(base: translator, downloads: self)
    }

    /// Hides a notice. The download goes on, and its end is still announced.
    func dismissNotice(_ id: TranslationDownloadNotice.ID) {
        notices.removeAll { $0.id == id }
    }

    /// A translation that needs a language this Mac does not have is about to run.
    func translationDidStart(_ pair: Pair) {
        var download = downloads[pair] ?? Download()
        // Trying again: this is another sheet, whose answer is not known yet.
        if download.waiting == 0 {
            download.hasSeenSheet = false
            download.isInBackground = false
        }
        download.waiting += 1
        download.checksWithoutSheet = 0
        downloads[pair] = download
        guard download.task == nil else { return }
        downloads[pair]?.task = Task { [weak self, hooks, id = download.id] in
            await self?.findLanguages(for: pair, downloadID: id)
            for _ in 0..<Self.maximumChecks {
                guard let interval = self?.checkInterval(for: pair) else { return }
                do { try await hooks.sleep(interval) } catch { return }
                guard let self, await check(pair) else { return }
            }
            self?.forget(pair)
        }
    }

    func translationDidEnd(_ pair: Pair, _ outcome: Outcome) async {
        guard var download = downloads[pair] else { return }
        download.waiting = max(0, download.waiting - 1)
        download.checksWithoutSheet = 0
        downloads[pair] = download
        switch outcome {
        case .translated:
            finish(pair)
        case .cancelled:
            // Only an answered sheet lets the person get at the chat list or the composer. One
            // never seen may not have been shown, so nothing is known to be downloading. One still
            // up may be the app's own, opened after Apple's was answered: the checks go on quietly.
            if download.hasSeenSheet, !hooks.isSheetShown() {
                showProgress(pair)
            } else if download.waiting == 0, !download.hasShownProgress, !download.hasSeenSheet {
                forget(pair)
            }
        case .failed:
            guard download.isInBackground else {
                // The sheet was closed: with Done, and the download goes on, or with Cancel. The
                // error is the same. Without a sheet, the translation says itself what went wrong.
                guard download.hasSeenSheet || hooks.isSheetShown() else { return }
                downloads[pair]?.checksSinceUnclearEnd = 0
                show(.downloading, for: pair)
                return
            }
            if await isInstalled(pair) {
                finish(pair)
            } else if let current = downloads[pair], current.id == download.id, current.waiting == 0 {
                // While another translation waits for these languages, its end tells how it went.
                show(.failed, for: pair)
                forget(pair, keepingNotice: true)
            }
        }
    }

    func stop() {
        for download in downloads.values { download.task?.cancel() }
        downloads.removeAll()
        notices.removeAll()
    }

    // MARK: Following a download

    private func checkInterval(for pair: Pair) -> Duration? {
        downloads[pair].map {
            $0.waiting > 0 && !$0.isInBackground ? Self.sheetCheckInterval : Self.downloadCheckInterval
        }
    }

    /// One look at a download. False once there is nothing left to follow.
    private func check(_ pair: Pair) async -> Bool {
        guard var download = downloads[pair] else { return false }
        if download.waiting > 0, !download.isInBackground {
            if hooks.isSheetShown() {
                download.hasSeenSheet = true
                download.checksWithoutSheet = 0
            } else {
                download.checksWithoutSheet += 1
            }
            downloads[pair] = download
            let needed = download.hasSeenSheet ? Self.checksAfterSheet : Self.checksWithNoSheetAtAll
            // Until then the sheet shows the download, or its result is about to show in the chat.
            guard download.checksWithoutSheet >= needed else { return true }
            showProgress(pair)
        }
        if download.waiting == 0, !download.isInBackground, download.hasShownProgress {
            download.checksSinceUnclearEnd += 1
            downloads[pair] = download
            if download.checksSinceUnclearEnd == Self.checksShowingUnclearProgress { dismissNotice(download.id) }
        }
        let isInstalled = await isInstalled(pair)
        guard downloads[pair]?.id == download.id else { return false }
        guard isInstalled else { return true }
        // Also when no translation waits any more: the one that asked was given up on.
        downloads[pair]?.isInBackground = true
        finish(pair)
        return false
    }

    private func findLanguages(for pair: Pair, downloadID: UUID) async {
        var missing: [Locale.Language] = []
        for language in [pair.source, pair.target].compactMap({ $0 }) where !(await hooks.isInstalled(language, nil)) {
            missing.append(language)
        }
        // Another download of the pair may have taken this one's place during the search.
        guard downloads[pair]?.id == downloadID else { return }
        // The pair needs a download, so with neither found missing, name both.
        downloads[pair]?.languages = missing.isEmpty ? [pair.source, pair.target].compactMap { $0 } : missing
    }

    private func isInstalled(_ pair: Pair) async -> Bool {
        await hooks.isInstalled(pair.target, pair.source)
    }

    private func showProgress(_ pair: Pair) {
        guard downloads[pair]?.isInBackground == false else { return }
        downloads[pair]?.isInBackground = true
        show(.downloading, for: pair)
    }

    /// The languages are here. Announced only for a download that went on without its sheet:
    /// otherwise the person was watching it, and the translation is on screen.
    private func finish(_ pair: Pair) {
        guard let download = downloads[pair] else { return }
        if download.isInBackground || download.hasShownProgress {
            show(.ready, for: pair)
        }
        forget(pair, keepingNotice: true)
    }

    private func forget(_ pair: Pair, keepingNotice: Bool = false) {
        guard let download = downloads.removeValue(forKey: pair) else { return }
        download.task?.cancel()
        if !keepingNotice { dismissNotice(download.id) }
    }

    private func show(_ stage: TranslationDownloadNotice.Stage, for pair: Pair) {
        guard let download = downloads[pair] else { return }
        if stage == .downloading { downloads[pair]?.hasShownProgress = true }
        let languages = download.languages.isEmpty ? [pair.target] : download.languages
        let notice = TranslationDownloadNotice(id: download.id, languages: languages, stage: stage)
        if let index = notices.firstIndex(where: { $0.id == download.id }) {
            notices[index] = notice
        } else {
            notices.append(notice)
        }
    }
}

/// Passes everything to the translator it wraps, and tells `TranslationDownloadsViewModel` when a
/// translation that has to download a language starts and ends.
///
/// Like the translator it wraps, it lives only as long as the `.translationTask` closure.
@MainActor
final class DownloadReportingTranslator<Base: MessageTranslating>: MessageTranslating {
    private let base: Base
    private let downloads: TranslationDownloadsViewModel
    /// The last answer from `availability`, which callers ask for just before translating.
    private var known: (text: String, availability: MessageTranslationAvailability)?

    init(base: Base, downloads: TranslationDownloadsViewModel) {
        self.base = base
        self.downloads = downloads
    }

    var target: Locale.Language? { base.target }

    func dominantLanguage(of text: String) -> Locale.Language? {
        base.dominantLanguage(of: text)
    }

    func availability(for text: String, to target: Locale.Language) async throws -> MessageTranslationAvailability {
        let availability = try await base.availability(for: text, to: target)
        known = (text, availability)
        return availability
    }

    func translate(_ text: String) async throws -> MessageTranslatorOutput {
        guard let target = base.target, await needsDownload(text, to: target) else {
            return try await base.translate(text)
        }
        let pair = TranslationDownloadsViewModel.Pair(source: base.dominantLanguage(of: text), target: target)
        downloads.translationDidStart(pair)
        do {
            let output = try await base.translate(text)
            await downloads.translationDidEnd(pair, Task.isCancelled ? .cancelled : .translated)
            return output
        } catch {
            await downloads.translationDidEnd(pair, Task.isCancelled ? .cancelled : .failed)
            throw error
        }
    }

    private func needsDownload(_ text: String, to target: Locale.Language) async -> Bool {
        if let known, known.text == text { return known.availability == .supported }
        return (try? await base.availability(for: text, to: target)) == .supported
    }
}
