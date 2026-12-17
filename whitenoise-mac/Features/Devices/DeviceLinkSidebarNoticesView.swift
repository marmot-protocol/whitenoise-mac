import MarmotKit
import SwiftUI

/// Non-intrusive sidebar notices for incoming device-link requests (active profile and other
/// signed-in profiles), consolidated repeated-request compromise warnings, and 72-hour newly linked
/// device notices (#1090, #1091).
///
/// Incoming link requests never open modal sheets or switch profiles on their own; every action
/// requires an explicit click here or in Settings → Devices.
struct DeviceLinkSidebarNoticesView: View {
    @Environment(\.locale) private var locale
    let model: DeviceLinkingViewModel?
    var otherProfileRequests: [ProfileLinkRequestsMonitor.Request] = []
    var onReviewOtherProfile: (ProfileLinkRequestsMonitor.Request) -> Void = { _ in }
    var onOpenDevicesSettings: () -> Void = {}

    /// Whether any notice row is currently active, so `SidebarAccountNoticeRows` omits the list
    /// row entirely when there is nothing to show.
    static func hasNotices(
        model: DeviceLinkingViewModel?,
        otherProfileRequests: [ProfileLinkRequestsMonitor.Request]
    ) -> Bool {
        let showsRepeated = model?.hasRepeatedLinkRequestsWithinHour == true
        let hasIncoming = !showsRepeated && model?.firstAttentionPrompt != nil
        let hasRecentlyLinked = model?.recentlyLinkedDevices.isEmpty == false
        return showsRepeated || hasIncoming || !otherProfileRequests.isEmpty || hasRecentlyLinked
    }

    var body: some View {
        let showsRepeated = model?.hasRepeatedLinkRequestsWithinHour == true
        let incomingPrompt = showsRepeated ? nil : model?.firstAttentionPrompt
        let repeatedOthers = otherProfileRequests.filter(\.hasRepeatedRequests)
        let ordinaryOthers = otherProfileRequests.filter { !$0.hasRepeatedRequests }
        let recentlyLinked = model?.recentlyLinkedDevices ?? []
        let hasAny =
            showsRepeated || incomingPrompt != nil || !otherProfileRequests.isEmpty || !recentlyLinked.isEmpty

        if hasAny {
            VStack(spacing: 0) {
                if showsRepeated, let model {
                    DeviceLinkRepeatedRequestsNoticeContent(
                        isBusy: model.isBusy(.handleRepeatedLinkRequests),
                        onReportUnrecognized: {
                            Task { await model.handleRepeatedLinkRequests() }
                        },
                        onDismissAsMine: {
                            model.dismissRepeatedLinkRequests()
                        }
                    )
                } else if let prompt = incomingPrompt, let model {
                    DeviceLinkIncomingNoticeContent(
                        message: DeviceLinkPresentation.message(for: prompt.state, now: model.currentTime()),
                        onReview: { model.showPrompt(prompt.promptId) }
                    )
                }

                if let repeatedOther = repeatedOthers.first {
                    DeviceLinkOtherProfileNoticeContent(
                        requests: repeatedOthers,
                        onReview: { onReviewOtherProfile(repeatedOther) }
                    )
                }

                if let ordinaryOther = ordinaryOthers.first {
                    DeviceLinkOtherProfileNoticeContent(
                        requests: ordinaryOthers,
                        onReview: { onReviewOtherProfile(ordinaryOther) }
                    )
                }

                if !recentlyLinked.isEmpty {
                    DeviceLinkRecentlyLinkedNoticeContent(
                        devices: recentlyLinked,
                        // Opening Devices answers the notice, even when the page is already up
                        // in the Settings window and so does not reappear to retire it itself.
                        onOpenDevicesSettings: {
                            model?.dismissRecentlyLinkedDevices()
                            onOpenDevicesSettings()
                        },
                        onDismiss: { model?.dismissRecentlyLinkedDevices() }
                    )
                }
            }
            .environment(\.locale, locale)
        }
    }
}

struct DeviceLinkRepeatedRequestsNoticeContent: View {
    @Environment(\.locale) private var locale
    var isBusy = false
    let onReportUnrecognized: () -> Void
    var onDismissAsMine: (() -> Void)?

    var body: some View {
        WNSidebarCallout(
            title: L10n.string("Repeated link requests: someone may have your key", locale: locale),
            message: L10n.string(
                "Decline any requests you didn’t start and review your account security.",
                locale: locale
            ),
            intent: .error,
            systemImage: WNCalloutIntent.error.systemImage,
            action: WNCalloutAction(
                title: L10n.string("I didn’t start this", locale: locale),
                isDisabled: isBusy,
                accessibilityIdentifier: "sidebar.deviceLink.repeatedRequests.action",
                perform: onReportUnrecognized
            ),
            dismiss: onDismissAsMine.map { dismiss in
                WNCalloutAction(
                    title: L10n.string("It was me", locale: locale),
                    isDisabled: isBusy,
                    accessibilityIdentifier: "sidebar.deviceLink.repeatedRequests.dismiss",
                    perform: dismiss
                )
            }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.deviceLink.repeatedRequests")
    }
}

struct DeviceLinkIncomingNoticeContent: View {
    @Environment(\.locale) private var locale
    let message: String
    let onReview: () -> Void

