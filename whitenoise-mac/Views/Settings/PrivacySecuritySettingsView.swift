//
//  PrivacySecuritySettingsView.swift
//  whitenoise-mac
//
//  The Privacy & Security page: the things this Mac can be asked to give up — remote GIFs and
//  link previews fetched from strangers' servers, optional diagnostics sent to White Noise, and
//  the local data itself.
//
//  Laid out after `wn-ios-prototype`'s Privacy & Security (`docs/screens/settings.md` and
//  `docs/screens/diagnostics-and-improvements.md`): one decision per group, each explained by its
//  own footer, with optional macOS App Lock (#1327) at the top and **Device Data** last because
//  erasure is the end of the page in every sense.
//
//  The two data-sharing switches used to sit in a "Data Sharing" group with the audit-log file
//  inventory beside them in a group of its own, which read as two unrelated features. They are one
//  feature — **Diagnostics & Improvements**, the same pair the one-time prompt offers — followed by
//  what those choices left on disk. Per the prototype this page reports only the combined size:
//  the per-file inventory, with names and paths, is a developer's concern and lives on the
//  Developer mode page.
//

import MarmotKit
import SwiftUI

struct PrivacySecuritySettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    let model: DiagnosticsSettingsViewModel
    /// The account's live block list, already observed for the chat list; read here only for the
    /// count beside Blocked Users, never loaded by this page.
    var blockedUsers: BlockedUsersViewModel?
    var gifPreference: RemoteGIFLoadingPreference = .shared
    var stickerPreference: StickerLoadingPreference = .shared
    var linkPreviewPreference: LinkPreviewPreference = .shared
    var appLock: (any AppLockPresenting)?
    @State private var showClearLogsConfirmation = false
    @State private var showEraseAppDataConfirmation = false

    var body: some View {
        SettingsScaffold(title: L10n.string("Privacy & Security")) {
            if let appLock {
                AppLockSettingsSection(controller: appLock)
            }

            RemoteContentSection(
                gifPreference: gifPreference,
                stickerPreference: stickerPreference,
                linkPreviewPreference: linkPreviewPreference
            )

            DiagnosticsAndImprovementsSections(model: model)

            StoredDiagnosticLogsSection(
                model: model,
                showClearConfirmation: $showClearLogsConfirmation
            )

            if model.showsRetention {
                DiagnosticLogRetentionSection(model: model.retention, isEnabled: model.canChangeRetention)
            }

            // No rows: the group is its note and the one action under it, trailing in the footer
            // (M-33). Neutral rather than red, and with no destructive `role` to contradict that —
            // the same call `StorageSettingsView`'s Clear Cache makes. The irreversible step is the
            // alert this opens, which is still drawn in red; the ellipsis says one follows.
            SettingsSection(
                title: L10n.string("Device Data"),
                description: L10n.string(
                    "Signs out every account and permanently removes all White Noise data from this Mac."
                )
            ) {
            } footerActions: {
                Button {
                    showEraseAppDataConfirmation = true
                } label: {
                    SettingsBusyLabel(
                        title: workspace.isDeletingAllData
                            ? L10n.string("Erasing…") : L10n.string("Erase App Data…"),
                        isBusy: workspace.isDeletingAllData
                    )
                }
                .disabled(workspace.isAccountMutationInProgress)
                .settingsSearchTarget(.eraseAppData)
            }

            // Last on the page (M-138): who you've blocked is looked up now and then, not set.
            SettingsSection {
                SettingsNavigationRow(page: .blockedUsers, value: blockedUsersCount)
                    .settingsSearchTarget(.blockedUsers)
            }
        }
        .task {
            await model.load()
        }
        // An alert like Erase's (M-31): the question names what goes, one sentence says it is
        // permanent, and the destructive verb is not the default.
        .alert(L10n.string("Clear diagnostic logs?"), isPresented: $showClearLogsConfirmation) {
            Button(L10n.string("Clear Logs"), role: .destructive) {
                Task { await model.deleteAllAuditLogs() }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "This permanently removes all recorded diagnostic activity from this Mac without changing your logging setting."
                )
            )
        }
        .alert(L10n.string("Erase app data?"), isPresented: $showEraseAppDataConfirmation) {
            Button(L10n.string("Erase App Data"), role: .destructive) {
                Task { await workspace.deleteAllData() }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "This clears all accounts, chats, and messages from this Mac and resets White Noise to a newly installed state. This cannot be undone."
                )
            )
        }
    }

    /// The count beside Blocked Users, once the live list has arrived and only when there is one
    /// to count (M-24: plain secondary text before the chevron).
    private var blockedUsersCount: String? {
        guard let blockedUsers, blockedUsers.isLoaded, !blockedUsers.users.isEmpty else { return nil }
        return blockedUsers.users.count.formatted()
    }
}

/// Content that loads from a server someone else picked, which learns the viewer's IP address:
/// remote GIFs, stickers from packs not installed, and link previews. One group (M-8), each
/// switch with its own explanation beside it rather than in a footer.
struct RemoteContentSection: View {
    let gifPreference: RemoteGIFLoadingPreference
    let stickerPreference: StickerLoadingPreference
    let linkPreviewPreference: LinkPreviewPreference

