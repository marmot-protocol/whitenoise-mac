import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
struct DoubleClickReactionTests {
    // MARK: - Preference resolution, persistence, and reset

    @Test func defaultsToThumbsUpWhenUnset() {
        let defaults = EphemeralUserDefaults()
        let preference = DoubleClickReactionPreference(defaults: defaults)

        #expect(preference.emoji == "👍")
        #expect(defaults.object(forKey: DoubleClickReactionPreference.storageKey) == nil)
    }

    @Test func persistsAndReloadsValidStandardEmoji() {
        let defaults = EphemeralUserDefaults()
        let preference = DoubleClickReactionPreference(defaults: defaults)

        #expect(preference.setEmoji("  🔥  "))
        #expect(preference.emoji == "🔥")
        #expect(defaults.string(forKey: DoubleClickReactionPreference.storageKey) == "🔥")

        // Multi-scalar and VS16-promoted Unicode emoji are accepted as a single emoji.
        for candidate in ["❤️", "☀️", "👍🏽", "👨‍👩‍👧‍👦", "🇺🇸", "1️⃣"] {
            #expect(preference.setEmoji(candidate))
            #expect(preference.emoji == candidate)
            let reloaded = DoubleClickReactionPreference(defaults: defaults)
            #expect(reloaded.emoji == candidate)
        }
    }

    @Test func rejectsInvalidCandidatesWithoutChangingStoredEmoji() {
        let defaults = EphemeralUserDefaults()
        let preference = DoubleClickReactionPreference(defaults: defaults)
        #expect(preference.setEmoji("🎉"))

        for invalid in [
            "", "   ", "a", "1", "hello", "👍🔥", ":party:", "★",
            "a\u{FE0F}", "\u{FE0F}", "1\u{FE0F}",
        ] {
            #expect(!preference.setEmoji(invalid), "Expected \(invalid.debugDescription) to be rejected")
            #expect(preference.emoji == "🎉")
            #expect(defaults.string(forKey: DoubleClickReactionPreference.storageKey) == "🎉")
        }
    }

    @Test func sanitizesMalformedStoredValuesBackToDefault() {
        let defaults = EphemeralUserDefaults()
        defaults.set("not-an-emoji", forKey: DoubleClickReactionPreference.storageKey)

        let preference = DoubleClickReactionPreference(defaults: defaults)

        #expect(preference.emoji == "👍")
        #expect(defaults.string(forKey: DoubleClickReactionPreference.storageKey) == "👍")

        defaults.set(["🔥", "🎉"], forKey: DoubleClickReactionPreference.storageKey)
        let fromWrongType = DoubleClickReactionPreference(defaults: defaults)
        #expect(fromWrongType.emoji == "👍")
        #expect(defaults.string(forKey: DoubleClickReactionPreference.storageKey) == "👍")
    }

    @Test func resetsToDefaultOnEraseAppData() {
        let defaults = EphemeralUserDefaults()
        let store = AppPreferencesStore(defaults: defaults)
        #expect(store.doubleClickReaction.setEmoji("❤️"))
        #expect(store.doubleClickReaction.emoji == "❤️")

        store.resetFeaturePreferences()

        #expect(store.doubleClickReaction.emoji == "👍")
        #expect(defaults.object(forKey: DoubleClickReactionPreference.storageKey) == nil)
    }

    // MARK: - Message eligibility

    private static func makeMessage(
        isOutgoing: Bool = false,
        isDeleted: Bool = false,
        presentation: MessagePresentation = .chat,
        sourceMessageIdHex: String? = "source-id",
        invalidationStatus: String? = nil,
        reactions: [MessageReaction] = []
    ) -> MessageItem {
        MessageItem(
            id: "msg-1",
            sourceMessageIdHex: sourceMessageIdHex,
            senderName: "Alice",
            body: "Hello",
            sentAt: Date(),
            isDeleted: isDeleted,
            invalidationStatus: invalidationStatus,
            isOutgoing: isOutgoing,
            reactions: reactions,
            presentation: presentation
        )
    }

