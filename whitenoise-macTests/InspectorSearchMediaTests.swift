//
//  InspectorSearchMediaTests.swift
//  whitenoise-macTests
//
//  Focused behavioral tests for Wave 3B:
//  - #1042 Chat inspector, InspectorCommands parity, and Find availability beside the inspector
//  - #1043 Search match highlight contrast (Light/Dark, incoming/outgoing), ⌘G/⇧⌘G/⌘E direction
//          and boundary behavior, sidebar global search, and non-destructive bulk selection pause
//  - #1044 Shared Media & Files native UTType/NSWorkspace icons (no download), truthful metadata,
//          and Media/Files-only categories
//

import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import whitenoise_mac

@MainActor
@Suite(.serialized)
struct InspectorSearchMediaTests: WorkspaceTestSupport {

    // MARK: - #1042: Inspector + Find parity

    @Test func conversationFindCommandsStayEnabledWhileInspectorIsOpen() async throws {
        let workspace = WorkspaceState.preview()
        let activeAccountId = try #require(workspace.activeAccountId)
        let selectedChat = try #require(workspace.selectedChat)

        let entries = [
            ConversationSearchEntry(
                messageId: "m1", sender: "peer", searchableText: GlobalMessageSearchText.searchableText("alpha one")),
            ConversationSearchEntry(
                messageId: "m2", sender: "peer", searchableText: GlobalMessageSearchText.searchableText("alpha two")),
            ConversationSearchEntry(
                messageId: "m3", sender: "peer", searchableText: GlobalMessageSearchText.searchableText("alpha three")),
        ]
        let searchModel = ConversationSearchViewModel(
            loadCorpus: { _ in entries },
            queryDebounce: .zero,
            refreshDebounce: .zero
        )
        searchModel.activate()
        searchModel.query = "alpha"
        let deadline = ContinuousClock.now + .seconds(5)
        while searchModel.navigation == nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }

        // Open both Group Details and Contact Details inspector targets: Find must stay enabled.
        workspace.isGroupDetailsPresented = true

        let messenger = MessengerCommandContext(
            workspace: workspace,
            accountID: activeAccountId,
            isMessengerWindowTarget: { true }
        )
        var usedSelection: String?
        var liveSelection: String? = "alpha"
        let command = ConversationSearchCommand(
            accountID: activeAccountId,
            chatID: selectedChat.id,
            model: searchModel,
            open: {},
            selectedTextForFind: { liveSelection },
            useSelectionForFind: { usedSelection = $0 }
        )

        #expect(ConversationFindCommandPolicy.canUseConversation(messenger: messenger, conversation: command))

        // Starts on newest match ("m3"): Find Previous (⇧⌘G -> older) and Find Next (⌘G -> newer, wrapping) are enabled.
        #expect(ConversationFindCommandPolicy.canFindPrevious(messenger: messenger, conversation: command))
        #expect(ConversationFindCommandPolicy.canFindNext(messenger: messenger, conversation: command))

        // Stepping previous moves to "m2", where both directions are enabled.
        ConversationFindCommandPolicy.findPrevious(messenger: messenger, conversation: command)
        #expect(searchModel.currentMatchMessageId == "m2")
        #expect(ConversationFindCommandPolicy.canFindPrevious(messenger: messenger, conversation: command))
        #expect(ConversationFindCommandPolicy.canFindNext(messenger: messenger, conversation: command))

        // Stepping next returns to "m3"; Find Next stays enabled there because it wraps.
        ConversationFindCommandPolicy.findNext(messenger: messenger, conversation: command)
        #expect(searchModel.currentMatchMessageId == "m3")
        #expect(ConversationFindCommandPolicy.canFindNext(messenger: messenger, conversation: command))

