//
//  StorageSettingsView.swift
//  whitenoise-mac
//
//  The Storage page: what the downloaded attachments on this Mac add up to, and how to
//  get the space back.
//

import MarmotKit
import SwiftUI

struct StorageSettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    @State private var showClearConfirmation = false
    /// Mirrors the stored preference, which is not observable; loaded when the pane opens.
    @State private var alwaysAsksWhereToSave = false
    /// The folder row says it cannot be opened only once a refresh has actually found that.
    @State private var hasRefreshedDownloadFolder = false
    let model: StorageSettingsViewModel

    var body: some View {
        SettingsScaffold(title: L10n.string("Data Usage")) {
            StorageDownloadsSection(
                destinationPath: workspace.mediaDownloadDestinationPath,
                hasRefreshedDownloadFolder: hasRefreshedDownloadFolder,
                alwaysAsksWhereToSave: Binding(
                    get: { alwaysAsksWhereToSave },
                    set: { asks in
                        alwaysAsksWhereToSave = asks
                        workspace.mediaDownloadDestinationStore.alwaysAsksWhereToSave = asks
                    }
                ),
                onChangeFolder: { workspace.changeMediaDownloadDestination() }
            )

            // A new profile's model starts with no pick in flight.
            StorageLimitsSection(model: model)
                .id(ObjectIdentifier(model))

            // What the limits above are spent on, chat by chat, and the bulk removals that give
            // the space back — iOS's Settings → Manage Storage. No figure before the chevron: this
            // page reads none of Manage Storage's totals, and the row is not worth a read of its own.
            SettingsSection {
                SettingsNavigationRow(page: .manageStorage)
                    .settingsSearchTarget(.manageStorage)
            }

            StorageMediaCacheSection(
                isLoadingFootprint: workspace.isLoadingMediaCacheFootprint,
                isClearingCache: workspace.isClearingMediaCache,
                footprintBytes: workspace.mediaCacheFootprint.byteCount,
                reclaimedBytes: workspace.mediaCacheReclaimedByteCount,
                onRequestClear: { showClearConfirmation = true }
            )
        }
        .task(id: ObjectIdentifier(model)) {
            alwaysAsksWhereToSave = workspace.mediaDownloadDestinationStore.alwaysAsksWhereToSave
            workspace.refreshMediaDownloadDestinationPath()
            hasRefreshedDownloadFolder = true
            await workspace.refreshMediaCacheFootprint()
            await model.load()
        }
        .confirmationDialog(
            L10n.string("Clear media cache?"),
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Clear Cache"), role: .destructive) {
                Task { await workspace.clearMediaCache() }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                String(
                    format: L10n.string(
                        "This removes %@ of encrypted cached attachments. Visible media will download again when needed."
                    ),
                    StorageLimitUnits.byteCount(workspace.mediaCacheFootprint.byteCount)
                )
            )
        }
    }
}

private struct StorageDownloadsSection: View {
    let destinationPath: String?
    let hasRefreshedDownloadFolder: Bool
    @Binding var alwaysAsksWhereToSave: Bool
    let onChangeFolder: () -> Void

    @State private var resolvedFolder: (path: String, name: String)?

    private var folderName: String {
        guard let destinationPath else {
            return hasRefreshedDownloadFolder ? L10n.string("The chosen folder can’t be opened") : ""
        }
        if let resolvedFolder, resolvedFolder.path == destinationPath { return resolvedFolder.name }
        return (destinationPath as NSString).lastPathComponent
    }

