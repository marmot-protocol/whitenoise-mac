// coverage:ignore-file
//
//  DebugSettingsPart+Privacy.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        static func logs(_ app: DebugApp, empty: Bool = false) {
            app.runtime.storedAuditLogSettings.enabled = true
            app.runtime.storedAuditLogFiles = (1...(empty ? 1 : 4)).map { index in
                let name = "diagnostics-\(index).jsonl"
                return AuditLogFileFfi(
                    accountRef: app.owner.label, path: app.runtime.storageRootPath + "/" + name, fileName: name,
                    sizeBytes: empty ? 0 : UInt64(index * 27200),
                    modifiedAtMs: DebugFixtures.daysAgo(Double(index)) * 1000)
            }
        }
        static func blockPeople(_ app: DebugApp, count: Int = 3) {
            app.runtime.blockedUsers = (0..<count).map { index in
                let people = DebugChats.Person.named
                let id = index < people.count ? people[index].id : String(format: "%064x", index + 2048)
                return BlockedUserFfi(
                    publicKey: id, isPrivate: true, createdAtMs: Int64(DebugFixtures.daysAgo(Double(index + 1))) * 1000)
            }
        }
        enum PrivacyScene {
            case normal, ready, unconfigured, unsupportedBuild, configurationRejected, confirmLogs, confirmErase,
                erasing, loading, saving, audit, error, choiceError
            case logs, uploaded, partlyUploaded, keptHere, uploading, clearing, retention, retentionError, retentionSave
        }
        static func privacyPage(_ title: String, _ note: String, _ scene: PrivacyScene) -> DebugScreen {
            page(
                .privacySecurity, title, note,
                place: scene == .confirmLogs || scene == .confirmErase ? .settingsSheet : .settings,
                prepare: { app in
                    let runtime = app.runtime
                    if scene == .normal { blockPeople(app) }
                    if [
                        .choiceError, .logs, .uploaded, .partlyUploaded, .keptHere, .uploading, .clearing, .confirmLogs,
                    ].contains(
                        scene)
                    {
                        logs(app)
                    }
                    let status: DiagnosticsExporterStatusFfi? =
                        switch scene {
                        case .ready: .ready
                        case .unconfigured: .unconfigured
                        case .unsupportedBuild: .unsupportedBuild
                        case .configurationRejected: .configurationRejected
                        default: nil
                        }
                    if let status {
                        runtime.usageSettings.decision = .granted
                        runtime.usageStatus.consent = .granted
                        runtime.usageStatus.productAnalytics = status
                        runtime.usageStatus.telemetry = status
                    }
                    switch scene {
                    case .loading:
                        app.hold(runtime.auditLogFilesGate)
                        runtime.auditLogFilesGateEnabled = true
                    case .error: runtime.usageDiagnosticsStatusError = MarmotKitError.StorageBusy(details: "busy")
                    case .choiceError:
                        runtime.setUsageDiagnosticsConsentError = MarmotKitError.StorageBusy(details: "busy")
                    case .saving:
                        let gate = app.holdRead()
                        runtime.beforeConsentSave = { gate.passIfArmed() }
                    case .audit:
                        let gate = app.holdAction()
                        runtime.beforeAuditSave = { await gate.passIfArmed() }
                    case .uploaded, .partlyUploaded:
                        let left: UInt64 = scene == .uploaded ? 0 : 1
                        runtime.nextAuditLogTrackerUpdate = .init(
                            enabled: true,
                            v5: .init(
                                acceptedBatches: 3, pendingAccounts: left, blockedAccounts: left, idleAccounts: 0,
                                skippedReason: nil))
                    case .uploading:
                        let gate = app.holdAction()
                        runtime.beforeAuditUpload = { await gate.passIfArmed() }
                    case .clearing:
                        let gate = app.holdAction()
                        runtime.beforeAuditDeletion = { await gate.passIfArmed() }
                    case .retentionError: runtime.auditLogRetentionError = MarmotKitError.StorageBusy(details: "busy")
                    default: break
                    }
                },
                act: { app in
                    guard let data = model(app)?.diagnostics, scene != .loading else { return }
                    await app.wait { data.showsRetention && !data.isLoading }
                    if scene != .normal { await bottom(app) }
                    if scene == .retentionError { await bottom(app) }
                    switch scene {
                    case .confirmErase: await app.press("Erase App Data…")
                    case .confirmLogs: await app.press("Clear Logs…")
                    case .erasing: app.workspace.isDeletingAllData = true
                    case .saving, .choiceError: await data.setEnabled(true)
                    case .audit: await data.setAuditEnabled(true)
                    case .uploaded, .partlyUploaded, .keptHere, .uploading: await data.uploadAuditLogs()
                    case .clearing: await data.deleteAllAuditLogs()
                    case .retention:
                        app.hold(app.runtime.auditLogRetentionGate)
                        await data.retention.load()
                    case .retentionSave:
                        app.runtime.auditLogRetentionError = MarmotKitError.StorageBusy(details: "busy")
                        _ = data.retention.setMaxAgeDays(7)
                    default: break
                    }
                },
                check: { app in
                    guard let data = model(app)?.diagnostics else { return false }
                    switch scene {
                    case .loading: return data.isLoadingAuditLogs
                    case .erasing: return app.workspace.isDeletingAllData
                    case .saving: return data.isSavingUsage
                    case .audit: return data.isSavingAudit
                    case .error, .choiceError: return data.error != nil
                    case .uploaded: return app.showsText("Audit logs sent.")
                    case .partlyUploaded: return app.showsText("Some accounts could not send their audit logs.")
                    case .keptHere:
                        return app.showsText("No audit destination is configured, so audit logs stay on this Mac.")
                    case .uploading: return data.isUploadingAuditLogs
                    case .clearing: return data.isDeletingAuditLogs
                    case .retention: return data.retention.isBusy && data.retention.retention != nil
                    case .retentionError, .retentionSave: return data.retention.error != nil
                    case .logs, .confirmLogs: return !data.auditLogFiles.isEmpty
                    case .ready: return app.showsText("Ready to share")
                    case .unconfigured: return app.showsText("Not configured")
                    case .unsupportedBuild: return app.showsText("Unavailable in this build")
                    case .configurationRejected: return app.showsText("Configuration rejected")
                    default: return data.hasLoadedAuditLogs && data.showsRetention
                    }
                })
        }

        /// Presses Done, which misses while the sheet is still arriving or settling.
        private static func finish(_ app: DebugApp, until isDone: () -> Bool) async {
            for _ in 0..<10 where !Task.isCancelled && !isDone() {
                await app.press("Done")
                for _ in 0..<10 where !Task.isCancelled && !isDone() {
                    try? await Task.sleep(for: .milliseconds(75))
                }
            }
        }

        enum ConsentScene { case choices, again, details, saving, toggle, done }
        static func prompt(_ title: String, _ note: String, _ scene: ConsentScene) -> DebugScreen {
            DebugScreen(
                title, note,
                DebugScenario(
                    prepare: { app in
                        app.runtime.usageSettings.decision = .acceptanceRequired
                        app.runtime.usageSettings.policyRevision = ""
                        app.runtime.usageSettings.previouslyEnabled = scene == .again
                        if scene == .saving {
                            let gate = app.holdRead()
                            app.runtime.beforeConsentSave = { gate.passIfArmed() }
                        }
                        if scene == .toggle || scene == .done {
                            app.runtime.setUsageDiagnosticsConsentError = MarmotKitError.StorageBusy(details: "busy")
                        }
                    },
                    act: { app in
                        guard let data = model(app)?.diagnostics else { return }
                        await app.workspace.presentImprovementsPromptIfNeeded(
                            forEnteredAccountIdHex: app.owner.accountIdHex)
                        await app.wait { data.isPromptPending && data.canFinishPrompt }
                        switch scene {
                        case .details: await app.press("What’s shared")
                        case .saving, .toggle: await data.setEnabled(true)
                        case .done: await finish(app) { data.error != nil }
                        default: break
                        }
                    })
            ).shows(in: .sheet) { app in
                guard let data = model(app)?.diagnostics, data.isPromptPending else { return false }
                switch scene {
                case .details: return app.showsText("Usage and telemetry")
                case .saving: return data.isSavingUsage
                case .toggle, .done: return data.error != nil
                case .again: return data.promptExplanation != nil
                case .choices: return data.canFinishPrompt
                }
            }
        }

        enum LogsScene { case off, on, files, zero, empty, loading, refresh, row, latest, error, exportError }
        static func developerPage(_ title: String, _ note: String, _ scene: LogsScene) -> DebugScreen {
            page(
                .developerMode, title, note,
                prepare: { app in
                    app.workspace.developerMode = scene != .off
                    if scene != .empty { logs(app, empty: scene == .zero) }
                    if scene == .loading {
                        app.hold(app.runtime.auditLogFilesGate)
                        app.runtime.auditLogFilesGateEnabled = true
                    }
                    if scene == .error { app.runtime.auditFilesError = .StorageBusy(details: "busy") }
                },
                act: { app in
                    guard scene != .off, scene != .on, let data = model(app)?.diagnostics else { return }
                    await bottom(app)
                    if scene == .refresh || scene == .row || scene == .latest {
                        await app.wait { data.hasLoadedAuditLogs && !data.isLoadingAuditLogs }
                        app.hold(app.runtime.auditLogFilesGate)
                        app.runtime.auditLogFilesGateEnabled = true
                    }
                    switch scene {
                    case .refresh: await data.loadAuditLogs()
                    case .row, .exportError: await app.press(L10n.string("Export") + " diagnostics-2.jsonl")
                    case .latest: await app.press("Export…")
                    default: break
                    }
                },
                check: { app in
                    guard let data = model(app)?.diagnostics else { return false }
                    switch scene {
                    case .off: return !app.workspace.developerMode
                    case .loading, .refresh: return data.isLoadingAuditLogs
                    case .row, .latest: return app.runtime.didReachAuditLogFilesGate
                    case .error: return data.error != nil
                    case .exportError: return app.showsText("Couldn’t export the log. Try again.")
                    case .empty: return data.hasLoadedAuditLogs && data.auditLogFiles.isEmpty
                    default: return !data.auditLogFiles.isEmpty
                    }
                })
        }
        private static let choiceError = privacyPage(
            "couldn’t save choice", "The usage choice could not be saved.", .choiceError)

        static let privacy = DebugSection(
            "Privacy Settings",
            [
                privacyPage("privacy choices", "Three people are blocked and there are no stored logs.", .normal),
                privacyPage("ready to share", "Both kinds of usage reporting are available.", .ready),
                privacyPage("not configured", "No destination has been configured.", .unconfigured),
                privacyPage("unavailable", "This build cannot share usage reports.", .unsupportedBuild),
                privacyPage("rejected", "The reporting configuration was rejected.", .configurationRejected),
                privacyPage("confirm clearing logs", "Someone chose to clear the logs.", .confirmLogs),
                privacyPage("confirm erasing data", "Someone asked to erase local app data.", .confirmErase),
                privacyPage("erasing", "Local app data is being erased.", .erasing),
                privacyPage("loading", "The sharing choices are being read.", .loading),
                privacyPage("saving usage choice", "A usage choice is being recorded.", .saving),
                privacyPage("saving log choice", "The log sharing choice is being recorded.", .audit),
                privacyPage("couldn’t load", "The sharing choices could not be read.", .error),
                choiceError,
                choiceError.askingAgain(
                    "saving the choice again", "The switch was turned on again and the earlier error is still there.",
                    asking: { app in
                        let gate = app.holdRead()
                        app.runtime.beforeConsentSave = { gate.passIfArmed() }
                        await model(app)?.diagnostics.setEnabled(true)
                    }, isAsking: { model($0)?.diagnostics.isSavingUsage == true }),
                choiceError.askingAgain(
                    "uploading after an error", "Logs are being shared while an earlier error is still there.",
                    asking: { app in
                        let gate = app.holdAction()
                        app.runtime.beforeAuditUpload = { await gate.passIfArmed() }
                        await model(app)?.diagnostics.uploadAuditLogs()
                    }, isAsking: { model($0)?.diagnostics.isUploadingAuditLogs == true }),
            ])

        static let logSettings = DebugSection(
            "Diagnostic Log Settings",
            [
                privacyPage("stored logs", "Several diagnostic logs are stored on this Mac.", .logs),
                privacyPage("upload complete", "The last upload has finished.", .uploaded),
                privacyPage("partly uploaded", "Some accounts still have logs to send.", .partlyUploaded),
                privacyPage("nowhere to upload", "This build has nowhere to send the logs.", .keptHere),
                privacyPage("uploading", "The stored logs are being shared.", .uploading),
                privacyPage("clearing", "Old logs are being removed.", .clearing),
                privacyPage("reading retention", "The retention period is being checked again.", .retention),
                privacyPage("couldn’t read retention", "The retention period could not be read.", .retentionError),
                privacyPage("couldn’t save retention", "A new retention period could not be saved.", .retentionSave),
                privacyPage(
                    "couldn’t save retention", "A new retention period could not be saved.", .retentionSave
                ).askingAgain(
                    "saving retention again", "Another period was chosen and the earlier error is still there.",
                    asking: { app in
                        app.runtime.auditLogRetentionError = nil
                        app.hold(app.runtime.auditLogRetentionGate)
                        _ = model(app)?.diagnostics.retention.setMaxAgeDays(3)
                    }, isAsking: { model($0)?.diagnostics.retention.isBusy == true }),
            ])

        static let help = DebugSection(
            "Sharing Diagnostics",
            [
                prompt("first visit", "This Mac has no previous sharing choice.", .choices),
                prompt("permission needed again", "An earlier choice needs to be confirmed.", .again),
                prompt("what’s shared", "Someone opened the explanation of data sharing.", .details),
                prompt("saving", "The sharing choice is being saved.", .saving),
                prompt("couldn’t change", "The switch could not be changed.", .toggle),
                prompt("couldn’t finish", "The choice could not be saved after pressing Done.", .done),
                prompt("couldn’t finish", "The choice could not be saved after pressing Done.", .done).askingAgain(
                    "finishing again", "Done was pressed again and the earlier error is still there.",
                    asking: { app in
                        let gate = app.holdRead()
                        app.runtime.beforeConsentSave = { gate.passIfArmed() }
                        await finish(app) { gate.didReach }
                    }, isAsking: { model($0)?.diagnostics.isSavingUsage == true }),
            ])

        static let developer = DebugSection(
            "Developer Settings",
            [
                developerPage("off", "Developer tools are switched off.", .off),
                developerPage("on", "Developer mode makes extra pages available.", .on),
                developerPage("stored logs", "Several files are available to export.", .files),
                developerPage("empty file", "A new log has no entries yet.", .zero),
                developerPage("no files", "There are no stored files.", .empty),
                developerPage("loading", "The first file list is being read.", .loading),
                developerPage("refreshing", "The previous files remain during a refresh.", .refresh),
                developerPage("exporting one log", "The chosen log is being prepared.", .row),
                developerPage("exporting latest", "The newest log is being prepared.", .latest),
                developerPage("couldn’t load", "The file list could not be read.", .error),
                developerPage("couldn’t load", "The file list could not be read.", .error).askingAgain(
                    "loading again", "Refresh was pressed and the earlier error is still there.",
                    asking: { app in
                        app.runtime.auditFilesError = nil
                        app.hold(app.runtime.auditLogFilesGate)
                        app.runtime.auditLogFilesGateEnabled = true
                        await model(app)?.diagnostics.loadAuditLogs()
                    }, isAsking: { model($0)?.diagnostics.isLoadingAuditLogs == true }),
                developerPage("couldn’t export", "The chosen log disappeared before export.", .exportError),
                developerPage("couldn’t export", "The chosen log disappeared before export.", .exportError).askingAgain(
                    "exporting again", "Export was pressed again and the earlier error is still there.",
                    asking: { app in
                        app.hold(app.runtime.auditLogFilesGate)
                        app.runtime.auditLogFilesGateEnabled = true
                        await app.press(L10n.string("Export") + " diagnostics-2.jsonl")
                    }, isAsking: { $0.runtime.didReachAuditLogFilesGate }),
            ])
    }
#endif
