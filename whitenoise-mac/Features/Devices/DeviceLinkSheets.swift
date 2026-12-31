import MarmotKit
import SwiftUI

extension View {
    /// Hosts the account's device-linking sheet: this Mac's own link, or another device's request.
    /// Hosted once, in `ContentView`, because a request can arrive whatever the user is looking at.
    /// `suggestionAllowed` is whether this device has just finished setup. The "Signed in on another
    /// device?" suggestion waits for that, and is never offered on a device that was already set up:
    /// only the new device can start a link, and on an established device's first check every other
    /// installation looks like an earlier sign-in.
    func deviceLinkSheet(
        _ model: DeviceLinkingViewModel?,
        profileName: String? = nil,
        locale: Locale,
        suggestionAllowed: Bool,
        onOpenDevicesSettings: @escaping () -> Void = {}
    ) -> some View {
        modifier(
            DeviceLinkSheetHost(
                model: model,
                profileName: profileName,
                locale: locale,
                suggestionAllowed: suggestionAllowed,
                onOpenDevicesSettings: onOpenDevicesSettings
            )
        )
    }
}

private struct DeviceLinkSheetHost: ViewModifier {
    let model: DeviceLinkingViewModel?
    let profileName: String?
    let locale: Locale
    let suggestionAllowed: Bool
    let onOpenDevicesSettings: () -> Void

    func body(content: Content) -> some View {
        let suggest = suggestionAllowed && model?.suggestsLinking == true
        return content.task(id: suggest) {
            if suggest { model?.presentLinkSuggestionIfNeeded() }
        }
        .sheet(
            item: Binding(
                get: { model?.presentedSheet },
                set: { next in
                    if next == nil { model?.closeSheet() }
                }
            )
        ) { sheet in
            if let model {
                Group {
                    switch sheet {
                    case .newDevice:
                        NewDeviceLinkSheet(model: model, profileName: profileName)
                    case .linkSuggestion:
                        DeviceLinkSuggestionSheet(model: model, profileName: profileName)
                    case .addNewDevice:
                        AddNewDeviceSheet(model: model, profileName: profileName)
                    case .prompt(let id):
                        DeviceLinkPromptSheet(model: model, promptId: id, profileName: profileName)
                    case .compromiseWarning:
                        DeviceLinkCompromiseWarningSheet(
                            model: model,
                            profileName: profileName,
                            onOpenDevicesSettings: {
                                model.closeSheet()
                                onOpenDevicesSettings()
                            }
                        )
                    }
                }
                .id(ObjectIdentifier(model))
                // A sheet is its own presentation and does not inherit the root's locale.
                .environment(\.locale, locale)
            }
        }
    }
}

// MARK: - This Mac asks to be linked

/// The new device's side: wait for a device already signed in, compare the emoji, confirm.
struct NewDeviceLinkSheet: View {
    let model: DeviceLinkingViewModel
    var profileName: String?

    var body: some View {
        let state = model.snapshot.newDevice
        DeviceLinkSheetFrame(
            profileName: profileName,
            title: state.map(DeviceLinkPresentation.title(for:)) ?? L10n.string("Link This Mac"),
            message: state.map(DeviceLinkPresentation.message(for:))
                ?? L10n.string("Asking your other devices to link this Mac…"),
            error: model.actionError
        ) {
            switch state {
            case .comparing(let code):
                DeviceLinkCodeView(code: code)
            case .waitingForAnswer, .waitingForOtherDevice, .joining, nil:
                DeviceLinkProgressRow()
            case .linked:
                // The device that approved this one named it however it liked ("New Device" on
                // iOS); this is where its own user names it.
                NameThisMacField(model: model)
            case .ended:
                EmptyView()
            }
        } footer: {
            NewDeviceLinkFooter(model: model, state: state)
        }
        .interactiveDismissDisabled(state.map(DeviceLinkPresentation.isActive) ?? true)
    }
}

private struct NewDeviceLinkFooter: View {
    let model: DeviceLinkingViewModel
    let state: NewDeviceLinkStateFfi?

