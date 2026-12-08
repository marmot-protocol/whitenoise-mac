//
//  ChatListWidthTests.swift
//  whitenoise-macTests
//
//  Guards on the resizable chat-list drawer.
//
//  The mistake these exist to catch is the drawer coming to rest at a width nothing
//  renders correctly at: wide enough for the title column but too narrow for a name,
//  or "collapsed" because an absent preference read as zero.
//

import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import whitenoise_mac

struct ChatListWidthTests {
    @Test func resolveClampsToTheAllowedFullRange() {
        #expect(ChatListWidthPolicy.resolve(proposedWidth: 1_000) == ChatListWidthPolicy.maximumWidth)
        #expect(ChatListWidthPolicy.resolve(proposedWidth: 260) == 260)
        #expect(
            ChatListWidthPolicy.resolve(proposedWidth: ChatListWidthPolicy.minimumExpandedWidth - 1)
                == ChatListWidthPolicy.minimumExpandedWidth
        )
    }

    @Test func resolveSnapsPastTheThresholdInsteadOfNarrowingFurther() {
        #expect(
            ChatListWidthPolicy.resolve(proposedWidth: ChatListWidthPolicy.collapseThreshold - 1)
                == ChatListWidthPolicy.collapsedWidth
        )
        #expect(ChatListWidthPolicy.resolve(proposedWidth: 0) == ChatListWidthPolicy.collapsedWidth)
        #expect(ChatListWidthPolicy.resolve(proposedWidth: -400) == ChatListWidthPolicy.collapsedWidth)
        // At and above the threshold the drawer stays a full row, at its narrowest.
        #expect(
            ChatListWidthPolicy.resolve(proposedWidth: ChatListWidthPolicy.collapseThreshold)
                == ChatListWidthPolicy.minimumExpandedWidth
        )
    }

    /// The whole point of the snap: there is no resting width between the avatar rail and the
    /// narrowest full row, because those are exactly the widths that truncate a group name.
    @Test func noProposedWidthResolvesBetweenTheTwoRegimes() {
        for proposed in stride(from: CGFloat(-200), through: 600, by: 1) {
            let resolved = ChatListWidthPolicy.resolve(proposedWidth: proposed)
            #expect(
                resolved == ChatListWidthPolicy.collapsedWidth
                    || (resolved >= ChatListWidthPolicy.minimumExpandedWidth
                        && resolved <= ChatListWidthPolicy.maximumWidth),
                "\(proposed) resolved to an unrenderable \(resolved)"
            )
        }
    }

    @Test func resolveRefusesToCollapseAPaneWithNoRailForm() {
        #expect(
            ChatListWidthPolicy.resolve(proposedWidth: 40, allowsCollapse: false)
                == ChatListWidthPolicy.minimumExpandedWidth
        )
        #expect(
            ChatListWidthPolicy.resolve(proposedWidth: 280, allowsCollapse: false) == 280
        )
    }

    @Test func resolveFallsBackToTheDefaultForANonFiniteWidth() {
        #expect(ChatListWidthPolicy.resolve(proposedWidth: .nan) == ChatListWidthPolicy.defaultWidth)
        #expect(ChatListWidthPolicy.resolve(proposedWidth: .infinity) == ChatListWidthPolicy.defaultWidth)
    }

    /// An absent preference means "never resized", not zero. Routing the missing key through
    /// `resolve` would read a first launch as a collapsed drawer.
    @Test func restoringAnAbsentPreferenceGivesTheDefaultWidthNotACollapsedDrawer() {
        #expect(ChatListWidthPolicy.restored(storedWidth: nil) == ChatListWidthPolicy.defaultWidth)
        #expect(ChatListWidthPolicy.defaultWidth == ChatListWidthPolicy.maximumWidth)
        #expect(!ChatListWidthPolicy.isCollapsed(width: ChatListWidthPolicy.restored(storedWidth: nil)))
        let insideRange = ChatListWidthPolicy.minimumExpandedWidth + 20
        #expect(ChatListWidthPolicy.restored(storedWidth: Double(insideRange)) == insideRange)
        // A width persisted by an older/newer build outside the range is pulled back in.
        #expect(ChatListWidthPolicy.restored(storedWidth: 900) == ChatListWidthPolicy.maximumWidth)
        #expect(ChatListWidthPolicy.restored(storedWidth: 12) == ChatListWidthPolicy.collapsedWidth)
    }

    @Test func isCollapsedSplitsExactlyAtTheNarrowestFullRow() {
        #expect(ChatListWidthPolicy.isCollapsed(width: ChatListWidthPolicy.collapsedWidth))
        #expect(ChatListWidthPolicy.isCollapsed(width: ChatListWidthPolicy.minimumExpandedWidth - 0.5))
        #expect(!ChatListWidthPolicy.isCollapsed(width: ChatListWidthPolicy.minimumExpandedWidth))
        #expect(!ChatListWidthPolicy.isCollapsed(width: ChatListWidthPolicy.maximumWidth))
    }

    /// Without the explicit hop at the boundary, `minimumExpandedWidth - stepIncrement` clamps
    /// straight back to `minimumExpandedWidth` and the rail is unreachable without a pointer.
    @Test func steppingReachesBothRegimesFromTheKeyboard() {
        #expect(
            ChatListWidthPolicy.stepped(from: ChatListWidthPolicy.minimumExpandedWidth, toward: .narrower)
                == ChatListWidthPolicy.collapsedWidth
        )
        #expect(
            ChatListWidthPolicy.stepped(from: ChatListWidthPolicy.collapsedWidth, toward: .wider)
                == ChatListWidthPolicy.minimumExpandedWidth
        )
        #expect(
            ChatListWidthPolicy.stepped(from: ChatListWidthPolicy.collapsedWidth, toward: .narrower)
                == ChatListWidthPolicy.collapsedWidth
        )
        #expect(
            ChatListWidthPolicy.stepped(from: ChatListWidthPolicy.maximumWidth, toward: .wider)
                == ChatListWidthPolicy.maximumWidth
        )
        // The middle of the full range, so a step in either direction lands mid-range rather
        // than on a clamp regardless of where the two ends sit.
        let midRange = (ChatListWidthPolicy.minimumExpandedWidth + ChatListWidthPolicy.maximumWidth) / 2
        #expect(
            ChatListWidthPolicy.stepped(from: midRange, toward: .narrower)
                == midRange - ChatListWidthPolicy.stepIncrement
        )
        #expect(
            ChatListWidthPolicy.stepped(from: midRange, toward: .wider)
                == midRange + ChatListWidthPolicy.stepIncrement
        )
        // A step never lands between the regimes either.
        #expect(
            ChatListWidthPolicy.stepped(
                from: ChatListWidthPolicy.minimumExpandedWidth + 5,
                toward: .narrower
            ) == ChatListWidthPolicy.minimumExpandedWidth
        )
        #expect(
            ChatListWidthPolicy.stepped(
                from: ChatListWidthPolicy.minimumExpandedWidth,
                toward: .narrower,
                allowsCollapse: false
            ) == ChatListWidthPolicy.minimumExpandedWidth
        )
    }

    @MainActor
    @Test func aDragCollapsesTheDrawerAndReleasesTheSidebarSearch() {
        let state = WorkspaceState()

        #expect(state.chatListDrawerWidth == ChatListWidthPolicy.defaultWidth)
        #expect(!state.isChatListCollapsed)

        state.searchText = "dinner"
        state.resizeChatListDrawer(toProposedWidth: 90)

        #expect(state.isChatListCollapsed)
        #expect(state.chatListDrawerWidth == ChatListWidthPolicy.collapsedWidth)
        // A query the rail can neither show nor clear would filter the list invisibly.
        #expect(state.searchText.isEmpty)

        state.searchText = "dinner"
        state.resizeChatListDrawer(toProposedWidth: 250)

        #expect(!state.isChatListCollapsed)
        #expect(state.chatListDrawerWidth == 250)
        // Widening is not a reason to throw the query away.
        #expect(state.searchText == "dinner")
    }

    @MainActor
    @Test func settingsFloorsTheRenderedWidthWithoutForgettingACollapsedChatList() {
        let state = WorkspaceState()
        state.resizeChatListDrawer(toProposedWidth: 90)
        #expect(state.chatListWidth == ChatListWidthPolicy.collapsedWidth)

        state.selection = .settings(.profile)

        #expect(!state.isChatListDrawerShowingChats)
        #expect(state.chatListDrawerWidth == ChatListWidthPolicy.minimumExpandedWidth)
        #expect(!state.isChatListCollapsed)
        // Merely visiting settings must not overwrite the preference.
        #expect(state.chatListWidth == ChatListWidthPolicy.collapsedWidth)

        state.selection = .chat("group")
        #expect(state.isChatListCollapsed)
    }

    @MainActor
    @Test func aPaneWithNoRailFormCannotBeDraggedShut() {
        let state = WorkspaceState()
        state.isNewChatComposerVisible = true

        #expect(!state.isChatListDrawerShowingChats)
        state.resizeChatListDrawer(toProposedWidth: 20)

        #expect(state.chatListWidth == ChatListWidthPolicy.minimumExpandedWidth)
        #expect(!state.isChatListCollapsed)
    }

    @MainActor
    @Test func steppingTheDrawerPersistsTheResolvedWidth() {
        let state = WorkspaceState()

        state.stepChatListDrawerWidth(.narrower)
        #expect(state.chatListWidth == ChatListWidthPolicy.maximumWidth - ChatListWidthPolicy.stepIncrement)
        #expect(
            state.preferences.defaults.object(forKey: WorkspaceState.chatListWidthKey) as? Double
                == Double(state.chatListWidth)
        )

        while !state.isChatListCollapsed {
            state.stepChatListDrawerWidth(.narrower)
        }
        #expect(state.chatListWidth == ChatListWidthPolicy.collapsedWidth)

        state.stepChatListDrawerWidth(.wider)
        #expect(state.chatListWidth == ChatListWidthPolicy.minimumExpandedWidth)
    }

    /// Regression test for #1151: the sidebar must enforce `ChatListWidthPolicy`'s expanded bounds
    /// (`minimumExpandedWidth`..`maximumWidth`), keep **New chat** visible in the toolbar at every
    /// allowed width (with secondary actions overflowing first), still persist dragged widths, and
    /// keep Filter + Search visible in Archived view where New chat is hidden.
    @MainActor
    @Test func sidebarEnforcesWidthBoundsAndKeepsNewChatVisibleAcrossAllowedWidths() async throws {
        let workspace = WorkspaceState.preview()
        let session = SessionState()
        let settings = SettingsWindowCoordinator(workspace: workspace)

        let window = NSWindow(
            contentRect: CGRect(x: -10_000, y: -10_000, width: 1_100, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.toolbarStyle = .unified
        window.contentViewController = NSHostingController(
            rootView: MessengerShellView(settings: settings)
                .environment(workspace)
                .environment(session)
                .environment(\.locale, Locale(identifier: "en"))
        )
        window.orderFrontRegardless()
        defer { window.close() }

        func findSplitView(in view: NSView) -> NSSplitView? {
            if let splitView = view as? NSSplitView { return splitView }
            for subview in view.subviews {
                if let found = findSplitView(in: subview) { return found }
            }
            return nil
        }

        func settle(timeout: Duration = .seconds(3), until predicate: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                window.layoutIfNeeded()
                if predicate() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            window.layoutIfNeeded()
            return predicate()
        }

        let newChatLabel = "New chat"
        let filterLabel = "Filter chats"
        let searchLabel = "Search all messages"

        let ready = await settle {
            guard let splitView = window.contentView.flatMap(findSplitView(in:)),
                splitView.delegate is NSSplitViewController,
                let labels = window.toolbar?.items.map(\.label)
            else { return false }
            return labels.contains(newChatLabel)
                && labels.contains(filterLabel)
                && labels.contains(searchLabel)
        }
        #expect(ready, "Expected MessengerShellView split view and sidebar toolbar items to mount")

        let splitView = try #require(window.contentView.flatMap(findSplitView(in:)))
        let splitController = try #require(splitView.delegate as? NSSplitViewController)
        let sidebarItem = try #require(splitController.splitViewItems.first)
        let toolbar = try #require(window.toolbar)

        // 1. `.navigationSplitViewColumnWidth` must reach AppKit's split-view item (not be dropped
        // by an outer modifier), so the sidebar cannot be dragged into the sub-250pt range where
        // chat names truncate and all toolbar buttons overflow.
        #expect(sidebarItem.minimumThickness == ChatListWidthPolicy.minimumExpandedWidth)
        #expect(sidebarItem.maximumThickness == ChatListWidthPolicy.maximumWidth)

        // 2. New chat must outrank secondary actions in AppKit's overflow order (higher
        // `visibilityPriority`, or earlier in `toolbar.items` at equal priority) so secondary
        // actions always overflow first when toolbar space tightens.
        let newChatItem = try #require(toolbar.items.first { $0.label == newChatLabel })
        let filterItem = try #require(toolbar.items.first { $0.label == filterLabel })
        let searchItem = try #require(toolbar.items.first { $0.label == searchLabel })

        func staysVisibleLonger(_ primary: NSToolbarItem, than secondary: NSToolbarItem) -> Bool {
            if primary.visibilityPriority != secondary.visibilityPriority {
                return primary.visibilityPriority.rawValue > secondary.visibilityPriority.rawValue
            }
            guard let primaryIndex = toolbar.items.firstIndex(where: { $0 === primary }),
                let secondaryIndex = toolbar.items.firstIndex(where: { $0 === secondary })
            else { return false }
            return primaryIndex < secondaryIndex
        }

        #expect(staysVisibleLonger(newChatItem, than: filterItem))
        #expect(staysVisibleLonger(newChatItem, than: searchItem))

        func visibleLabels() -> Set<String> {
            Set((toolbar.visibleItems ?? []).map(\.label))
        }

        func resizeSidebar(to proposedWidth: CGFloat, expecting expectedWidth: CGFloat) async -> CGFloat {
            splitView.setPosition(proposedWidth, ofDividerAt: 0)
            _ = await settle(timeout: .seconds(1)) {
                guard let width = splitView.arrangedSubviews.first?.frame.width else { return false }
                return abs(width - expectedWidth) <= 1
            }
            return splitView.arrangedSubviews.first?.frame.width ?? 0
        }

        // 3. Attempting to drag below minimum clamps at `minimumExpandedWidth`, and New chat stays
        // visible at the narrowest allowed width.
        let clampedWidth = await resizeSidebar(to: 150, expecting: ChatListWidthPolicy.minimumExpandedWidth)
        #expect(clampedWidth >= ChatListWidthPolicy.minimumExpandedWidth)
        let newChatVisibleAtNarrowest = await settle(timeout: .seconds(1)) {
            visibleLabels().contains(newChatLabel)
        }
        #expect(newChatVisibleAtNarrowest, "New chat must stay visible at the narrowest allowed sidebar width")

        // 4. Dragging to an intermediate expanded width still updates `workspace.chatListWidth` via
        // `.onGeometryChange`, and New chat remains visible.
        let draggedTarget = ChatListWidthPolicy.minimumExpandedWidth + 22
        let draggedWidth = await resizeSidebar(to: draggedTarget, expecting: draggedTarget)
        #expect(abs(draggedWidth - draggedTarget) <= 1)
        let persistedDrag = await settle(timeout: .seconds(1)) {
            abs(workspace.chatListWidth - draggedTarget) <= 1
        }
        #expect(persistedDrag, "Dragging the sidebar must still persist the resized width")
        #expect(visibleLabels().contains(newChatLabel))

        // 5. At the maximum width, all three sidebar actions fit without overflowing.
        _ = await resizeSidebar(to: ChatListWidthPolicy.maximumWidth, expecting: ChatListWidthPolicy.maximumWidth)
        let allVisibleAtMax = await settle(timeout: .seconds(1)) {
            let labels = visibleLabels()
            return labels.contains(newChatLabel)
                && labels.contains(filterLabel)
                && labels.contains(searchLabel)
        }
        #expect(allVisibleAtMax, "All sidebar actions should be visible at maximum sidebar width")

        // 6. Archived view omits New chat and keeps Filter + Search visible at the narrowest width.
        workspace.chatListFilter = .archived
        let archivedToolbarUpdated = await settle(timeout: .seconds(1)) {
            !toolbar.items.map(\.label).contains(newChatLabel)
        }
        #expect(archivedToolbarUpdated)
        _ = await resizeSidebar(
            to: ChatListWidthPolicy.minimumExpandedWidth,
            expecting: ChatListWidthPolicy.minimumExpandedWidth
        )
        let archivedActionsVisible = await settle(timeout: .seconds(1)) {
            let labels = visibleLabels()
            return !labels.contains(newChatLabel)
                && labels.contains(filterLabel)
                && labels.contains(searchLabel)
        }
        #expect(archivedActionsVisible, "Archived view should keep Filter and Search visible at minimum width")
    }
}
