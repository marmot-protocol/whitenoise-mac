//
//  DrawnTextTests.swift
//  whitenoise-macTests
//
//  Deterministic unit tests for `DrawnText`'s column-aware reading order across split-view panes,
//  toolbars above split views, wrapped prose in multiple columns, and cross-column false positives.
//

import CoreGraphics
import Testing

@testable import whitenoise_mac

@MainActor
struct DrawnTextTests {
    @Test func wrappedSidebarSentenceMatchesWhenDetailPaneTextSitsAtMiddleHeight() {
        // Exact normalized bounding boxes from `LoadFailureTests` on macOS 27.3:
        // "No Chat Selected" sits vertically between "This device is out of" and "storage. Free up some".
        let lines: [DrawnText.PositionedLine] = [
            .init(text: "Couldn't load chats", box: CGRect(x: 0.078, y: 0.560, width: 0.144, height: 0.020)),
            .init(text: "This device is out of", box: CGRect(x: 0.081, y: 0.519, width: 0.140, height: 0.023)),
            .init(text: "storage. Free up some", box: CGRect(x: 0.072, y: 0.483, width: 0.156, height: 0.031)),
            .init(text: "space and try again.", box: CGRect(x: 0.080, y: 0.449, width: 0.143, height: 0.032)),
            .init(text: "No Chat Selected", box: CGRect(x: 0.590, y: 0.494, width: 0.121, height: 0.021)),
        ]

        #expect(DrawnText.contains("Couldn't load chats", in: lines))
        #expect(DrawnText.contains("out of storage", in: lines))
        #expect(DrawnText.contains("This device is out of storage. Free up some space and try again.", in: lines))
        #expect(DrawnText.contains("No Chat Selected", in: lines))
        #expect(
            DrawnText.recognized(from: lines)
                == "Couldn't load chats This device is out of storage. Free up some space and try again. No Chat Selected"
        )
        // Column blocks are matched independently so neither block boundaries nor adjacent rows
        // across separate panes create cross-column false positives.
        #expect(!DrawnText.contains("try again. No Chat Selected", in: lines))
        #expect(!DrawnText.contains("out of No Chat Selected", in: lines))
        #expect(!DrawnText.contains("No Chat Selected storage", in: lines))
        #expect(!DrawnText.contains("storage. Free up some No Chat Selected", in: lines))
    }

    @Test func wrappedTextInBothColumnsStaysContiguousWithoutCrossColumnLeakage() {
        let lines: [DrawnText.PositionedLine] = [
            .init(text: "Sidebar error line", box: CGRect(x: 0.06, y: 0.56, width: 0.18, height: 0.022)),
            .init(text: "continues down here.", box: CGRect(x: 0.06, y: 0.52, width: 0.18, height: 0.022)),
            .init(text: "Detail notice starts", box: CGRect(x: 0.56, y: 0.56, width: 0.20, height: 0.022)),
            .init(text: "and wraps neatly.", box: CGRect(x: 0.56, y: 0.52, width: 0.20, height: 0.022)),
        ]

        #expect(DrawnText.contains("Sidebar error line continues down here.", in: lines))
        #expect(DrawnText.contains("Detail notice starts and wraps neatly.", in: lines))
        #expect(!DrawnText.contains("Sidebar error line Detail notice starts", in: lines))
        #expect(!DrawnText.contains("continues down here. Detail notice starts", in: lines))
        #expect(!DrawnText.contains("continues down here. and wraps neatly.", in: lines))
    }

    @Test func fullWidthToolbarAboveSplitViewStillSeparatesSidebarAndDetailColumns() {
        let lines: [DrawnText.PositionedLine] = [
            .init(
                text: "White Noise Window Toolbar Spanning Full Width",
                box: CGRect(x: 0.03, y: 0.94, width: 0.94, height: 0.022)),
            .init(text: "First line of", box: CGRect(x: 0.05, y: 0.54, width: 0.16, height: 0.022)),
            .init(text: "wrapped sidebar note", box: CGRect(x: 0.05, y: 0.50, width: 0.18, height: 0.022)),
            .init(text: "Detail Pane Title", box: CGRect(x: 0.55, y: 0.52, width: 0.18, height: 0.022)),
        ]

        #expect(DrawnText.contains("First line of wrapped sidebar note", in: lines))
        #expect(DrawnText.contains("Detail Pane Title", in: lines))
        #expect(DrawnText.contains("White Noise Window Toolbar Spanning Full Width", in: lines))
        #expect(!DrawnText.contains("sidebar note Detail Pane", in: lines))
        #expect(!DrawnText.contains("First line of Detail Pane", in: lines))
    }

    @Test func singleColumnWithTitleGapStaysOneContiguousBlock() {
        let lines: [DrawnText.PositionedLine] = [
            .init(text: "Section Heading", box: CGRect(x: 0.10, y: 0.70, width: 0.30, height: 0.020)),
            .init(text: "Body text below heading", box: CGRect(x: 0.10, y: 0.60, width: 0.40, height: 0.020)),
        ]

        #expect(DrawnText.readingOrderBlocks(from: lines).count == 1)
        #expect(DrawnText.contains("Section Heading Body text below heading", in: lines))
    }
}
