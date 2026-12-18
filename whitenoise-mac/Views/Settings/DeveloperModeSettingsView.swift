//
//  DeveloperModeSettingsView.swift
//  whitenoise-mac
//
//  The Developer mode page: the storage, diagnostics and KeyPackages only a developer needs.
//

import AppKit
import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

struct DeveloperModeSettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    let model: DiagnosticsSettingsViewModel

    var body: some View {
        @Bindable var workspace = workspace

        SettingsScaffold(
            title: L10n.string("Developer Tools"),
            purpose: L10n.string(
                "Details for troubleshooting White Noise: where it keeps data on this Mac, diagnostics, audit logs and key packages."
            )
        ) {
            // Untitled: the window already names the page, and a title here would sit under the
            // purpose paragraph as a second name for it.
            SettingsSection {
                WNToggle(L10n.string("Developer mode"), isOn: $workspace.developerMode)
                    .settingsSearchTarget(.developerMode)

                WNToggle(isOn: $workspace.streamingDebugMode) {
                    SettingsToggleLabel(title: L10n.string("Streaming debug"))
                }
                .disabled(!workspace.developerMode)
                .settingsSearchTarget(.streamingDebug)
            }

            // Key Packages is a destination of this page rather than a drawer row beside
            // Profile and Relays, as `wn-ios-prototype` keeps it. Like Streaming debug, the rows
            // depend on Developer mode, so they stay in view and disabled while it is off (M-33),
            // with a footer naming the switch that turns them on; the coordinator refuses the same
            // pages while it is off, too.
            SettingsSection(
                footer: workspace.developerMode ? nil : L10n.string("Turn on Developer mode to use these.")
            ) {
                SettingsNavigationRow(page: .keyPackages)
                    .settingsSearchTarget(.keyPackages)
                SettingsNavigationRow(page: .quarantinedGroups)
                    .settingsSearchTarget(.quarantinedGroups)
            }
            .disabled(!workspace.developerMode)

            SettingsSection(title: L10n.string("Storage")) {
                DeveloperStorageFolderRow(path: workspace.storageRootPath)
            }

            // Versions and identifiers stay on one line, cut in the middle where the disposable
            // part is; selectable, so the whole value can still be copied. Every value is in the
            // regular font, identifiers included (M-133).
            SettingsSection(title: L10n.string("Diagnostics")) {
                ForEach(workspace.diagnosticsInfo) { item in
                    SettingsValueRow(
                        title: item.title,
                        value: item.value,
                        truncatesMiddle: true,
                        isSelectable: true
                    )
                }
            }

            AuditLogFilesSection(model: model)

        }
    }
}

/// Where White Noise keeps its data on this Mac: the name, the path cut in the middle, and the
/// button that opens it, all on one line. Selectable, because a developer reading this wants it in
/// a terminal.
struct DeveloperStorageFolderRow: View {
    let path: String

    var body: some View {
        SettingsSingleLineValueRow(title: L10n.string("Location")) {
            Text(path)
                .font(.callout)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(path)

            Button(L10n.string("Show in Finder")) {
                NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
            }
            .wnSecondaryButtonStyle()
            .fixedSize()
        }
    }
}

/// The audit-log files themselves: names, sizes, timestamps and paths.
///
/// This is here rather than on Privacy & Security because of what the two pages are for.
/// Privacy & Security answers "how much is stored, and can I get rid of it" — it reports the
/// combined size and owns the clear action. What each file is called and where it sits on disk
/// answers a different question, one only somebody about to open a terminal is asking, and
/// putting it on the privacy page buried the choice under an inventory. Turning logging on and
/// off, and clearing what it wrote, stay on Privacy & Security; this group only looks.
struct AuditLogFilesSection: View {
    let model: DiagnosticsSettingsViewModel
    @State private var requestedModel: ObjectIdentifier?
    @State private var exportingPath: String?
    @State private var exportError: String?