        // Use Selection for Find (⌘E) routes the live selection and disables immediately when focus leaves.
        #expect(
            ConversationFindCommandPolicy.selectedQueryForFind(messenger: messenger, conversation: command) == "alpha")
        ConversationFindCommandPolicy.useSelectionForFind(messenger: messenger, conversation: command)
        #expect(usedSelection == "alpha")

        liveSelection = nil
        usedSelection = nil
        #expect(ConversationFindCommandPolicy.selectedQueryForFind(messenger: messenger, conversation: command) == nil)
        ConversationFindCommandPolicy.useSelectionForFind(messenger: messenger, conversation: command)
        #expect(usedSelection == nil)

        // Stale chat or unavailable messenger target disables Find commands.
        let staleChatCommand = ConversationSearchCommand(
            accountID: activeAccountId,
            chatID: "other-chat",
            model: searchModel,
            open: {}
        )
        #expect(!ConversationFindCommandPolicy.canUseConversation(messenger: messenger, conversation: staleChatCommand))

        let inactiveWindow = MessengerCommandContext(
            workspace: workspace,
            accountID: activeAccountId,
            isMessengerWindowTarget: { false }
        )
        #expect(!ConversationFindCommandPolicy.canUseConversation(messenger: inactiveWindow, conversation: command))
    }

    /// A fresh query lands on the newest match. `⌘G` (Find Next, newer) must not be greyed out
    /// there: it wraps to the oldest match, and `⇧⌘G` wraps back from the oldest to the newest.
    @Test func findNextIsEnabledRightAfterTheFirstQuery() async throws {
        let workspace = WorkspaceState.preview()
        let activeAccountId = try #require(workspace.activeAccountId)
        let selectedChat = try #require(workspace.selectedChat)

        let entries = ["m1", "m2", "m3"].map {
            ConversationSearchEntry(
                messageId: $0, sender: "peer", searchableText: GlobalMessageSearchText.searchableText("lunch \($0)"))
        }
        let searchModel = ConversationSearchViewModel(
            loadCorpus: { _ in entries },
            queryDebounce: .zero,
            refreshDebounce: .zero
        )
        let messenger = MessengerCommandContext(
            workspace: workspace,
            accountID: activeAccountId,
            isMessengerWindowTarget: { true }
        )
        let command = ConversationSearchCommand(
            accountID: activeAccountId,
            chatID: selectedChat.id,
            model: searchModel,
            open: {}
        )

        searchModel.activate()
        searchModel.query = "lunch"
        let deadline = ContinuousClock.now + .seconds(5)
        while searchModel.navigation == nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(searchModel.currentMatchMessageId == "m3")

        #expect(ConversationFindCommandPolicy.canFindNext(messenger: messenger, conversation: command))
        ConversationFindCommandPolicy.findNext(messenger: messenger, conversation: command)
        #expect(searchModel.currentMatchMessageId == "m1")
        #expect(searchModel.displayPosition == 1)

        #expect(ConversationFindCommandPolicy.canFindPrevious(messenger: messenger, conversation: command))
        ConversationFindCommandPolicy.findPrevious(messenger: messenger, conversation: command)
        #expect(searchModel.currentMatchMessageId == "m3")
        #expect(searchModel.displayPosition == 3)
    }

    @Test func openSidebarGlobalSearchPreservesNewGroupDraft() throws {
        let workspace = WorkspaceState.preview()
        let activeAccountId = try #require(workspace.activeAccountId)
        workspace.showNewChat()
        workspace.composePane = .nameGroup
        workspace.groupDraftRetentionSecs = 86_400

        let globalSearch = SidebarGlobalSearchViewModel(debounce: .zero)
        let context = MessengerCommandContext(
            workspace: workspace,
            accountID: activeAccountId,
            onSearchAllMessages: {
                SidebarGlobalSearchViewModel.open(in: workspace, globalSearch: globalSearch)
            },
            isMessengerWindowTarget: { true }
        )

        context.searchAllMessages()
        #expect(globalSearch.isActive)
        #expect(workspace.isNewChatComposerVisible)
        #expect(workspace.composePane == .nameGroup)
        #expect(workspace.groupDraftRetentionSecs == 86_400)

        globalSearch.dismiss()
        #expect(!globalSearch.isActive)
        #expect(workspace.isNewChatComposerVisible)
        #expect(workspace.groupDraftRetentionSecs == 86_400)
    }

    @Test func closingACoveredDraftKeepsSidebarSearchAtItsQuery() throws {
        let workspace = WorkspaceState.preview()
        let chat = try #require(workspace.activeChats.first)
        workspace.showNewChat()
        workspace.newChatQuery = "Alex"
        workspace.searchText = "release"
        let search = SidebarGlobalSearchViewModel(debounce: .zero)
        SidebarGlobalSearchViewModel.open(in: workspace, globalSearch: search)

        workspace.selectChat(chat)
        #expect(!workspace.isNewChatComposerVisible)
        #expect(workspace.newChatQuery.isEmpty)
        // The cleared draft can notify the sidebar before it observes the composer closing.
        SidebarGlobalSearchViewModel.uncoverComposer(in: workspace, globalSearch: search)
        search.releaseComposerCover()

        #expect(search.isActive)
        #expect(search.query == "release")
        #expect(workspace.searchText == "release")
    }

    // MARK: - #1043: Search highlight contrast, ⌘E selection extraction, sidebar global search

    @Test func searchMatchHighlightIsLegibleOnBothBubblePolaritiesInLightAndDark() throws {
        let appearances = [
            try #require(NSAppearance(named: .aqua)),
            try #require(NSAppearance(named: .darkAqua)),
        ]

        for appearance in appearances {
            // The highlight chip itself (findHighlightColor fill + dynamic content ink) must satisfy WCAG AA 4.5:1.
            let textContrast = try Self.contrastRatio(
                between: SearchMatchHighlightStyle.nsBackground,
                and: SearchMatchHighlightStyle.nsContent,
                in: appearance
            )
            #expect(
                textContrast >= 4.5,
                "Search highlight text contrast \(textContrast) fell below 4.5 in \(appearance.name.rawValue)"
            )

            // And the highlight fill (`NSColor.findHighlightColor`) must visually separate from BOTH
            // incoming and outgoing neutral bubbles (yellow vs monochrome neutral in Light & Dark).
            for (bubbleName, bubbleColor) in [
                ("incoming", WNNSColor.backgroundMessageIncoming),
                ("outgoing", WNNSColor.fillPrimary),
            ] {
                let distance = try Self.srgbColorDistance(
                    between: SearchMatchHighlightStyle.nsBackground,
                    and: bubbleColor,
                    in: appearance
                )
                #expect(
                    distance >= 0.5,
                    "Search highlight fill blends into \(bubbleName) bubble (distance=\(distance)) in \(appearance.name.rawValue)"
                )
            }
        }
    }

    @Test func useSelectionForFindAcceptsTranscriptSelectionAndRejectsComposerAndSecureField() {
        let transcriptTable = TranscriptNSTableView()
        let transcriptTextView = NSTextView()
        transcriptTable.addSubview(transcriptTextView)
        transcriptTextView.string = "Hello   world\nagain"
        transcriptTextView.setSelectedRange(NSRange(location: 0, length: 19))
        #expect(ConversationFindSelection.selectedQuery(from: transcriptTextView) == "Hello world again")

        transcriptTextView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(ConversationFindSelection.selectedQuery(from: transcriptTextView) == nil)

        transcriptTextView.string = "   ...  "
        transcriptTextView.setSelectedRange(NSRange(location: 0, length: 8))
        #expect(ConversationFindSelection.selectedQuery(from: transcriptTextView) == nil)

        // A composer or sidebar text view outside `TranscriptNSTableView` must never feed `⌘E`.
        let composerContainer = NSView()
        let composerTextView = NSTextView()
        composerContainer.addSubview(composerTextView)
        composerTextView.string = "unsent draft text"
        composerTextView.setSelectedRange(NSRange(location: 0, length: 12))
        #expect(ConversationFindSelection.selectedQuery(from: composerTextView) == nil)

        let secureField = NSSecureTextField()
        secureField.stringValue = "topsecret"
        #expect(ConversationFindSelection.selectedQuery(from: secureField) == nil)
    }

    @Test func activateWithQueryAnchorsOnRequestedMessageId() async {
        let entries = [
            ConversationSearchEntry(
                messageId: "m1", sender: "peer", searchableText: GlobalMessageSearchText.searchableText("deploy notes")),
            ConversationSearchEntry(
                messageId: "m2", sender: "peer", searchableText: GlobalMessageSearchText.searchableText("deploy today")),
            ConversationSearchEntry(
                messageId: "m3", sender: "peer", searchableText: GlobalMessageSearchText.searchableText("deploy done")),
        ]
        let search = ConversationSearchViewModel(
            loadCorpus: { _ in entries },
            queryDebounce: .zero,
            refreshDebounce: .zero
        )

        search.activate(withQuery: "deploy", anchorMessageId: "m2")
        let deadline = ContinuousClock.now + .seconds(5)
        while search.navigation == nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }

        #expect(search.isActive)
        #expect(search.query == "deploy")
        #expect(search.currentMatchMessageId == "m2")
        #expect(search.navigation?.messageId == "m2")
        #expect(search.canGoToOlderMatch)
        #expect(search.canGoToNewerMatch)
    }

    @Test func sidebarGlobalSearchViewModelSearchesJumpsAndHandsOffQuery() async {
        let hit = GlobalMessageSearchResult(
            messageId: "m42",
            groupId: "g1",
            chatTitle: "Design",
            senderName: "Alice",
            timelineAt: 1_700_000_000,
            snippet: GlobalMessageSearchSnippet(leading: "Ship the ", match: "release", trailing: " checklist")
        )

        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            searchRunner: { query, _ in
                query == "release" ? [hit] : []
            }
        )

        model.activate(initialQuery: "release")
        #expect(model.isActive)
        #expect(model.query == "release")

        let deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }

        #expect(model.results == [hit])
        #expect(!model.isTruncated)
        #expect(model.selectedResultID == nil)
        #expect(model.error == nil)

        #expect(model.moveSelection(down: true))
        #expect(model.selectedResultID == hit.id)
        #expect(model.selectedResult() == hit)

        // Reordering chats without changing membership keeps results and selection untouched.
        model.handleVisibleChatsChanged(visibleGroupIds: ["g1", "g2"])
        let resultsAfterFirstSet = await waitForSearchIdle(model)
        #expect(resultsAfterFirstSet == [hit])
        #expect(model.moveSelection(down: true))
        #expect(model.selectedResultID == hit.id)

        var runnerCalls = 0
        let reorderModel = SidebarGlobalSearchViewModel(
            debounce: .zero,
            searchRunner: { query, _ in
                runnerCalls += 1
                return query == "release" ? [hit] : []
            }
        )
        reorderModel.handleVisibleChatsChanged(visibleGroupIds: ["g1", "g2"])
        reorderModel.activate(initialQuery: "release")
        _ = await waitForSearchIdle(reorderModel)
        #expect(runnerCalls == 1)
        #expect(reorderModel.moveSelection(down: true))
        #expect(reorderModel.selectedResultID == hit.id)

        // Same membership in any order does not clear results, reset selection, or re-run search.
        reorderModel.handleVisibleChatsChanged(visibleGroupIds: ["g2", "g1"])
        #expect(runnerCalls == 1)
        #expect(reorderModel.results == [hit])
        #expect(reorderModel.selectedResultID == hit.id)

        // Removing a chat invalidates and re-runs the search.
        reorderModel.handleVisibleChatsChanged(visibleGroupIds: ["g2"])
        _ = await waitForSearchIdle(reorderModel)
        #expect(runnerCalls == 2)

        // Stopping (as AccountScope.cancelAll does on account switch) resets everything cleanly.
        model.stop()
        #expect(!model.isActive)
        #expect(model.query.isEmpty)
        #expect(model.results.isEmpty)
        #expect(model.selectedResultID == nil)
    }

    @Test func retainedMessageMatchCanOpenWhileTheNextQueryIsPending() async throws {
        let hit = GlobalMessageSearchResult(
            messageId: "m42", groupId: "g1", chatTitle: "Design", senderName: "Alice",
            timelineAt: 1_700_000_000,
            snippet: GlobalMessageSearchSnippet(leading: "", match: "Release", trailing: " today")
        )
        let model = SidebarGlobalSearchViewModel(debounce: .seconds(60)) { query, _ in
            query == "release" ? [hit] : []
        }
        defer { model.dismiss() }
        model.activate(initialQuery: "release")
        model.retry()
        #expect(await waitForSearchIdle(model) == [hit])

        model.query = "lunch"
        #expect(model.isSearching)
        #expect(model.moveSelection(down: true))
        let selected = try #require(model.selectedResult())
        #expect(selected == hit)
        model.openResult(selected, query: model.resultsQuery) { _, query in
            #expect(query == "release")
            return nil
        }
        let opening = try #require(model.openResultTask)
        await opening.value

        #expect(model.isSearching)
        #expect(model.query == "lunch")
        #expect(model.selectedResult() == hit)
        model.retry()
        #expect(await waitForSearchIdle(model) == [])
    }

    /// The sidebar search keeps one session while the query is edited, so a failed open that
    /// finishes after the query moved on must refresh only its own query's results.
    @Test func lateFailedOpenCannotClearANewerQuerysResults() async throws {
        let releaseHit = GlobalMessageSearchResult(
            messageId: "m42",
            groupId: "g1",
            chatTitle: "Design",
            senderName: "Alice",
            timelineAt: 1_700_000_000,
            snippet: GlobalMessageSearchSnippet(leading: "Ship the ", match: "release", trailing: " checklist")
        )
        let deployHit = GlobalMessageSearchResult(
            messageId: "m43",
            groupId: "g2",
            chatTitle: "Ops",
            senderName: "Bob",
            timelineAt: 1_700_000_100,
            snippet: GlobalMessageSearchSnippet(leading: "", match: "Deploy", trailing: " at five")
        )
        var runnerCalls = 0
        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            searchRunner: { query, _ in
                runnerCalls += 1
                return query == "release" ? [releaseHit] : [deployHit]
            }
        )
        model.activate(initialQuery: "release")
        #expect(await waitForSearchIdle(model) == [releaseHit])

        var resumeNavigate: CheckedContinuation<GlobalMessageNavigationTarget?, Never>?
        model.openResult(releaseHit, query: "release") { _, _ in
            await withCheckedContinuation { continuation in
                resumeNavigate = continuation
            }
        }
        let openTask = try #require(model.openResultTask)

        // The user edits the query while that open is still running.
        model.activate(initialQuery: "deploy")
        #expect(await waitForSearchIdle(model) == [deployHit])
        #expect(runnerCalls == 2)

        // The open has reached navigate and is waiting there.
        let deadline = ContinuousClock.now + .seconds(5)
        while resumeNavigate == nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(resumeNavigate != nil)

        // The old open now fails (the message is gone). Its recovery belongs to "release".
        resumeNavigate?.resume(returning: nil)
        await openTask.value

        #expect(model.query == "deploy")
        #expect(!model.isSearching)
        #expect(model.results == [deployHit])
        #expect(runnerCalls == 2)
    }

    @Test func openGlobalMessageSearchResultReturnsNilWhenChatIsMissingAndCarriesQueryWhenPresent() async throws {
        let workspace = WorkspaceState.preview()
        let missing = GlobalMessageSearchResult(
            messageId: "m1",
            groupId: "missing-chat-id",
            chatTitle: "Deleted",
            senderName: "Alice",
            timelineAt: 10,
            snippet: GlobalMessageSearchSnippet(leading: "", match: "needle", trailing: "")
        )

        let missingTarget = await workspace.openGlobalMessageSearchResult(missing, searchQuery: "needle")
        #expect(missingTarget == nil)
        #expect(workspace.pendingMessageNavigation == nil)

        let chat = try #require(workspace.activeChats.first)
        workspace.selectChat(chat)
        let present = GlobalMessageSearchResult(
            messageId: String(repeating: "b", count: 64),
            groupId: chat.id,
            chatTitle: chat.title,
            senderName: "Alice",
            timelineAt: 10,
            snippet: GlobalMessageSearchSnippet(leading: "", match: "needle", trailing: "")
        )
        let target = await workspace.openGlobalMessageSearchResult(present, searchQuery: "  needle  ")
        #expect(target?.groupId == chat.id)
        #expect(target?.messageId == present.messageId)
        #expect(target?.searchQuery == "needle")
        #expect(workspace.pendingMessageNavigation == target)
    }

    @Test func pagingToADownloadingPhotoDisplaysItWhenReadyWithChatInfoClosed() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = AttachmentViewModel(accountRef: "desktop", groupIdHex: "g1", runtime: runtime)
        model.endTransferObservation(model.beginTransferObservation())
        let items = ["first", "second"].map { name in
            RetainedAttachmentItem(
                entry: Self.sharedImageEntry(messageId: name, fileName: name + ".png", timelineAt: 1))
        }
        let target = try #require(items[1].target)
        var presentation = try #require(
            SharedMediaViewerPresentation(items: items, initial: items[0], origin: .transcript))
        let first = try Self.testPNGData(width: 16, height: 16)
        presentation.initialDownload = MessageMediaDownload(
            payload: DownloadedMediaPayload(id: "first", data: first), fileName: "first.png",
            mediaType: "image/png", sizeBytes: UInt64(first.count))
        let second = try #require(DrawnPixels.fixturePNG())
        runtime.explicitAttachmentRequestResult = "transfer-intent"
        runtime.attachmentTransferSnapshots = [AttachmentTransferStateFfi.downloading, .ready].map { state in
            AttachmentTransferSnapshotFfi(items: [
                AttachmentTransferStatusFfi(
                    reference: "transfer-intent", state: state, attempt: 1,
                    received: 0, total: nil, retryAt: nil)
            ])
        }
        runtime.attachmentReadyGate.isEnabled = true
        let host = HostedViewWindow(
            SharedMediaViewerOverlay(presentation: presentation, model: model, senders: [:], onClose: {}),
            size: CGSize(width: 480, height: 320))
        defer {
            runtime.attachmentReadyGate.release()
            host.close()
        }
        // The first photo already has bytes. Only clicking Next starts the second download.
        _ = await host.steadyDrawing()
        #expect(runtime.explicitAttachmentRequestTargets.isEmpty)
        host.click(at: CGPoint(x: 443, y: 160))
        try #require(await host.settle { runtime.attachmentReadyGate.didReach })
        #expect(runtime.explicitAttachmentRequestTargets == [target])
        let waiting = try #require(host.snapshot())
        #expect(DrawnPixels.fixturePixels(in: waiting) == 0)

        runtime.attachmentBytesByReference["retained-photo"] = second
        runtime.attachmentLocalAssetResults = [
            AttachmentLocalAssetFfi(reference: "retained-photo", byteCount: UInt64(second.count))
        ]
        runtime.attachmentReadyGate.release()
        #expect(await host.settleDrawing { DrawnPixels.fixturePixels(in: $0) > 0 } != nil)
        #expect(runtime.explicitAttachmentRequestTargets == [target])
    }

    @Test(arguments: [false, true])
    func closingSharedMediaRestoresTheEditedFieldAndItsSelection(beforeLayout: Bool) async throws {
        let viewer = SharedMediaViewerHost()
        let host = HostedViewWindow(SharedMediaFocusFixture(viewer: viewer), size: CGSize(width: 480, height: 320))
        defer { host.close() }
        host.window.styleMask.insert([.titled, .closable])
        let closeButton = try #require(host.window.standardWindowButton(.closeButton))
        let content = try #require(host.window.contentView)
        host.click(at: CGPoint(x: content.bounds.midX, y: content.bounds.midY))
        try #require(await host.settle { (host.window.firstResponder as? NSTextView)?.isFieldEditor == true })
        let editor = try #require(host.window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        let selection = NSRange(location: 2, length: 3)
        editor.setSelectedRange(selection)

        let reference = mediaAttachmentReference(mediaType: "video/mp4", fileName: "clip.mp4")
        let item = RetainedAttachmentItem(
            entry: AttachmentEntryFfi(
                messageIdHex: "one", sourceMessageIdHex: "one", sender: "alice", timelineAt: 1, receivedAt: 1,
                sourceEpoch: 1, category: .video, role: .shared,
                attachment: .accepted(attachmentIndex: 0, reference: reference)))
        var presentation = try #require(SharedMediaViewerPresentation(items: [item], initial: item))
        // The native player takes focus as soon as its view is installed, before decoding frames.
        presentation.initialDownload = MessageMediaDownload(
            payload: DownloadedMediaPayload(id: "viewer-focus", data: Data([0])),
            fileName: "clip.mp4", mediaType: "video/mp4", sizeBytes: 1)
        let model = AttachmentViewModel(
            accountRef: "desktop", groupIdHex: "g1", runtime: FakeMarmotRuntime(accounts: []))

        try #require(!closeButton.isHidden)
        viewer.present(presentation, model: model, senders: [:])
        try #require(closeButton.isHidden)
        let countsAsVisible = WorkspaceState.defaultConversationWindowVisibilityProvider(
            keyWindow: host.window, conversationWindow: host.window)
        #expect(!countsAsVisible)
        if !beforeLayout {
            let playerClass = try #require(NSClassFromString("AVPlayerView"))
            func player(in view: NSView) -> NSView? {
                if view.isKind(of: playerClass) { return view }
                return view.subviews.lazy.compactMap { player(in: $0) }.first
            }
            try #require(await host.settle { !field.isEnabled && player(in: content) != nil })
            let control = try #require(player(in: content))
            try #require(host.window.makeFirstResponder(control))
            // AVKit can give focus to a child playback control.
            let focused = try #require(host.window.firstResponder as? NSView)
            try #require(focused === control || focused.isDescendant(of: control))
        }
        viewer.dismiss()
        #expect(!closeButton.isHidden)
        #expect(
            await host.settle {
                guard let restored = field.currentEditor() as? NSTextView, host.window.firstResponder === restored
                else { return false }
                return restored.selectedRange() == selection
            })
    }

    @Test func closingRenderedSharedMediaReturnsFocusToAMultilineEditor() async throws {
        let viewer = SharedMediaViewerHost()
        let host = HostedViewWindow(
            SharedMediaFocusFixture(viewer: viewer, multiline: true), size: CGSize(width: 480, height: 320))
        defer { host.close() }
        host.click(at: CGPoint(x: 150, y: 48))
        let editor = try #require(host.window.firstResponder as? NSTextView)
        try #require(!editor.isFieldEditor)
        let item = RetainedAttachmentItem(
            entry: Self.sharedImageEntry(messageId: "one", fileName: "one.png", timelineAt: 1))
        let presentation = try #require(SharedMediaViewerPresentation(items: [item], initial: item))
        let model = AttachmentViewModel(
            accountRef: "desktop", groupIdHex: "g1", runtime: FakeMarmotRuntime(accounts: []))

        viewer.present(presentation, model: model, senders: [:])
        _ = try #require(await host.steadyDrawing())
        try #require(host.window.firstResponder !== editor)
        viewer.dismiss()
        #expect(await host.settle { host.window.firstResponder === editor })
    }

    @Test func theLibraryReclaimsFocusOnlyAfterClosingItsOwnViewer() async throws {
        let viewer = SharedMediaViewerHost()
        let entry = Self.sharedImageEntry(messageId: "one", fileName: "one.png", timelineAt: 1)
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [entry], version: AttachmentHistoryVersion(noPointer: .init()), nextCursor: nil,
                hasMore: false))
        let model = AttachmentViewModel(accountRef: "desktop", groupIdHex: "g1", runtime: runtime)
        var libraryReceivedEscape = false
        let host = HostedViewWindow(
            SharedMediaLibraryFocusFixture(
                viewer: viewer, model: model, onLibraryEscape: { libraryReceivedEscape = true }),
            size: CGSize(width: 600, height: 600))
        defer { host.close() }
        try #require(await host.settle { !model.items.isEmpty })
        _ = await host.steadyDrawing()
        host.click(at: CGPoint(x: 140, y: 20))
        let editor = try #require(host.window.firstResponder as? NSTextView)
        let field = try #require(editor.delegate as? NSTextField)
        let item = try #require(model.items.first)
        let target = try #require(item.target)
        let transcript = try #require(SharedMediaViewerPresentation.loaded(target, in: model))

        viewer.present(transcript, model: model, senders: [:])
        try #require(await host.settle { !field.isEnabled && host.window.firstResponder !== editor })
        viewer.dismiss()
        _ = await host.steadyDrawing()
        let restored = try #require(field.currentEditor())
        #expect(host.window.firstResponder === restored)

        // Open the first tile in the real grid, below the 40-point search row. On return
        // Escape must reach the library page rather than the background search field.
        host.click(at: CGPoint(x: host.window.frame.width * 0.18, y: 185))
        try #require(await host.settle { viewer.content?.presentation.origin == .library && !field.isEnabled })
        viewer.dismiss()
        _ = await host.steadyDrawing()
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        host.window.sendEvent(escape)
        #expect(libraryReceivedEscape)
    }

    @Test func resizingASparseSharedMediaMonthKeepsThePhotosInTheirGallerySlots() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [
                    Self.sharedImageEntry(messageId: "newer", fileName: "newer.png", timelineAt: 200),
                    Self.sharedImageEntry(messageId: "older", fileName: "older.png", timelineAt: 100),
                ],
                version: AttachmentHistoryVersion(noPointer: .init()), nextCursor: nil, hasMore: false
            ))
        let model = AttachmentViewModel(accountRef: "Desktop Account", groupIdHex: "g1", runtime: runtime)
        var opened: SharedMediaViewerPresentation?
        let host = HostedViewWindow(
            SharedMediaLibraryView(
                model: model, category: .constant(.media), onEscape: nil, viewerOrigin: nil,
                allowsEntryFocus: true,
                onOpenMedia: { opened = $0 }),
            size: CGSize(width: 600, height: 600))
        defer { host.close() }
        try #require(await host.settle { model.items.count == 2 && !model.isLoading })

        func open(atWidthFraction fraction: CGFloat) async throws -> SharedMediaViewerPresentation {
            opened = nil
            let point = CGPoint(x: host.window.frame.width * fraction, y: 145)
            _ = await host.settle {
                if opened == nil { host.click(at: point) }
                return opened != nil
            }
            return try #require(opened)
        }

        let compact = try await open(atWidthFraction: 0.18)
        #expect(compact.items.map(\.messageIdHex) == ["newer", "older"])
        #expect(compact.initialIndex == 0)
        #expect(compact.origin == .library)
        // In a three-column gallery this reaches the second photo. If two photos stretch to fill
        // the month, this click still falls on the first.
        #expect(try await open(atWidthFraction: 0.40).initialIndex == 1)

        host.window.setContentSize(CGSize(width: 1_800, height: 600))
        // The inspector keeps three slots when it widens. An adaptive six-column grid would
        // open the second photo at 18%; stretching just the two photos would open the first at 40%.
        let wideFirst = try await open(atWidthFraction: 0.18)
        let wideSecond = try await open(atWidthFraction: 0.40)
        #expect(wideFirst.initialIndex == 0)
        #expect(wideSecond.initialIndex == 1)
        #expect(wideSecond.items.map(\.messageIdHex) == ["newer", "older"])
    }

    @Test func returningFromMemberProfileKeepsScrollPositionAndLoadsTheCurrentPhoto() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let workspace = WorkspaceState(clientFactory: { runtime })
        let contact = NewChatRecipient(
            sourceQuery: "alice", memberRef: "alice", accountIdHex: "alice", npub: "",
            displayName: "Alice", pictureURL: nil)
        let model = AttachmentViewModel(accountRef: "Desktop Account", groupIdHex: "group", runtime: runtime)
        let entry = Self.sharedImageEntry(messageId: "photo", fileName: "photo.png", timelineAt: 100)
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [entry], version: AttachmentHistoryVersion(noPointer: .init()),
                nextCursor: nil, hasMore: false))
        let photo = try Self.testPNGData(width: 8, height: 8)
        let original = UUID().uuidString
        let replacement = UUID().uuidString
        runtime.attachmentBytesByReference = [original: photo, replacement: photo]
        runtime.attachmentLocalAssetResults = [.init(reference: original, byteCount: UInt64(photo.count))]
        await model.refreshHistory()
        defer { model.stopTransferObservation() }
        let item = try #require(model.items.first)
        let target = try #require(item.target)
        var reads: [String] = []
        runtime.attachmentAssetReadHook = { @MainActor reference in
            #expect(workspace.contactDetailsTarget == nil, "A covered photo should wait until Back to load its bytes")
            reads.append(reference)
        }
        defer { runtime.attachmentAssetReadHook = nil }

        let blocked = BlockedUsersViewModel(accountRef: "Desktop Account", runtime: runtime)
        var pushedProfile: String?
        var projectedAsset: String?
        let host = HostedViewWindow(
            ChatInfoNavigationStack(contact: { workspace.contactDetailsTarget }, showsChatInfo: true) {
                ScrollView {
                    VStack {
                        RetainedMediaTile(item: item, model: model, sideLength: 80) { _ in }
                        Color.clear.frame(height: 1200)
                    }
                }
                .onChange(of: model.localAssetsByTarget[target]?.reference, initial: true) { _, reference in
                    projectedAsset = reference
                }
            } contactDetails: { member, isPushed in
                ContactDetailsView(contact: member, blockedUsersModel: blocked, returnsToGroupInfo: isPushed)
                    .onAppear { if isPushed { pushedProfile = member.accountIdHex } }
            }
            .environment(workspace)
            .environment(SessionState()),
            size: CGSize(width: 320, height: 360))
        defer { host.close() }
        try #require(await host.settle { reads.contains(original) })

        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = scrollView(in: child) { return scroll }
            }
            return nil
        }
        let content = try #require(host.window.contentView)
        let scroll = try #require(scrollView(in: content))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        try #require(await host.settle { scroll.documentVisibleRect.minY > 100 })
        let beforePush = scroll.documentVisibleRect.minY

        workspace.contactDetailsTarget = contact
        try #require(await host.settle { pushedProfile == contact.accountIdHex })
        runtime.attachmentLocalAssetResults = [.init(reference: replacement, byteCount: UInt64(photo.count))]
        await model.refreshLocalAssets()
        try #require(await host.settle { projectedAsset == replacement })
        // Keep the profile open while SwiftUI schedules a task for the new asset and dispatches its read.
        let readWhileCovered = await host.settle(timeout: .milliseconds(500)) { reads.contains(replacement) }
        #expect(!readWhileCovered)

        workspace.closeContactDetails()
        try #require(await host.settle { reads.contains(replacement) })
        let restoredScroll = try #require(scrollView(in: content))
        #expect(restoredScroll.documentVisibleRect.minY == beforePush)
    }

    @Test func attachmentViewModelReopeningInspectorDoesNotEraseInFlightLoadMorePages() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let entry1 = Self.sharedImageEntry(messageId: "m1", fileName: "one.png", timelineAt: 200)
        let entry2 = Self.sharedImageEntry(messageId: "m2", fileName: "two.png", timelineAt: 100)
        let page1 = AttachmentPageReadFfi.page(
            page: AttachmentPageFfi(
                entries: [entry1],
                version: AttachmentHistoryVersion(noPointer: .init()),
                nextCursor: nil,
                hasMore: true
            )
        )
        let page2 = AttachmentPageReadFfi.page(
            page: AttachmentPageFfi(
                entries: [entry2],
                version: AttachmentHistoryVersion(noPointer: .init()),
                nextCursor: nil,
                hasMore: false
            )
        )
        runtime.attachmentHistoryPageQueue = [page1, page2]
        let model = AttachmentViewModel(accountRef: "Desktop Account", groupIdHex: "g1", runtime: runtime)
        await model.refreshHistory()
        #expect(model.items.map(\.messageIdHex) == ["m1"])

        // Pause page 2 in flight and simulate reopening Chat Info calling refreshHistory().
        let enteredPage2 = AsyncStream<Void>.makeStream()
        let releasePage2 = AsyncStream<Void>.makeStream()
        runtime.attachmentHistoryPageHook = {
            enteredPage2.continuation.yield(())
            var iterator = releasePage2.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        let loadMoreTask = Task { await model.loadMore() }
        var enteredIterator = enteredPage2.stream.makeAsyncIterator()
        _ = await enteredIterator.next()

        // Calling refreshHistory while loadMore is in flight must NOT wipe entries/cursor/version.
        await model.refreshHistory()
        #expect(model.items.map(\.messageIdHex) == ["m1"])

        releasePage2.continuation.yield(())
        await loadMoreTask.value
        #expect(model.items.map(\.messageIdHex) == ["m1", "m2"])
    }

    @Test func attachmentViewModelTransferObservationSurvivesFirstCloseAndDoesNotRestartAfterFinalClose() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let entry = Self.sharedImageEntry(messageId: "m1", fileName: "one.png", timelineAt: 200)
        let target = AttachmentLocalTargetFfi(messageIdHex: "m1", sourceMessageIdHex: "m1", attachmentIndex: 0)
        runtime.attachmentHistoryPageResult = .page(
            page: AttachmentPageFfi(
                entries: [entry],
                version: AttachmentHistoryVersion(noPointer: .init()),
                nextCursor: nil,
                hasMore: false
            )
        )
        runtime.attachmentTransferSnapshots = [
            AttachmentTransferSnapshotFfi(items: [
                AttachmentTransferStatusFfi(
                    reference: "ref-1",
                    state: .downloading,
                    attempt: 1,
                    received: 64,
                    total: 128,
                    retryAt: nil
                )
            ])
        ]
        runtime.attachmentTransferDelayNanoseconds = 60_000_000

        let model = AttachmentViewModel(accountRef: "Desktop Account", groupIdHex: "g1", runtime: runtime)
        let inspectorOwner = model.beginTransferObservation()
        let libraryOwner = model.beginTransferObservation()
        await model.refreshHistory()

        // Close the first surface while the transfer snapshot is still pending.
        model.endTransferObservation(inspectorOwner)
        #expect(runtime.attachmentTransferCancellationCount == 0)

        // The second surface still receives the snapshot!
        let deadline = ContinuousClock.now + .seconds(5)
        while model.transfersByTarget[target]?.state != .downloading && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.transfersByTarget[target]?.state == .downloading)

        // Now pause an explicit refreshLocalAssets() in flight, close the FINAL owner, then let the
        // refresh finish: it must NOT start a replacement transfer subscription with zero owners!
        let subscriptionsBeforeFinalClose = runtime.attachmentTransferSubscriptionCount
        let enteredRefresh = AsyncStream<Void>.makeStream()
        let releaseRefresh = AsyncStream<Void>.makeStream()
        runtime.attachmentLocalAssetsHook = {
            enteredRefresh.continuation.yield(())
            var iterator = releaseRefresh.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        let refreshTask = Task { await model.refreshLocalAssets() }
        var enteredRefreshIterator = enteredRefresh.stream.makeAsyncIterator()
        _ = await enteredRefreshIterator.next()

        model.endTransferObservation(libraryOwner)
        #expect(runtime.attachmentTransferCancellationCount >= 1)

        releaseRefresh.continuation.yield(())
        await refreshTask.value
        #expect(runtime.attachmentTransferSubscriptionCount == subscriptionsBeforeFinalClose)
    }

    private static func sharedImageEntry(messageId: String, fileName: String, timelineAt: UInt64)
        -> AttachmentEntryFfi
    {
        AttachmentEntryFfi(
            messageIdHex: messageId,
            sourceMessageIdHex: messageId,
            sender: "alice",
            timelineAt: timelineAt,
            receivedAt: timelineAt,
            sourceEpoch: 1,
            category: .image,
            role: .shared,
            attachment: .accepted(
                attachmentIndex: 0,
                reference: MediaAttachmentReferenceFfi(
                    locators: [],
                    ciphertextSha256: "ciphertext-\(messageId)",
                    plaintextSha256: "plaintext-\(messageId)",
                    nonceHex: "nonce-\(messageId)",
                    fileName: fileName,
                    mediaType: "image/png",
                    version: .v2,
                    sourceEpoch: 1,
                    dim: nil,
                    thumbhash: nil
                )
            )
        )
    }

    private func waitForSearchIdle(_ model: SidebarGlobalSearchViewModel) async -> [GlobalMessageSearchResult] {
        let deadline = ContinuousClock.now + .seconds(5)
        while model.isSearching && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        return model.results
    }

    // MARK: - #1044: Shared Media & Files icons, truthful metadata, categories

    @Test func sharedMediaCategoriesOnlyIncludeMediaAndFiles() {
        #expect(SharedMediaLibraryCategory.allCases == [.media, .files])
    }

    @Test func retainedFileTypeIconsResolveViaUTTypeWithoutTriggeringDownloads() {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let pdfType = AttachmentFileTypeIcon.contentType(mediaType: "application/pdf", fileName: "spec.pdf")
        #expect(pdfType.conforms(to: .pdf))

        let fallbackByExtension = AttachmentFileTypeIcon.contentType(
            mediaType: "application/octet-stream",
            fileName: "archive.zip"
        )
        #expect(fallbackByExtension.conforms(to: .zip) || fallbackByExtension == .data)

        let unknownType = AttachmentFileTypeIcon.contentType(mediaType: "", fileName: "mystery")
        #expect(unknownType == .data)

        let icon = AttachmentFileTypeIcon.icon(mediaType: "application/pdf", fileName: "spec.pdf")
        #expect(icon.size.width > 0 && icon.size.height > 0)

        // Resolving file icons must never call MDK or trigger any download.
        #expect(runtime.timelineMessageQueries.isEmpty)
    }

    @Test func retainedFileRowMetadataIsTruthfulAboutLocalSizeAndRejection() {
        #expect(
            RetainedFileRowMetadata.subtitle(
                mediaType: "application/pdf",
                fileName: "spec.pdf",
                isRejected: true,
                retainedByteCount: 4_096
            ) == L10n.string("Attachment couldn’t be read")
        )

        #expect(
            RetainedFileRowMetadata.subtitle(
                mediaType: "application/pdf",
                fileName: "spec.pdf",
                isRejected: false,
                retainedByteCount: nil
            ) == "PDF"
        )

        let retainedSubtitle = RetainedFileRowMetadata.subtitle(
            mediaType: "application/pdf",
            fileName: "spec.pdf",
            isRejected: false,
            retainedByteCount: 12_345
        )
        #expect(retainedSubtitle.hasPrefix("PDF · "))
    }

    @Test func retainedFileRowMetadataNamesTheKindNotTheMIMEType() {
        // The row's icon resolves the file's kind; the label must agree with it, never print
        // `application/octet-stream` for a file the sender could not classify.
        #expect(
            RetainedFileRowMetadata.subtitle(
                mediaType: "application/octet-stream",
                fileName: "design.sketch",
                isRejected: false,
                retainedByteCount: nil
            ) == "SKETCH"
        )
        #expect(
            RetainedFileRowMetadata.subtitle(
                mediaType: nil,
                fileName: nil,
                isRejected: false,
                retainedByteCount: nil
            ) == L10n.string("File")
        )
    }

    @Test func globalMessageSearchSnippetFallsBackToBoundedPrefixWhenNoTokenMatches() {
        let shortSnippet = GlobalMessageSearchText.snippet(from: "Short note", tokens: ["missing"])
        #expect(shortSnippet == GlobalMessageSearchSnippet(leading: "Short note", match: "", trailing: ""))

        let longText = String(repeating: "a", count: 200)
        let longSnippet = GlobalMessageSearchText.snippet(from: longText, tokens: ["missing"])
        #expect(longSnippet.match.isEmpty)
        #expect(longSnippet.trailing.isEmpty)
        #expect(longSnippet.leading == String(repeating: "a", count: 160) + "…")
    }

    @Test func globalMessageSearchEnginePaginatesOlderPagesUntilItFindsNewestMatch() throws {
        let account = desktopAccount()
        let unknownSender = String(repeating: "e", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        var group = messageGroup()
        group.groupIdHex = "paged-group"
        runtime.installGroups([group])
        var records: [TimelineMessageRecordFfi] = [
            timelineMessage(
                id: "m-match",
                groupIdHex: "paged-group",
                sender: unknownSender,
                plaintext: "needle in page two",
                recordedAt: 1_700_000_000
            )
        ]
        for index in 1...205 {
            records.append(
                timelineMessage(
                    id: "m-\(index)",
                    groupIdHex: "paged-group",
                    sender: unknownSender,
                    plaintext: "unrelated filler \(index)",
                    recordedAt: 1_700_000_000 + UInt64(index)
                )
            )
        }
        runtime.installTimelinePage(
            TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "paged-group"
        )

        let results = try GlobalMessageSearchEngine.searchLatestByChat(
            client: runtime,
            accountRef: account.label,
            localAccountId: account.accountIdHex,
            localDisplayName: "Me",
            nicknames: .none,
            scopes: [GlobalMessageSearchScope(groupId: "paged-group", title: "Paged")],
            query: "needle",
            checkCancellation: {}
        )
        #expect(results.count == 1)
        #expect(results.first?.messageId == "m-match")
        #expect(runtime.timelineMessageQueries.count == 2)
    }

    @Test func completePendingMessageNavigationClearsOnlyMatchingTarget() {
        let workspace = WorkspaceState.preview()
        let first = GlobalMessageNavigationTarget(
            requestId: UUID(), groupId: "g1", messageId: "m1", searchQuery: "needle"
        )
        let other = GlobalMessageNavigationTarget(
            requestId: UUID(), groupId: "g1", messageId: "m2", searchQuery: "needle"
        )
        workspace.pendingMessageNavigation = first
        workspace.completePendingMessageNavigation(other)
        #expect(workspace.pendingMessageNavigation == first)
        workspace.completePendingMessageNavigation(first)
        #expect(workspace.pendingMessageNavigation == nil)
    }

    @Test func sidebarGlobalSearchViewModelHandlesEmptyQueryErrorsRetryAndOpenResult() async throws {
        // Without a searchRunner or with whitespace query, results clear cleanly.
        let runnerless = SidebarGlobalSearchViewModel(debounce: .zero, searchRunner: nil)
        runnerless.activate(initialQuery: "hello")
        #expect(runnerless.results.isEmpty)
        #expect(!runnerless.isSearching)

        let hit = GlobalMessageSearchResult(
            messageId: "m1",
            groupId: "g1",
            chatTitle: "Chat",
            senderName: "Alice",
            timelineAt: 1_700_000_000,
            snippet: GlobalMessageSearchSnippet(leading: "", match: "hello", trailing: "")
        )
        var shouldFail = true
        var searchRuns = 0
        let model = SidebarGlobalSearchViewModel(
            debounce: .zero,
            searchRunner: { _, _ in
                searchRuns += 1
                if shouldFail { throw FakeMarmotRuntimeError.unused }
                return [hit]
            }
        )

        model.activate(initialQuery: "hello")
        _ = await waitForSearchIdle(model)
        #expect(model.error != nil)
        #expect(model.results.isEmpty)

        // Re-activating with a different query updates query; retry re-runs immediately.
        shouldFail = false
        model.retry()
        let recovered = await waitForSearchIdle(model)
        #expect(model.error == nil)
        #expect(recovered == [hit])

        // Re-activating while already active updates the query.
        model.activate(initialQuery: "hello again")
        _ = await waitForSearchIdle(model)
        #expect(model.query == "hello again")

        // Clearing to whitespace resets results.
        model.query = "   "
        #expect(model.results.isEmpty)
        #expect(!model.isSearching)

        // openResult returning nil invalidates and restarts; returning a target keeps search active
        // (so the reader can step across hits) without restarting search.
        model.query = "hello"
        _ = await waitForSearchIdle(model)
        let runsBeforeNilOpen = searchRuns
        model.openResult(hit, query: "hello") { _, _ in nil }
        let restarted = await waitFor(attempts: 200) { searchRuns > runsBeforeNilOpen && !model.isSearching }
        #expect(restarted)
        #expect(model.isActive)

        let runsBeforeSuccessOpen = searchRuns
        var navigated = false
        model.openResult(hit, query: "hello") { _, _ in
            navigated = true
            return GlobalMessageNavigationTarget(
                requestId: UUID(), groupId: "g1", messageId: "m1", searchQuery: "hello")
        }
        let opened = await waitFor(attempts: 200) { navigated }
        #expect(opened)
        #expect(model.isActive)
        #expect(searchRuns == runsBeforeSuccessOpen)
    }

    // MARK: - Contrast helper (WCAG 2.1)

    private static func contrastRatio(
        between first: NSColor,
        and second: NSColor,
        in appearance: NSAppearance
    ) throws -> Double {
        let l1 = try relativeLuminance(of: first, in: appearance)
        let l2 = try relativeLuminance(of: second, in: appearance)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private static func srgbColorDistance(
        between first: NSColor,
        and second: NSColor,
        in appearance: NSAppearance
    ) throws -> Double {
        let a = try resolveSRGB(first, in: appearance)
        let b = try resolveSRGB(second, in: appearance)
        let dr = Double(a.redComponent - b.redComponent)
        let dg = Double(a.greenComponent - b.greenComponent)
        let db = Double(a.blueComponent - b.blueComponent)
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    private static func resolveSRGB(_ color: NSColor, in appearance: NSAppearance) throws -> NSColor {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return try #require(resolved)
    }

    private static func relativeLuminance(of color: NSColor, in appearance: NSAppearance) throws -> Double {
        let srgb = try resolveSRGB(color, in: appearance)
        func linearize(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(srgb.redComponent)
            + 0.7152 * linearize(srgb.greenComponent)
            + 0.0722 * linearize(srgb.blueComponent)
    }

    @Test func escapeClosesTheSharedMediaViewerAndRespectsAttachedSheets() async throws {
        let model = AttachmentViewModel(
            accountRef: "desktop", groupIdHex: "group-escape", runtime: FakeMarmotRuntime(accounts: []))
        let viewer = SharedMediaViewerHost()
        let host = HostedViewWindow(SharedMediaFocusFixture(viewer: viewer), size: CGSize(width: 480, height: 320))
        defer { host.close() }

        let reference = mediaAttachmentReference(mediaType: "image/jpeg", fileName: "photo.jpg")
        let item = RetainedAttachmentItem(
            entry: AttachmentEntryFfi(
                messageIdHex: "m1", sourceMessageIdHex: "m1", sender: "alice", timelineAt: 1_700_000_000,
                receivedAt: 1_700_000_000, sourceEpoch: 1, category: .image, role: .shared,
                attachment: .accepted(attachmentIndex: 0, reference: reference)))
        let presentation = try #require(SharedMediaViewerPresentation(items: [item], initial: item, origin: .library))
        viewer.present(presentation, model: model, senders: [:])
        try #require(await host.settle { viewer.content != nil && host.window.firstResponder != nil })

        let responder = try #require(host.window.firstResponder)
        let bareEscape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: ComposerSurfaceKey.escape))
        let cmdEscape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false,
                keyCode: ComposerSurfaceKey.escape))

        // Modified Escape leaves the viewer open.
        NSApp.sendEvent(cmdEscape)
        #expect(viewer.content != nil)

        // While a sheet (such as Save As or an error alert) is attached, Escape does not dismiss the viewer.
        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.animationBehavior = .none
        host.window.beginSheet(sheet, completionHandler: nil)
        defer { if host.window.attachedSheet === sheet { host.window.endSheet(sheet) } }
        try #require(await host.settle { host.window.attachedSheet === sheet })
        NSApp.sendEvent(bareEscape)
        responder.cancelOperation(nil)
        #expect(viewer.content != nil)

        // Move focus off `ButtonsView` (mirroring AVPlayerView taking focus during video playback)
        // and verify bare Escape still dismisses via the local `.keyDown` monitor.
        host.window.endSheet(sheet)
        try #require(await host.settle { host.window.attachedSheet == nil })
        host.window.makeFirstResponder(host.window)
        NSApp.sendEvent(bareEscape)
        #expect(await host.settle { viewer.content == nil })
    }
}

private struct SharedMediaFocusFixture: View {
    let viewer: SharedMediaViewerHost
    var multiline = false
    @State private var query = "library search"

    var body: some View {
        Group {
            if multiline {
                TextEditor(text: $query)
            } else {
                TextField("Search", text: $query)
            }
        }
        .padding()
        .disabled(viewer.content != nil)
        .overlay { SharedMediaViewerLayer(host: viewer) }
        .sharedMediaViewerWindowChrome(viewer)
    }
}

private struct SharedMediaLibraryFocusFixture: View {
    let viewer: SharedMediaViewerHost
    let model: AttachmentViewModel
    let onLibraryEscape: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search", text: .constant("conversation"))
                .frame(height: 40)
            SharedMediaLibraryView(
                model: model, category: .constant(.media), onEscape: onLibraryEscape,
                viewerOrigin: viewer.content?.presentation.origin, allowsEntryFocus: true,
                onOpenMedia: { viewer.present($0, model: model, senders: [:]) })
        }
        .disabled(viewer.content != nil)
        .overlay { SharedMediaViewerLayer(host: viewer) }
        .sharedMediaViewerWindowChrome(viewer)
    }
}
