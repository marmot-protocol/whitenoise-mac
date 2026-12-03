import MarmotKit
import SwiftUI

/// Summarizes persistent account-level security and device-group warnings from
/// `DeviceLinkingViewModel` so they remain reachable in the main window sidebar rather than only
/// inside Settings → Devices (E07, #1112).
///
/// Presenting these notices never acknowledges or dismisses them; dismissal stays an explicit user
/// action on the Devices page.
nonisolated struct AccountDeviceWarningSummary: Equatable, Sendable {
    let compromiseMessages: [String]
    let isDeviceGroupStalled: Bool
    let isKeyPackageRefreshOverdue: Bool

    var hasWarnings: Bool {
        !compromiseMessages.isEmpty || isDeviceGroupStalled || isKeyPackageRefreshOverdue
    }

    static func from(
        compromiseItems: [CompromiseWarningItemFfi],
        deviceGroupStalled: Bool,
        keyPackageRefreshOverdue: Bool
    ) -> Self {
        Self(
            compromiseMessages: compromiseItems.map { DeviceLinkPresentation.message(for: $0) },
            isDeviceGroupStalled: deviceGroupStalled,
            isKeyPackageRefreshOverdue: keyPackageRefreshOverdue
        )
    }
}

/// Compact persistent sidebar banner surfacing account security and device-sync warnings with a
/// direct Review route to Settings → Devices. Keeps the sidebar bounded so multiple compromise
/// records never crowd out the chat list; full records and repair actions live on Settings → Devices.
struct AccountDeviceWarningsBanner: View {
    let model: DeviceLinkingViewModel
    let onOpenDevicesSettings: () -> Void

    /// Whether the banner has anything to show, so a list can leave its row out instead of holding
    /// an empty one.
    static func hasWarnings(_ model: DeviceLinkingViewModel) -> Bool {
        summary(for: model).hasWarnings
    }

    private static func summary(for model: DeviceLinkingViewModel) -> AccountDeviceWarningSummary {
        AccountDeviceWarningSummary.from(
            compromiseItems: model.compromiseItems,
            deviceGroupStalled: model.snapshot.deviceGroupStalled,
            keyPackageRefreshOverdue: model.keyPackageRefreshOverdue
        )
    }

    var body: some View {
        let summary = Self.summary(for: model)
        if summary.hasWarnings {
            AccountDeviceWarningsBannerContent(
                summary: summary,
                onReview: onOpenDevicesSettings
            )
            // A row of the chat list: the box's own margin is the row's only vertical padding.
        }
    }
}

struct AccountDeviceWarningsBannerContent: View {
    @Environment(\.locale) private var locale
    let summary: AccountDeviceWarningSummary
    let onReview: () -> Void

    /// Monochrome (M-22) except the one case that is a real security alarm: a key that may be in
    /// someone else's hands keeps the error treatment.
    private var primaryIntent: WNCalloutIntent {
        summary.compromiseMessages.isEmpty ? .primary : .error
    }

    private var primaryGlyph: String? {
        summary.compromiseMessages.isEmpty ? "exclamationmark.triangle" : nil
    }

    private var primaryTitle: String {
        if !summary.compromiseMessages.isEmpty {
            return L10n.string("Someone Else May Have Your Private Key", locale: locale)
        }
        if summary.isDeviceGroupStalled {
            // Short enough for one line in the 300 pt column; the body explains.
            return L10n.string("Devices Out of Sync", locale: locale)
        }
        return L10n.string("Key Package Refresh Overdue", locale: locale)
    }

    private var primaryMessage: String {
        if let first = summary.compromiseMessages.first {
            return first
        }
        if summary.isDeviceGroupStalled {
            return L10n.string(
                "Reset this Mac’s copy of your device list, then link it again. Your chats and messages stay on this Mac.",
                locale: locale
            )
        }
        return L10n.string(
            "Your devices couldn’t sync this Mac’s new key package. After 30 days, people may not be able to add this Mac to chats.",
            locale: locale
        )
    }

    var body: some View {
        // The detail wraps in full: its last sentence ("Your chats and messages stay on this Mac")
        // is the reassurance, and a line cap cut it off. The action sits inside the notice it acts on;
        // there is no dismissal here, since presenting these never acknowledges them (Devices does).
        WNCallout(
            title: primaryTitle,
            message: primaryMessage,
            intent: primaryIntent,
            systemImage: primaryGlyph,
            action: WNCalloutAction(
                // Names where it goes: the action opens Settings → Devices.
                title: L10n.string("Open Devices", locale: locale),
                accessibilityIdentifier: "sidebar.securityWarning.review",
                perform: onReview
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.securityWarning")
    }
}

#Preview("Security warnings") {
    VStack(spacing: 12) {
        AccountDeviceWarningsBannerContent(
            summary: AccountDeviceWarningSummary(
                compromiseMessages: ["An unrecognized sign-in appeared on another device."],
                isDeviceGroupStalled: false,
                isKeyPackageRefreshOverdue: false
            ),
            onReview: {}
        )
        AccountDeviceWarningsBannerContent(
            summary: AccountDeviceWarningSummary(
                compromiseMessages: [],
                isDeviceGroupStalled: true,
                isKeyPackageRefreshOverdue: true
            ),
            onReview: {}
        )
    }
    .padding(.horizontal, 10)
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}