    var body: some View {
        SettingsSection(title: L10n.string("Remote Content")) {
            WNToggle(
                isOn: Binding(
                    get: { gifPreference.automaticallyLoads },
                    set: { gifPreference.setAutomaticallyLoads($0) }
                )
            ) {
                SettingsToggleLabel(
                    title: L10n.string("Automatically load remote GIFs"),
                    subtitle: L10n.string(
                        "When enabled, opening a conversation can tell GIPHY your IP address and which GIF was requested. Otherwise, received GIFs load only when you click them."
                    )
                )
            }
            .settingsSearchTarget(.remoteGIFs)

            WNToggle(
                isOn: Binding(
                    get: { stickerPreference.automaticallyLoads },
                    set: { stickerPreference.setAutomaticallyLoads($0) }
                )
            ) {
                SettingsToggleLabel(
                    title: L10n.string("Automatically load stickers"),
                    subtitle: L10n.string(
                        "When enabled, opening a conversation can tell a sticker pack’s server your IP address and which sticker was requested. Otherwise, stickers from packs you haven’t installed load only when you click them."
                    )
                )
            }
            .settingsSearchTarget(.stickers)

            WNToggle(
                isOn: Binding(
                    get: { linkPreviewPreference.showsPreviews },
                    set: { linkPreviewPreference.setShowsPreviews($0) }
                )
            ) {
                SettingsToggleLabel(
                    title: L10n.string("Show link previews"),
                    subtitle: L10n.string(
                        "Shows the title and image of links in chats, and the Nostr posts they point to. Loading a preview tells your IP address to the linked website, the sites hosting its images, and the relays and lookup services a post is fetched from."
                    )
                )
            }
            .settingsSearchTarget(.linkPreviews)
        }
    }
}

#Preview("Remote content") {
    Form {
        RemoteContentSection(
            gifPreference: RemoteGIFLoadingPreference(defaults: UserDefaults(suiteName: "gif-settings-preview")!),
            stickerPreference: StickerLoadingPreference(
                defaults: UserDefaults(suiteName: "sticker-settings-preview")!),
            linkPreviewPreference: LinkPreviewPreference(
                defaults: UserDefaults(suiteName: "link-preview-settings-preview")!)
        )
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 360)
}

/// The two data-sharing choices, in one group named the way the one-time prompt and the prototype
/// name the pair. Each switch explains itself in its own subtitle, as Remote Content's do, because
/// the two share different things: usage sharing is anonymous, group logs carry group and message
/// identifiers. The usage subtitle is the one place that says what is never included.
///
/// What the usage choice's exporters report sits directly under its switch while the switch is on:
/// it describes that switch (product analytics and telemetry), not group logs.
private struct DiagnosticsAndImprovementsSections: View {
    let model: DiagnosticsSettingsViewModel

    var body: some View {
        SettingsSection(title: L10n.string("Diagnostics & Improvements")) {
            DataSharingToggleRows(model: model, showsSymbols: false, usageExplanation: .full, rows: .usage)

            // While sharing is off the rows would only repeat the switch ("Off", "Off"), so they
            // appear once it is on, to say whether each exporter can actually send.
            if model.settings?.decision == .granted, let status = model.status {
                SettingsValueRow(
                    title: L10n.string("Usage"),
                    value: exporterLabel(status.productAnalytics)
                )
                SettingsValueRow(
                    title: L10n.string("Telemetry"),
                    value: exporterLabel(status.telemetry)
                )
            }

            DataSharingToggleRows(model: model, showsSymbols: false, rows: .groupLogs)
        }

        if let error = model.error {
            SettingsSection {
                SettingsErrorView(error: error.message)
            }
        }
    }

    private func exporterLabel(_ status: DiagnosticsExporterStatusFfi) -> String {
        switch status {
        case .disabled: L10n.string("Off")
        // Consent is the switch above, not a macOS permission: while it is off, nothing is shared.
        case .consentRequired: L10n.string("Off")
        case .unconfigured: L10n.string("Not configured")
        case .unsupportedBuild: L10n.string("Unavailable in this build")
        case .ready: L10n.string("Ready to share")
        case .configurationRejected: L10n.string("Configuration rejected")
        }
    }
}

/// What audit logging has left on this Mac, and the two things that can be done with it.
///
/// One size, not a list of files: the prototype's rule is that this page reports the amount
/// without naming files or paths, because someone deciding whether to keep logs needs to know how
/// much there is, not what it is called. The inventory is on the Developer mode page.
///
/// With nothing stored, one line says so and the actions go (M-33: an empty list is one line, with
/// a button only if there is something to do). That line waits for a finished, successful read of
/// the log files, so a load in flight or a failed one never claims there are no logs, even after an
/// unrelated save clears the page's error.
private struct StoredDiagnosticLogsSection: View {
    let model: DiagnosticsSettingsViewModel
    @Binding var showClearConfirmation: Bool

    private var hasLogs: Bool {
        !model.auditLogFiles.isEmpty
    }

