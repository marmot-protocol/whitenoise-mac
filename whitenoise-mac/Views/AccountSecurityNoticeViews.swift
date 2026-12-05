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
    let reviewableSignInCount: Int

    init(
        compromiseMessages: [String],
        isDeviceGroupStalled: Bool,
        isKeyPackageRefreshOverdue: Bool,
        reviewableSignInCount: Int = 0
    ) {
        self.compromiseMessages = compromiseMessages
        self.isDeviceGroupStalled = isDeviceGroupStalled
        self.isKeyPackageRefreshOverdue = isKeyPackageRefreshOverdue
        self.reviewableSignInCount = reviewableSignInCount
    }

    var hasWarnings: Bool {
        !compromiseMessages.isEmpty
            || isDeviceGroupStalled
            || isKeyPackageRefreshOverdue
            || reviewableSignInCount > 0
    }

    static func from(
        compromiseItems: [CompromiseWarningItemFfi],
        deviceGroupStalled: Bool,
        keyPackageRefreshOverdue: Bool,
        reviewableSignInCount: Int = 0
    ) -> Self {
        Self(
            compromiseMessages: compromiseItems.map { DeviceLinkPresentation.message(for: $0) },
            isDeviceGroupStalled: deviceGroupStalled,
            isKeyPackageRefreshOverdue: keyPackageRefreshOverdue,
            reviewableSignInCount: reviewableSignInCount
        )
    }
}

/// Compact persistent sidebar banner surfacing account security and device-sync warnings with a
/// direct Review route to Settings → Devices. Keeps the sidebar bounded so multiple compromise
/// records never crowd out the chat list; full records and repair actions live on Settings → Devices.
struct AccountDeviceWarningsBanner: View {
    let model: DeviceLinkingViewModel
    let onOpenDevicesSettings: () -> Void

    var body: some View {
        let summary = AccountDeviceWarningSummary.from(
            compromiseItems: model.compromiseItems,
            deviceGroupStalled: model.snapshot.deviceGroupStalled,
            keyPackageRefreshOverdue: model.keyPackageRefreshOverdue,
            reviewableSignInCount: model.reviewableSignIns.count
        )
        if summary.hasWarnings {
            AccountDeviceWarningsBannerContent(
                summary: summary,
                onReview: onOpenDevicesSettings
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

struct AccountDeviceWarningsBannerContent: View {
    @Environment(\.locale) private var locale
    let summary: AccountDeviceWarningSummary
    let onReview: () -> Void

    private var primaryIntent: WNCalloutIntent {
        if !summary.compromiseMessages.isEmpty { return .error }
        if summary.isDeviceGroupStalled || summary.isKeyPackageRefreshOverdue { return .warning }
        return .primary
    }

    private var primaryTitle: String {
        if !summary.compromiseMessages.isEmpty {
            return L10n.string("Someone Else May Have Your Private Key", locale: locale)
        }
        if summary.isDeviceGroupStalled {
            return L10n.string("This Mac Can’t Catch Up With Your Other Devices", locale: locale)
        }
        if summary.isKeyPackageRefreshOverdue {
            return L10n.string("Key Package Refresh Overdue", locale: locale)
        }
        if summary.reviewableSignInCount == 1 {
            return L10n.string("New sign-in to review", locale: locale)
        }
        return L10n.plural("%lld new sign-ins to review", Int64(summary.reviewableSignInCount), locale: locale)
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
        if summary.isKeyPackageRefreshOverdue {
            return L10n.string(
                "Your devices couldn’t sync this Mac’s new key package. After 30 days, people may not be able to add this Mac to chats.",
                locale: locale
            )
        }
        return L10n.string("Open Devices to check whether this was you.", locale: locale)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            WNCallout(
                title: primaryTitle,
                message: primaryMessage,
                intent: primaryIntent
            )
            .lineLimit(2)

            Button(L10n.string("Review", locale: locale), action: onReview)
                .wnSecondaryButtonStyle()
                .controlSize(.small)
                .accessibilityIdentifier("sidebar.securityWarning.review")
        }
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
    .padding()
    .frame(width: 320)
}