    var body: some View {
        let hasRequested = requestedModel == ObjectIdentifier(model)
        let needsRetry = hasRequested && !model.hasLoadedAuditLogs && !model.isLoadingAuditLogs && model.error == nil
        SettingsSection(
            title: L10n.string("Audit Log Files"),
            footer: L10n.string("Turn audit logging on or off, and clear these files, in Privacy & Security.")
        ) {
            if model.auditLogFiles.isEmpty {
                // "No audit logs" waits for a successful read: a first read in flight shows a
                // spinner, and a failed one leaves only its error below, never an empty claim.
                if model.hasLoadedAuditLogs {
                    Text(L10n.string("No audit logs"))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                } else if needsRetry {
                    Button(L10n.string("Retry Loading"), action: refresh)
                        .wnSecondaryButtonStyle()
                } else if model.isLoadingAuditLogs || (!hasRequested && model.error == nil) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                }
            } else {
                ForEach(model.auditLogFiles, id: \.path) { file in
                    HStack(spacing: 10) {
                        AuditLogFileRow(file: file)
                        Button {
                            Task { await exportLog(path: file.path) }
                        } label: {
                            if exportingPath == file.path {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(file.sizeBytes == 0 || exportingPath != nil)
                        .help("\(L10n.string("Export")) \(file.fileName)")
                        .accessibilityLabel("\(L10n.string("Export")) \(file.fileName)")
                    }
                }
            }

            if let errorMessage = exportError ?? model.error?.message {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footerActions: {
            // The list's actions trail under its note (M-33), as text: the busy label's glyph is
            // for its spinner, not for the button at rest.
            if !needsRetry {
                Button(action: refresh) {
                    SettingsBusyLabel(
                        title: L10n.string("Refresh"),
                        systemImage: "arrow.clockwise",
                        isBusy: model.isLoadingAuditLogs
                    )
                }
                .labelStyle(.titleOnly)
                .disabled(model.isLoadingAuditLogs)
            }

            if DiagnosticLogExport.latestFile(in: model.auditLogFiles) != nil {
                // A save panel follows, so the action keeps its ellipsis.
                Button {
                    Task { await exportLog(path: nil) }
                } label: {
                    SettingsBusyLabel(
                        title: L10n.string("Export…"),
                        systemImage: "square.and.arrow.up",
                        isBusy: exportingPath == ""
                    )
                }
                .labelStyle(.titleOnly)
                .disabled(exportingPath != nil)
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.loadAuditLogs()
            if !Task.isCancelled { requestedModel = ObjectIdentifier(model) }
        }
    }

    private func refresh() {
        exportError = nil
        Task { await model.loadAuditLogs() }
    }

    private func exportLog(path: String?) async {
        guard exportingPath == nil else { return }
        exportingPath = path ?? ""
        defer { exportingPath = nil }
        do {
            let snapshot = try await model.diagnosticLogExport(path: path)
            let panel = NSSavePanel()
            panel.title = L10n.string("Export")
            panel.prompt = L10n.string("Export")
            panel.nameFieldStringValue = snapshot.fileName
            panel.allowedContentTypes = [.json, .plainText, .data]
            panel.allowsOtherFileTypes = true
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try snapshot.data.write(to: url, options: .atomic)
            exportError = nil
        } catch is CancellationError {
            return
        } catch {
            exportError = L10n.string("Couldn’t export the log. Try again.")
        }
    }
}

struct AuditLogFileRow: View {
    let file: AuditLogFileFfi

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(file.fileName)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(AuditLogByteCount.string(file.sizeBytes))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }

            Text(details)
                .font(.caption)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .lineLimit(1)

            Text(file.path)
                .font(.caption2)
                .foregroundStyle(WNColor.backgroundContentTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.vertical, 4)
    }

    private var details: String {
        var parts = [shortAccountRef(file.accountRef)]
        if let modifiedAtMs = file.modifiedAtMs {
            let date = Date(timeIntervalSince1970: TimeInterval(modifiedAtMs) / 1_000)
            parts.append(DisplayText.dateTimeTimestamp(for: date))
        }
        return parts.joined(separator: " - ")
    }

    private func shortAccountRef(_ ref: String) -> String {
        let capped = String(ref.prefix(64))
        guard capped.count > 14 else { return capped }
        return "\(capped.prefix(8))...\(capped.suffix(6))"
    }
}

#Preview {
    DeveloperModeSettingsView(model: .preview())
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}

#Preview("Storage folder row") {
    Form {
        DeveloperStorageFolderRow(
            path: "/Users/someone/Library/Application Support/White Noise Dev/marmot"
        )
    }
    .formStyle(.grouped)
    .frame(width: 560)
}
