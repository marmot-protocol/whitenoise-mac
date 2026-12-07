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
            // A row of the chat list: the box's own margin is the row's only vertical padding.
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
        // As the other sidebar notices: the action inside the box it acts on, the dismissal the ×
        // in its corner.
        WNSidebarCallout(
            title: DeviceLinkPresentation.postLinkNoticeTitle(for: progress, locale: locale),
            message: DeviceLinkPresentation.postLinkNoticeMessage(for: progress, locale: locale),
            intent: .primary,
            systemImage: "laptopcomputer.and.iphone",
            showsProgress: (progress?.remaining ?? 0) > 0,
            action: WNCalloutAction(
                title: L10n.string("Open Devices", locale: locale),
                accessibilityIdentifier: "sidebar.postLinkNotice.devices",
                perform: onOpenDevicesSettings
            ),
            dismiss: WNCalloutAction(
                title: L10n.string("Got It", locale: locale),
                accessibilityIdentifier: "sidebar.postLinkNotice.dismiss",
                perform: onDismiss
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.postLinkNotice")
    }
}

#Preview("Post-link notice (generic)") {
    PostLinkChatsNoticeBannerContent(onDismiss: {}, onOpenDevicesSettings: {})
        .padding(.horizontal, 10)
        .environment(\.wnCalloutPlacement, .sidebarRow)
        .frame(width: 300)
}

#Preview("Post-link notice (syncing with closed chats)") {
    PostLinkChatsNoticeBannerContent(
        progress: LinkChatProgressFfi(slotIdHex: "a", onNewDevice: true, total: 6, remaining: 4, closed: 14),
        onDismiss: {},
        onOpenDevicesSettings: {}
    )
    .padding(.horizontal, 10)
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}

#Preview("Post-link notice (synced with closed chats)") {
    PostLinkChatsNoticeBannerContent(
        progress: LinkChatProgressFfi(slotIdHex: "a", onNewDevice: true, total: 2, remaining: 0, closed: 14),
        onDismiss: {},
        onOpenDevicesSettings: {}
    )
    .padding(.horizontal, 10)
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}
