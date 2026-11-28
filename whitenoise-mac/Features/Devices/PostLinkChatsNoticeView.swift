import SwiftUI

/// Dismissible sidebar notice shown on a newly linked Mac so a user who sees only a handful of
/// chats appear understands why older chats didn't sync yet.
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
    let onDismiss: () -> Void
    let onOpenDevicesSettings: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            WNCallout(
                title: L10n.string("Missing older chats?", locale: locale),
                message: L10n.string(
                    "Chats that support linked devices sync when “Add to all my chats” is on. Older chats may not appear until everyone updates White Noise and a chat admin turns it on.",
                    locale: locale
                ),
                intent: .primary
            )

            HStack(spacing: 6) {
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

#Preview("Post-link notice") {
    PostLinkChatsNoticeBannerContent(onDismiss: {}, onOpenDevicesSettings: {})
        .padding()
        .frame(width: 320)
}
