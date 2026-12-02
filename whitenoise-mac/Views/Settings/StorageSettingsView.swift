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
    /// `nil` while a limit's field is empty or holds something that is not a whole number.
    @State private var retainedMiB: Int? = 2_048
    @State private var reserveMiB: Int? = 256
    @State private var transferMiB: Int? = 64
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

            StorageLimitsSection(
                model: model,
                retainedMiB: $retainedMiB,
                reserveMiB: $reserveMiB,
                transferMiB: $transferMiB
            )

            // What the limits above are spent on, chat by chat, and the bulk removals that give
            // the space back — iOS's Settings → Manage Storage. No figure before the chevron: this
            // page reads none of Manage Storage's totals, and the row is not worth a read of its own.
            SettingsSection {
                SettingsNavigationRow(page: .manageStorage)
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
        .task(id: model.policy) {
            guard let policy = model.policy else { return }
            let clamped = StorageLimitUnits.mebibytes(from: policy)
            retainedMiB = clamped.retainedMiB
            reserveMiB = clamped.reserveMiB
            transferMiB = clamped.transferMiB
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

    private var folderName: String {
        guard let destinationPath else {
            return hasRefreshedDownloadFolder ? L10n.string("The chosen folder can’t be opened") : ""
        }
        return FileManager.default.displayName(atPath: destinationPath)
    }

    var body: some View {
        SettingsSection(title: L10n.string("Downloads")) {
            // Downloads until the user picks another folder here; without this row there would
            // be no way to see where files went or to move them elsewhere.
            // The folder and the button that changes it share a row (M-33); the button opens the
            // open panel, hence the ellipsis.
            // The folder goes by its Finder name ("Downloads") so label, folder and button keep
            // one line; the full path is in the tooltip.
            LabeledContent(L10n.string("Save downloads to")) {
                HStack {
                    Text(folderName)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(destinationPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "")

                    Button(L10n.string("Change Folder…"), action: onChangeFolder)
                        .wnSecondaryButtonStyle()
                        .fixedSize()
                }
            }

            WNToggle(isOn: $alwaysAsksWhereToSave) {
                Text(L10n.string("Always ask where to save"))
            }
        }
    }
}

private struct StorageLimitsSection: View {
    let model: StorageSettingsViewModel
    @Binding var retainedMiB: Int?
    @Binding var reserveMiB: Int?
    @Binding var transferMiB: Int?

    /// The three limits when every field holds a whole number in its range, the automatic
    /// download limit no larger than the storage limit; `nil` otherwise.
    private var validLimits: (retainedMiB: Int, reserveMiB: Int, transferMiB: Int)? {
        guard let retainedMiB, let reserveMiB, let transferMiB,
            (256...32_768).contains(retainedMiB),
            (0...8_192).contains(reserveMiB),
            (1...min(512, retainedMiB)).contains(transferMiB)
        else { return nil }
        return (retainedMiB, reserveMiB, transferMiB)
    }

    /// The automatic download limit only while it is itself in range, so the storage limit's
    /// lower bound, and the range its caption names, never comes from the other field's error.
    private var validTransferMiB: Int? {
        transferMiB.flatMap { (1...512).contains($0) ? $0 : nil }
    }

    /// The storage limit only while it is itself in range, for the same reason in the other
    /// direction: typing a new storage limit never flashes a caption under the download limit.
    private var validRetainedMiB: Int? {
        retainedMiB.flatMap { (256...32_768).contains($0) ? $0 : nil }
    }

    private var hasUnsavedChanges: Bool {
        guard let policy = model.policy, let limits = validLimits else { return false }
        return StorageLimitUnits.bytes(fromMebibytes: limits.retainedMiB) != policy.retainedBytes
            || StorageLimitUnits.bytes(fromMebibytes: limits.reserveMiB) != policy.diskReserve
            || StorageLimitUnits.bytes(fromMebibytes: limits.transferMiB) != policy.transferLimit
    }

    var body: some View {
        SettingsSection(
            title: L10n.string("Storage"),
            footer: L10n.string(
                "Limits apply to this profile. Downloads pause when storage is full; existing files are kept. Remove individual downloads in Manage Storage."
            ),
            showsFooterActions: model.policy != nil
        ) {
            if model.policy == nil {
                if let error = model.error {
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
            } else {
                // Each range keeps the stepper's bounds; the two that depend on each other are
                // clamped so a value typed out of range in one never inverts the other's range.
                StorageLimitRow(
                    title: L10n.string("Download storage limit"),
                    value: $retainedMiB,
                    bounds: max(256, validTransferMiB ?? 256)...32_768,
                    step: 256,
                    onSubmit: save
                )

                StorageLimitRow(
                    title: L10n.string("Keep disk space free"),
                    value: $reserveMiB,
                    bounds: 0...8_192,
                    step: 256,
                    onSubmit: save
                )

                StorageLimitRow(
                    title: L10n.string("Automatic download size limit"),
                    value: $transferMiB,
                    bounds: 1...min(512, validRetainedMiB ?? 512),
                    step: 1,
                    onSubmit: save
                )

                if let error = model.error {
                    SettingsStatusNote(text: error.message, intention: .failure)
                }
            }
        } footerActions: {
            Button(action: save) {
                StorageBusyLabel(title: L10n.string("Save"), isBusy: model.isSaving)
            }
            .wnPrimaryButtonStyle()
            .disabled(!canSave)
        }
    }

    private var canSave: Bool {
        !model.isSaving && hasUnsavedChanges
    }

    /// Save, from the button or Return in a limit field; does nothing while Save is disabled.
    private func save() {
        guard canSave, let limits = validLimits else { return }
        Task {
            await model.saveLimits(
                retainedBytes: StorageLimitUnits.bytes(fromMebibytes: limits.retainedMiB),
                diskReserve: StorageLimitUnits.bytes(fromMebibytes: limits.reserveMiB),
                transferLimit: StorageLimitUnits.bytes(fromMebibytes: limits.transferMiB)
            )
        }
    }
}

/// One limit (M-12): an editable whole number, its unit and a stepper, together on the right of
/// the row. A value that is empty, not a number or outside `bounds` is held as typed and leaves
/// `value` `nil` or out of range so Save stays disabled; once the field is committed (focus
/// leaves it or Return) the accepted range shows under the control. Return also saves.
private struct StorageLimitRow: View {
    @Environment(\.locale) private var locale
    let title: String
    @Binding var value: Int?
    let bounds: ClosedRange<Int>
    let step: Int
    let onSubmit: () -> Void
    @FocusState private var isFocused: Bool
    /// False while the field is being typed in, so the range caption does not flash mid-number.
    @State private var isCommitted = true
    /// What was typed, kept until the stepper or a load replaces the value, so "2," or an empty
    /// field is not rewritten under the cursor.
    @State private var input: String?

    private var isValid: Bool {
        value.map(bounds.contains) == true
    }

    private var fieldText: Binding<String> {
        Binding(
            get: { input ?? value.map { $0.formatted(.number.grouping(.never).locale(locale)) } ?? "" },
            set: { text in
                input = text
                isCommitted = false
                value = StorageLimitNumber.wholeNumber(text, locale: locale)
            }
        )
    }

    private var stepperValue: Binding<Int> {
        Binding(
            get: { clampedValue },
            set: { newValue in
                // From an empty or out-of-range value the first click lands on the nearest
                // bound, not one step past it.
                value = isValid ? newValue : clampedValue
                isCommitted = true
            }
        )
    }

    private var clampedValue: Int {
        min(bounds.upperBound, max(bounds.lowerBound, value ?? bounds.lowerBound))
    }

    /// The limit with its unit for assistive technologies, or what was typed while it is invalid.
    private var spokenValue: String {
        guard isValid, let value else { return fieldText.wrappedValue }
        return StorageLimitNumber.measurement(value, locale: locale)
    }

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    TextField(title, text: fieldText)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: StorageLimitRowMetrics.numberFieldWidth)
                        .focused($isFocused)
                        .onSubmit {
                            isCommitted = true
                            onSubmit()
                        }

                    Text(StorageLimitNumber.unitSymbol(locale: locale))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .fixedSize()

                    Stepper(title, value: stepperValue, in: bounds, step: step)
                        .labelsHidden()
                        .accessibilityValue(spokenValue)
                }

                if !isValid && isCommitted {
                    Text(
                        String(
                            format: L10n.string("Enter a value from %1$@ to %2$@."),
                            StorageLimitNumber.measurement(bounds.lowerBound, locale: locale),
                            StorageLimitNumber.measurement(bounds.upperBound, locale: locale)
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: value) { _, newValue in
            // The stepper or a reload changed the value: show it, not the stale typing.
            if let input, StorageLimitNumber.wholeNumber(input, locale: locale) != newValue {
                self.input = nil
            }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { isCommitted = true }
        }
        .onChange(of: locale) { _, newLocale in
            // Re-read typing in the new locale, then redisplay a valid number in its format;
            // invalid typing stays as typed.
            if let input { value = StorageLimitNumber.wholeNumber(input, locale: newLocale) }
            if isValid { input = nil }
        }
    }
}

private enum StorageLimitRowMetrics {
    /// Holds the widest accepted limit, "32768", in the body font's monospaced digits with the
    /// rounded field's insets, so the field does not resize as the number is typed.
    static let numberFieldWidth: CGFloat = 72
}

/// Reading and writing a limit in the reader's locale.
private enum StorageLimitNumber {
    /// The whole number in `text`, read strictly in the reader's locale: digits, optionally
    /// grouped by the locale's separator in the right places ("2,048" in English, "2.048" in
    /// German, "2 048" in French), or ungrouped ("2048"). `nil` for an empty field, a decimal,
    /// a misplaced or doubled separator ("1.5" or "1..5" in German), a sign, or more than nine
    /// digits.
    static func wholeNumber(_ text: String, locale: Locale) -> Int? {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.isLenient = false
        formatter.generatesDecimalNumbers = false
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        let separator = formatter.groupingSeparator ?? ""
        // A locale that groups with a no-break space also accepts the space a keyboard types.
        if !separator.isEmpty, separator.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains) {
            trimmed = trimmed.replacingOccurrences(of: " ", with: separator)
        }
        let scalars = trimmed.unicodeScalars
        let digitCount = scalars.filter(CharacterSet.decimalDigits.contains).count
        guard digitCount > 0, digitCount <= 9,
            scalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) || separator.unicodeScalars.contains($0) }),
            let number = formatter.number(from: trimmed)
        else { return nil }
        let wholeNumber = number.doubleValue
        guard wholeNumber.rounded() == wholeNumber else { return nil }
        return Int(wholeNumber)
    }

    /// "MiB" in the reader's language.
    static func unitSymbol(locale: Locale) -> String {
        formatter(locale: locale).string(from: UnitInformationStorage.mebibytes)
    }

    /// "32,768 MiB" in the reader's language.
    static func measurement(_ mebibytes: Int, locale: Locale) -> String {
        formatter(locale: locale).string(
            from: Measurement(value: Double(mebibytes), unit: UnitInformationStorage.mebibytes)
        )
    }

    private static func formatter(locale: Locale) -> MeasurementFormatter {
        let numbers = NumberFormatter()
        numbers.locale = locale
        numbers.numberStyle = .decimal
        numbers.maximumFractionDigits = 0
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.unitStyle = .medium
        formatter.unitOptions = .providedUnit
        formatter.numberFormatter = numbers
        return formatter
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
            footer: L10n.string(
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
        }
    }
}

/// A footer button's text, with a spinner beside it while its work runs.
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

#Preview("Limit rows") {
    @Previewable @State var valid: Int? = 2_048
    @Previewable @State var outOfRange: Int? = 40_000
    @Previewable @State var empty: Int?
    Form {
        StorageLimitRow(title: "Download storage limit", value: $valid, bounds: 256...32_768, step: 256) {}
        StorageLimitRow(title: "Keep disk space free", value: $outOfRange, bounds: 0...8_192, step: 256) {}
        StorageLimitRow(title: "Automatic download size limit", value: $empty, bounds: 1...512, step: 1) {}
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