    var body: some View {
        WNSidebarCallout(
            title: L10n.string("Link a New Device?", locale: locale),
            message: message,
            intent: .primary,
            systemImage: "laptopcomputer.and.iphone",
            action: WNCalloutAction(
                title: L10n.string("Review", locale: locale),
                accessibilityIdentifier: "sidebar.deviceLink.incomingRequest.review",
                perform: onReview
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.deviceLink.incomingRequest")
    }
}

struct DeviceLinkOtherProfileNoticeContent: View {
    @Environment(\.locale) private var locale
    let requests: [ProfileLinkRequestsMonitor.Request]
    let onReview: () -> Void

    var body: some View {
        let repeatedProfile = requests.first(where: \.hasRepeatedRequests)
        Group {
            if let repeatedProfile {
                WNSidebarCallout(
                    title: L10n.string("Repeated link requests: someone may have your key", locale: locale),
                    message: ProfileLinkRequestsPresentation.repeatedMessage(
                        profileName: repeatedProfile.profileName,
                        locale: locale
                    ),
                    intent: .error,
                    systemImage: WNCalloutIntent.error.systemImage,
                    action: WNCalloutAction(
                        title: L10n.string("I didn’t start this", locale: locale),
                        accessibilityIdentifier: "sidebar.deviceLink.otherProfileRequest.review",
                        perform: onReview
                    )
                )
            } else {
                WNSidebarCallout(
                    title: L10n.string("Link a New Device?", locale: locale),
                    message: ProfileLinkRequestsPresentation.consolidatedMessage(for: requests, locale: locale),
                    intent: .primary,
                    systemImage: "laptopcomputer.and.iphone",
                    action: WNCalloutAction(
                        title: L10n.string("Review", locale: locale),
                        accessibilityIdentifier: "sidebar.deviceLink.otherProfileRequest.review",
                        perform: onReview
                    )
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.deviceLink.otherProfileRequest")
    }
}

struct DeviceLinkRecentlyLinkedNoticeContent: View {
    @Environment(\.locale) private var locale
    let devices: [LinkedDeviceFfi]
    let onOpenDevicesSettings: () -> Void
    var onDismiss: (() -> Void)?

    var body: some View {
        WNSidebarCallout(
            title: DeviceLinkPresentation.recentlyLinkedDevicesTitle(for: devices, locale: locale),
            message: L10n.string("If you didn’t link this device, remove it in Devices.", locale: locale),
            intent: .primary,
            systemImage: "laptopcomputer.and.iphone",
            action: WNCalloutAction(
                title: L10n.string("Open Devices", locale: locale),
                accessibilityIdentifier: "sidebar.deviceLink.recentlyLinked.devices",
                perform: onOpenDevicesSettings
            ),
            dismiss: onDismiss.map { dismiss in
                WNCalloutAction(
                    title: L10n.string("Dismiss", locale: locale),
                    accessibilityIdentifier: "sidebar.deviceLink.recentlyLinked.dismiss",
                    perform: dismiss
                )
            }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.deviceLink.recentlyLinked")
    }
}

#Preview("Device link sidebar notices container") {
    DeviceLinkSidebarNoticesView(
        model: .preview(
            snapshot: DeviceLinkSnapshotFfi(
                newDevice: nil,
                prompts: [
                    DeviceLinkPromptFfi(
                        promptId: "p1",
                        slotIdHex: nil,
                        requestedAt: UInt64(Date().timeIntervalSince1970),
                        state: .preparing
                    )
                ],
                moves: [],
                deviceGroupStalled: false
            ),
            devices: [
                LinkedDeviceFfi(
                    slotIdHex: String(repeating: "b", count: 64),
                    isThisDevice: false,
                    label: "iPhone",
                    client: "whitenoise",
                    platform: "iOS",
                    linkedAt: UInt64(Date().timeIntervalSince1970),
                    linkedBySlotIdHex: String(repeating: "a", count: 64),
                    status: .active,
                    addToAllChats: true,
                    bringHistory: true,
                    keepWhileInactive: false,
                    lastActiveAt: nil,
                    inactive: false,
                    removalPending: false
                )
            ]
        ),
        otherProfileRequests: [ProfileLinkRequestsMonitor.Request(accountIdHex: "b", profileName: "Work")],
        onReviewOtherProfile: { _ in },
        onOpenDevicesSettings: {}
    )
    .padding(.horizontal, 10)
    .frame(width: 300)
}

#Preview("Device link sidebar notice variants") {
    VStack(spacing: 0) {
        DeviceLinkIncomingNoticeContent(
            message: "A device signed in to your profile is asking to be linked.",
            onReview: {}
        )
        DeviceLinkRepeatedRequestsNoticeContent(onReportUnrecognized: {}, onDismissAsMine: {})
        DeviceLinkOtherProfileNoticeContent(
            requests: [ProfileLinkRequestsMonitor.Request(accountIdHex: "b", profileName: "Work")],
            onReview: {}
        )
        DeviceLinkRecentlyLinkedNoticeContent(
            devices: [
                LinkedDeviceFfi(
                    slotIdHex: String(repeating: "b", count: 64),
                    isThisDevice: false,
                    label: "iPhone",
                    client: "whitenoise",
                    platform: "iOS",
                    linkedAt: UInt64(Date().timeIntervalSince1970),
                    linkedBySlotIdHex: String(repeating: "a", count: 64),
                    status: .active,
                    addToAllChats: true,
                    bringHistory: true,
                    keepWhileInactive: false,
                    lastActiveAt: nil,
                    inactive: false,
                    removalPending: false
                )
            ],
            onOpenDevicesSettings: {}
        )
    }
    .padding(.horizontal, 10)
    .frame(width: 300)
}
