import MarmotKit
import SwiftUI

/// Settings → Devices: this account's linked devices, linking this Mac or approving another device,
/// sign-ins no device recognizes, and the warnings MDK raises about them.
///
/// The model is the account's `DeviceLinkingViewModel`, shared with the sheet the shell hosts, so a
/// request answered there shows here and the other way round.
struct DevicesSettingsView: View {
    let model: DeviceLinkingViewModel
    var profileName: String?
    /// Link requests waiting on the user's other signed-in profiles; Review switches to one.
    var otherProfileRequests: [ProfileLinkRequestsMonitor.Request] = []
    var onReviewOtherProfile: (ProfileLinkRequestsMonitor.Request) -> Void = { _ in }

    @State private var selectedDevice: LinkedDeviceSelection?
    /// Hosted by the Devices settings pane, which can live in its own Settings window apart from
    /// `ContentView`'s main-window advisory prompter.
    @State private var closedChatsAdvisory = GroupChangeAdvisoryPrompter()

    var body: some View {
        // No page subtitle (M-33); the sidebar's identity row already names the profile.
        SettingsScaffold(title: L10n.string("Devices")) {
            if model.isAvailable {
                DeviceWarningsSection(model: model)
                LinkedDevicesSection(
                    model: model,
                    onSelect: { selectedDevice = LinkedDeviceSelection(id: $0) }
                )
                if model.chatsClosedToLinkedDevices > 0 || model.closedChats.hasClosedChats {
                    ClosedChatsSection(model: model, advisory: closedChatsAdvisory)
                }
                DeviceLinkSection(model: model)
                if !otherProfileRequests.isEmpty {
                    OtherProfileLinkRequestsSection(requests: otherProfileRequests, onReview: onReviewOtherProfile)
                }
                if !model.snapshot.moves.isEmpty {
                    DeviceMovesSection(model: model)
                }
                SignInsSection(model: model)
                if !model.devices.isEmpty || model.resetOutcome != nil {
                    DeviceGroupRepairSection(model: model)
                }
                if let error = model.actionError, model.presentedSheet == nil, selectedDevice == nil {
                    SettingsSection {
                        SettingsErrorView(error: error)
                    }
                }
            } else {
                SettingsSection {
                    Text(L10n.string("Device linking isn’t available in this build."))
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            await model.refreshAll()
            await model.closedChats.observe(
                loadInitially: model.chatsClosedToLinkedDevices > 0 || model.closedChats.hasClosedChats)
        }
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            selectedDevice = nil
            closedChatsAdvisory.close()
            closedChatsAdvisory = GroupChangeAdvisoryPrompter()
        }
        .onDisappear {
            closedChatsAdvisory.close()
            closedChatsAdvisory = GroupChangeAdvisoryPrompter()
        }
        .groupChangeAdvisoryAlert(closedChatsAdvisory)
        .sheet(item: $selectedDevice) { selection in
            LinkedDeviceSheet(model: model, slotIdHex: selection.id, profileName: profileName)
                .id(ObjectIdentifier(model))
        }
    }
}

struct LinkedDeviceSelection: Identifiable, Hashable {
    let id: String
}

// MARK: - Warnings

private struct DeviceWarningsSection: View {
    let model: DeviceLinkingViewModel
    @State private var confirmingReset = false

    // One section per warning, so each one's action trails under it (M-33). Monochrome (M-22): the
    // words and the triangle carry the warning, as none of these is a failed action.
    var body: some View {
        if !model.compromiseItems.isEmpty {
            SettingsSection {
                VStack(alignment: .leading, spacing: 8) {
                    DeviceWarningRow(
                        title: L10n.string("Someone Else May Have Your Private Key"),
                        message: model.compromiseItems.map { DeviceLinkPresentation.message(for: $0) }
                            .joined(separator: "\n")
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("What to do"))
                            .font(.subheadline.weight(.semibold))
                        ForEach(DeviceLinkPresentation.compromiseNextSteps, id: \.self) { step in
                            Text(step)
                                .font(.subheadline)
                                .foregroundStyle(WNColor.backgroundContentSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.leading, 26)
                }
            } footerActions: {
                Button(L10n.string("Dismiss")) {
                    Task { await model.dismissCompromiseWarning() }
                }
                .disabled(model.isBusy(.dismissCompromise))
            }
        }
        if model.snapshot.deviceGroupStalled {
            SettingsSection {
                DeviceWarningRow(
                    title: L10n.string("This Mac Can’t Catch Up With Your Other Devices"),
                    message: L10n.string(
                        "Reset this Mac’s copy of your device list, then link it again. Your chats and messages stay on this Mac."
                    )
                )
            } footerActions: {
                Button(L10n.string("Reset Device List…")) { confirmingReset = true }
                    .disabled(model.isBusy(.reset))
            }
            .confirmationDialog(
                L10n.string("Reset this Mac’s device group?"),
                isPresented: $confirmingReset
            ) {
                Button(L10n.string("Reset Device Group"), role: .destructive) {
                    Task { await model.resetForRepair() }
                }
            } message: {
                Text(
                    L10n.string(
                        "This discards only this Mac’s copy of the hidden device group. It does not sign you out, delete chats, or remove your keys. Afterwards, link your devices again."
                    ))
            }
        }
        if model.keyPackageRefreshOverdue {
            SettingsSection {
                DeviceWarningRow(
                    title: L10n.string("Key Package Refresh Overdue"),
                    message: L10n.string(
                        "Your devices couldn’t sync this Mac’s new key package. After 30 days, people may not be able to add this Mac to chats."
                    )
                )
            }
        }
    }
}

/// A warning about this account's devices: the triangle, the title, and what to do, in the
/// page's own ink rather than an amber or red box.
private struct DeviceWarningRow: View {
    let title: String
    let message: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.primary)
        }
    }
}