    private var knowsThereAreNone: Bool {
        !hasLogs && model.auditSettings != nil && model.hasLoadedAuditLogs
            && !model.isLoading && !model.isLoadingAuditLogs
    }

    var body: some View {
        if hasLogs || knowsThereAreNone {
            SettingsSection(
                title: L10n.string("Stored Diagnostic Logs"),
                // The description is about logs that exist; with none stored it has nothing to keep.
                description: hasLogs
                    ? L10n.string("Turning logging off keeps existing logs until you clear them.") : nil,
                showsFooterActions: hasLogs
            ) {
                if hasLogs {
                    SettingsValueRow(
                        title: L10n.string("On this Mac"),
                        value: AuditLogByteCount.string(storedByteCount)
                    )
                } else {
                    Text(L10n.string("No logs stored on this Mac"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }

                if let auditLogUploadStatus = model.auditUploadStatus {
                    SettingsStatusNote(
                        text: auditLogUploadStatus,
                        intention: .success,
                        systemImage: "checkmark.seal"
                    )
                }
            } footerActions: {
                // Text-only list actions, trailing (M-33); Clear Logs… opens an alert.
                Button {
                    Task { await model.uploadAuditLogs() }
                } label: {
                    SettingsBusyLabel(
                        title: model.isUploadingAuditLogs
                            ? L10n.string("Uploading…") : L10n.string("Upload Now"),
                        isBusy: model.isUploadingAuditLogs
                    )
                }
                .disabled(model.isUploadingAuditLogs)

                Button {
                    showClearConfirmation = true
                } label: {
                    SettingsBusyLabel(
                        title: model.isDeletingAuditLogs
                            ? L10n.string("Clearing…") : L10n.string("Clear Logs…"),
                        isBusy: model.isDeletingAuditLogs
                    )
                }
                .disabled(model.isDeletingAuditLogs)
            }
        }
    }

    private var storedByteCount: UInt64 {
        model.auditLogFiles.reduce(into: UInt64(0)) { total, file in
            total += file.sizeBytes
        }
    }
}

/// How long diagnostic logs stay on this Mac and how much room they may take.
///
/// Presets rather than free entry: MDK clamps whatever it is given, and a picker cannot offer a
/// value it would change. A stored value outside the presets is listed too, so the picker never
/// shows nothing selected.
struct DiagnosticLogRetentionSection: View {
    let model: AuditLogRetentionViewModel
    /// False while the page reloads or a retention save runs (`canChangeRetention`).
    var isEnabled = true

    var body: some View {
        SettingsSection(
            title: L10n.string("Log Retention"),
            description: L10n.string(
                "Older logs are deleted automatically. Over the storage limit, the oldest logs that were already sent, or have nowhere to be sent, are deleted; logs waiting to be sent are kept until they reach the age limit."
            )
        ) {
            if let retention = model.retention {
                Picker(
                    L10n.string("Keep logs for"),
                    selection: Binding(
                        get: { retention.maxAgeDays },
                        set: { days in model.setMaxAgeDays(days) }
                    )
                ) {
                    ForEach(model.ageChoices, id: \.self) { days in
                        Text(Self.ageLabel(days)).tag(days)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!isEnabled || model.isBusy)

                Picker(
                    L10n.string("Storage limit per account"),
                    selection: Binding(
                        get: { retention.maxBytesPerAccount },
                        set: { bytes in model.setMaxBytesPerAccount(bytes) }
                    )
                ) {
                    ForEach(model.sizeChoices, id: \.self) { bytes in
                        Text(Self.sizeLabel(bytes)).tag(bytes)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!isEnabled || model.isBusy)
            }

            if let error = model.error {
                SettingsErrorView(error: error)
            }
        }
    }

    /// The limits are whole mebibytes, so they read in binary units: 256 MiB as "256 MB", not
    /// the "268.4 MB" a file-size count would print.
    static func sizeLabel(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .binary)
    }

    static func ageLabel(_ days: UInt32) -> String {
        L10n.plural("%llu days", UInt64(days))
    }
}

#Preview("Log retention") {
    Form {
        DiagnosticLogRetentionSection(model: .preview())
    }
    .formStyle(.grouped)
    .frame(width: 560, height: 220)
}

/// A button's label while its work is running: the spinner takes the place the glyph held, so the
/// button keeps its width and the row does not jump when the work starts.
struct SettingsBusyLabel: View {
    let title: String
    /// Leave it out for a text-only Settings button (M-33); the spinner then simply leads the title.
    var systemImage: String? = nil
    let isBusy: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                Text(title)
            } else if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
    }
}

/// How an audit-log size is written, in the one place both pages read it from.
enum AuditLogByteCount {
    static func string(_ bytes: UInt64) -> String {
        ManageStoragePresentation.byteText(bytes)
    }
}

#Preview("Privacy & Security") {
    PrivacySecuritySettingsView(model: .preview(), appLock: AppLockController.makeUnlockedPreview())
        .environment(WorkspaceState.preview())
        .frame(width: 600, height: 760)
}