    @Test func eligibleForConfirmedIncomingAndOutgoingChatBubbles() {
        let incoming = Self.makeMessage(isOutgoing: false)
        let outgoing = Self.makeMessage(isOutgoing: true, sourceMessageIdHex: "confirmed-id")

        #expect(
            MessageDoubleClickReaction.isEligible(
                message: incoming,
                deliveryIndicator: .none,
                isSelectionMode: false,
                isSearchActive: false,
                isReadOnly: false
            )
        )
        #expect(
            MessageDoubleClickReaction.isEligible(
                message: outgoing,
                deliveryIndicator: .delivered,
                isSelectionMode: false,
                isSearchActive: false,
                isReadOnly: false
            )
        )
    }

    @Test func disabledForSendingFailedDeletedAndNonBubbleRows() {
        let sending = Self.makeMessage(isOutgoing: true, sourceMessageIdHex: nil)
        let failed = Self.makeMessage(
            isOutgoing: true,
            sourceMessageIdHex: nil,
            invalidationStatus: MessageItem.localPublishFailedStatus
        )
        let deleted = Self.makeMessage(isDeleted: true)
        let poll = Self.makeMessage(presentation: .poll)
        let system = Self.makeMessage(presentation: .groupSystem)
        let unsupported = Self.makeMessage(presentation: .unsupported)

        #expect(
            !MessageDoubleClickReaction.isEligible(
                message: sending,
                deliveryIndicator: .sending,
                isSelectionMode: false,
                isSearchActive: false,
                isReadOnly: false
            )
        )
        #expect(
            !MessageDoubleClickReaction.isEligible(
                message: failed,
                deliveryIndicator: .failed,
                isSelectionMode: false,
                isSearchActive: false,
                isReadOnly: false
            )
        )
        #expect(
            !MessageDoubleClickReaction.isEligible(
                message: deleted,
                deliveryIndicator: .none,
                isSelectionMode: false,
                isSearchActive: false,
                isReadOnly: false
            )
        )
        for nonBubble in [poll, system, unsupported] {
            #expect(
                !MessageDoubleClickReaction.isEligible(
                    message: nonBubble,
                    deliveryIndicator: .none,
                    isSelectionMode: false,
                    isSearchActive: false,
                    isReadOnly: false
                )
            )
        }
    }

    @Test func disabledInSelectionSearchReadOnlyAndPreviewStates() {
        let message = Self.makeMessage()

        #expect(
            !MessageDoubleClickReaction.isEligible(
                message: message,
                deliveryIndicator: .none,
                isSelectionMode: true,
                isSearchActive: false,
                isReadOnly: false
            )
        )
        #expect(
            !MessageDoubleClickReaction.isEligible(
                message: message,
                deliveryIndicator: .none,
                isSelectionMode: false,
                isSearchActive: true,
                isReadOnly: false
            )
        )
        #expect(
            !MessageDoubleClickReaction.isEligible(
                message: message,
                deliveryIndicator: .none,
                isSelectionMode: false,
                isSearchActive: false,
                isReadOnly: true
            )
        )
        #expect(
            !MessageDoubleClickReaction.isEligible(
                message: message,
                deliveryIndicator: .none,
                isSelectionMode: false,
                isSearchActive: false,
                isReadOnly: false,
                isPreview: true
            )
        )
    }

    // MARK: - Accessibility action & multi-reaction removal safety

    @Test func accessibilityActionTitleReflectsAddOrRemoveState() {
        let en = Locale(identifier: "en")
        let addTitle = MessageDoubleClickReaction.accessibilityActionTitle(
            emoji: "👍",
            reactions: [],
            locale: en
        )
        #expect(addTitle == "React with 👍")

        let removeTitle = MessageDoubleClickReaction.accessibilityActionTitle(
            emoji: "🔥",
            reactions: [MessageReaction(emoji: "🔥", count: 1, isOwn: true)],
            locale: en
        )
        #expect(removeTitle == "Remove 🔥 reaction")
    }

    @Test func togglingOffDefaultReactionRequiresConfirmationWhenOtherOwnReactionsExist() {
        let singleOwn = Self.makeMessage(reactions: [
            MessageReaction(emoji: "👍", count: 1, isOwn: true)
        ])
        let singlePick = MessageReactionPick.resolve(emoji: "👍", reactions: singleOwn.reactions)
        #expect(!singlePick.needsConfirmation(on: singleOwn))

        let multipleOwn = Self.makeMessage(reactions: [
            MessageReaction(emoji: "👍", count: 1, isOwn: true),
            MessageReaction(emoji: "❤️", count: 1, isOwn: true),
        ])
        let multiPick = MessageReactionPick.resolve(emoji: "👍", reactions: multipleOwn.reactions)
        #expect(multiPick.needsConfirmation(on: multipleOwn))
    }

    // MARK: - Light & Dark appearance rendering

    @Test func appearanceSettingsRendersDoubleClickReactionInLightAndDarkMode() async {
        let workspace = WorkspaceState.preview()
        let size = CGSize(width: 560, height: 600)
        for (scheme, appearanceName) in [
            (ColorScheme.light, NSAppearance.Name.aqua),
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
        ] {
            let host = HostedViewWindow(
                AppearanceSettingsView()
                    .environment(workspace)
                    .environment(\.locale, Locale(identifier: "en"))
                    .frame(width: size.width, height: size.height)
                    .background(WNColor.backgroundPrimary)
                    .environment(\.colorScheme, scheme),
                size: size
            )
            defer { host.close() }
            host.window.appearance = NSAppearance(named: appearanceName)
            let drawing = await host.settleDrawing { rep in
                DrawnText.contains("Double-Click Reaction", in: rep)
                    && DrawnText.contains("Double-click a message to react", in: rep)
            }
            if drawing == nil, let snapshot = host.snapshot() {
                Issue.record(
                    "AppearanceSettingsView (\(scheme)) recognized: \(DrawnText.recognized(in: snapshot))"
                )
            } else {
                #expect(drawing != nil)
            }
        }
    }

    // MARK: - View identity & link-region exclusion

    @MainActor
    @Observable
    fileprivate final class AccessibilityIdentityHarness {
        var isEnabled = false
        var appearCount = 0
        var disappearCount = 0
    }

    @Test func accessibilityModifierPreservesChildIdentityAcrossEligibilityFlips() async {
        struct ProbeView: View {
            let harness: AccessibilityIdentityHarness
            var body: some View {
                Text(verbatim: "Hello")
                    .onAppear { harness.appearCount += 1 }
                    .onDisappear { harness.disappearCount += 1 }
                    .modifier(
                        MessageDoubleClickReactionAccessibilityModifier(
                            isEnabled: harness.isEnabled,
                            title: "React with 👍",
                            action: {}
                        )
                    )
            }
        }

        let harness = AccessibilityIdentityHarness()
        let host = HostedViewWindow(ProbeView(harness: harness), size: CGSize(width: 200, height: 60))
        defer { host.close() }
        #expect(await host.settle { harness.appearCount == 1 })

        harness.isEnabled = true
        #expect(await host.settle { harness.appearCount == 1 && harness.disappearCount == 0 })
        harness.isEnabled = false
        #expect(await host.settle { harness.appearCount == 1 && harness.disappearCount == 0 })
        #expect(harness.appearCount == 1)
        #expect(harness.disappearCount == 0)
    }

    @Test func linkRegionsSuppressDoubleClickOverLinksAndMentions() {
        let regions = MessageLinkRegions()
        let linkRect = CGRect(x: 10, y: 10, width: 80, height: 20)
        regions.record([linkRect], layoutID: "body")

        // Single-layout spatial hit inside the link rect is suppressed; outside passes through.
        #expect(regions.isPointOverLink(CGPoint(x: 40, y: 20)))
        #expect(!regions.isPointOverLink(CGPoint(x: 150, y: 20)))

        // Multi-block markdown relies on live per-block hover tracking.
        regions.record([CGRect(x: 0, y: 0, width: 40, height: 20)], layoutID: "second-block")
        #expect(!regions.isPointOverLink(CGPoint(x: 40, y: 20)))
        regions.setHovered(isOverLink: true, layoutID: "body")
        #expect(regions.isPointOverLink(CGPoint(x: 40, y: 20)))
        regions.setHovered(isOverLink: false, layoutID: "body")
        #expect(!regions.isPointOverLink(CGPoint(x: 40, y: 20)))
    }

    @Test func doubleClickingBodyTextReactsOnPlainTextButNotInsideLinkRegion() async {
        let regions = MessageLinkRegions()
        let linkRect = CGRect(x: 0, y: 0, width: 80, height: 40)
        regions.record([linkRect], layoutID: "body")
        var reactionCount = 0

        struct TapFixture: View {
            @State var presentation = MessageInlineActionPresentation()
            let regions: MessageLinkRegions
            let onDoubleClick: () -> Void
            var body: some View {
                Text(verbatim: "Check example.com and plain words")
                    .frame(width: 240, height: 40, alignment: .leading)
                    .contentShape(Rectangle())
                    .modifier(
                        MessageBodyTextInteraction(
                            presentation: $presentation,
                            messageID: "msg-1",
                            isHoldEnabled: true,
                            isDoubleClickEnabled: true,
                            isSelectable: false,
                            linkRegions: regions,
                            onDoubleClick: onDoubleClick
                        )
                    )
            }
        }

        let size = CGSize(width: 240, height: 40)
        let host = HostedViewWindow(
            TapFixture(regions: regions, onDoubleClick: { reactionCount += 1 }),
            size: size
        )
        defer { host.close() }
        _ = await host.steadyDrawing()

        // Double-click inside link rect: ignored.
        Self.sendDoubleClick(to: host, size: size, at: CGPoint(x: 30, y: 20))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(reactionCount == 0)

        // Double-click on plain text outside link rect: triggers once.
        Self.sendDoubleClick(to: host, size: size, at: CGPoint(x: 180, y: 20))
        #expect(await host.settle { reactionCount == 1 })
    }

    /// The rows on screen are not configured again when Find opens or closes, so they have to notice.
    @Test func aDoubleClickReactsOnlyWhileFindIsClosed() async throws {
        let size = CGSize(width: 1000, height: 640)
        let text = "Lunch at noon"
        var snapshot = ProjectionMigrationTests.conversationSnapshot(sequence: 1, title: "Team")
        snapshot.messages = [
            ProjectionMigrationTests.conversationMessage(
                timelineMessage(id: "message", groupIdHex: "group", sender: "peer", plaintext: text, recordedAt: 10))
        ]
        try await HostedConversation.with(
            chatListRow(groupIdHex: "group", title: "Team", preview: "", sender: "peer", timelineAt: 1),
            showing: snapshot, size: size
        ) { chat in
            @MainActor func doubleClickMessage() async throws {
                let drawing = try #require(await chat.host.settleDrawing { DrawnText.contains(text, in: $0) })
                let box = try #require(DrawnText.bounds(of: text, in: drawing))
                Self.sendDoubleClick(
                    to: chat.host, size: size, at: CGPoint(x: box.midX * size.width, y: (1 - box.midY) * size.height))
            }

            _ = await chat.host.steadyDrawing()
            chat.model.search.activate()
            try await doubleClickMessage()
            try? await Task.sleep(for: .milliseconds(50))
            let reactionsWhileFinding = chat.runtime.reactToMessageCallCount
            #expect(reactionsWhileFinding == 0)

            chat.model.search.end()
            try await doubleClickMessage()
            let reacted = await chat.host.settle { chat.runtime.reactToMessageCallCount == 1 }
            #expect(reacted)
        }
    }

    @Test func doubleClickingCodeBlockCopyButtonDoesNotReactAndTruncatedBlocksHideCopy() async {
        var copied: [(text: String, concealed: Bool)] = []
        let workspace = WorkspaceState(copyTextHandler: { text, concealed in
            copied.append((text: text, concealed: concealed))
        })

        struct CodeBlockFixture: View {
            @State var presentation = MessageInlineActionPresentation()
            let message: MessageItem
            var excerpt: MessageBodyCollapse.Excerpt? = nil
            let regions: MessageLinkRegions
            let workspace: WorkspaceState
            let onDoubleClick: () -> Void

            var body: some View {
                MarkdownMessageView(message: message, excerpt: excerpt)
                    .frame(width: 320, height: 60, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .modifier(
                        MessageBodyTextInteraction(
                            presentation: $presentation,
                            messageID: message.id,
                            isHoldEnabled: true,
                            isDoubleClickEnabled: true,
                            isSelectable: false,
                            linkRegions: regions,
                            onDoubleClick: onDoubleClick
                        )
                    )
                    .environment(\.messageLinkRegions, regions)
                    .environment(workspace)
            }
        }

        // 1. Full code block: Copy button registers its interactive region; double-clicking it
        // copies without triggering a reaction, while double-clicking the code text still reacts.
        let fullDoc = MarkdownDocumentFfi(
            blocks: [.codeBlock(kind: .fenced, info: "bash", content: "echo hello\n")],
            truncated: false
        )
        let fullMessage = MessageItem(
            id: "code-full", senderName: "Hermes", body: "echo hello", contentMarkdown: fullDoc,
            sentAt: Date(), isOutgoing: false)
        let fullRegions = MessageLinkRegions()
        var reactionCount = 0
        let size = CGSize(width: 320, height: 60)
        let fullHost = HostedViewWindow(
            CodeBlockFixture(
                message: fullMessage, regions: fullRegions, workspace: workspace,
                onDoubleClick: { reactionCount += 1 }),
            size: size
        )
        defer { fullHost.close() }
        _ = await fullHost.steadyDrawing()

        // The 20x20 copy button sits at trailing=8, top=8 inside the 320pt code block.
        let copyButtonPoint = CGPoint(x: 302, y: 18)
        #expect(fullRegions.isPointOverLink(copyButtonPoint))

        Self.sendDoubleClick(to: fullHost, size: size, at: copyButtonPoint)
        #expect(await fullHost.settle { !copied.isEmpty })
        #expect(copied.allSatisfy { $0.text == "echo hello" && $0.concealed })
        #expect(reactionCount == 0)

        Self.sendDoubleClick(to: fullHost, size: size, at: CGPoint(x: 40, y: 18))
        #expect(await fullHost.settle { reactionCount == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(reactionCount == 1)

        // 2. Collapsed excerpt: Copy button is withheld so truncated text with "…" is not copied.
        let longLines = (1...15).map { "echo line \($0)" }.joined(separator: "\n")
        let longMessage = MessageItem(
            id: "code-collapsed", senderName: "Hermes", body: longLines,
            contentMarkdown: MarkdownDocumentFfi(
                blocks: [.codeBlock(kind: .fenced, info: "bash", content: longLines + "\n")],
                truncated: false),
            sentAt: Date(), isOutgoing: false)
        let excerpt = MessageBodyCollapse.excerpt(for: longMessage, isExpanded: false, isSearchMatch: false)
        #expect(excerpt != nil)
        let excerptRegions = MessageLinkRegions()
        let excerptHost = HostedViewWindow(
            CodeBlockFixture(
                message: longMessage, excerpt: excerpt, regions: excerptRegions, workspace: workspace,
                onDoubleClick: {}),
            size: CGSize(width: 320, height: 260)
        )
        defer { excerptHost.close() }
        _ = await excerptHost.steadyDrawing()
        #expect(!excerptRegions.isPointOverLink(copyButtonPoint))

        // 3. MarmotKit-truncated document: Copy button is also withheld.
        let truncatedMessage = MessageItem(
            id: "code-truncated", senderName: "Hermes", body: "echo cut",
            contentMarkdown: MarkdownDocumentFfi(
                blocks: [.codeBlock(kind: .fenced, info: "bash", content: "echo cut\n")],
                truncated: true),
            sentAt: Date(), isOutgoing: false)
        let truncatedRegions = MessageLinkRegions()
        let truncatedHost = HostedViewWindow(
            CodeBlockFixture(
                message: truncatedMessage, regions: truncatedRegions, workspace: workspace,
                onDoubleClick: {}),
            size: size
        )
        defer { truncatedHost.close() }
        _ = await truncatedHost.steadyDrawing()
        #expect(!truncatedRegions.isPointOverLink(copyButtonPoint))
    }

    private static func sendDoubleClick(to host: HostedViewWindow, size: CGSize, at point: CGPoint) {
        let nsPoint = CGPoint(x: point.x, y: size.height - point.y)
        for clickCount in 1...2 {
            let timestamp = ProcessInfo.processInfo.systemUptime
            if let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: nsPoint,
                modifierFlags: [],
                timestamp: timestamp,
                windowNumber: host.window.windowNumber,
                context: nil,
                eventNumber: clickCount * 2 - 1,
                clickCount: clickCount,
                pressure: 1
            ) {
                host.window.sendEvent(down)
            }
            if let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: nsPoint,
                modifierFlags: [],
                timestamp: timestamp,
                windowNumber: host.window.windowNumber,
                context: nil,
                eventNumber: clickCount * 2,
                clickCount: clickCount,
                pressure: 0
            ) {
                host.window.sendEvent(up)
            }
        }
    }
}