    var body: some View {
        switch state {
        case .comparing:
            Button(L10n.string("They Don’t Match")) {
                Task { await model.reportMismatch() }
            }
            .wnSecondaryButtonStyle()
            .disabled(model.isBusy(.reportMismatch) || model.isBusy(.confirmMatch))
            Button(L10n.string("They Match")) {
                Task { await model.confirmMatch() }
            }
            .wnPrimaryButtonStyle()
            .disabled(model.isBusy(.confirmMatch) || model.isBusy(.reportMismatch))
        case .waitingForAnswer, .waitingForOtherDevice, .joining:
            Button(L10n.string("Cancel Linking")) {
                Task { await model.cancelLink() }
            }
            .wnSecondaryButtonStyle()
            .disabled(model.isBusy(.cancelLink))
        case .ended:
            Button(L10n.string("Done")) { model.closeSheet() }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
            Button(L10n.string("Try Again")) {
                Task { await model.startLink() }
            }
            .wnPrimaryButtonStyle()
            .disabled(model.isBusy(.startLink))
        case .linked:
            Button(L10n.string("Done")) { model.closeSheet() }
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
        case nil:
            // Before the first answer, or after `startDeviceLink` was refused.
            Button(L10n.string("Close")) { model.closeSheet() }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
            if model.actionError != nil {
                Button(L10n.string("Try Again")) {
                    Task { await model.startLink() }
                }
                .wnPrimaryButtonStyle()
                .disabled(model.isBusy(.startLink))
            }
        }
    }
}

// MARK: - Suggesting a link after sign-in

/// After signing in on this Mac, when the profile is already signed in on a device from before it:
/// the moment Signal and Element ask whether to link. Linking is what brings the chats over.
struct DeviceLinkSuggestionSheet: View {
    let model: DeviceLinkingViewModel
    var profileName: String?

    var body: some View {
        DeviceLinkSheetFrame(
            profileName: profileName,
            title: L10n.string("Signed In on Another Device?"),
            message: L10n.string(
                "This profile is also signed in on another device. Link this Mac to it to keep them in sync."
            ),
            error: model.actionError
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.earlierSignIns, id: \.slotIdHex) { signIn in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(
                            DeviceLinkPresentation.subtitle(for: signIn),
                            systemImage: "iphone"
                        )
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        if signIn.otherPqKey {
                            Text(
                                L10n.string(
                                    "This device holds a different quantum-safe key. Link it, or your contacts will see a security warning."
                                )
                            )
                            .font(.footnote)
                            .foregroundStyle(WNColor.intentionWarningContent)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        } footer: {
            Button(L10n.string("Not Now")) { model.closeSheet() }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
            Button(L10n.string("Link This Mac")) {
                Task { await model.startLink() }
            }
            .wnPrimaryButtonStyle()
            .disabled(model.isBusy(.startLink))
        }
    }
}

// MARK: - Adding a new device from this one

/// This Mac is the device already set up. MDK lets only the new device start a link, so this says
/// how and waits; the request's own sheet replaces this one when it arrives.
struct AddNewDeviceSheet: View {
    let model: DeviceLinkingViewModel
    var profileName: String?

