import MarmotKit
import SwiftUI

/// The detail pane with no conversation in it.
///
/// Which of the three things it has to say is decided here rather than in the rail,
/// because the rail cannot say the useful one: an account with no chats at all has
/// nothing to select, so "No Chat Selected" would be pointing at an empty list. In that
/// case the invitation to start one takes this pane — the widest, most legible space
/// in the window — and `ChatListDrawerView` leaves its own copy of the notice off so
/// the window carries the message once instead of twice. While the list has not been read, the rail
/// says so and this pane claims nothing about it.
struct EmptyDetailView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    let chatListModel: ChatListViewModel?
    var deviceLinking: DeviceLinkingViewModel? = nil
    var onOpenDevicesSettings: () -> Void = {}

    var body: some View {
        Group {
            // "No Chat Selected" stays text only, as Mail's "No Message Selected" (M-25). Only an
            // account with nothing to select gets the full empty state and its one action.
            if workspace.accounts.isEmpty {
                ContentUnavailableView {
                    Text(L10n.string("No Profiles", locale: locale))
                }
            } else if chatListModel?.hasNoChats == true, let linkedEmptyState = deviceLinking?.linkedEmptyState {
                let progress =
                    linkedEmptyState == .syncingOrWaiting ? deviceLinking?.newDeviceChatProgress : nil
                ContentUnavailableView {
                    Label(
                        linkedEmptyState == .addToAllChatsDisabled
                            ? L10n.string("No chats on this Mac yet", locale: locale)
                            : progress.map {
                                $0.remaining > 0
                                    ? L10n.string("Syncing chats…", locale: locale)
                                    : ($0.closed > 0
                                        ? DeviceLinkPresentation.newDeviceProgressSummary(for: $0, locale: locale)
                                        : L10n.string("No synced chats yet", locale: locale))
                            } ?? L10n.string("No synced chats yet", locale: locale),
                        systemImage: "laptopcomputer.and.iphone"
                    )
                } description: {
                    Text(
                        linkedEmptyState == .addToAllChatsDisabled
                            ? L10n.string(
                                "“Add to all my chats” is turned off for this Mac. Turn it on in Devices settings to bring over eligible chats, or start a new chat here.",
                                locale: locale
                            )
                            : progress.map {
                                DeviceLinkPresentation.postLinkNoticeMessage(for: $0, locale: locale)
                            }
                                ?? L10n.string(
                                    "Chats that support linked devices arrive here from your other devices while automatic syncing is on. Older chats turn on automatically once everyone in them updates White Noise.",
                                    locale: locale
                                )
                    )
                } actions: {
                    HStack(spacing: 8) {
                        Button(L10n.string("Open Devices Settings", locale: locale), action: onOpenDevicesSettings)
                            .wnSecondaryButtonStyle()
                        Button {
                            workspace.showNewChat()
                        } label: {
                            Label(L10n.string("New chat", locale: locale), systemImage: "square.and.pencil")
                        }
                        .wnPrimaryButtonStyle()
                        .disabled(workspace.isNewChatComposerVisible)
                    }
                }
            } else if chatListModel?.hasNoChats == true {
                NoChatsDetailState(offersNewChat: !workspace.isNewChatComposerVisible) {
                    workspace.showNewChat()
                }
            } else {
                ContentUnavailableView {
                    Text(L10n.string("No Chat Selected", locale: locale))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

}

/// The detail pane for an account with no chats at all: the full Apple empty state, with a
/// large prominent New Chat pill when the pane is allowed to offer it.
private struct NoChatsDetailState: View {
    @Environment(\.locale) private var locale
    let offersNewChat: Bool
    let onNewChat: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(L10n.string("No Chats", locale: locale), systemImage: "bubble.left.and.bubble.right")
        } description: {
            Text(L10n.string("Start a new chat to send a message.", locale: locale))
        } actions: {
            if offersNewChat {
                NewChatPillButton(action: onNewChat)
            }
        }
    }
}

/// The empty state's one action: the largest prominent capsule the platform draws, in the app's
/// monochrome ink. Liquid Glass on macOS 26; the existing prominent capsule on macOS 15.6.
///
/// In a window that is not key it draws as neutral glass with the primary label, the way Apple's
/// default button stops being filled in an inactive window; tinted ink glass would otherwise fade
/// to a light grey capsule under the forced light label.
private struct NewChatPillButton: View {
    @Environment(\.locale) private var locale
    @Environment(\.appearsActive) private var appearsActive
    let action: () -> Void

    var body: some View {
        let title = L10n.string("New Chat", locale: locale)

        // `.extraLarge` resolves to `.large` on the Mac, so `.large` is the largest pill. The
        // size and shape wrap the style so the tier's own environment reads see them.
        Group {
            if #available(macOS 26, *) {
                if appearsActive {
                    Button(action: action) {
                        // Named, as the sent bubble's text is: the ink glass is `fillPrimary`, so
                        // its content is the `fill` family's pairing token in both appearances.
                        Label(title, systemImage: "plus.bubble")
                            .foregroundStyle(WNColor.fillContentPrimary)
                    }
                    .buttonBorderShape(.capsule)
                    .tint(WNColor.fillPrimary)
                    .buttonStyle(.glassProminent)
                } else {
                    Button(action: action) {
                        // M-103: an inactive window's default button is neutral with dark text,
                        // as Apple's are; the glass style alone dims the label to grey.
                        Label(title, systemImage: "plus.bubble")
                            .foregroundStyle(.primary)
                    }
                    .buttonBorderShape(.capsule)
                    .buttonStyle(.glass)
                }
            } else {
                Button(action: action) {
                    Label(title, systemImage: "plus.bubble")
                }
                .wnPrimaryButtonStyle()
            }
        }
        .controlSize(.large)
        .wnButtonShape(.capsule)
    }
}

#Preview("Empty detail") {
    EmptyDetailView(chatListModel: nil)
        .environment(WorkspaceState.preview())
        .environment(SessionState())
        .frame(width: 480, height: 360)
}

#Preview("No chats, New Chat offered") {
    NoChatsDetailState(offersNewChat: true) {}
        .frame(width: 480, height: 360)
}

#Preview("No chats, sidebar busy") {
    NoChatsDetailState(offersNewChat: false) {}
        .frame(width: 480, height: 360)
}

#Preview("New Chat pill") {
    NewChatPillButton {}
        .padding()
}