    var body: some View {
        SettingsSection(title: L10n.string("Downloads")) {
            // Downloads until the user picks another folder here; without this row there would
            // be no way to see where files went or to move them elsewhere.
            // The folder and the button that changes it share a row (M-33); the button opens the
            // open panel, hence the ellipsis.
            // Use the stored path for the label so redraws never query the selected volume.
            LabeledContent(L10n.string("Save downloads to")) {
                HStack {
                    Text(folderName)
                        .task(id: destinationPath) {
                            guard let destinationPath else { return }
                            let name = await Task.detached(priority: .utility) {
                                FileManager.default.displayName(atPath: destinationPath)
                            }.value
                            guard !Task.isCancelled else { return }
                            resolvedFolder = (destinationPath, name)
                        }
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(destinationPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "")

                    Button(L10n.string("Change Folder…"), action: onChangeFolder)
                        .wnSecondaryButtonStyle()
                        .fixedSize()
                }
            }
            .settingsSearchTarget(.downloadFolder)

            WNToggle(isOn: $alwaysAsksWhereToSave) {
                Text(L10n.string("Always ask where to save"))
            }
            .settingsSearchTarget(.alwaysAskWhereToSave)
        }
    }
}

/// The three limits as pop-up menus of presets that apply as soon as one is picked, like the
/// rest of Settings: no Save step. Each pick runs the same save the Save button used to.
private struct StorageLimitsSection: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let model: StorageSettingsViewModel
    /// The latest pick MDK has not confirmed yet, shown in the menus until a save settles it.
    @State private var pendingLimits: StorageLimits?
    /// True while the save loop in `apply` runs; a pick made meanwhile only replaces
    /// `pendingLimits`, and the loop saves it once the save in flight finishes.
    @State private var isApplying = false

    private var storedLimits: StorageLimits? {
        model.policy.map { StorageLimits(policy: $0) }
    }

    // A reopened page has no local save loop to accept a pick until the previous one finishes.
    private var isSavingElsewhere: Bool {
        model.isSaving && !isApplying
    }

    var body: some View {
        SettingsSection(
            title: L10n.string("Storage"),
            description: L10n.string(
                "Limits apply to this profile. When storage is full, downloads pause and existing files are kept."
            )
        ) {
            if let stored = storedLimits {
                let shown = pendingLimits ?? stored

                // Only choices that keep the automatic download limit within the storage limit
                // are offered, so a pick can never be refused for the other menu's value.
                StorageLimitPicker(
                    title: L10n.string("Download storage limit"),
                    selection: selection(\.retainedMiB),
                    choices: StorageLimitUnits.choices(
                        StorageLimitUnits.retainedPresets,
                        including: shown.retainedMiB,
                        where: { $0 >= shown.transferMiB }
                    ),
                    isApplying: shown.retainedMiB != stored.retainedMiB
                )
                .disabled(isSavingElsewhere)
                .settingsSearchTarget(.downloadStorageLimit)
                .onChange(of: settings?.requestedStorageLimitMiB, initial: true) { _, value in
                    if let value { selection(\.retainedMiB).wrappedValue = value }
                }

                StorageLimitPicker(
                    title: L10n.string("Keep disk space free"),
                    selection: selection(\.reserveMiB),
                    choices: StorageLimitUnits.choices(
                        StorageLimitUnits.reservePresets,
                        including: shown.reserveMiB
                    ),
                    isApplying: shown.reserveMiB != stored.reserveMiB
                )
                .disabled(isSavingElsewhere)
                .settingsSearchTarget(.keepDiskSpaceFree)

                StorageLimitPicker(
                    title: L10n.string("Automatic download size limit"),
                    selection: selection(\.transferMiB),
                    choices: StorageLimitUnits.choices(
                        StorageLimitUnits.transferPresets,
                        including: shown.transferMiB,
                        where: { $0 <= shown.retainedMiB }
                    ),
                    isApplying: shown.transferMiB != stored.transferMiB
                )
                .disabled(isSavingElsewhere)
                .settingsSearchTarget(.automaticDownloadSizeLimit)

                if isSavingElsewhere || (isApplying && shown == stored) {
                    StorageBusyLabel(title: L10n.string("Saving..."), isBusy: true)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }

                if let error = model.error {
                    SettingsStatusNote(text: error.message, intention: .failure)
                }
            } else if let error = model.error {
                HStack(spacing: 8) {
                    SettingsStatusNote(text: error.message, intention: .failure)
                    Button(L10n.string("Try Again")) {
                        Task { await model.load() }
                    }
                    .wnSecondaryButtonStyle()
                    .disabled(model.isLoading)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    /// One limit of the shown set; picking a value applies the whole set with it.
    private func selection(_ limit: WritableKeyPath<StorageLimits, Int>) -> Binding<Int> {
        Binding(
            get: { (pendingLimits ?? storedLimits)?[keyPath: limit] ?? 0 },
            set: { value in
                guard var next = pendingLimits ?? storedLimits else { return }
                next[keyPath: limit] = value
                apply(next)
            }
        )
    }

    /// Saves `limits` now, or after the save in flight if there is one, coalescing picks made
    /// meanwhile into the latest. A failed save puts the menus back on the stored limits, and the
    /// model's error note says why.
    private func apply(_ limits: StorageLimits) {
        guard !isSavingElsewhere else { return }
        pendingLimits = limits
        guard !isApplying else { return }
        isApplying = true
        Task {
            while let next = pendingLimits, next != storedLimits {
                await model.saveLimits(
                    retainedBytes: StorageLimitUnits.bytes(fromMebibytes: next.retainedMiB),
                    diskReserve: StorageLimitUnits.bytes(fromMebibytes: next.reserveMiB),
                    transferLimit: StorageLimitUnits.bytes(fromMebibytes: next.transferMiB)
                )
                if storedLimits != next, pendingLimits == next {
                    pendingLimits = nil
                }
            }
            pendingLimits = nil
            isApplying = false
        }
    }
}

/// The three limits in whole mebibytes, as the menus choose them and the save sends them.
private struct StorageLimits: Equatable {
    var retainedMiB: Int
    var reserveMiB: Int
    var transferMiB: Int
}

extension StorageLimits {
    init(policy: AttachmentDownloadPolicyFfi) {
        let clamped = StorageLimitUnits.mebibytes(from: policy)
        self.init(
            retainedMiB: clamped.retainedMiB,
            reserveMiB: clamped.reserveMiB,
            transferMiB: clamped.transferMiB
        )
    }
}

/// One limit (M-12): a native pop-up menu of sizes, like Log Retention's, with a small spinner
/// beside its name while a pick of it is being applied.
private struct StorageLimitPicker: View {
    let title: String
    @Binding var selection: Int
    /// Whole mebibytes, ascending; always includes `selection`.
    let choices: [Int]
    var isApplying = false

    var body: some View {
        Picker(selection: $selection) {
            ForEach(choices, id: \.self) { mebibytes in
                Text(StorageLimitUnits.label(mebibytes: mebibytes))
                    .tag(mebibytes)
            }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                if isApplying {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .pickerStyle(.menu)
        .textSelection(.disabled)
    }
}

private struct StorageMediaCacheSection: View {
    let isLoadingFootprint: Bool
    let isClearingCache: Bool
    let footprintBytes: UInt64
    let reclaimedBytes: UInt64?
    let onRequestClear: () -> Void

    var body: some View {
        SettingsSection(
            title: L10n.string("Media Cache"),
            description: L10n.string(
                "White Noise encrypts cached attachment data on this Mac. Clearing it does not remove accounts, messages, drafts, or settings."
            )
        ) {
            LabeledContent(L10n.string("Cached attachments")) {
                if isLoadingFootprint {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(StorageLimitUnits.byteCount(footprintBytes))
                        .monospacedDigit()
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            }

            if let reclaimed = reclaimedBytes {
                SettingsStatusNote(
                    text: String(
                        format: L10n.string("%@ reclaimed."),
                        StorageLimitUnits.byteCount(reclaimed)
                    )
                )
            }
        } footerActions: {
            // A list action in the footer (M-33), with the ellipsis for the confirmation it opens.
            // Neutral rather than red, and with no destructive `role` to contradict that: the
            // system-rendered confirmation is the step drawn as destructive.
            Button(action: onRequestClear) {
                StorageBusyLabel(
                    title: isClearingCache ? L10n.string("Clearing…") : L10n.string("Clear Cache…"),
                    isBusy: isClearingCache
                )
            }
            .disabled(isClearingCache || isLoadingFootprint || footprintBytes == 0)
            .settingsSearchTarget(.clearMediaCache)
        }
    }
}

/// The action or status text, with a spinner beside it while its work runs.
private struct StorageBusyLabel: View {
    let title: String
    let isBusy: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }
            Text(title)
        }
    }
}

private enum StorageLimitUnits {
    static func mebibytes(from policy: AttachmentDownloadPolicyFfi) -> (
        retainedMiB: Int, reserveMiB: Int, transferMiB: Int
    ) {
        let transfer = min(512, max(1, Int(policy.transferLimit / 1_048_576)))
        let retained = max(transfer, min(32_768, max(256, Int(policy.retainedBytes / 1_048_576))))
        let reserve = min(8_192, max(0, Int(policy.diskReserve / 1_048_576)))
        return (retained, reserve, transfer)
    }

    /// Written like every other size in Settings, so an empty cache reads "0 KB", not "Zero KB".
    static func byteCount(_ bytes: UInt64) -> String {
        ManageStoragePresentation.byteText(bytes)
    }

    static func bytes(fromMebibytes mebibytes: Int) -> UInt64 {
        UInt64(mebibytes) * 1_048_576
    }

    static let retainedPresets = [256, 512, 1_024, 2_048, 4_096, 8_192, 16_384, 32_768]
    static let reservePresets = [0, 256, 512, 1_024, 2_048, 4_096, 8_192]
    static let transferPresets = [16, 32, 64, 128, 256, 512]

    /// The presets `isAllowed` keeps, plus the current value when it is not one of them, so a
    /// stored limit set elsewhere is never lost from the menu.
    static func choices(
        _ presets: [Int],
        including current: Int,
        where isAllowed: (Int) -> Bool = { _ in true }
    ) -> [Int] {
        var values = presets.filter(isAllowed)
        if !values.contains(current) { values.append(current) }
        return values.sorted()
    }

    /// The limits are whole mebibytes, so they read in binary units: 1,024 MiB as "1 GB", not the
    /// "1.07 GB" a file-size count would print. No reserve reads "None".
    static func label(mebibytes: Int) -> String {
        guard mebibytes > 0 else { return L10n.string("None") }
        return ByteCountFormatter.string(
            fromByteCount: Int64(mebibytes) * 1_048_576,
            countStyle: .binary
        )
    }
}

#Preview("Loading") {
    StorageSettingsView(model: .preview())
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 720)
}

#if DEBUG
    #Preview("Load error") {
        StorageSettingsView(
            model: .preview(
                policy: nil,
                error: .unavailable("Couldn't load storage usage")
            )
        )
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 720)
    }

    #Preview("Limits loaded") {
        StorageSettingsView(
            model: .preview(
                policy: AttachmentDownloadPolicyFfi(
                    automatic: true,
                    retainedBytes: 2_048 * 1_048_576,
                    diskReserve: 256 * 1_048_576,
                    transferLimit: 64 * 1_048_576
                )
            )
        )
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 720)
    }
#endif

#Preview("Limit pickers") {
    @Previewable @State var retained = 2_048
    @Previewable @State var reserve = 0
    @Previewable @State var transfer = 100
    Form {
        StorageLimitPicker(
            title: "Download storage limit",
            selection: $retained,
            choices: StorageLimitUnits.retainedPresets,
            isApplying: true
        )
        StorageLimitPicker(
            title: "Keep disk space free",
            selection: $reserve,
            choices: StorageLimitUnits.reservePresets
        )
        StorageLimitPicker(
            title: "Automatic download size limit",
            selection: $transfer,
            choices: StorageLimitUnits.choices(StorageLimitUnits.transferPresets, including: transfer)
        )
    }
    .formStyle(.grouped)
    .frame(width: 560)
}

#Preview("Busy label") {
    Button {
    } label: {
        StorageBusyLabel(title: "Clearing…", isBusy: true)
    }
    .padding()
}
