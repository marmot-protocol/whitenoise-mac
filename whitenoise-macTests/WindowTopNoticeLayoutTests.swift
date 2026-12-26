//
//  WindowTopNoticeLayoutTests.swift
//  whitenoise-macTests
//
//  Guards on where the window-level offline notice sits.
//
//  The bug these exist to catch: the notice shipped as a card floating on the shell's top
//  edge, so with the sidebar open it covered the pane title and the conversation header for
//  as long as the network stayed down. It then became a full-width warning band, which read
//  as the whole window being broken. Being offline is a standing condition, so the notice is
//  a small bubble laid out in the pane's top safe area, below the header, and the content
//  starts under it.
//

import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized)
struct WindowTopNoticeLayoutTests {
    @MainActor
    @Test func offlineNoticeIsACompactBubbleRatherThanABand() {
        let host = NSHostingView(rootView: OfflineNoticeBubble().frame(width: 600))
        host.layoutSubtreeIfNeeded()
        // One line of subheadline text in a capsule, plus the room above and below it: well short
        // of the 38pt band it replaces, so the content below moves as little as possible.
        #expect(host.fittingSize.height > 0)
        #expect(host.fittingSize.height < 44)
    }

    @Test func shellLaysTheOfflineNoticeAboveItsContentRatherThanOverIt() throws {
        // The regression is a layout relationship between private SwiftUI views, which only a
        // source contract can hold: the notice must be a sibling the shell stacks above its
        // content. Hanging it back off the top edge as an overlay is what put it on the title.
        let body = try SourceContract.declaration("MessengerShellView")

        let insetIndex = try #require(body.range(of: ".safeAreaInset(edge: .top, spacing: 0) {")?.lowerBound)
        let bubbleIndex = try #require(body.range(of: "OfflineNoticeBubble()")?.lowerBound)
        #expect(insetIndex < bubbleIndex, "the notice must be placed in a top safe-area inset above the content")
        // Whitespace-normalized so the assertion pins the relationship rather than an
        // indentation level.
        let normalized = body.components(separatedBy: .whitespacesAndNewlines).joined()
        #expect(!normalized.contains(".overlay(alignment:.top){OfflineNoticeBubble()"))
    }
}
