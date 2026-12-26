import SwiftUI

struct GroupDetailsPane: View {
    let chat: ChatItem
    let conversationModel: ConversationViewModel
    let attachmentModel: AttachmentViewModel
    let safetyModel: GroupSafetyViewModel
    let disbandModel: GroupDisbandViewModel
    let accountDevicesModel: GroupAccountDevicesViewModel
    let blockedUsersModel: BlockedUsersViewModel
    /// Shared Media is pushed over Chat Info inside the inspector; the toolbar's back chevron and
    /// the page's Escape return here.
    @Binding var isSharedMediaLibraryPresented: Bool
    let libraryEscapeAction: (() -> Void)?
    let viewerOrigin: SharedMediaViewerPresentation.Origin?
    let allowsEntryFocus: Bool
    @Binding var sharedMediaCategory: SharedMediaLibraryCategory
    let onOpenSharedMediaViewer: (SharedMediaViewerPresentation) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isPushed = isSharedMediaLibraryPresented
        ZStack {
            // Kept mounted under the page so its scroll position survives the round trip; out of
            // sight, hit testing and the key loop meanwhile.
            GroupDetailsSheet(
                chat: chat,
                conversationModel: conversationModel,
                attachmentModel: attachmentModel,
                safetyModel: safetyModel,
                disbandModel: disbandModel,
                accountDevicesModel: accountDevicesModel,
                blockedUsersModel: blockedUsersModel,
                isSharedMediaLibraryPresented: isPushed,
                onOpenSharedMediaLibrary: { isSharedMediaLibraryPresented = true },
                onOpenSharedMediaViewer: onOpenSharedMediaViewer
            )
            .opacity(isPushed ? 0 : 1)
            .allowsHitTesting(!isPushed)
            .accessibilityHidden(isPushed)
            .disabled(isPushed)

            if isPushed {
                SharedMediaLibraryView(
                    model: attachmentModel,
                    category: $sharedMediaCategory,
                    onEscape: libraryEscapeAction,
                    viewerOrigin: viewerOrigin,
                    allowsEntryFocus: allowsEntryFocus,
                    onOpenMedia: onOpenSharedMediaViewer
                )
                .disabled(viewerOrigin != nil)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Clips the sliding page to the column's sides, not the band under the toolbar.
        .mask { Rectangle().ignoresSafeArea() }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.3), value: isPushed)
        .accessibilityIdentifier("group.details.pane")
    }
}
