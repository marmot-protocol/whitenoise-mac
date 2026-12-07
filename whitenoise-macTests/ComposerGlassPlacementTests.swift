import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Where a message's quick-reaction bar lands against the message it opened from: above it, flush
/// with its open side, flipping below near the top of the transcript, and never past the
/// transcript's edges or over the message itself.
@MainActor struct ComposerGlassPlacementTests {
    /// A transcript area in screen coordinates (y grows upward).
    private static let bounds = NSRect(x: 0, y: 0, width: 800, height: 600)
    private static let bar = NSSize(width: 288, height: 48)

    @Test func aReceivedMessagesBarSitsAboveItFlushWithItsTrailingEdge() {
        let anchor = NSRect(x: 100, y: 200, width: 400, height: 40)
        let frame = ComposerGlassPlacement.aboveAligned(.trailing)
            .clampedFrame(size: Self.bar, anchor: anchor, isLeftToRight: true, bounds: Self.bounds)

        #expect(frame.maxX == anchor.maxX)
        #expect(frame.minY == anchor.maxY + ComposerGlassPlacement.anchorGap)
    }

    @Test func aSentMessagesBarIsFlushWithItsLeadingEdge() {
        let anchor = NSRect(x: 300, y: 200, width: 400, height: 40)
        let frame = ComposerGlassPlacement.aboveAligned(.leading)
            .clampedFrame(size: Self.bar, anchor: anchor, isLeftToRight: true, bounds: Self.bounds)

        #expect(frame.minX == anchor.minX)
    }

    @Test func nearTheTopTheBarFlipsBelowRatherThanCoveringTheMessage() {
        let anchor = NSRect(x: 100, y: 540, width: 400, height: 40)
        let frame = ComposerGlassPlacement.aboveAligned(.trailing)
            .clampedFrame(size: Self.bar, anchor: anchor, isLeftToRight: true, bounds: Self.bounds)

        #expect(frame.maxY == anchor.minY - ComposerGlassPlacement.anchorGap)
        #expect(!frame.intersects(anchor))
    }

    @Test func aShortMessageAtTheEdgeKeepsTheBarInsideTheTranscript() {
        // Flush with a short received bubble's trailing edge would start left of the transcript.
        let anchor = NSRect(x: 20, y: 200, width: 120, height: 40)
        let frame = ComposerGlassPlacement.aboveAligned(.trailing)
            .clampedFrame(size: Self.bar, anchor: anchor, isLeftToRight: true, bounds: Self.bounds)

        #expect(frame.minX >= Self.bounds.minX + ComposerGlassPlacement.windowMargin)
        #expect(frame.maxX <= Self.bounds.maxX - ComposerGlassPlacement.windowMargin)
    }

    @Test func aMessagePanelWaitsForAUsableTranscriptArea() {
        let anchor = NSRect(x: 120, y: 100, width: 80, height: 30)
        let outside = Self.bounds.offsetBy(dx: Self.bounds.width + 1, dy: 0)
        let shortBand = NSRect(x: 0, y: 12, width: 800, height: 15)
        for bounds in [Self.bounds.intersection(outside), .zero, shortBand] {
            let frame = ComposerGlassPlacement.aboveCentered
                .clampedFrame(size: Self.bar, anchor: anchor, isLeftToRight: true, bounds: bounds)
            #expect(frame == .zero)
        }
    }

    @Test func aRunsFirstMessageLiftsTheBarClearOfTheSendersName() {
        // The name sits in the band just above the bubble; the bar must start above it.
        let anchor = NSRect(x: 100, y: 200, width: 400, height: 40)
        let nameBand = NSRect(x: anchor.minX, y: anchor.maxY, width: 120, height: 21)
        let frame = ComposerGlassPlacement.aboveAligned(.trailing, lift: nameBand.height)
            .clampedFrame(size: Self.bar, anchor: anchor, isLeftToRight: true, bounds: Self.bounds)

        #expect(!frame.intersects(nameBand))
        #expect(frame.minY == nameBand.maxY + ComposerGlassPlacement.anchorGap)
    }
}
