// coverage:ignore-file
// Asks macOS's AssetInventory about and for the speech model, which a unit test cannot reach.
// The status rule it relies on, `DictationModelStatus.afterInstallAttempt`, is tested.

import Foundation
import OSLog
import Observation
import Speech

/// Downloads the speech model for a language. macOS owns the download and shares the model
/// between apps; it comes from Apple, not from White Noise.
@available(macOS 26.0, *)
@MainActor
@Observable
final class DictationModelInstaller {
    static let shared = DictationModelInstaller()

    /// Dictation's model: what Settings and the composer show. Only microphone installs move it.
    private(set) var status: DictationModelStatus = .unknown
    /// Installs under way, one per model asked for: a caller joins only a request for the same
    /// languages and module, so it is answered with the status of the model it asked for.
    @ObservationIgnored private var installs: [InstallRequest: Task<DictationModelStatus, Never>] = [:]

    private struct InstallRequest: Hashable {
        let localeIdentifiers: [String]
        let source: DictationRecognizer.Source
    }

    /// Whether an install that reports through `status` is under way.
    private var isInstallingDictationModel: Bool {
        installs.keys.contains { $0.source == .microphone }
    }

    /// How often a download macOS is already running is re-read.
    private static let downloadPollInterval: Duration = .seconds(2)
    /// How many times an install of ours re-reads a download macOS is still finishing. The install
    /// runs in a task nobody cancels, so it must stop by itself; Settings' own `.task` keeps
    /// polling for as long as it is on screen.
    private static let postInstallPollLimit = 90

    /// Reports whether the model for the best-matching language is installed. While macOS is
    /// downloading it, re-reads up to `maxPolls` times, stopping early when the download ends or
    /// the calling task is cancelled.
    func refresh(localeIdentifiers: [String], maxPolls: Int = .max) async {
        guard !isInstallingDictationModel else { return }
        status = .checking
        guard let recognizer = await DictationRecognizer.resolve(localeIdentifiers) else {
            status = .unsupportedLanguage
            return
        }
        await readStatus(of: recognizer)
        // An install of ours reports its own outcome, so the loop stops once one starts.
        var polls = 0
        while status == .downloading, !isInstallingDictationModel, polls < maxPolls {
            polls += 1
            do {
                try await Task.sleep(for: Self.downloadPollInterval)
            } catch {
                return
            }
            await readStatus(of: recognizer)
        }
    }

    private func readStatus(of recognizer: DictationRecognizer) async {
        guard !isInstallingDictationModel else { return }
        let assetStatus = await AssetInventory.status(forModules: [recognizer.module])
        guard !isInstallingDictationModel else { return }
        status = Self.status(for: assetStatus)
    }

    /// Asks macOS for the model `source` uses in the first of `localeIdentifiers` it supports,
    /// joining a request already made from here for the same model, and resolves to the status that
    /// model settles on. A `.recording` install leaves dictation's `status` alone.
    @discardableResult
    func install(
        localeIdentifiers: [String], source: DictationRecognizer.Source = .microphone
    ) -> Task<DictationModelStatus, Never> {
        let request = InstallRequest(localeIdentifiers: localeIdentifiers, source: source)
        if let install = installs[request] { return install }
        if source == .microphone { status = .downloading }
        let task = Task { @MainActor [weak self] () -> DictationModelStatus in
            await Self.download(localeIdentifiers: localeIdentifiers, source: source)
            guard let self else { return .unknown }
            self.installs[request] = nil
            guard source == .microphone else {
                return DictationModelStatus.afterInstallAttempt(
                    await Self.settledStatus(localeIdentifiers: localeIdentifiers, source: source))
            }
            await self.refresh(localeIdentifiers: localeIdentifiers, maxPolls: Self.postInstallPollLimit)
            self.status = DictationModelStatus.afterInstallAttempt(self.status)
            return self.status
        }
        installs[request] = task
        return task
    }

    /// The status of the model `source` uses, re-read while macOS is still downloading it, up to
    /// `postInstallPollLimit` times.
    private static func settledStatus(
        localeIdentifiers: [String], source: DictationRecognizer.Source
    ) async -> DictationModelStatus {
        guard let recognizer = await DictationRecognizer.resolve(localeIdentifiers, source: source) else {
            return .unsupportedLanguage
        }
        var status = Self.status(for: await AssetInventory.status(forModules: [recognizer.module]))
        var polls = 0
        while status == .downloading, polls < postInstallPollLimit {
            polls += 1
            do {
                try await Task.sleep(for: downloadPollInterval)
            } catch {
                break
            }
            status = Self.status(for: await AssetInventory.status(forModules: [recognizer.module]))
        }
        return status
    }

    private static func download(localeIdentifiers: [String], source: DictationRecognizer.Source) async {
        guard let recognizer = await DictationRecognizer.resolve(localeIdentifiers, source: source) else { return }
        do {
            if let locale = recognizer.locale,
                !(await AssetInventory.reservedLocales).contains(locale)
            {
                // Keeps the model on device; failing only means macOS may reclaim it later.
                _ = try? await AssetInventory.reserve(locale: locale)
            }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [recognizer.module]) {
                try await request.downloadAndInstall()
            }
        } catch {
            DictationDiagnostics.log.error(
                "Speech model download failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private static func status(for assetStatus: AssetInventory.Status) -> DictationModelStatus {
        switch assetStatus {
        case .installed: .ready
        case .downloading: .downloading
        case .supported: .notInstalled
        case .unsupported: .unsupportedLanguage
        @unknown default: .unsupportedLanguage
        }
    }
}
