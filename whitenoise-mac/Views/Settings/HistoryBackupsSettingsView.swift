//
//  HistoryBackupsSettingsView.swift
//  whitenoise-mac
//
//  Settings → Data Usage → History Backups (#1339).
//  Manages encrypted chat-history backup setup, recovery-word confirmation, foreground due-pass
//  checks, disabling backups, and history-only restoration without storing words in persistent UI.
//

import AppKit
import MarmotKit
import SwiftUI

struct HistoryBackupsSettingsView: View {
    let model: HistoryBackupsViewModel
    @Environment(\.locale) private var locale

    @State private var confirmationAnswers: [String] = ["", ""]
    @State private var restorePhraseInput = ""
    @State private var showTurnOffConfirmation = false

    var body: some View {
        SettingsScaffold(title: L10n.string("History Backups", locale: locale)) {
            if let setup = model.setup {
                if setup.isConfirming {
                    HistoryBackupConfirmWordsSection(
                        setup: setup,
                        answers: $confirmationAnswers,
                        isBusy: model.isBusy,
                        problem: model.setupProblem,
                        onConfirm: {
                            let submitted = confirmationAnswers
                            Task {
                                let ok = await model.confirmSetup(answers: submitted)
                                if ok {
                                    confirmationAnswers = ["", ""]
                                }
                            }
                        },
                        onCancel: {
                            confirmationAnswers = ["", ""]
                            Task { await model.cancelSetup() }
                        }
                    )
                } else {
                    HistoryBackupRecoveryWordsSection(
                        setup: setup,
                        isRevealed: model.isWordsRevealed,
                        didCopy: model.didCopyWords,
                        isBusy: model.isBusy,
                        problem: model.setupProblem,
                        onToggleReveal: {
                            if model.isWordsRevealed {
                                model.maskWords()
                            } else {
                                Task { await model.revealWords() }
                            }
                        },
                        onCopy: { model.copyWords() },
                        onSaved: {
                            confirmationAnswers = Array(repeating: "", count: setup.confirmPositions.count)
                            model.continueToConfirm()
                        },
                        onCancel: {
                            Task { await model.cancelSetup() }
                        }
                    )
                }
            } else {
                HistoryBackupStatusSection(
                    model: model,
                    onBeginSetup: { replacing in
                        Task { await model.beginSetup(isReplacingExisting: replacing) }
                    },
                    onRequestTurnOff: { showTurnOffConfirmation = true },
                    onRunDuePass: {
                        Task { await model.runDueBackupPass() }
                    },
                    onRetryLoad: {
                        Task { await model.load() }
                    }
                )

                if model.status != .unavailable {
                    HistoryBackupRestoreSection(
                        restore: model.restore,
                        phraseInput: $restorePhraseInput,
                        isBusy: model.isBusy,
                        problem: model.restoreProblem,
                        onBeginRestore: {
                            let phrase = restorePhraseInput
                            restorePhraseInput = ""
                            Task {
                                let started = await model.beginRestore(phrase: phrase)
                                if !started {
                                    restorePhraseInput = phrase
                                }
                            }
                        },
                        onCancelRestore: {
                            Task { await model.cancelRestore() }
                        }
                    )
                }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.load()
        }
        .onDisappear {
            restorePhraseInput = ""
            confirmationAnswers = ["", ""]
            model.screenDidDisappear()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.maskWords()
        }
        .alert(L10n.string("Turn off history backups?", locale: locale), isPresented: $showTurnOffConfirmation) {
            Button(L10n.string("Turn Off Backups", locale: locale), role: .destructive) {
                Task { await model.turnOffBackups() }
            }
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "White Noise will stop saving new encrypted backups for this account. Existing backup archives aren’t deleted.",
                    locale: locale
                )
            )
        }
    }
}

