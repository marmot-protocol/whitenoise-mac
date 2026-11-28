//
//  ChatInfoNavigationStack.swift
//  whitenoise-mac
//
//  The chat info inspector's hierarchy (N07): chat info at the root, and a member's profile
//  pushed on top of it, so going back lands on chat info where it was left. A profile opened
//  without chat info (a message's sender, an invite's inviter) is the root itself and closes.
//

import SwiftUI

/// The one destination chat info pushes. It names no person: the profile on top always shows
/// the workspace's current contact, so relabelling or resolving that contact never re-pushes.
enum ChatInfoDestination: Hashable {
    case contact
}

/// Drives a `NavigationStack` from the workspace's existing inspector state, which stays the
/// only source of truth: the path is `[.contact]` exactly when chat info is open with a contact
/// over it, and popping it only asks the owner to close the contact.
///
/// The stack supplies the hierarchy and its transition; the panes keep their own header. A
/// nested stack's back button belongs to the window toolbar, and this inspector sits under the
/// conversation's toolbar, whose leading slot holds the chat title, so the system button is
/// hidden rather than left to land beside the title.
struct ChatInfoNavigationStack<ChatInfo: View, Contact: View>: View {
    /// The contact whose profile is open, if any. Read live, so the pushed page follows the
    /// owner's contact as it resolves or is relabelled.
    let contact: () -> NewChatRecipient?
    /// Whether chat info itself is open, which makes it the root and the profile a push.
    let showsChatInfo: Bool
    /// Back from a pushed profile, by any route the stack offers.
    let onPopContact: () -> Void
    @ViewBuilder let chatInfo: () -> ChatInfo
    /// The profile view; the flag is true when it was pushed over chat info.
    @ViewBuilder let contactDetails: (NewChatRecipient, Bool) -> Contact

    /// The profile last shown on top, so it stays drawn while a pop slides it away.
    @State private var lastPushedContact: NewChatRecipient?

    private var path: Binding<[ChatInfoDestination]> {
        Binding(
            get: { showsChatInfo && contact() != nil ? [.contact] : [] },
            set: { newPath in
                // Back only from a profile actually pushed: an empty write over a profile that is
                // the root (chat info closed) is not a pop and must not close it.
                if newPath.isEmpty, showsChatInfo, contact() != nil { onPopContact() }
            }
        )
    }

    var body: some View {
        let currentContact = contact()
        NavigationStack(path: path) {
            Group {
                if showsChatInfo {
                    chatInfo()
                } else if let currentContact {
                    contactDetails(currentContact, false)
                }
            }
            .navigationDestination(for: ChatInfoDestination.self) { _ in
                ChatInfoPushedContact(contact: contact, popping: lastPushedContact, content: contactDetails)
                    .navigationBarBackButtonHidden(true)
            }
        }
        .onChange(of: currentContact, initial: true) { _, newContact in
            if let newContact { lastPushedContact = newContact }
        }
    }
}

/// The profile pushed over chat info. Its own body reads the owner's contact, so the page
/// redraws whenever that contact changes; the last one shown stands in only while a pop slides
/// the page away after the contact is cleared.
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
            onPopContact: {},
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