// MARK: - Devices

/// The device list, with the two ways to grow it trailing under it (M-33).
private struct LinkedDevicesSection: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let model: DeviceLinkingViewModel
    let onSelect: (String) -> Void

    /// A link sheet already open on the chat window comes forward rather than being replaced.
    private var revealsSheetElsewhere: Bool {
        settings?.revealDeviceLinkSheetElsewhere(sheetIsPresented: model.presentedSheet != nil) == true
    }

    var body: some View {
        let linking = model.snapshot.newDevice.map(DeviceLinkPresentation.isActive) == true
        SettingsSection(
            title: L10n.string("Your Devices"),
            footer: footer
        ) {
            if model.devices.isEmpty, let error = model.devicesReadError {
                SettingsRetryRow(message: error) { Task { await model.refreshAll() } }
            } else if model.devices.isEmpty {
                Text(L10n.string("Not linked to other devices yet"))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            } else {
                ForEach(model.devices, id: \.slotIdHex) { device in
                    LinkedDeviceRow(model: model, device: device, onSelect: { onSelect(device.slotIdHex) })
                }
            }
        } footerActions: {
            // MDK lets only the new device start a link, so offer both sides: Add Device waits here
            // for a new device to ask, Link This Mac asks a device already signed in. Short labels,
            // and the same words the footer and the other device use.
            Button(L10n.string("Add Device…")) {
                if !revealsSheetElsewhere { model.showAddNewDevice() }
            }
            .disabled(linking)
            .settingsSearchTarget(.addDevice)
            Button {
                if !revealsSheetElsewhere { Task { await model.startLink() } }
            } label: {
                DeviceActionBusyLabel(
                    title: L10n.string("Link This Mac…"),
                    isBusy: model.isBusy(.startLink)
                )
            }
            .disabled(linking || model.isBusy(.startLink))
            .settingsSearchTarget(.linkThisMac)
        }
    }

    /// What the list holds back, then how the two actions under it work.
    private var footer: String {
        var paragraphs: [String] = []
        if let chatNotes {
            paragraphs.append(chatNotes)
        }
        paragraphs.append(
            L10n.string(
                "Choose Add Device to approve a request from your other device. Choose Link This Mac if this Mac is the new device."
            ))
        if !model.otherDevices.isEmpty {
            paragraphs.append(
                L10n.string(
                    "This Mac is already linked. Linking it to a device from a different list moves it to that list."
                ))
        }
        return paragraphs.joined(separator: "\n")
    }

    private var chatNotes: String? {
        guard model.removedDeviceLeftoverChats > 0 else { return nil }
        return String(
            format: L10n.string(
                "Chats still holding a device you removed: %lld. A chat admin can remove it."),
            Int64(model.removedDeviceLeftoverChats))
    }
}

private struct ClosedChatsSection: View {
    let model: DeviceLinkingViewModel
    let advisory: GroupChangeAdvisoryPrompter
    @State private var pendingEnable: ClosedChatsViewModel.Entry?

    var body: some View {
        let closed = model.closedChats
        SettingsSection(
            title: L10n.string("Chats Not Ready for Linked Devices"),
            footer: L10n.string(
                "Chats turn on linked devices automatically once everyone updates White Noise. Chats without usable relays or at the 20-device limit can’t add more devices."
            )
        ) {
            if closed.isLoading && !closed.hasClosedChats {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("Checking chats…"))
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            } else if !closed.hasClosedChats {
                Text(
                    String(
                        format: L10n.string(
                            "Chats that can’t add your linked devices yet: %lld. Eligible chats turn on automatically once everyone updates."
                        ),
                        Int64(model.chatsClosedToLinkedDevices))
                )
                .font(.subheadline)
                .foregroundStyle(WNColor.backgroundContentSecondary)
            } else {
                if !closed.turningOnAutomatically.isEmpty {
                    ClosedChatTurningOnDisclosure(
                        entries: closed.turningOnAutomatically,
                        isEnabling: { closed.isEnabling($0) },
                        onTurnOnNow: { pendingEnable = $0 }
                    )
                }
                if !closed.waitingForUpdates.isEmpty {
                    ClosedChatGroupDisclosure(
                        title: L10n.string("Waiting on members to update"),
                        entries: closed.waitingForUpdates
                    )
                }
                if !closed.deviceLimitReached.isEmpty {
                    ClosedChatGroupDisclosure(
                        title: L10n.string("20-device limit reached"),
                        entries: closed.deviceLimitReached
                    )
                }
                if !closed.missingRelays.isEmpty {
                    ClosedChatGroupDisclosure(
                        title: L10n.string("Missing chat relays"),
                        entries: closed.missingRelays
                    )
                }
                if !closed.legacy.isEmpty {
                    ClosedChatGroupDisclosure(
                        title: L10n.string("Older protocol chats"),
                        entries: closed.legacy
                    )
                }
            }

            if let error = closed.error {
                SettingsErrorView(error: error)
            }
        }
        .confirmationDialog(
            L10n.string("Turn on linked devices now?"),
            isPresented: Binding(
                get: { pendingEnable != nil },
                set: { presented in
                    if !presented { pendingEnable = nil }
                }
            )
        ) {
            if let entry = pendingEnable {
                Button(L10n.string("Turn On Now")) {
                    pendingEnable = nil
                    Task {
                        await model.closedChats.enable(groupIdHex: entry.groupIdHex, advisory: advisory)
                    }
                }
            }
        } message: {
            Text(
                L10n.string(
                    "Linked devices will turn on automatically soon, or you can turn them on for this chat now. This can’t be turned off."
                ))
        }
    }
}