private struct HistoryBackupStatusSection: View {
    let model: HistoryBackupsViewModel
    let onBeginSetup: (Bool) -> Void
    let onRequestTurnOff: () -> Void
    let onRunDuePass: () -> Void
    let onRetryLoad: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        SettingsSection(
            title: L10n.string("Encrypted Backups", locale: locale),
            description: L10n.string(
                "Encrypted chat history is stored on Blossom file servers, with encrypted references on your Nostr relays. Restoring brings back history only for chats this Mac is already in and does not sign in or link devices.",
                locale: locale
            )
        ) {
            LabeledContent(L10n.string("Status", locale: locale)) {
                Text(statusLabel)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("historyBackups.status")
            }

            if case .on(let thisDeviceWrites) = model.status {
                Text(
                    thisDeviceWrites
                        ? L10n.string(
                            "This Mac checks daily for due backups when charging on an unmetered network.",
                            locale: locale
                        )
                        : L10n.string(
                            "Another linked device saves backups for this account.",
                            locale: locale
                        )
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if let duePassMessage {
                    Text(duePassMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("historyBackups.duePassOutcome")
                }
            } else if case .unavailable = model.status {
                Text(
                    L10n.string(
                        "History backups require device groups, which aren’t available for this account in this build.",
                        locale: locale
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let problem = model.statusProblem {
                SettingsErrorView(error: problem.message(in: locale))
            }
        } footerActions: {
            switch model.status {
            case .loading:
                ProgressView()
                    .controlSize(.small)
            case .unavailable:
                EmptyView()
            case .loadFailed:
                Button(L10n.string("Retry", locale: locale), action: onRetryLoad)
                    .disabled(model.isBusy)
            case .off:
                Button {
                    onBeginSetup(false)
                } label: {
                    SettingsBusyLabel(
                        title: L10n.string("Turn On Backups…", locale: locale),
                        isBusy: model.activeAction == .beginSetup
                    )
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("historyBackups.turnOnButton")
            case .on:
                Button(action: onRunDuePass) {
                    SettingsBusyLabel(
                        title: L10n.string("Check for Due Backup", locale: locale),
                        isBusy: model.activeAction == .runDuePass
                    )
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("historyBackups.runDuePassButton")

                Button {
                    onBeginSetup(true)
                } label: {
                    Text(L10n.string("New Recovery Words…", locale: locale))
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("historyBackups.newWordsButton")

                Button(action: onRequestTurnOff) {
                    SettingsBusyLabel(
                        title: L10n.string("Turn Off…", locale: locale),
                        isBusy: model.activeAction == .turnOff
                    )
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("historyBackups.turnOffButton")
            }
        }
    }

    private var statusLabel: String {
        switch model.status {
        case .loading:
            L10n.string("Checking…", locale: locale)
        case .unavailable:
            L10n.string("Not available", locale: locale)
        case .off:
            L10n.string("Off", locale: locale)
        case .on(let thisDeviceWrites):
            thisDeviceWrites
                ? L10n.string("On · Saved by this Mac", locale: locale)
                : L10n.string("On · Saved by another device", locale: locale)
        case .loadFailed:
            L10n.string("Couldn’t load status", locale: locale)
        }
    }

    private var duePassMessage: String? {
        switch model.duePassState {
        case .idle:
            nil
        case .running:
            L10n.string("Checking for due backups…", locale: locale)
        case .finishedAttempt:
            L10n.string("Backup pass finished.", locale: locale)
        case .notDue:
            L10n.string("No backup pass was due right now.", locale: locale)
        }
    }
}

private struct HistoryBackupRecoveryWordsSection: View {
    let setup: RecoveryWordsSetup
    let isRevealed: Bool
    let didCopy: Bool
    let isBusy: Bool
    let problem: HistoryBackupProblem?
    let onToggleReveal: () -> Void
    let onCopy: () -> Void
    let onSaved: () -> Void
    let onCancel: () -> Void
    @Environment(\.locale) private var locale

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        SettingsSection(
            title: L10n.string("Save Your Recovery Words", locale: locale),
            description: L10n.string(
                "Write down or store these 24 recovery words safely. They are shown once and are required to restore encrypted chat history later.",
                locale: locale
            )
        ) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(Array(setup.words.enumerated()), id: \.offset) { index, word in
                    HStack(spacing: 6) {
                        Text("\(index + 1).")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 24, alignment: .trailing)
                        Text(isRevealed ? word : "••••••")
                            .font(.body.monospaced())
                            .foregroundStyle(WNColor.textPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WNColor.fillSecondary, in: .rect(cornerRadius: 6))
                    .accessibilityElement(children: .combine)
                }
            }
            .textSelection(.disabled)
            .accessibilityIdentifier("historyBackups.wordsGrid")

            HStack(spacing: 12) {
                Button(action: onToggleReveal) {
                    Label(
                        isRevealed
                            ? L10n.string("Hide Words", locale: locale)
                            : L10n.string("Reveal Words", locale: locale),
                        systemImage: isRevealed ? "eye.slash" : "eye"
                    )
                }
                .accessibilityIdentifier("historyBackups.revealWordsButton")

                Button(action: onCopy) {
                    Label(
                        didCopy
                            ? L10n.string("Copied", locale: locale)
                            : L10n.string("Copy Words", locale: locale),
                        systemImage: didCopy ? "checkmark" : "doc.on.doc"
                    )
                }
                .disabled(!isRevealed)
                .accessibilityIdentifier("historyBackups.copyWordsButton")
            }

            if let problem {
                SettingsErrorView(error: problem.message(in: locale))
            }
        } footerActions: {
            Button(L10n.string("Cancel", locale: locale), role: .cancel, action: onCancel)
                .disabled(isBusy)

            Button(L10n.string("I Saved Them", locale: locale), action: onSaved)
                .wnPrimaryButtonStyle()
                .disabled(isBusy)
                .accessibilityIdentifier("historyBackups.savedWordsButton")
        }
    }
}

private struct HistoryBackupConfirmWordsSection: View {
    let setup: RecoveryWordsSetup
    @Binding var answers: [String]
    let isBusy: Bool
    let problem: HistoryBackupProblem?
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(\.locale) private var locale

    private var canConfirm: Bool {
        !isBusy
            && answers.count == setup.confirmPositions.count
            && answers.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        SettingsSection(
            title: L10n.string("Confirm Your Recovery Words", locale: locale),
            description: L10n.string(
                "Enter the requested words from your saved recovery phrase to turn encrypted history backups on.",
                locale: locale
            )
        ) {
            ForEach(Array(setup.confirmPositions.enumerated()), id: \.offset) { index, position in
                let binding = Binding<String>(
                    get: { answers.indices.contains(index) ? answers[index] : "" },
                    set: { newValue in
                        if answers.count <= index {
                            answers.append(contentsOf: Array(repeating: "", count: index - answers.count + 1))
                        }
                        answers[index] = newValue
                    }
                )
                let matchState = setup.matchesAnswer(at: index, typed: binding.wrappedValue)

                LabeledContent(
                    String(format: L10n.string("Word #%lld", locale: locale), Int64(position))
                ) {
                    HStack(spacing: 8) {
                        SecureField(
                            L10n.string("Enter word", locale: locale),
                            text: binding
                        )
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .accessibilityIdentifier("historyBackups.confirmWord.\(position)")

                        if matchState == true {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(WNColor.textPrimary)
                                .accessibilityLabel(L10n.string("Word matches", locale: locale))
                        } else if matchState == false {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(WNColor.statusError)
                                .accessibilityLabel(L10n.string("Word does not match", locale: locale))
                        }
                    }
                }
            }

            if let problem {
                SettingsErrorView(error: problem.message(in: locale))
            }
        } footerActions: {
            Button(L10n.string("Cancel", locale: locale), role: .cancel, action: onCancel)
                .disabled(isBusy)

            Button(action: onConfirm) {
                SettingsBusyLabel(
                    title: L10n.string("Confirm & Turn On", locale: locale),
                    isBusy: isBusy
                )
            }
            .wnPrimaryButtonStyle()
            .disabled(!canConfirm)
            .accessibilityIdentifier("historyBackups.confirmButton")
        }
    }
}

private struct HistoryBackupRestoreSection: View {
    let restore: HistoryRestoreProgress?
    @Binding var phraseInput: String
    let isBusy: Bool
    let problem: HistoryBackupProblem?
    let onBeginRestore: () -> Void
    let onCancelRestore: () -> Void
    @Environment(\.locale) private var locale

    private var isRestoreRunning: Bool {
        restore?.isRunning == true
    }

    private var canStartRestore: Bool {
        !isBusy && !isRestoreRunning && RecoveryPhraseInput.hasSupportedWordCount(phraseInput)
    }

    var body: some View {
        SettingsSection(
            title: L10n.string("Restore Chat History", locale: locale),
            description: L10n.string(
                "Enter your 12- or 24-word recovery phrase to restore encrypted history into chats this Mac is already in. If you lost access to a group, ask a member for a new invite first.",
                locale: locale
            )
        ) {
            if let restore, restore.phase != .idle {
                HStack(spacing: 8) {
                    if restore.isRunning {
                        ProgressView()
                            .controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(restorePhaseTitle(restore))
                            .font(.body)
                            .foregroundStyle(WNColor.textPrimary)
                            .accessibilityIdentifier("historyBackups.restorePhase")
                        if let detail = HistoryBackupsSettingsView.restorePhaseDetail(restore, locale: locale) {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !isRestoreRunning {
                SecureField(
                    L10n.string("12 or 24 recovery words separated by spaces", locale: locale),
                    text: $phraseInput
                )
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("historyBackups.restorePhraseField")
            }

            if let problem {
                SettingsErrorView(error: problem.message(in: locale))
            }
        } footerActions: {
            if isRestoreRunning {
                Button(action: onCancelRestore) {
                    SettingsBusyLabel(
                        title: L10n.string("Cancel Restore", locale: locale),
                        isBusy: isBusy
                    )
                }
                .disabled(isBusy)
                .accessibilityIdentifier("historyBackups.cancelRestoreButton")
            } else {
                Button(action: onBeginRestore) {
                    SettingsBusyLabel(
                        title: L10n.string("Restore History", locale: locale),
                        isBusy: isBusy
                    )
                }
                .disabled(!canStartRestore)
                .accessibilityIdentifier("historyBackups.restoreButton")
            }
        }
    }

    private func restorePhaseTitle(_ progress: HistoryRestoreProgress) -> String {
        switch progress.phase {
        case .idle:
            ""
        case .discovering:
            L10n.string("Looking for backups…", locale: locale)
        case .restoring:
            L10n.string("Restoring chat history…", locale: locale)
        case .complete:
            L10n.string("Restore finished", locale: locale)
        case .partial:
            L10n.string("Restore finished with some unreadable backups", locale: locale)
        case .unavailable:
            L10n.string("No readable backups were found", locale: locale)
        case .cancelled:
            L10n.string("Restore canceled", locale: locale)
        }
    }
}

extension HistoryBackupsSettingsView {
    static func restorePhaseDetail(_ progress: HistoryRestoreProgress, locale: Locale) -> String? {
        var sentences: [String] = []
        if progress.importedMessages > 0 {
            sentences.append(
                L10n.plural("Restored %llu messages.", progress.importedMessages, locale: locale)
            )
        }
        if progress.phase == .partial, progress.failedParts > 0 {
            sentences.append(
                L10n.plural("%llu backup parts could not be read.", progress.failedParts, locale: locale)
            )
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }
}

#Preview("History Backups — Off") {
    HistoryBackupsSettingsView(model: .preview(status: .off))
        .frame(width: 600, height: 520)
}

#Preview("History Backups — On") {
    HistoryBackupsSettingsView(
        model: .preview(status: .on(thisDeviceWrites: true), duePassState: .finishedAttempt)
    )
    .frame(width: 600, height: 520)
}

#Preview("History Backups — Recovery Words Setup") {
    HistoryBackupsSettingsView(
        model: .preview(
            status: .off,
            setup: RecoveryWordsSetup(words: (1...24).map { "word\($0)" }, confirmPositions: [3, 17]),
            isWordsRevealed: true
        )
    )
    .frame(width: 600, height: 640)
}

#Preview("History Backups — Confirm Words") {
    let setup = RecoveryWordsSetup(words: (1...24).map { "word\($0)" }, confirmPositions: [3, 17]).confirming()
    HistoryBackupsSettingsView(
        model: .preview(status: .off, setup: setup)
    )
    .frame(width: 600, height: 520)
}

#Preview("History Backups — Restoring") {
    HistoryBackupsSettingsView(
        model: .preview(
            status: .on(thisDeviceWrites: false),
            restore: HistoryRestoreProgress(
                from: BackupRestoreStatusFfi(
                    operation: "op-1",
                    phase: .restoring,
                    importedBundles: 2,
                    importedEvents: 48,
                    failedArchives: 0,
                    failedBundles: 0,
                    skippedBundles: 0,
                    revision: 3
                )
            )
        )
    )
    .frame(width: 600, height: 520)
}

#Preview("History Backups — Unavailable") {
    HistoryBackupsSettingsView(model: .preview(status: .unavailable))
        .frame(width: 600, height: 420)
}
