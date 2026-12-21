//
//  ChatRowMenuActionTests.swift
//  whitenoise-macTests
//

import AppKit
import Testing

@testable import whitenoise_mac

@MainActor
struct ChatRowMenuActionTests {
    /// M-30: only read state, Pin, Mute and Archive carry a symbol, and each one exists — a
    /// misspelled name would leave the item with an empty icon slot. Both sides of a toggle carry
    /// one, so flipping an item does not shift the menu's text column.
    @Test func onlyTheMostUsedActionsCarryAResolvableSymbol() {
        let withSymbol: Set<ChatRowMenuAction> = [
            .markRead, .markUnread, .clearUnread, .mute, .unmute, .pin, .unpin, .archive, .unarchive,
        ]
        for action in ChatRowMenuAction.allCases {
            if withSymbol.contains(action) {
                let resolves = action.systemImage.map {
                    NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil
                }
                #expect(resolves == true, "\(action)")
            } else {
                #expect(action.systemImage == nil, "\(action) should be text only")
            }
        }
    }

    /// The titles are catalog keys; Leave and Delete end in an ellipsis because both open a
    /// confirmation before anything changes.
    @Test func titlesAreTheCatalogKeys() {
        #expect(
            ChatRowMenuAction.allCases.map(\.titleKey) == [
                "Mark as Read", "Mark as Unread", "Clear Unread Reminder", "Mute", "Unmute", "Pin",
                "Unpin", "Archive", "Unarchive", "Leave Chat…", "Delete From This Device…",
            ])
    }

    /// The conversation's `⋯` menu and the Conversation menu show the same read-state action as the
    /// sidebar row's menu, with the same symbol (K03, #1418): whichever of the three the chat's
    /// state resolves to carries its own symbol and the title the menu already showed.
    @Test func theConversationMenuReadActionsUseTheRowMenuLabels() {
        let expected: [(ConversationUnreadMenuAction, ChatRowMenuAction, String)] = [
            (.markRead, .markRead, "Mark as Read"),
            (.clearUnreadReminder, .clearUnread, "Clear Unread Reminder"),
            (.markUnread, .markUnread, "Mark as Unread"),
        ]
        for (unread, row, title) in expected {
            #expect(unread.menuAction == row, "\(unread)")
            #expect(unread.titleKey == title, "\(unread)")
            #expect(row.systemImage != nil, "\(unread) should carry a symbol")
        }
    }

    /// Archive and Unarchive are a toggle, so both carry a symbol and the item keeps its text column.
    @Test func archiveAndUnarchiveBothCarryASymbol() {
        #expect(ChatRowMenuAction.archive.systemImage == "archivebox")
        #expect(ChatRowMenuAction.unarchive.systemImage == "tray.and.arrow.up")
    }
}
