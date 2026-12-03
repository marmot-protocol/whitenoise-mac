import MarmotKit
import SwiftUI

/// Dismissible sidebar notice shown on a newly linked Mac so a user who sees only a handful of
/// chats appear understands why older chats didn't sync yet — and shows live sync + closed counts
/// from MDK's `LinkChatProgressFfi` whenever the approving device has sent an inventory.
///
/// Shown only while the account has at least one chat on screen; when no chats have arrived yet,
/// `EmptyDetailView` carries the explanation once in the wider detail pane instead.
struct PostLinkChatsNoticeBanner: View {
    @Environment(\.locale) private var locale
    let model: DeviceLinkingViewModel
    let onOpenDevicesSettings: () -> Void

    var body: some View {
        if model.showsPostLinkChatsNotice {
            PostLinkChatsNoticeBannerContent(
                progress: model.newDeviceChatProgress,
                onDismiss: { model.dismissPostLinkChatsNotice() },
                onOpenDevicesSettings: onOpenDevicesSettings
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .environment(\.locale, locale)
        }
    }
}

struct PostLinkChatsNoticeBannerContent: View {
    @Environment(\.locale) private var locale
    var progress: LinkChatProgressFfi? = nil
    let onDismiss: () -> Void
    let onOpenDevicesSettings: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            WNCallout(
                title: DeviceLinkPresentation.postLinkNoticeTitle(for: progress, locale: locale),
                message: DeviceLinkPresentation.postLinkNoticeMessage(for: progress, locale: locale),
                intent: .primary
            )

            HStack(spacing: 6) {
                if let progress, progress.remaining > 0 {
                    ProgressView()
                        .controlSize(.small)
                    Spacer(minLength: 0)
                }

                Button(L10n.string("Got It", locale: locale), action: onDismiss)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                    .accessibilityIdentifier("sidebar.postLinkNotice.dismiss")

                Button(L10n.string("Devices…", locale: locale), action: onOpenDevicesSettings)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                    .accessibilityIdentifier("sidebar.postLinkNotice.devices")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.postLinkNotice")
    }
}

#Preview("Post-link notice (generic)") {
    PostLinkChatsNoticeBannerContent(onDismiss: {}, onOpenDevicesSettings: {})
        .padding()
        .frame(width: 320)
}

#Preview("Post-link notice (syncing with closed chats)") {
    PostLinkChatsNoticeBannerContent(
        progress: LinkChatProgressFfi(slotIdHex: "a", onNewDevice: true, total: 6, remaining: 4, closed: 14),
        onDismiss: {},
        onOpenDevicesSettings: {}
    )
    .padding()
    .frame(width: 320)
}

#Preview("Post-link notice (synced with closed chats)") {
    PostLinkChatsNoticeBannerContent(
        progress: LinkChatProgressFfi(slotIdHex: "a", onNewDevice: true, total: 2, remaining: 0, closed: 14),
        onDismiss: {},
        onOpenDevicesSettings: {}
    )
    .padding()
    .frame(width: 320)
}