private struct ClosedChatTurningOnDisclosure: View {
    let entries: [ClosedChatsViewModel.Entry]
    let isEnabling: (String) -> Bool
    let onTurnOnNow: (ClosedChatsViewModel.Entry) -> Void

    var body: some View {
        DisclosureGroup {
            ForEach(entries) { entry in
                HStack(spacing: 8) {
                    Image(systemName: entry.isDirect ? "person" : "person.2")
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .frame(width: 16)
                    Text(entry.title)
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if entry.activation == .eligible {
                        let enabling = isEnabling(entry.groupIdHex)
                        Button {
                            onTurnOnNow(entry)
                        } label: {
                            HStack(spacing: 4) {
                                if enabling {
                                    ProgressView().controlSize(.small)
                                }
                                Text(L10n.string("Turn On Now…"))
                            }
                        }
                        .wnSecondaryButtonStyle()
                        .controlSize(.small)
                        .disabled(enabling)
                    }
                }
                .padding(.vertical, 2)
            }
        } label: {
            HStack {
                Text(L10n.string("Turning on automatically"))
                Spacer(minLength: 0)
                Text(verbatim: "\(entries.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        }
    }
}

private struct ClosedChatGroupDisclosure: View {
    let title: String
    let entries: [ClosedChatsViewModel.Entry]

    var body: some View {
        DisclosureGroup {
            ForEach(entries) { entry in
                HStack(spacing: 8) {
                    Image(systemName: entry.isDirect ? "person" : "person.2")
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .frame(width: 16)
                    Text(entry.title)
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if entry.reason == .accountDevicesOff
                        && entry.activation != .membersNeedUpdate
                        && entry.activation != .notAdmin
                        && entry.activation != .legacyGroup
                    {
                        Text(GroupAccountDevicesPresentation.statusLabel(for: entry.activation))
                            .font(.caption)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } label: {
            HStack {
                Text(title)
                Spacer(minLength: 0)
                Text(verbatim: "\(entries.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        }
    }
}

private struct LinkedDeviceRow: View {
    let model: DeviceLinkingViewModel
    let device: LinkedDeviceFfi
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    Image(systemName: device.platform.lowercased().contains("ios") ? "iphone" : "laptopcomputer")
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(DeviceLinkPresentation.name(of: device))
                                .font(.body)
                            if device.isThisDevice {
                                WNBadge(text: L10n.string("This Mac"), emphasis: .neutral)
                            }
                        }
                        if let detail {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(WNColor.backgroundContentSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)

            if DeviceLinkPresentation.offersKeepOrRemove(device) {
                Button(L10n.string("Keep")) {
                    Task { await model.update(slotIdHex: device.slotIdHex, keepWhileInactive: true) }
                }
                .wnSecondaryButtonStyle()
                .disabled(model.isBusy(.device(slotIdHex: device.slotIdHex)))
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(WNColor.backgroundContentTertiary)
                .accessibilityHidden(true)
        }
    }

    /// What the device runs, then anything worth knowing about it — "iOS · White Noise · Inactive".
    /// The app line is left off a device that already shows it as its name.
    private var detail: String? {
        let app =
            device.label.isEmpty
            ? nil
            : DeviceLinkPresentation.appDescription(
                platform: device.platform, client: device.client)
        let syncProgress = model.chatProgress(forSlotIdHex: device.slotIdHex).flatMap {
            DeviceLinkPresentation.approverProgressDetail(for: $0)
        }
        let parts = [app, DeviceLinkPresentation.status(of: device), syncProgress].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The plain-style button's label is not read out on its own, so the row says what it shows.
    private var accessibilityLabel: String {
        var parts = [DeviceLinkPresentation.name(of: device)]
        if device.isThisDevice { parts.append(L10n.string("This Mac")) }
        if let detail { parts.append(detail) }
        return parts.joined(separator: ", ")
    }
}

/// A text-only button label that swaps its title for a spinner while the action runs.
///
/// The title stays laid out (hidden) underneath the spinner, so the button keeps its width and
/// the footer buttons beside it do not shift while it is busy.
private struct DeviceActionBusyLabel: View {
    let title: String
    let isBusy: Bool

    var body: some View {
        ZStack {
            Text(title)
                .opacity(isBusy ? 0 : 1)
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

// MARK: - Linking

/// A link under way: the new device's own link, requests to approve, and the note about moving
/// this Mac while one is still joining. Shown only while there is one of them.
private struct DeviceLinkSection: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let model: DeviceLinkingViewModel

    /// A link sheet already open on the chat window comes forward rather than being replaced.
    private var revealsSheetElsewhere: Bool {
        settings?.revealDeviceLinkSheetElsewhere(sheetIsPresented: model.presentedSheet != nil) == true
    }

    var body: some View {
        let newDevice = model.snapshot.newDevice
        let linking = newDevice.map(DeviceLinkPresentation.isActive) == true
        if linking || !model.openPrompts.isEmpty || model.approvedLinkStillJoining {
            SettingsSection(title: L10n.string("Link a Device")) {
                if let newDevice, linking {
                    DeviceLinkStatusRow(
                        title: DeviceLinkPresentation.title(for: newDevice),
                        actionTitle: L10n.string("Show"),
                        action: { if !revealsSheetElsewhere { model.showNewDeviceLink() } }
                    )
                }
                ForEach(model.openPrompts, id: \.promptId) { prompt in
                    DeviceLinkStatusRow(
                        title: DeviceLinkPresentation.message(for: prompt.state),
                        actionTitle: L10n.string("Review"),
                        action: { if !revealsSheetElsewhere { model.showPrompt(prompt.promptId) } }
                    )
                }
                // A note only: moving is still allowed, but can fail a link this Mac approved.
                if model.approvedLinkStillJoining {
                    SettingsStatusNote(
                        text: L10n.string(
                            "Finish linking your new device before moving this Mac. Moving now can stop it from joining your chats."
                        ),
                        intention: .warning
                    )
                }
            }
        }
    }
}

private struct OtherProfileLinkRequestsSection: View {
    let requests: [ProfileLinkRequestsMonitor.Request]
    let onReview: (ProfileLinkRequestsMonitor.Request) -> Void

    var body: some View {
        SettingsSection(
            title: L10n.string("Other Profiles"),
            footer: L10n.string("Review switches to that profile to compare the emoji.")
        ) {
            ForEach(requests) { request in
                DeviceLinkStatusRow(
                    title: request.hasRepeatedRequests
                        ? ProfileLinkRequestsPresentation.repeatedMessage(profileName: request.profileName)
                        : ProfileLinkRequestsPresentation.message(profileName: request.profileName),
                    actionTitle: request.hasRepeatedRequests
                        ? L10n.string("I didn’t start this")
                        : L10n.string("Review"),
                    action: { onReview(request) }
                )
            }
        }
    }
}

private struct DeviceLinkStatusRow: View {
    let title: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(actionTitle, action: action)
                .wnSecondaryButtonStyle()
        }
    }
}

private struct DeviceMovesSection: View {
    let model: DeviceLinkingViewModel

    var body: some View {
        SettingsSection(title: L10n.string("Moving This Mac")) {
            ForEach(model.snapshot.moves, id: \.moveId) { move in
                VStack(alignment: .leading, spacing: 6) {
                    Text(DeviceLinkPresentation.title(for: move.state))
                    ForEach(move.oldSiblings.filter(\.questionSuppressed), id: \.slotIdHex) { sibling in
                        DeviceLinkStatusRow(
                            title: String(
                                format: L10n.string("%@ is still in your old device list. Link it from that device."),
                                sibling.label.isEmpty ? L10n.string("Unnamed device") : sibling.label),
                            actionTitle: L10n.string("Dismiss"),
                            action: {
                                Task {
                                    await model.dismissMoveSibling(moveId: move.moveId, slotIdHex: sibling.slotIdHex)
                                }
                            }
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Sign-ins

private struct SignInsSection: View {
    let model: DeviceLinkingViewModel

    var body: some View {
        let offersStartFresh =
            model.otherDevices.isEmpty && !model.startedFresh
            && model.signIns.contains { $0.beforeThisDevice && $0.state == .prompt }
        SettingsSection(
            title: L10n.string("Sign-Ins"),
            footer: model.startedFresh
                ? L10n.string("You started fresh on this Mac. Only chats you’re invited to from now on are here.")
                : L10n.string("Sign-ins to your profile that none of your devices recognizes.")
        ) {
            if model.signIns.isEmpty, let error = model.signInsReadError {
                // Check Now, under the list, is its Try Again.
                SettingsStatusNote(text: error, intention: .failure)
            } else if model.signIns.isEmpty {
                Text(L10n.string("No unrecognized sign-ins"))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
            ForEach(model.signIns, id: \.slotIdHex) { signIn in
                SignInRow(model: model, signIn: signIn)
            }
        } footerActions: {
            Button {
                Task { await model.checkSignIns() }
            } label: {
                DeviceActionBusyLabel(
                    title: L10n.string("Check Now"),
                    isBusy: model.isBusy(.checkSignIns)
                )
            }
            .disabled(model.isBusy(.checkSignIns))
            if offersStartFresh {
                Button(L10n.string("I Don’t Have Those Devices")) {
                    Task { await model.startFresh() }
                }
                .disabled(model.isBusy(.startFresh))
            }
        }
    }
}

private struct SignInRow: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let model: DeviceLinkingViewModel
    let signIn: UnrecognizedSignInFfi
    @State private var confirmingReject = false

    /// A link sheet already open on the chat window comes forward rather than being replaced.
    private var revealsSheetElsewhere: Bool {
        settings?.revealDeviceLinkSheetElsewhere(sheetIsPresented: model.presentedSheet != nil) == true
    }

    var body: some View {
        let busy = model.isBusy(.signIn(slotIdHex: signIn.slotIdHex))
        VStack(alignment: .leading, spacing: 6) {
            Text(DeviceLinkPresentation.title(for: signIn))
                .font(.headline)
            Text(DeviceLinkPresentation.subtitle(for: signIn))
                .font(.subheadline)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if signIn.otherPqKey {
                SettingsStatusNote(
                    text: L10n.string(
                        "Another device is using your account with a different quantum-safe key. Link it from this Mac, or your contacts will see a security warning."
                    ),
                    intention: .warning
                )
            }
            if signIn.previouslyLinkedHere {
                SettingsStatusNote(
                    text: L10n.string(
                        "A device linked here before is missing from this Mac’s device list. Open both devices to check the link."
                    ),
                    intention: .warning
                )
            }
            HStack(spacing: 8) {
                switch signIn.state {
                case .prompt, .notNow:
                    if model.isSignInIgnored(signIn.slotIdHex) {
                        Button(L10n.string("Show in Alerts")) {
                            model.setSignInIgnored(false, slotIdHex: signIn.slotIdHex)
                        }
                        .wnSecondaryButtonStyle()
                        .disabled(busy)
                    } else {
                        if signIn.state == .prompt {
                            Button(L10n.string("Not Now")) {
                                Task { await model.answer(slotIdHex: signIn.slotIdHex, response: .notNow) }
                            }
                            .wnSecondaryButtonStyle()
                            .disabled(busy)
                        }
                        // Linking starts on that device; this explains how and waits for its request.
                        if signIn.otherPqKey {
                            Button(L10n.string("Link This Device…")) {
                                if !revealsSheetElsewhere { model.showAddNewDevice() }
                            }
                            .wnPrimaryButtonStyle()
                            .disabled(busy)
                        } else {
                            Button(L10n.string("Link This Device…")) {
                                if !revealsSheetElsewhere { model.showAddNewDevice() }
                            }
                            .wnSecondaryButtonStyle()
                            .disabled(busy)
                        }
                        Button(L10n.string("Mine, Don’t Link")) {
                            model.setSignInIgnored(true, slotIdHex: signIn.slotIdHex)
                        }
                        .wnSecondaryButtonStyle()
                        .disabled(busy)
                        // Neutral: red belongs to the confirmation's own button (M-22).
                        Button(L10n.string("This Wasn’t Me…")) { confirmingReject = true }
                            .wnSecondaryButtonStyle()
                            .disabled(busy)
                    }
                case .linkedElsewhere, .rejectedElsewhere:
                    Button(L10n.string("Dismiss")) {
                        Task { await model.answer(slotIdHex: signIn.slotIdHex, response: .dismiss) }
                    }
                    .wnSecondaryButtonStyle()
                    .disabled(busy)
                }
            }
        }
        .padding(.vertical, 2)
        .confirmationDialog(L10n.string("This wasn’t you?"), isPresented: $confirmingReject) {
            Button(L10n.string("This Wasn’t Me"), role: .destructive) {
                Task { await model.answer(slotIdHex: signIn.slotIdHex, response: .reject) }
            }
        } message: {
            Text(
                L10n.string(
                    "It’s marked as rejected on all your devices and can’t be linked. Someone else may have your private key."
                ))
        }
    }
}

// MARK: - Device group repair

private struct DeviceGroupRepairSection: View {
    let model: DeviceLinkingViewModel
    @State private var confirmingReset = false

    var body: some View {
        SettingsSection(
            title: L10n.string("Device Group Repair"),
            footer: L10n.string(
                "Discards only this Mac’s copy of the hidden device group. It does not sign you out, delete chats, or remove your keys."
            )
        ) {
            if let outcome = model.resetOutcome {
                switch outcome {
                case .succeeded:
                    SettingsStatusNote(
                        text: L10n.string("Device group reset. Link your devices again to sync."),
                        intention: .success
                    )
                case .busy:
                    SettingsStatusNote(
                        text: L10n.string(
                            "Your devices are still syncing an earlier change. Try resetting again in a moment."
                        ),
                        intention: .warning
                    )
                case .unclear(let message):
                    SettingsStatusNote(text: message, intention: .warning)
                }
            }
            if !model.devices.isEmpty {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string("Reset Device Group"))
                            .font(.body)
                        Text(
                            L10n.string(
                                "Use this if device linking is stuck or to move to a quantum-safe device group."
                            )
                        )
                        .font(.footnote)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                    }
                    Spacer()
                    Button {
                        confirmingReset = true
                    } label: {
                        DeviceActionBusyLabel(
                            title: L10n.string("Reset Device Group…"),
                            isBusy: model.isBusy(.reset)
                        )
                    }
                    .wnSecondaryButtonStyle()
                    .disabled(model.isBusy(.reset))
                    .accessibilityIdentifier("devices.resetDeviceGroup")
                }
            }
        }
        .confirmationDialog(
            L10n.string("Reset this Mac’s device group?"),
            isPresented: $confirmingReset
        ) {
            Button(L10n.string("Reset Device Group"), role: .destructive) {
                Task { await model.resetForRepair() }
            }
        } message: {
            Text(
                L10n.string(
                    "This discards only this Mac’s copy of the hidden device group. It does not sign you out, delete chats, or remove your keys. Afterwards, link your devices again."
                )
            )
        }
    }
}

// MARK: - One device

/// A device's name, settings and removal. Every control writes the roster through MDK and shows
/// what the roster says after, not what was typed: a competing edit from another device can win.
struct LinkedDeviceSheet: View {
    let model: DeviceLinkingViewModel
    let slotIdHex: String
    var profileName: String?

    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var confirmingRemoval = false
    @State private var visitID: UUID?
    @State private var isSavingName = false
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let device = model.device(slotIdHex: slotIdHex) {
                let busy = model.isBusy(.device(slotIdHex: device.slotIdHex))
                // Compared as `rename` saves it, trimmed, so a saved name with a stray space
                // doesn't read as a new edit.
                let hasUnsavedName =
                    DeviceLinkPresentation.savedLabel(label) != DeviceLinkPresentation.savedLabel(device.label)
                let isNameTooLong =
                    label.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
                    > DeviceLinkPresentation.maxLabelBytes
                // No hairlines under the title or over the buttons: the form's own spacing
                // separates them, as in the other short-editor sheets (M-31).
                LinkedDeviceSheetHeader(
                    device: device,
                    profileName: profileName
                )
                LinkedDeviceSheetForm(
                    model: model, device: device, label: $label, nameIsFocused: $nameIsFocused,
                    isSavingName: isSavingName
                ) {
                    finish(device: device, hasUnsavedName: hasUnsavedName)
                }
                // Settings-style sheet: its controls apply as they change, so it ends with one Done
                // (M-9, M-31) as the default action, in the large sheet-footer capsule (M-4).
                HStack(spacing: 8) {
                    if !device.isThisDevice && !device.removalPending {
                        // Neutral: red belongs to the confirmation's own button (M-22).
                        Button(L10n.string("Remove Device…")) { confirmingRemoval = true }
                            .wnSecondaryButtonStyle()
                            .disabled(isSavingName || busy)
                    }
                    Spacer(minLength: 0)
                    Button {
                        finish(device: device, hasUnsavedName: hasUnsavedName)
                    } label: {
                        Text(L10n.string("Done")).frame(minWidth: 72)
                    }
                    .wnPrimaryButtonStyle()
                    // A name too long to save is explained under the field; Done waits for it.
                    .disabled(isSavingName || (hasUnsavedName && (busy || isNameTooLong)))
                    // Not while a new name is typed: Return in the name field does what Done does
                    // through the field's own submit, so the two never both fire.
                    .keyboardShortcut(hasUnsavedName && nameIsFocused ? nil : KeyboardShortcut.defaultAction)
                }
                .modifier(LinkedDeviceSheetFooterButtons())
                // As far from the bottom edge as from the trailing one; the form's own bottom
                // inset is the gap above.
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .confirmationDialog(
                    String(format: L10n.string("Remove %@?"), DeviceLinkPresentation.name(of: device)),
                    isPresented: $confirmingRemoval
                ) {
                    Button(L10n.string("Remove"), role: .destructive) {
                        guard let visitID else { return }
                        Task {
                            if await model.remove(slotIdHex: slotIdHex), self.visitID == visitID { close() }
                        }
                    }
                } message: {
                    Text(
                        L10n.string(
                            "It’s removed from your chats and stops getting their messages. A chat that can’t remove it keeps it until a chat admin does. To use it again, sign in on it and link it again."
                        ))
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.string("That device is no longer in your device list."))
                        .font(.body)
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            close()
                        } label: {
                            Text(L10n.string("Done")).frame(minWidth: 72)
                        }
                        .wnPrimaryButtonStyle()
                        .keyboardShortcut(.defaultAction)
                    }
                    .modifier(LinkedDeviceSheetFooterButtons())
                }
                .padding(20)
            }
        }
        // One column that sizes to its content (M-31), with nothing focused as it opens; Tab
        // still reaches the name field first.
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .opensWithoutFieldFocus()
        // Escape discards an unsubmitted name. A rename already submitted can finish in the
        // roster after dismissal without closing a later device sheet.
        .background {
            Button(L10n.string("Cancel")) { close() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onDisappear { visitID = nil }
        .onAppear {
            visitID = UUID()
            isSavingName = false
            label = model.device(slotIdHex: slotIdHex)?.label ?? ""
        }
        // A rename from another device replaces the name shown here unless one is being typed, so
        // Done never writes the old name back as though it were an edit.
        .onChange(of: model.device(slotIdHex: slotIdHex)?.label) { previous, current in
            if let current,
                DeviceLinkPresentation.savedLabel(label) == DeviceLinkPresentation.savedLabel(previous ?? "")
            {
                label = current
            }
        }
        // Removed meanwhile, here or from another device: go back to the list rather than leave
        // the reader on a sheet about a device that's gone.
        .onChange(of: model.device(slotIdHex: slotIdHex) == nil) { _, isGone in
            if isGone { close() }
        }
    }

    /// Done, and Return in the name field: a typed name is saved with the device's rename, then
    /// the sheet closes; if the rename fails the sheet stays, showing why, with the name. There is
    /// no separate Save (M-139).
    private func finish(device: LinkedDeviceFfi, hasUnsavedName: Bool) {
        guard !isSavingName else { return }
        guard hasUnsavedName else {
            close()
            return
        }
        guard let visitID else { return }
        let submittedLabel = label
        isSavingName = true
        Task {
            defer {
                if self.visitID == visitID { isSavingName = false }
            }
            guard await model.rename(slotIdHex: device.slotIdHex, label: submittedLabel) else { return }
            if device.isThisDevice {
                await model.waitForThisDeviceNameWrite()
                guard let saved = model.device(slotIdHex: device.slotIdHex),
                    DeviceLinkPresentation.savedLabel(saved.label) == DeviceLinkPresentation.savedLabel(submittedLabel)
                else { return }
            }
            if self.visitID == visitID { close() }
        }
    }

    private func close() {
        visitID = nil
        dismiss()
    }
}

private struct LinkedDeviceSheetHeader: View {
    let device: LinkedDeviceFfi
    let profileName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let profileName, !profileName.isEmpty {
                Text(profileName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
            HStack(spacing: 8) {
                Text(DeviceLinkPresentation.name(of: device))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if device.isThisDevice {
                    WNBadge(text: L10n.string("This Mac"), emphasis: .neutral)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        // The form's own top inset is the gap to the first row.
        .padding(.top, 16)
    }
}

private struct LinkedDeviceSheetForm: View {
    let model: DeviceLinkingViewModel
    let device: LinkedDeviceFfi
    @Binding var label: String
    var nameIsFocused: FocusState<Bool>.Binding
    let isSavingName: Bool
    /// Return in the name field: the same as the sheet's Done.
    let onCommit: () -> Void

    /// How far a grouped form's section header sits in from its cards' edges.
    private static let headerInset: CGFloat = 10

    var body: some View {
        let busy = isSavingName || model.isBusy(.device(slotIdHex: device.slotIdHex))
        // Measured trimmed, as Done measures it, so the caption never disagrees with it.
        let isTooLong =
            label.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
            > DeviceLinkPresentation.maxLabelBytes

        Form {
            // The field sits on the sheet itself, in the header of a section with no rows, never
            // in a card (no box in a box, M-139), the way Profile Keys sets its fields.
            Section {
                EmptyView()
            } header: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.string("Device Name"))
                    TextField(
                        L10n.string("Device Name"),
                        text: $label,
                        prompt: Text(L10n.string("e.g. iPhone"))
                    )
                    .labelsHidden()
                    .wnRoundedField()
                    // Stated, because the field sits in a section header, whose emphasised style
                    // would otherwise reach the text typed into it.
                    .font(.body)
                    .fontWeight(.regular)
                    .frame(maxWidth: .infinity)
                    .focused(nameIsFocused)
                    .disabled(busy)
                    .onSubmit {
                        guard !busy, !isTooLong else { return }
                        onCommit()
                    }

                    if isTooLong {
                        Text(L10n.string("That name is too long."))
                            .font(.caption)
                            .fontWeight(.regular)
                            .foregroundStyle(WNColor.intentionErrorContent)
                    }
                }
                // Out to the cards' edges below: the field is as wide as they are, and its title and
                // note sit on the field's leading edge, as Apple aligns a field's label (M-143).
                .padding(.horizontal, -Self.headerInset)
                .textCase(nil)
            }

            SettingsSection {
                LinkedDeviceToggle(
                    title: L10n.string("Add to all my chats"),
                    detail: L10n.string("Your other devices add it to the chats you’re in."),
                    isOn: device.addToAllChats, isDisabled: busy
                ) { value in
                    Task { await model.update(slotIdHex: device.slotIdHex, addToAllChats: value) }
                }
                LinkedDeviceToggle(
                    title: L10n.string("Bring chat history"),
                    detail: L10n.string("Your other devices send it history when they add it to a chat."),
                    isOn: device.bringHistory, isDisabled: busy
                ) { value in
                    Task { await model.update(slotIdHex: device.slotIdHex, bringHistory: value) }
                }
                LinkedDeviceToggle(
                    title: L10n.string("Keep while inactive"),
                    detail: L10n.string("It isn’t removed automatically after 90 days without activity."),
                    isOn: device.keepWhileInactive, isDisabled: busy
                ) { value in
                    Task { await model.update(slotIdHex: device.slotIdHex, keepWhileInactive: value) }
                }
            }

            SettingsSection(title: L10n.string("Details")) {
                if !device.client.isEmpty || !device.platform.isEmpty {
                    SettingsValueRow(
                        title: L10n.string("App"),
                        value: DeviceLinkPresentation.appDescription(platform: device.platform, client: device.client)
                            ?? ""
                    )
                }
                SettingsValueRow(
                    title: L10n.string("Linked"),
                    value: Date(timeIntervalSince1970: TimeInterval(device.linkedAt))
                        .formatted(date: .abbreviated, time: .shortened))
                if let linker = model.device(slotIdHex: device.linkedBySlotIdHex) {
                    SettingsValueRow(title: L10n.string("Linked by"), value: DeviceLinkPresentation.name(of: linker))
                }
                if let status = DeviceLinkPresentation.status(of: device) {
                    SettingsValueRow(title: L10n.string("Status"), value: status)
                }
            }

            if let error = model.actionError {
                SettingsSection {
                    SettingsErrorView(error: error)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
    }
}

private struct LinkedDeviceToggle: View {
    let title: String
    let detail: String
    let isOn: Bool
    let isDisabled: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        WNToggle(isOn: Binding(get: { isOn }, set: onChange)) {
            SettingsToggleLabel(title: title, subtitle: detail)
        }
        .disabled(isDisabled)
    }
}

/// The sheet footer's large capsules (M-4), set here because the sheet does not sit under a
/// Settings scaffold.
private struct LinkedDeviceSheetFooterButtons: ViewModifier {
    func body(content: Content) -> some View {
        content
            .wnButtonShape(.capsule)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
    }
}

// MARK: - Previews

private let previewDevices: [LinkedDeviceFfi] = [
    LinkedDeviceFfi(
        slotIdHex: String(repeating: "a", count: 64), isThisDevice: true, label: "Studio Mac", client: "whitenoise",
        platform: "macOS", linkedAt: 1_760_000_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
        bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
    LinkedDeviceFfi(
        slotIdHex: String(repeating: "b", count: 64), isThisDevice: false, label: "iPhone", client: "whitenoise",
        platform: "iOS", linkedAt: 1_760_100_000, linkedBySlotIdHex: String(repeating: "a", count: 64),
        status: .inactive, addToAllChats: true, bringHistory: false, keepWhileInactive: false,
        lastActiveAt: 1_760_200_000, inactive: true, removalPending: false),
]

#Preview("Devices") {
    DevicesSettingsView(
        model: .preview(
            devices: previewDevices,
            signIns: [
                UnrecognizedSignInFfi(
                    slotIdHex: String(repeating: "c", count: 64), client: "amethyst", appearedAt: 1_760_300_000,
                    lastSeenAt: 1_760_300_000, beforeThisDevice: false, signedIn: true, state: .prompt,
                    linkedBySlotIdHex: nil, previouslyLinkedHere: false, otherPqKey: false)
            ]
        ),
        profileName: "Alice"
    )
    .environment(WorkspaceState.preview())
    .frame(width: 760, height: 720)
}

#Preview("Devices: this Mac only") {
    DevicesSettingsView(model: .preview(devices: [previewDevices[0]]), profileName: "Alice")
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 560)
}

#Preview("Devices: warnings") {
    DevicesSettingsView(
        model: .preview(
            snapshot: DeviceLinkSnapshotFfi(
                newDevice: nil, prompts: [], moves: [], deviceGroupStalled: true),
            devices: previewDevices,
            compromiseItems: [
                CompromiseWarningItemFfi(
                    reason: .rejectedSignIn,
                    slotIdHex: String(repeating: "c", count: 64),
                    keyPackageRefHex: nil,
                    occurredAt: 1_760_300_000
                )
            ]
        )
    )
    .environment(WorkspaceState.preview())
    .frame(width: 760, height: 720)
}

#Preview("Device parts") {
    Form {
        Section {
            HStack(spacing: 8) {
                Text(verbatim: "Studio Mac")
                WNBadge(text: L10n.string("This Mac"), emphasis: .neutral)
            }
            DeviceWarningRow(
                title: "Key Package Refresh Overdue",
                message: "Your devices couldn’t sync this Mac’s new key package."
            )
            Button {
            } label: {
                DeviceActionBusyLabel(title: "Check Now", isBusy: true)
            }
        }
    }
    .formStyle(.grouped)
    .frame(width: 480, height: 260)
}

#Preview("Device") {
    LinkedDeviceSheet(model: .preview(devices: previewDevices), slotIdHex: String(repeating: "b", count: 64))
        .environment(WorkspaceState.preview())
}
