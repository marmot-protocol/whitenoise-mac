//
//  ChatInfoNavigationStack.swift
//  whitenoise-mac
//
//  The chat info inspector's hierarchy (N07): chat info at the root, and a person's profile page
//  pushed on top of it, so going back lands on chat info where it was left. A profile opened
//  without chat info (a message's sender, an invite's inviter) is the root itself and closes.
//

import SwiftUI

/// Switches the inspector between chat info and a person's profile from the workspace's existing
/// inspector state, which stays the only source of truth: the profile is pushed exactly when chat
/// info is open with a contact over it. The toolbar's back chevron (M-161) and the page's Escape
/// close the contact.
///
/// The push happens in place, inside the inspector column. A `NavigationStack` here would hand its
/// destination to the window's split view, which then replaced the whole conversation with the
/// profile. Chat info stays mounted underneath, so its scroll position survives the round trip,
/// and the profile slides in over it from the trailing edge (a cross-fade with Reduce Motion). The
/// page draws no back button or title of its own: the toolbar row carries them.
struct ChatInfoNavigationStack<ChatInfo: View, Contact: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The contact whose profile is open, if any. Read live, so the pushed page follows the
    /// owner's contact as it resolves or is relabelled.
    let contact: () -> NewChatRecipient?
    /// Whether chat info itself is open, which makes it the root and the profile a push.
    let showsChatInfo: Bool
    /// Chat info shows a page with controls resting at the top of its safe area (Shared Media's
    /// picker), so its fade ends there instead of reaching into the page.
    var chatInfoRestsAtTop = false
    @ViewBuilder let chatInfo: () -> ChatInfo
    /// The profile view; the flag is true when it was pushed over chat info.
    @ViewBuilder let contactDetails: (NewChatRecipient, Bool) -> Contact

    /// The profile last shown on top, so it stays drawn while going back slides it away.
    @State private var lastPushedContact: NewChatRecipient?

    var body: some View {
        let currentContact = contact()
        let isPushed = showsChatInfo && currentContact != nil
        ZStack {
            if showsChatInfo {
                // Faded out rather than covered: the inspector's backdrop is translucent, so no
                // fill drawn behind the profile hides the rows underneath.
                chatInfo()
                    .mask { InspectorTopFadeMask(ramp: chatInfoRestsAtTop ? 0 : 24) }
                    .opacity(isPushed ? 0 : 1)
                    .allowsHitTesting(!isPushed)
                    .accessibilityHidden(isPushed)
                    // Out of the key loop too, so Tab never lands on a control nobody can see.
                    .disabled(isPushed)
                    // Still mounted, so its work that only makes sense on screen holds off.
                    .environment(\.isCoveredByPushedProfile, isPushed)
                if isPushed {
                    ChatInfoPushedContact(contact: contact, popping: lastPushedContact, content: contactDetails)
                        .mask { InspectorTopFadeMask(ramp: 24) }
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                        .zIndex(1)
                }
            } else if let currentContact {
                contactDetails(currentContact, false)
                    .mask { InspectorTopFadeMask(ramp: 24) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Clips the sliding profile to the column's sides, and fades rows out as they scroll up
        // under the window toolbar. The toolbar's glass belongs to the conversation, so the
        // system's scroll-edge effect never reaches the inspector; a plain clip stopped rows in
        // a hard line instead.
        .mask { Rectangle().ignoresSafeArea() }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.3), value: isPushed)
        .onChange(of: currentContact, initial: true) { _, newContact in
            if let newContact { lastPushedContact = newContact }
        }
    }
}

extension EnvironmentValues {
    /// True for chat info while a member's profile is pushed over it: the page stays mounted to
    /// keep its scroll position, but is not on screen.
    @Entry var isCoveredByPushedProfile = false
}

/// Opaque below the top safe area and fading to clear across it, so content scrolled under the
/// toolbar band dissolves rather than meeting the glass in a hard edge.
private struct InspectorTopFadeMask: View {
    /// How far below the top safe area the fade reaches.
    let ramp: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let band = proxy.safeAreaInsets.top
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: band * 0.7 / max(band + ramp, 1)),
                        .init(color: .black, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: band + ramp)
                Rectangle()
            }
            .ignoresSafeArea()
        }
    }
}

/// The profile pushed over chat info. Its own body reads the owner's contact, so the page
/// redraws whenever that contact changes; the last one shown stands in only while going back
/// slides the page away after the contact is cleared.
private struct ChatInfoPushedContact<Content: View>: View {
    let contact: () -> NewChatRecipient?
    let popping: NewChatRecipient?
    @ViewBuilder let content: (NewChatRecipient, Bool) -> Content

    var body: some View {
        if let shown = contact() ?? popping {
            content(shown, true)
        }
    }
}

#if DEBUG
    private let previewContact = NewChatRecipient(
        sourceQuery: "alice",
        memberRef: "npub1alice",
        accountIdHex: "a1ce",
        npub: "npub1alice",
        displayName: "Alice",
        pictureURL: nil
    )

    #Preview("Chat info with a member pushed") {
        ChatInfoNavigationStack(
            contact: { previewContact },
            showsChatInfo: true,
            chatInfo: { Form { Text(verbatim: "Chat info") }.formStyle(.grouped) },
            contactDetails: { contact, _ in
                Form { Text(verbatim: contact.displayName ?? "") }.formStyle(.grouped)
            }
        )
        .frame(width: 300, height: 400)
    }

    #Preview("Pushed profile, popping") {
        ChatInfoPushedContact(
            contact: { nil },
            popping: previewContact,
            content: { contact, _ in Form { Text(verbatim: contact.displayName ?? "") }.formStyle(.grouped) }
        )
    }
#endif
