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
            .markUnread, .clearUnread, .mute, .unmute, .pin, .unpin, .archive, .unarchive,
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
                "Mark as Unread", "Clear Unread Reminder", "Mute", "Unmute", "Pin to Top", "Unpin",
                "Archive", "Unarchive", "Leave Chat…", "Delete From This Device…", "Select",
            ])
    }
}