    var body: some View {
        DeviceLinkSheetFrame(
            profileName: profileName,
            title: L10n.string("Add Device"),
            message: L10n.string("Linking starts on the new device. Keep White Noise open here while you do this."),
            error: nil
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(AddNewDeviceSheet.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(index + 1).")
                            .font(.subheadline)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .monospacedDigit()
                        Text(step)
                            .font(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let waitingPrompt = model.firstAttentionPrompt {
                HStack(spacing: 10) {
                    Text(L10n.string("A link request is ready to review."))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(WNColor.textPrimary)
                    Spacer(minLength: 0)
                    Button(L10n.string("Review")) {
                        model.showPrompt(waitingPrompt.promptId)
                    }
                    .wnPrimaryButtonStyle()
                    .accessibilityIdentifier("addNewDevice.reviewPrompt")
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("Waiting for a request…"))
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            }
        } footer: {
            Button(L10n.string("Close")) { model.closeSheet() }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
        }
    }

    private static var steps: [String] {
        [
            L10n.string("On the new device, sign in to this profile with its private key."),
            // The new device may be a phone, whose action has another name, so no button is named.
            L10n.string("Open Settings → Devices there and ask to link it."),
            L10n.string("The request appears here. Check that both screens show the same emoji."),
        ]
    }
}

// MARK: - Another device asks this Mac

/// A device already signed in answering a new sign-in: confirm the user initiated the link,
/// authenticate with Touch ID or the macOS password, compare emoji (kept out of screen sharing),
/// name the device, choose what it gets, and link after the 1-second anti-tapjacking delay.
struct DeviceLinkPromptSheet: View {
    @Environment(\.locale) private var locale
    let model: DeviceLinkingViewModel
    let promptId: String
    var profileName: String?

    @State private var label = ""
    @State private var addToAllChats = true
    @State private var bringHistory = true
    /// This Mac's own name, asked for only while it has none: the first link makes its roster
    /// entry, and an unnamed one would read as unnamed on every other device.
    @State private var thisDeviceLabel = L10n.string("Mac")

    var body: some View {
        Group {
            if let prompt = model.prompt(id: promptId) {
                let stage = model.approvalStage(for: prompt.promptId)
                let needsConfirmation =
                    DeviceLinkPresentation.requiresInitiatorConfirmation(prompt.state) && stage != .verified
                let requestTime = DeviceLinkPresentation.requestTime(
                    for: prompt.requestedAt,
                    now: model.currentTime(),
                    locale: locale
                )
                DeviceLinkSheetFrame(
                    profileName: profileName,
                    requestTime: requestTime,
                    title: DeviceLinkPresentation.title(for: prompt.state),
                    message: needsConfirmation
                        ? DeviceLinkPresentation.preEmojiWarningMessage(locale: locale)
                        : DeviceLinkPresentation.message(for: prompt.state, now: model.currentTime()),
                    error: model.actionError
                ) {
                    if needsConfirmation {
                        DeviceLinkInitiatorConfirmationChoices(
                            isAuthenticating: stage == .authenticating,
                            isReporting: model.isBusy(.reportUnrecognizedLink(promptId: prompt.promptId)),
                            isDeclining: model.isBusy(.decline(promptId: prompt.promptId)),
                            onConfirmWithMe: {
                                Task { _ = await model.confirmNewDeviceIsWithMe(promptId: prompt.promptId) }
                            },
                            onDidNotStart: {
                                Task { await model.reportUnrecognizedLinkRequest(promptId: prompt.promptId) }
                            },
                            onSomeoneAsked: {
                                Task { await model.reportUnrecognizedLinkRequest(promptId: prompt.promptId) }
                            }
                        )
                    } else {
                        switch prompt.state {
                        case .comparing(let code):
                            DeviceLinkCodeView(code: code)
                            DeviceLinkPromptOptions(
                                label: $label,
                                addToAllChats: $addToAllChats,
                                bringHistory: $bringHistory,
                                chatsClosedToLinkedDevices: model.chatsClosedToLinkedDevices
                            )
                            if model.thisDeviceNeedsName {
                                DeviceLabelField(title: L10n.string("This Mac’s Name"), label: $thisDeviceLabel)
                            }
                        case .preparing, .linking:
                            DeviceLinkProgressRow()
                        default:
                            EmptyView()
                        }
                    }
                } footer: {
                    DeviceLinkPromptFooter(
                        model: model,
                        prompt: prompt,
                        stage: stage,
                        canLink: model.isLinkEnabled(for: prompt.promptId)
                            && DeviceLinkPresentation.isValidLabel(label)
                            && (!model.thisDeviceNeedsName || DeviceLinkPresentation.isValidLabel(thisDeviceLabel)),
                        onLink: {
                            let ownName = model.thisDeviceNeedsName ? thisDeviceLabel : nil
                            Task {
                                await model.link(
                                    promptId: promptId, label: label, addToAllChats: addToAllChats,
                                    bringHistory: bringHistory, thisDeviceLabel: ownName)
                            }
                        }
                    )
                }
                // Escape triggers Not Now (explicit decline) rather than silently stranding the
                // requesting device without an answer.
                .interactiveDismissDisabled(DeviceLinkPresentation.needsAttention(prompt.state))
                .opensWithoutFieldFocus()
                .task(id: promptId) {
                    await model.refreshDevices()
                }
            } else {
                DeviceLinkSheetFrame(
                    profileName: profileName,
                    title: L10n.string("Linking Stopped"),
                    message: L10n.string("That link request has expired."),
                    error: nil
                ) {
                    EmptyView()
                } footer: {
                    Button(L10n.string("Done")) { model.closeSheet() }
                        .wnPrimaryButtonStyle()
                }
            }
        }
        .preventScreenCapture()
    }
}

private struct DeviceLinkInitiatorConfirmationChoices: View {
    let isAuthenticating: Bool
    let isReporting: Bool
    let isDeclining: Bool
    let onConfirmWithMe: () -> Void
    let onDidNotStart: () -> Void
    let onSomeoneAsked: () -> Void

    private var isDisabled: Bool {
        isAuthenticating || isReporting || isDeclining
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onConfirmWithMe) {
                HStack(spacing: 8) {
                    if isAuthenticating {
                        ProgressView().controlSize(.small)
                        Text(L10n.string("Verifying…"))
                    } else {
                        Label(L10n.string("The new device is with me"), systemImage: "touchid")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .wnPrimaryButtonStyle()
            .disabled(isDisabled)
            .accessibilityIdentifier("deviceLinkPrompt.confirmWithMe")

            VStack(alignment: .leading, spacing: 8) {
                Button(role: .destructive, action: onDidNotStart) {
                    Text(L10n.string("I didn’t start this"))
                        .frame(maxWidth: .infinity)
                }
                .wnDestructiveButtonStyle()
                .disabled(isDisabled)
                .accessibilityIdentifier("deviceLinkPrompt.didNotStart")

                Button(role: .destructive, action: onSomeoneAsked) {
                    Text(L10n.string("Someone asked me to do this"))
                        .frame(maxWidth: .infinity)
                }
                .wnDestructiveButtonStyle()
                .disabled(isDisabled)
                .accessibilityIdentifier("deviceLinkPrompt.someoneAsked")
            }
        }
        .controlSize(.large)
    }
}

/// Compromise warning shown after "I didn't start this", "Someone asked me to do this", or the
/// consolidated repeated-link-requests notice.
struct DeviceLinkCompromiseWarningSheet: View {
    let model: DeviceLinkingViewModel
    var profileName: String?
    var onOpenDevicesSettings: (() -> Void)?

    var body: some View {
        let detailMessage =
            model.compromiseItems.isEmpty
            ? L10n.string("Check Devices settings for any unrecognized sign-ins or devices.")
            : model.compromiseItems.map { DeviceLinkPresentation.message(for: $0, now: model.currentTime()) }
                .joined(separator: "\n")
        let headerMessage =
            model.compromiseSheetState?.didConfirmDecline == true
            ? L10n.string(
                "The link request was declined. If someone else has your private key, they can sign in to your profile on their own device."
            )
            : L10n.string(
                "If someone else has your private key, they can sign in to your profile on their own device."
            )

        DeviceLinkSheetFrame(
            profileName: profileName,
            title: L10n.string("Someone Else May Have Your Private Key"),
            message: headerMessage,
            error: model.actionError
        ) {
            WNCallout(
                title: L10n.string("Someone Else May Have Your Private Key"),
                message: detailMessage,
                intent: .error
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
        } footer: {
            if model.compromiseSheetState?.canRetry == true {
                Button(L10n.string("Try Again")) {
                    Task { await model.retryCompromiseAction() }
                }
                .wnSecondaryButtonStyle()
                .disabled(model.isBusy(.handleRepeatedLinkRequests))
                .accessibilityIdentifier("deviceLinkCompromise.retry")
            }
            if let onOpenDevicesSettings {
                Button(L10n.string("Open Devices"), action: onOpenDevicesSettings)
                    .wnSecondaryButtonStyle()
                    .accessibilityIdentifier("deviceLinkCompromise.openDevices")
            }
            Button(L10n.string("Done")) { model.closeSheet() }
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("deviceLinkCompromise.done")
        }
    }
}

/// A device name field with MDK's limit: not blank, at most 64 bytes.
private struct DeviceLabelField: View {
    let title: String
    var prompt: String = L10n.string("Mac")
    @Binding var label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WNColor.textPrimary)

            TextField(title, text: $label, prompt: Text(prompt))
                .labelsHidden()
                .wnRoundedField()

            if label.utf8.count > DeviceLinkPresentation.maxLabelBytes {
                Text(L10n.string("That name is too long."))
                    .font(.caption)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// On the new device once linked: its own name, prefilled with what the roster says or "Mac".
private struct NameThisMacField: View {
    let model: DeviceLinkingViewModel
    @State private var label = ""

    var body: some View {
        let current = model.thisDevice?.label ?? ""
        HStack(alignment: .bottom, spacing: 8) {
            DeviceLabelField(title: L10n.string("Name This Mac"), label: $label)
            Button(L10n.string("Save")) {
                model.saveThisDeviceName(label)
            }
            .wnSecondaryButtonStyle()
            .disabled(!DeviceLinkPresentation.isValidLabel(label) || label == current)
        }
        .onAppear {
            // iOS names a device it approves "New Device"; that default is not a name to keep.
            label = current.isEmpty || current == "New Device" ? L10n.string("Mac") : current
        }
    }
}

private struct DeviceLinkPromptOptions: View {
    @Binding var label: String
    @Binding var addToAllChats: Bool
    @Binding var bringHistory: Bool
    var chatsClosedToLinkedDevices: UInt32 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DeviceLabelField(
                title: L10n.string("Device Name"),
                prompt: L10n.string("e.g. iPhone"),
                label: $label
            )
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    WNToggle(L10n.string("Add to all my chats"), isOn: $addToAllChats, presentation: .checkbox)
                    if addToAllChats && chatsClosedToLinkedDevices > 0 {
                        Text(
                            String(
                                format: L10n.string(
                                    "Chats that can’t add linked devices yet: %lld. Eligible chats turn on automatically once everyone updates White Noise."
                                ),
                                Int64(chatsClosedToLinkedDevices)
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                WNToggle(L10n.string("Bring chat history"), isOn: $bringHistory, presentation: .checkbox)
            }
        }
    }
}

private struct DeviceLinkPromptFooter: View {
    let model: DeviceLinkingViewModel
    let prompt: DeviceLinkPromptFfi
    let stage: DeviceLinkPromptApprovalStage
    let canLink: Bool
    let onLink: () -> Void

    var body: some View {
        let declineAction = DeviceLinkingViewModel.Action.decline(promptId: prompt.promptId)
        let mismatchAction = DeviceLinkingViewModel.Action.reportPromptMismatch(promptId: prompt.promptId)
        let linkAction = DeviceLinkingViewModel.Action.link(promptId: prompt.promptId)
        let rejectAction = DeviceLinkingViewModel.Action.reportUnrecognizedLink(promptId: prompt.promptId)
        let authAction = DeviceLinkingViewModel.Action.authenticatePrompt(promptId: prompt.promptId)
        let busyPreConfirm = model.isBusy(declineAction) || model.isBusy(rejectAction) || model.isBusy(authAction)
        let busyComparing = model.isBusy(declineAction) || model.isBusy(mismatchAction) || model.isBusy(linkAction)

        switch prompt.state {
        case .comparing:
            if stage == .verified {
                Button(L10n.string("Not Now")) {
                    Task { await model.decline(promptId: prompt.promptId) }
                }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                .disabled(busyComparing)
                Button(L10n.string("They Don’t Match")) {
                    Task { await model.reportPromptMismatch(promptId: prompt.promptId) }
                }
                .wnSecondaryButtonStyle()
                .disabled(busyComparing)
                Button(L10n.string("Link Device")) { onLink() }
                    .wnPrimaryButtonStyle()
                    .disabled(!canLink || busyComparing)
                    .accessibilityIdentifier("deviceLinkPrompt.linkDevice")
            } else {
                Button(L10n.string("Not Now")) {
                    Task { await model.decline(promptId: prompt.promptId) }
                }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                .disabled(busyPreConfirm)
            }
        case .preparing:
            Button(L10n.string("Not Now")) {
                Task { await model.decline(promptId: prompt.promptId) }
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)
            .disabled(busyPreConfirm)
        case .competingRequests, .rateLimited, .cannotLink, .updateNewDevice, .updateThisDevice, .tooManyDevices:
            Button(L10n.string("I didn’t start this"), role: .destructive) {
                Task { await model.reportUnrecognizedLinkRequest(promptId: prompt.promptId) }
            }
            .wnDestructiveButtonStyle()
            .disabled(model.isBusy(rejectAction) || model.isBusy(declineAction))
            Button(L10n.string("Not Now")) {
                Task { await model.decline(promptId: prompt.promptId) }
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)
            .disabled(model.isBusy(declineAction) || model.isBusy(rejectAction))
        case .linking:
            Button(L10n.string("Close")) { model.closePrompt(prompt.promptId) }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
        case .linked, .addedElsewhere, .ended:
            Button(L10n.string("Done")) { model.closePrompt(prompt.promptId) }
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Shared pieces

/// The seven emoji both screens show. Users compare the pictures; each one's English description is
/// for screen readers only, as MDK asks.
struct DeviceLinkCodeView: View {
    let code: [DeviceLinkEmojiFfi]

    var body: some View {
        // Four over three, the shape `whitenoise-ios` draws, so both screens read alike and the order
        // is easy to compare line by line.
        GroupBox {
            VStack(spacing: 16) {
                DeviceLinkCodeRow(items: Array(code.prefix(4)), offset: 0, total: code.count)
                if code.count > 4 {
                    DeviceLinkCodeRow(items: Array(code.dropFirst(4)), offset: 4, total: code.count)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Emoji to compare"))
    }
}

/// One line of the code: each emoji over MDK's description of it, which is also what VoiceOver says.
private struct DeviceLinkCodeRow: View {
    let items: [DeviceLinkEmojiFfi]
    let offset: Int
    let total: Int

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                VStack(spacing: 4) {
                    Text(verbatim: item.emoji)
                        .font(.system(size: 40))
                    Text(verbatim: item.description)
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                .frame(width: 68)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: item.description))
                .accessibilityValue(
                    Text(verbatim: String(format: L10n.string("%lld of %lld"), Int64(offset + index + 1), Int64(total)))
                )
            }
        }
    }
}

private struct DeviceLinkProgressRow: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
    }
}

/// The chrome every linking sheet shares: active profile context, optional request time, title,
/// explanation, content, an inline error, and a native macOS action footer.
private struct DeviceLinkSheetFrame<Content: View, Footer: View>: View {
    var profileName: String?
    var requestTime: String?
    let title: String
    let message: String
    let error: String?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    if (profileName?.isEmpty == false) || (requestTime?.isEmpty == false) {
                        HStack(spacing: 8) {
                            if let profileName, !profileName.isEmpty {
                                Label(profileName, systemImage: "person.crop.circle")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(WNColor.backgroundContentSecondary)
                            }
                            if let requestTime, !requestTime.isEmpty {
                                Label(requestTime, systemImage: "clock")
                                    .font(.caption)
                                    .foregroundStyle(WNColor.backgroundContentSecondary)
                            }
                        }
                    }
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(WNColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                content

                SettingsErrorView(error: error)
            }
            .padding(20)

            Divider()

            HStack {
                Spacer(minLength: 0)
                footer
            }
            .wnSheetFooterButtons()
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Previews

private let previewCode: [DeviceLinkEmojiFfi] = [
    ("🐶", "dog"), ("🔑", "key"), ("🌵", "cactus"), ("🚲", "bicycle"), ("🎸", "guitar"), ("🍋", "lemon"),
    ("⚓️", "anchor"),
].map { DeviceLinkEmojiFfi(emoji: $0.0, description: $0.1) }

#Preview("New device: comparing") {
    NewDeviceLinkSheet(
        model: .preview(
            snapshot: DeviceLinkSnapshotFfi(
                newDevice: .comparing(code: previewCode), prompts: [], moves: [], deviceGroupStalled: false)
        )
    )
}

#Preview("Link suggestion") {
    DeviceLinkSuggestionSheet(
        model: .preview(signIns: [
            UnrecognizedSignInFfi(
                slotIdHex: String(repeating: "a", count: 64), client: "whitenoise", appearedAt: 1_760_000_000,
                lastSeenAt: 1_763_000_000, beforeThisDevice: true, signedIn: true, state: .prompt,
                linkedBySlotIdHex: nil, previouslyLinkedHere: false, otherPqKey: false)
        ])
    )
}

#Preview("Add a new device") {
    AddNewDeviceSheet(model: .preview())
}

#Preview("Prompt: comparing") {
    DeviceLinkPromptSheet(
        model: .preview(
            snapshot: DeviceLinkSnapshotFfi(
                newDevice: nil,
                prompts: [
                    DeviceLinkPromptFfi(
                        promptId: "p1", slotIdHex: nil, requestedAt: 1_700_000_000,
                        state: .comparing(code: previewCode))
                ],
                moves: [],
                deviceGroupStalled: false
            )
        ),
        promptId: "p1",
        profileName: "Alice"
    )
}

#Preview("Prompt: initiator confirmation choices") {
    DeviceLinkInitiatorConfirmationChoices(
        isAuthenticating: false,
        isReporting: false,
        isDeclining: false,
        onConfirmWithMe: {},
        onDidNotStart: {},
        onSomeoneAsked: {}
    )
    .padding()
    .frame(width: 420)
}

#Preview("Compromise warning") {
    DeviceLinkCompromiseWarningSheet(
        model: .preview(
            compromiseItems: [
                CompromiseWarningItemFfi(
                    reason: .rejectedSignIn,
                    slotIdHex: String(repeating: "c", count: 64),
                    keyPackageRefHex: nil,
                    occurredAt: 1_700_000_000
                )
            ]
        ),
        profileName: "Alice",
        onOpenDevicesSettings: {}
    )
}
