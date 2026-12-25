//
//  TimelineTests.swift
//  whitenoise-macTests
//
//  The open conversation: reactions, message rendering and markdown, the timeline
//  window and its pagination, peer profiles, the composer and everything Send does.
//
//  Split out of `whitenoise_macTests.swift` verbatim: every test body below is the
//  one that lived in that file, moved rather than rewritten.
//

import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import ImageIO
import MarmotKit
import Observation
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications

@testable import whitenoise_mac

struct TimelineTests: WorkspaceTestSupport {
    @Test func quickReactionNormalizationPreservesComposedEmojiAndRepairsInvalidValues() {
        let normalized = QuickReactionSet.normalized([
            "  👨‍👩‍👧  ",
            "🇮🇹",
            "👍🏽",
            "A",
            "",
            "🇮🇹",
            "🧑🏾‍💻",
            "🎉",
            "🚀",
            "🥳",
        ])

        #expect(normalized == ["👨‍👩‍👧", "🇮🇹", "👍🏽", "🧑🏾‍💻", "🎉", "🚀"])
        #expect(normalized.count == QuickReactionSet.slotCount)
        #expect(Set(normalized).count == QuickReactionSet.slotCount)
    }

    @MainActor
    @Test func quickReactionStorePersistsMigratesRecoversAndResets() throws {
        let suiteName = "QuickReactionStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyKey = try #require(UserDefaultsQuickReactionStore.legacyStorageKeys.first)
        let legacyJSON = try JSONEncoder().encode(["👨‍👩‍👧", "🔥", "🔥", "bad"])
        defaults.set(legacyJSON, forKey: legacyKey)

        let store = UserDefaultsQuickReactionStore(defaults: defaults)
        let migrated = store.load()

        #expect(migrated == ["👨‍👩‍👧", "🔥", "❤️", "👍", "👎", "😂"])
        #expect(defaults.stringArray(forKey: UserDefaultsQuickReactionStore.storageKey) == migrated)
        #expect(defaults.object(forKey: legacyKey) == nil)

        defaults.set(["unexpected": true], forKey: UserDefaultsQuickReactionStore.storageKey)
        let recovered = store.load()

        #expect(recovered == ChatReactionDefaults.quick)
        #expect(defaults.stringArray(forKey: UserDefaultsQuickReactionStore.storageKey) == recovered)

        let configured = ["🔥", "🎉", "🚀", "🥳", "🤯", "🫡"]
        store.save(configured)
        #expect(UserDefaultsQuickReactionStore(defaults: defaults).load() == configured)

        store.reset()
        #expect(defaults.object(forKey: UserDefaultsQuickReactionStore.storageKey) == nil)
        #expect(store.load() == ChatReactionDefaults.quick)
    }

    @MainActor
    @Test func quickReactionEditsApplyLivePersistAndRestoreDefaults() {
        let configured = ["🔥", "🎉", "🚀", "🥳", "🤯", "🫡"]
        let store = InMemoryQuickReactionStore(configured)
        let state = WorkspaceState(quickReactionStore: store)

        #expect(state.quickReactions == configured)
        #expect(state.replaceQuickReaction(at: 0, with: "🧑🏾‍💻"))
        #expect(state.quickReactions[0] == "🧑🏾‍💻")
        #expect(store.savedValues.last == state.quickReactions)

        let saveCount = store.savedValues.count
        #expect(!state.replaceQuickReaction(at: 0, with: "🎉"))
        #expect(!state.replaceQuickReaction(at: 0, with: "   "))
        #expect(store.savedValues.count == saveCount)

        state.moveQuickReaction(at: 0, by: 1)
        #expect(state.quickReactions.prefix(2) == ["🎉", "🧑🏾‍💻"])
        #expect(store.savedValues.last == state.quickReactions)

        state.restoreDefaultQuickReactions()
        #expect(state.quickReactions == ChatReactionDefaults.quick)
        #expect(store.resetCallCount == 1)
    }

    @MainActor
    @Test func emojiRecentsDoNotReorderConfiguredQuickReactions() throws {
        let suiteName = "QuickReactionRecentsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let configured = ["🔥", "🎉", "🚀", "🥳", "🤯", "🫡"]
        let store = InMemoryQuickReactionStore(configured)
        let state = WorkspaceState(quickReactionStore: store)

        let recents = ChatEmojiRecents.record("🇮🇹", defaults: defaults)

        #expect(recents.first == "🇮🇹")
        #expect(state.quickReactions == configured)
        #expect(store.savedValues.isEmpty)
    }

    @Test func quickReactionMenuAndPopoverUseSameComponentAndPreference() throws {
        let popoverSource = try SourceContract.declaration("MessageEmojiPickerPopover")
        let pickerSource = try SourceContract.declaration("QuickReactionPicker")
        let menuSource = try SourceContract.declaration("MessageContextMenuItems")
        let bubbleSource = try SourceContract.declaration("MessageBubble")

        // The menu and quick picker use the account's configured reactions.
        #expect(popoverSource.contains("QuickReactionPicker("))
        #expect(popoverSource.contains("emojis: workspace.quickReactions"))
        #expect(pickerSource.contains("QuickReactionButtons(emojis: emojis"))
        #expect(menuSource.contains("QuickReactionButtons("))
        #expect(menuSource.contains("emojis: workspace.quickReactions"))
        for actionSource in [popoverSource, pickerSource, menuSource, bubbleSource] {
            #expect(!actionSource.contains("ChatReactionDefaults.quick"))
        }

        // Every reaction menu hands its pick to the bubble's `pickReaction`, which takes a selected
        // emoji back (confirming when that retracts more); reacting straight through the workspace
        // would re-send it as a no-op.
        let inlineSource = try SourceContract.declaration("MessageInlineActions")
        for pickerHost in [menuSource, inlineSource] {
            #expect(pickerHost.contains("onReactionPick"))
            #expect(!pickerHost.contains("workspace.react(to: message"))
        }
        #expect(bubbleSource.contains("onReactionPick: pickReaction"))
        #expect(!bubbleSource.contains("workspace.react(to: message"))
    }

    @Test func reactionPillsSitUnderTheContentTowardTheMiddleOfTheTranscript() {
        // A row 300 wide, content (the bubble) 200 wide, pills 80 wide. Outgoing content hugs the
        // trailing edge, so the pills start at its leading edge (x 100); incoming content hugs the
        // leading edge, so the pills end at its trailing edge (x 200).
        #expect(
            MessageRowContentStack.reactionsMinX(
                in: 0...300, contentWidth: 200, reactionsWidth: 80, isOutgoing: true) == 100)
        #expect(
            MessageRowContentStack.reactionsMinX(
                in: 0...300, contentWidth: 200, reactionsWidth: 80, isOutgoing: false) == 120)
        // Pills wider than a short bubble stay inside the row instead of running past the
        // message's own edge.
        #expect(
            MessageRowContentStack.reactionsMinX(
                in: 0...300, contentWidth: 40, reactionsWidth: 120, isOutgoing: true) == 180)
        #expect(
            MessageRowContentStack.reactionsMinX(
                in: 0...300, contentWidth: 40, reactionsWidth: 120, isOutgoing: false) == 0)
    }

    @Test func reactionPillsOverlapTheBubbleAndTheFooterDropsUnderThemOnlyWhenTheyCollide() {
        // An outgoing 200 × 40 bubble in a 300 pt row, 80 pt of pills, then the footer.
        func layout(footerWidth: CGFloat) -> MessageRowContentStack.Frames {
            MessageRowContentStack.frames(
                sizes: [
                    CGSize(width: 200, height: 40), CGSize(width: 80, height: 22),
                    CGSize(width: footerWidth, height: 16),
                ],
                roles: [.content, .reactions, .footer],
                in: CGRect(x: 0, y: 0, width: 300, height: 0), isOutgoing: true, spacing: 8)
        }
        let roomy = layout(footerWidth: 60)
        // The pills reach 7 pt up over the bubble, 12 pt in from its leading edge; the avatar
        // guide stays on the bubble's own bottom.
        #expect(roomy.frames[1] == CGRect(x: 112, y: 33, width: 80, height: 22))
        #expect(roomy.bodyBottom == 40)
        // The footer shares the pills' line, 3 pt under the bubble and 12 pt in from its trailing edge.
        #expect(roomy.frames[2] == CGRect(x: 228, y: 43, width: 60, height: 16))
        #expect(roomy.height == 59)

        // A footer that would come within 8 pt of the pills drops 2 pt under them instead of
        // drawing over them, and the row grows to hold it.
        let crowded = layout(footerWidth: 100)
        #expect(crowded.frames[2].minY == 57)
        #expect(crowded.height == 73)

        // An incoming 60 pt bubble under a 180 pt sender name: the pills hang off the bubble's
        // trailing edge, not the name's, so they never float beside empty space.
        let named = MessageRowContentStack.frames(
            sizes: [CGSize(width: 180, height: 16), CGSize(width: 60, height: 40), CGSize(width: 34, height: 22)],
            roles: [.content, .content, .reactions],
            in: CGRect(x: 0, y: 0, width: 300, height: 0), isOutgoing: false, spacing: 4)
        #expect(named.frames[2].maxX == 48)
    }

    @Test func stickerKeepsItsArtworkClearOfReactionChips() {
        let layout = MessageRowContentStack.frames(
            sizes: [CGSize(width: 60, height: 60), CGSize(width: 34, height: 22)],
            roles: [.content, .reactions], in: CGRect(x: 0, y: 0, width: 100, height: 0),
            isOutgoing: false, spacing: 4, hasSurfaceForReactions: false)
        #expect(layout.frames[1].minY == layout.frames[0].maxY + 4)
    }

    @Test func reactionChipsDrawOnePillPerEmojiRatherThanOneMergedCluster() {
        // The tally arrives already grouped by emoji, and each group is its own pill: a row that
        // merges them (👍❤️😂 over a total of 4) says four people reacted without saying that two
        // of them agreed, which is the only thing the row is read for.
        let tally = [
            MessageReaction(emoji: "👍", count: 2, isOwn: true, senders: ["a", "b"]),
            MessageReaction(emoji: "❤️", count: 1, isOwn: false, senders: ["c"]),
            MessageReaction(emoji: "😂", count: 1, isOwn: false, senders: ["d"]),
        ]

        let row = MessageReactionChipRow.value(reactions: tally)

        #expect(row.visible.map(\.emoji) == ["👍", "❤️", "😂"])
        #expect(row.visible.map(\.count) == [2, 1, 1])
        // Own-ness is per pill, not per cluster: only the emoji you actually sent is selected.
        #expect(row.visible.map(\.isOwn) == [true, false, false])
        #expect(row.hiddenGroupCount == 0)
    }

    @Test func reactionChipsFoldEmojisPastTheCapIntoAnOverflowPill() {
        let tally = (0..<7).map { index in
            MessageReaction(emoji: "e\(index)", count: index + 1, isOwn: false, senders: ["a"])
        }

        let row = MessageReactionChipRow.value(reactions: tally)

        // The core's order is kept as given — `byEmoji` is deterministic, and a pill that sorted
        // itself by count would move under the pointer when someone else reacted.
        #expect(row.visible.map(\.emoji) == ["e0", "e1", "e2", "e3"])
        #expect(row.visible.count == MessageReactionChipRow.maxVisibleGroups)
        #expect(row.hiddenGroupCount == 3)

        // Exactly at the cap there is no overflow pill.
        #expect(MessageReactionChipRow.value(reactions: Array(tally.prefix(4))).hiddenGroupCount == 0)
        #expect(MessageReactionChipRow.value(reactions: []).visible.isEmpty)
    }

    /// A conversation window sends at most eight emoji kinds and reports the rest as
    /// `omittedKinds`. Those have no pill, so they belong in the overflow count.
    @Test func reactionChipsCountWindowOmittedKindsIntoTheOverflowPill() {
        let tally = (0..<8).map { index in
            MessageReaction(emoji: "e\(index)", count: 1, isOwn: false, senders: ["a"])
        }

        #expect(MessageReactionChipRow.value(reactions: tally, omittedKinds: 2).hiddenGroupCount == 6)
        // Under the pill cap, omitted kinds still surface as an overflow pill.
        let short = MessageReactionChipRow.value(reactions: Array(tally.prefix(2)), omittedKinds: 3)
        #expect(short.visible.count == 2)
        #expect(short.hiddenGroupCount == 3)
    }

    /// The window fills its eight slots by popularity, so an omitted kind may be the viewer's own.
    /// One visible own reaction is then no proof that unreacting removes only that one.
    @Test func unreactRemovalScopeAccountsForOmittedKinds() {
        func message(_ reactions: [MessageReaction], omitted: Int = 0) -> MessageItem {
            MessageItem(
                id: "parent",
                senderName: "Alice",
                body: "Ship it",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false,
                reactions: reactions,
                omittedReactionKinds: omitted
            )
        }
        let own = MessageReaction(emoji: "👍", count: 3, isOwn: true)
        let peer = MessageReaction(emoji: "🎉", count: 1, isOwn: false)
        let ownToo = MessageReaction(emoji: "❤️", count: 1, isOwn: true)

        #expect(!message([own, peer]).unreactMayRemoveSeveralReactions)
        #expect(message([own, ownToo]).unreactMayRemoveSeveralReactions)
        #expect(message([own, peer], omitted: 1).unreactMayRemoveSeveralReactions)
    }

    @Test func reactionChipCountClampsSoOnePillCannotWidenTheRowWithoutBound() {
        #expect(MessageReactionChipRow.countLabel(for: 2) == "2")
        #expect(MessageReactionChipRow.countLabel(for: 99) == "99")
        #expect(MessageReactionChipRow.countLabel(for: 100) == "99+")
    }

    @MainActor
    @Test func messageDisplayMetadataShowsTimeAndOnlyOutgoingStatus() async throws {
        let outgoing = MessageItem(
            id: "outgoing",
            sourceMessageIdHex: "outgoing-source",
            senderName: "Jeff",
            body: "On my way",
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: true
        )
        let incoming = MessageItem(
            id: "incoming",
            senderName: "NVK",
            body: "Synced here",
            sentAt: Date(timeIntervalSince1970: 1_800_000_060),
            isOutgoing: false
        )

        #expect(!outgoing.timeLabel.isEmpty)
        #expect(outgoing.statusLabel == "Sent")
        #expect(incoming.statusLabel == nil)
    }

    @MainActor
    @Test func undeliveredOutgoingMessageOffersRetry() async throws {
        let pending = MessageItem(
            id: "pending",
            groupIdHex: "group",
            sourceMessageIdHex: nil,
            senderName: "Jeff",
            body: "Offline message",
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: true
        )
        let delivered = MessageItem(
            id: "delivered",
            groupIdHex: "group",
            sourceMessageIdHex: "source-event",
            senderName: "Jeff",
            body: "Online message",
            sentAt: Date(timeIntervalSince1970: 1_800_000_001),
            isOutgoing: true
        )

        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        let failed = sentAt.addingTimeInterval(MessageItem.pendingDeliveryGrace + 1)

        #expect(pending.isPendingDelivery)
        #expect(pending.canRetryDelivery(at: failed))
        #expect(pending.statusLabel == "Not delivered")
        #expect(!delivered.isPendingDelivery)
        #expect(!delivered.canRetryDelivery(at: failed))
        #expect(delivered.statusLabel == "Sent")

        // Retry is withheld while the bubble still reads "Sending": offering it there asks the
        // user to re-drive a first attempt the app has just told them is still going out.
        #expect(pending.deliveryIndicator(at: sentAt.addingTimeInterval(1)) == .sending)
        #expect(!pending.canRetryDelivery(at: sentAt.addingTimeInterval(1)))
    }

    @MainActor
    @Test func inFlightSendReadsAsSendingBeforeItReadsAsFailed() async throws {
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        let pending = MessageItem(
            id: "pending",
            groupIdHex: "group",
            sourceMessageIdHex: nil,
            senderName: "Jeff",
            body: "Photo",
            sentAt: sentAt,
            isOutgoing: true
        )

        // The publish round-trip is the whole point: a send that has only just left must not be
        // painted as a failure.
        #expect(pending.deliveryIndicator(at: sentAt) == .sending)
        #expect(pending.statusLabel(for: pending.deliveryIndicator(at: sentAt)) == "Sending")
        #expect(
            pending.deliveryIndicator(at: sentAt.addingTimeInterval(MessageItem.pendingDeliveryGrace - 1))
                == .sending)

        // Once the window closes the bubble escalates, keeping the retry affordance meaningful.
        let afterGrace = sentAt.addingTimeInterval(MessageItem.pendingDeliveryGrace + 1)
        #expect(pending.deliveryIndicator(at: afterGrace) == .failed)
        #expect(pending.statusLabel(for: pending.deliveryIndicator(at: afterGrace)) == "Not delivered")
        #expect(pending.metadataLabel(at: afterGrace).contains("Not delivered"))
    }

    /// MarmotKit 0.15: a peer reacting to an own send that failed with no relay acceptance proves
    /// delivery. MDK leaves `sourceMessageIdHex` nil on that row and sets `recipientConfirmed`, so
    /// reading only the source id would paint a delivered message as "Not delivered".
    @MainActor
    @Test func recipientConfirmedSendReadsAsDeliveredDespiteMissingSourceEvent() async throws {
        let recordedAt: UInt64 = 1_800_000_000
        var confirmed = timelineMessage(
            id: "confirmed", direction: "outbound", groupIdHex: "group", sender: "self",
            plaintext: "hello", recordedAt: recordedAt
        )
        confirmed.recipientConfirmed = true
        let unconfirmed = timelineMessage(
            id: "unconfirmed", direction: "outbound", groupIdHex: "group", sender: "self",
            plaintext: "hello", recordedAt: recordedAt
        )
        let page = TimelinePageFfi(messages: [confirmed, unconfirmed], hasMoreBefore: false, hasMoreAfter: false)
        let messages = MessageItem.timeline(from: page, activeAccountIdHex: "self")
        let afterGrace = Date(timeIntervalSince1970: TimeInterval(recordedAt) + MessageItem.pendingDeliveryGrace + 60)

        let delivered = try #require(messages.first { $0.id == "confirmed" })
        #expect(delivered.sourceMessageIdHex == nil)
        #expect(!delivered.isPendingDelivery)
        #expect(delivered.deliveryIndicator(at: afterGrace) == .delivered)
        #expect(delivered.statusLabel == "Sent")

        let failed = try #require(messages.first { $0.id == "unconfirmed" })
        #expect(failed.deliveryIndicator(at: afterGrace) == .failed)
        #expect(failed.statusLabel == "Not delivered")
    }

    /// Chat history another of the account's devices sent arrives with no source event id, even for
    /// the account's own messages. Those were delivered by the device that sent them, so they must not
    /// read as "Not delivered" with a Retry on the device that imported them.
    @MainActor
    @Test func importedOwnHistoryReadsAsDeliveredDespiteMissingSourceEvent() async throws {
        let recordedAt: UInt64 = 1_800_000_000
        var imported = timelineMessage(
            id: "imported", direction: "received", groupIdHex: "group", sender: "self",
            plaintext: "hello", recordedAt: recordedAt
        )
        imported.historyImportProvenance = .device(deviceSlotIdHex: String(repeating: "a", count: 64))
        let page = TimelinePageFfi(messages: [imported], hasMoreBefore: false, hasMoreAfter: false)
        let message = try #require(MessageItem.timeline(from: page, activeAccountIdHex: "self").first)
        let afterGrace = Date(timeIntervalSince1970: TimeInterval(recordedAt) + MessageItem.pendingDeliveryGrace + 60)

        #expect(message.isOutgoing)
        #expect(!message.isPendingDelivery)
        #expect(message.deliveryIndicator(at: afterGrace) == .delivered)
        #expect(!message.canRetryDelivery(at: afterGrace))
        #expect(message.statusLabel == "Sent")
    }

    @MainActor
    @Test func deliveryIndicatorDistinguishesDeliveredIncomingAndInvalidatedRows() async throws {
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        let delivered = MessageItem(
            id: "delivered",
            sourceMessageIdHex: "source-event",
            senderName: "Jeff",
            body: "Online message",
            sentAt: sentAt,
            isOutgoing: true
        )
        let incoming = MessageItem(
            id: "incoming",
            sourceMessageIdHex: "source-event",
            senderName: "NVK",
            body: "Hello",
            sentAt: sentAt,
            isOutgoing: false
        )
        let invalidated = MessageItem(
            id: "invalidated",
            sourceMessageIdHex: nil,
            senderName: "Jeff",
            body: "Lost the branch",
            sentAt: sentAt,
            invalidationStatus: "forked",
            isOutgoing: true
        )
        let incomingInvalidated = MessageItem(
            id: "incoming-invalidated",
            sourceMessageIdHex: "source-incoming",
            senderName: "NVK",
            body: "Lost the branch too",
            sentAt: sentAt,
            invalidationStatus: "losing_branch",
            isOutgoing: false
        )
        let unpublished = MessageItem(
            id: "unpublished",
            sourceMessageIdHex: nil,
            senderName: "Jeff",
            body: "Never left",
            sentAt: sentAt,
            invalidationStatus: "local_publish_failed",
            isOutgoing: true
        )

        #expect(delivered.deliveryIndicator(at: sentAt) == .delivered)
        #expect(incoming.deliveryIndicator(at: sentAt) == .none)
        // Convergence retired these after they went out: some members may still have them, so
        // they warn on sight instead of reading as an unsent message.
        #expect(invalidated.deliveryIndicator(at: sentAt) == .warning)
        #expect(invalidated.statusLabel(for: .warning) == "May not have reached everyone")
        #expect(invalidated.statusLabel == "May not have reached everyone")
        #expect(incomingInvalidated.deliveryIndicator(at: sentAt) == .warning)
        // Red is kept for the one invalidation that is a real send failure of our own.
        #expect(unpublished.deliveryIndicator(at: sentAt) == .failed)
        #expect(unpublished.statusLabel(for: .failed) == "Not delivered")
        #expect(unpublished.statusLabel == "Not delivered")
    }

    @MainActor
    @Test func pendingDeliveryGraceCountsFromSendTimeNotFromDisplay() async throws {
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        let pending = MessageItem(
            id: "pending",
            sourceMessageIdHex: nil,
            senderName: "Jeff",
            body: "Offline message",
            sentAt: sentAt,
            isOutgoing: true
        )
        let delivered = MessageItem(
            id: "delivered",
            sourceMessageIdHex: "source-event",
            senderName: "Jeff",
            body: "Online message",
            sentAt: sentAt,
            isOutgoing: true
        )

        let remaining = try #require(pending.pendingDeliveryGraceRemaining(at: sentAt))
        #expect(remaining == MessageItem.pendingDeliveryGrace)
        // A second-granular `sentAt` can round ahead of the wall clock; the wait never exceeds
        // the window.
        let skewed = try #require(pending.pendingDeliveryGraceRemaining(at: sentAt.addingTimeInterval(-5)))
        #expect(skewed == MessageItem.pendingDeliveryGrace)
        // A message left pending across a relaunch has already had its grace.
        #expect(pending.pendingDeliveryGraceRemaining(at: sentAt.addingTimeInterval(3_600)) == nil)
        #expect(delivered.pendingDeliveryGraceRemaining(at: sentAt) == nil)
    }

    @MainActor
    @Test func deliverySignatureIgnoresChangesThatCannotMoveDelivery() async throws {
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        let pending = MessageItem(
            id: "pending",
            sourceMessageIdHex: nil,
            senderName: "Jeff",
            body: "Photo",
            sentAt: sentAt,
            isOutgoing: true
        )
        let reacted = MessageItem(
            id: "pending",
            sourceMessageIdHex: nil,
            senderName: "Jeff",
            body: "Photo",
            sentAt: sentAt,
            isOutgoing: true,
            reactions: [MessageReaction(emoji: "🔥", count: 1, isOwn: true)]
        )
        let confirmed = MessageItem(
            id: "pending",
            sourceMessageIdHex: "source-event",
            senderName: "Jeff",
            body: "Photo",
            sentAt: sentAt,
            isOutgoing: true
        )

        // A reaction landing mid-flight must not restart the grace window.
        #expect(pending.deliverySignature == reacted.deliverySignature)
        #expect(pending.deliverySignature != confirmed.deliverySignature)
    }

    /// The display model supplies a tappable profile reference. The bubble draws its weight and pill.
    @Test func mentionKeepsItsProfileLinkAndInheritsTheBubbleColor() {
        let npub = "npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq0l5v8"
        let tokens = MarkdownDocumentFfi(
            blocks: [
                .paragraph(inlines: [
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: npub))
                ])
            ],
            truncated: false
        )
        func mentionRun(isOutgoing: Bool) -> AttributedString.Runs.Element? {
            MessageItem(
                id: "mention-\(isOutgoing)",
                senderName: "Alice",
                body: "@Alex",
                contentMarkdown: tokens,
                mentionNames: [npub: "Alex"],
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: isOutgoing
            )
            .contentMarkdown?.inlineParagraph?.runs.first
        }

        for isOutgoing in [true, false] {
            let run = mentionRun(isOutgoing: isOutgoing)
            #expect(run?.link == URL(string: "nostr:\(npub)"))
            #expect(run?[MarkdownMentionAttribute.self] == true)
            #expect(run?.underlineStyle == nil)
            #expect(run?.foregroundColor == nil)
            #expect(run?.backgroundColor == nil)
        }
    }

    @Test func singleEmojiMessagesAreClassifiedForStickerPresentation() {
        let singleEmoji = [
            "😀",
            "  👍🏽\n",
            "🇮🇹",
            "1️⃣",
            "👨‍👩‍👧‍👦",
            "❤️",
        ]
        for candidate in singleEmoji {
            #expect(EmojiPresentation.singleEmoji(in: candidate) != nil)
        }

        let regularText = [
            "",
            "1",
            "A",
            "©",
            "😀😀",
            "Hello 😀",
        ]
        for candidate in regularText {
            #expect(EmojiPresentation.singleEmoji(in: candidate) == nil)
        }

        let message = MessageItem(
            id: "emoji",
            senderName: "Alice",
            body: "  👋🏽  ",
            sentAt: Date(timeIntervalSince1970: 1_800_000_000),
            isOutgoing: false
        )
        #expect(message.singleEmoji == "👋🏽")
    }

    @MainActor
    @Test func messageItemEqualityAndHashingIgnoreDerivedMarkdownAST() async throws {
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)
        let plain = MessageItem(
            id: "m1",
            senderName: "Alice",
            body: "Hello",
            contentMarkdown: nil,
            sentAt: sentAt,
            isOutgoing: false
        )
        let withMarkdown = MessageItem(
            id: "m1",
            senderName: "Alice",
            body: "Hello",
            contentMarkdown: MarkdownDocumentFfi(
                blocks: [.paragraph(inlines: [.text(content: "Hello")])],
                truncated: false
            ),
            sentAt: sentAt,
            isOutgoing: false
        )
        // `contentMarkdown` is a deterministic projection of the content-bearing fields,
        // so it is intentionally excluded from equality/hashing to keep timeline diffing
        // off the recursive AST. Items agreeing on those fields are equal regardless.
        #expect(plain == withMarkdown)
        #expect(plain.hashValue == withMarkdown.hashValue)

        let differentBody = MessageItem(
            id: "m1",
            senderName: "Alice",
            body: "Goodbye",
            sentAt: sentAt,
            isOutgoing: false
        )
        #expect(plain != differentBody)

        let differentSender = MessageItem(
            id: "m1",
            senderName: "Bob",
            body: "Hello",
            sentAt: sentAt,
            isOutgoing: false
        )
        #expect(plain != differentSender)
    }

    @MainActor
    @Test func markdownPlainTextFastPathKeepsEscapedAndPlaceholderContentCorrect() async throws {
        let plainTokens = MarkdownDocumentFfi(
            blocks: [.paragraph(inlines: [.text(content: "Hello")])],
            truncated: false
        )
        let escapedTokens = MarkdownDocumentFfi(
            blocks: [.paragraph(inlines: [.text(content: "*")])],
            truncated: false
        )
        let richTokens = MarkdownDocumentFfi(
            blocks: [.paragraph(inlines: [.strong(children: [.text(content: "Failed")])])],
            truncated: false
        )
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "plain",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "Hello",
                    recordedAt: 1_800_000_000,
                    contentTokens: plainTokens
                ),
                timelineMessage(
                    id: "escaped",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "\\*",
                    recordedAt: 1_800_000_001,
                    contentTokens: escapedTokens
                ),
                timelineMessage(
                    id: "failed",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "**Failed**",
                    recordedAt: 1_800_000_002,
                    contentTokens: richTokens,
                    invalidationStatus: "signature-check-failed"
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(from: page, activeAccountIdHex: "self")

        #expect(messages[0].body == "Hello")
        #expect(messages[0].contentMarkdown == nil)
        #expect(messages[1].body == "\\*")
        #expect(messages[1].contentMarkdown != nil)
        // An invalidated row keeps its own text and its own formatting — the failure is carried
        // by the delivery footer, not by replacing the body.
        #expect(messages[2].body == "**Failed**")
        #expect(messages[2].contentMarkdown != nil)
    }

    /// whitenoise-mac: a message that lost convergence used to be replaced by a
    /// "Message did not reach the group" tombstone, throwing away the one thing the reader
    /// needs — what it was that failed to send. It now renders like the iOS client: the real
    /// content, marked in the footer — with a warning, not the red failure glyph, because the
    /// message did go out and only some of the group may lack it.
    @MainActor
    @Test func invalidatedMessagesKeepTheirContentAndWarnInTheFooter() async throws {
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "outgoing-invalidated",
                    groupIdHex: "group",
                    sender: "self",
                    plaintext: "Meet at seven",
                    recordedAt: 1_800_000_000,
                    invalidationStatus: "LosingBranch"
                ),
                timelineMessage(
                    id: "incoming-invalidated",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "Bring the keys",
                    recordedAt: 1_800_000_001,
                    invalidationStatus: "LosingBranch"
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(from: page, activeAccountIdHex: "self")
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(messages.map(\.body) == ["Meet at seven", "Bring the keys"])
        // Both directions warn on sight: convergence has already decided, so neither waits out
        // the pending-delivery grace window — and neither reads as an unsent message.
        #expect(messages.allSatisfy { $0.deliveryIndicator(at: sentAt) == .warning })
        #expect(messages.allSatisfy { $0.statusLabel(for: .warning) == "May not have reached everyone" })
        // Convergence-lost content is still actionable: it carries the user's own words, so it gets
        // the same menu every other row has rather than being a bubble nothing can be done about.
        #expect(messages.allSatisfy { $0.supportsChatActions })
    }

    @MainActor
    @Test func timelineStoreFoldsKind1009EditsIntoTargetChatRows() async throws {
        let originalTokens = MarkdownDocumentFfi(
            blocks: [.paragraph(inlines: [.strong(children: [.text(content: "Original")])])],
            truncated: false
        )
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "target",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "**Original**",
                    recordedAt: 1_800_000_000,
                    contentTokens: originalTokens
                ),
                timelineMessage(
                    id: "edit-old",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "Edited once",
                    kind: 1_009,
                    tags: [MessageTagFfi(values: ["e", "target"])],
                    recordedAt: 1_800_000_030
                ),
                timelineMessage(
                    id: "edit-new",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "Edited twice",
                    kind: 1_009,
                    tags: [MessageTagFfi(values: ["e", "target"])],
                    recordedAt: 1_800_000_060
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(from: page, activeAccountIdHex: "self")
        #expect(messages.count == 1)
        #expect(messages[0].body == "**Original**")
        #expect(!messages[0].isEdited)

        let editMutations = MessageEditOverlay.mutations(from: page.messages)
        #expect(editMutations.filter { if case .upsert = $0 { true } else { false } }.count == 2)

        let store = MessageTimelineStore.loaded(with: messages)
        store.replace(with: messages, editMutations: editMutations)

        #expect(store.messages.count == 1)
        let message = try #require(store.messages.first)
        #expect(message.id == "target")
        #expect(message.timelineKind == 9)
        #expect(message.body == "Edited twice")
        #expect(message.isEdited)
        #expect(message.metadataLabel.contains("Edited"))
        #expect(message.contentMarkdown == nil)
    }

    @MainActor
    @Test func messageEditAcceptsNip10RelayHintedTargetTag() async throws {
        let editRecord = timelineMessage(
            id: "edit",
            groupIdHex: "group",
            sender: "alice",
            plaintext: "Edited",
            kind: 1_009,
            tags: [MessageTagFfi(values: ["e", "target", "wss://relay.example", "reply"])],
            recordedAt: 1_800_000_030
        )

        #expect(
            MessageEditOverlay.mutations(from: [editRecord]) == [
                .upsert(
                    MessageEditOverlay(
                        targetMessageIdHex: "target",
                        editMessageIdHex: "edit",
                        sender: "alice",
                        plaintext: "Edited",
                        timelineAt: 1_800_000_030,
                        contentTokens: editRecord.contentTokens
                    ))
            ])
    }

    @MainActor
    @Test func messageEditUsesFirstValidTargetWhenAdditionalETagsArePresent() async throws {
        let editRecord = timelineMessage(
            id: "edit",
            groupIdHex: "group",
            sender: "alice",
            plaintext: "Edited",
            kind: 1_009,
            tags: [
                MessageTagFfi(values: ["e", "target"]),
                MessageTagFfi(values: ["e", "reply-target", "wss://relay.example", "reply"]),
            ],
            recordedAt: 1_800_000_030
        )

        #expect(
            MessageEditOverlay.mutations(from: [editRecord]) == [
                .upsert(
                    MessageEditOverlay(
                        targetMessageIdHex: "target",
                        editMessageIdHex: "edit",
                        sender: "alice",
                        plaintext: "Edited",
                        timelineAt: 1_800_000_030,
                        contentTokens: editRecord.contentTokens
                    ))
            ])
    }

    @MainActor
    @Test func messageEditWithoutValidTargetRetractsCandidate() async throws {
        let missingTarget = timelineMessage(
            id: "missing-target",
            groupIdHex: "group",
            sender: "alice",
            plaintext: "Edited",
            kind: 1_009,
            recordedAt: 1_800_000_030
        )
        let blankTarget = timelineMessage(
            id: "blank-target",
            groupIdHex: "group",
            sender: "alice",
            plaintext: "Edited",
            kind: 1_009,
            tags: [MessageTagFfi(values: ["e", "   ", "wss://relay.example"])],
            recordedAt: 1_800_000_031
        )

        #expect(
            MessageEditOverlay.mutations(from: [missingTarget, blankTarget]) == [
                .retract(editMessageIdHex: "missing-target"),
                .retract(editMessageIdHex: "blank-target"),
            ])
    }

    @MainActor
    @Test func timelineStoreIgnoresKind1009EditsFromDifferentAuthors() async throws {
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "target",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "Original",
                    recordedAt: 1_800_000_000
                ),
                timelineMessage(
                    id: "mallory-edit",
                    groupIdHex: "group",
                    sender: "mallory",
                    plaintext: "Forged edit",
                    kind: 1_009,
                    tags: [MessageTagFfi(values: ["e", "target"])],
                    recordedAt: 1_800_000_030
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(from: page, activeAccountIdHex: "self")
        let editMutations = MessageEditOverlay.mutations(from: page.messages)
        let store = MessageTimelineStore.loaded(with: messages)
        store.replace(with: messages, editMutations: editMutations)

        #expect(store.messages.count == 1)
        let message = try #require(store.messages.first)
        #expect(message.id == "target")
        #expect(message.body == "Original")
        #expect(!message.isEdited)
        #expect(!message.metadataLabel.contains("Edited"))
    }

    @MainActor
    @Test func messageEditRecordInvalidationAndDeletionRetractCandidates() async throws {
        func editRecord(
            id: String,
            plaintext: String,
            recordedAt: UInt64,
            deleted: Bool = false,
            invalidationStatus: String? = nil
        ) -> TimelineMessageRecordFfi {
            timelineMessage(
                id: id,
                groupIdHex: "group",
                sender: "alice",
                plaintext: plaintext,
                kind: 1_009,
                tags: [MessageTagFfi(values: ["e", "target"])],
                recordedAt: recordedAt,
                deleted: deleted,
                invalidationStatus: invalidationStatus
            )
        }

        let oldEdit = editRecord(id: "edit-old", plaintext: "Older", recordedAt: 1_800_000_030)
        let newEdit = editRecord(id: "edit-new", plaintext: "Newer", recordedAt: 1_800_000_060)
        let store = MessageTimelineStore.loaded(with: [
            MessageItem(
                id: "target",
                groupIdHex: "group",
                senderAccountIdHex: "alice",
                senderName: "alice",
                body: "Original",
                sentAt: Date(timeIntervalSince1970: 1_800_000_000),
                timelineAt: 1_800_000_000,
                isOutgoing: false
            )
        ])

        _ = store.applyProjection(
            upserts: [],
            removals: [],
            editMutations: MessageEditOverlay.mutations(from: [oldEdit, newEdit]),
            anchoredToNewest: true,
            windowLimit: 10
        )
        #expect(store.lookup["target"]?.body == "Newer")

        let invalidatedNew = editRecord(
            id: "edit-new",
            plaintext: "Newer",
            recordedAt: 1_800_000_060,
            invalidationStatus: "losing-branch"
        )
        _ = store.applyProjection(
            upserts: [],
            removals: [],
            editMutations: MessageEditOverlay.mutations(from: [invalidatedNew]),
            anchoredToNewest: true,
            windowLimit: 10
        )
        #expect(store.lookup["target"]?.body == "Older")

        let deletedOld = editRecord(
            id: "edit-old",
            plaintext: "Older",
            recordedAt: 1_800_000_030,
            deleted: true
        )
        _ = store.applyProjection(
            upserts: [],
            removals: [],
            editMutations: MessageEditOverlay.mutations(from: [deletedOld]),
            anchoredToNewest: true,
            windowLimit: 10
        )
        let restored = try #require(store.lookup["target"])
        #expect(restored.body == "Original")
        #expect(!restored.isEdited)
    }

    @MainActor
    @Test func timelineWindowAppliesEditOverlayToTargetInFullWindow() async throws {
        // Complete-window replacement folds kind-1009 edit overlays into their target message
        // rather than emitting a separate row.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountItem = AccountItem(summary: account)
        let runtime = FakeMarmotRuntime(accounts: [account])
        let chat = ChatItem(
            id: "group",
            title: "Test Group",
            subtitle: "Group message",
            preview: "Original",
            updatedAt: nil,
            avatarSeed: "group",
            pictureURL: nil,
            unreadCount: 0
        )
        let state = WorkspaceState(
            accounts: [accountItem],
            chatsByAccount: [accountItem.id: [chat]],
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )
        state.activeAccountId = accountItem.id
        state.selection = .chat("group")

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "target",
                        groupIdHex: "group",
                        sender: "alice",
                        plaintext: "Original",
                        recordedAt: 1_800_000_000
                    ),
                    timelineMessage(
                        id: "edit-new",
                        groupIdHex: "group",
                        sender: "alice",
                        plaintext: "Edited via projection",
                        kind: 1_009,
                        tags: [MessageTagFfi(values: ["e", "target"])],
                        recordedAt: 1_800_000_060
                    ),
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: accountItem,
            client: runtime
        )

        let message = try #require(state.ensureMessageTimelineStore(for: "group").lookup["target"])
        #expect(message.body == "Edited via projection")
        #expect(message.isEdited)
        #expect(state.ensureMessageTimelineStore(for: "group").messages.count == 1)
    }

    @MainActor
    @Test func deeplyNestedMarkdownBlocksCollapseInsteadOfRecursing() async throws {
        // Regression for whitenoise-mac#231: contentTokens is parsed from untrusted peer
        // content. A block quote nested far beyond the Swift-side depth bound must collapse
        // the over-depth remainder to empty display rather than recursing the full attacker
        // chain (which can overflow the stack).
        let document = MarkdownDocumentFfi(
            blocks: [nestedBlockQuote(depth: 256, leaf: .paragraph(inlines: [.text(content: "deep")]))],
            truncated: false
        )

        let display = MarkdownDisplayDocument(document: document)

        // The display tree stops nesting at the bound, so the deepest preserved quote holds
        // no further blocks instead of the attacker's remaining 200+ levels.
        let preservedDepth = blockQuoteNestingDepth(display.blocks)
        #expect(preservedDepth <= 32)
        #expect(preservedDepth >= 1)
        #expect(display.truncated)
    }

    @Test func aTypedNewlineStaysALineBreakInTheBubble() throws {
        // CommonMark parses a single newline as a soft break, which it would join with a space.
        let document = MarkdownDocumentFfi(
            blocks: [
                .paragraph(inlines: [
                    .text(content: "First line"), .softBreak, .strong(children: [.text(content: "second")]),
                    .hardBreak, .text(content: "third"),
                ])
            ],
            truncated: false
        )

        let display = MarkdownDisplayDocument(document: document)

        guard case .paragraph(let text) = display.blocks.first?.block else {
            Issue.record("expected a paragraph block")
            return
        }
        #expect(String(text.characters) == "First line\nsecond\nthird")
    }

    @MainActor
    @Test func deeplyNestedMarkdownInlinesCollapseInsteadOfRecursing() async throws {
        // Inline emphasis/strong/strikethrough/link/image-alt recurse proportionally to
        // attacker-chosen nesting. Past the bound the inline subtree must collapse to empty
        // safe display rather than recursing the full chain.
        let document = MarkdownDocumentFfi(
            blocks: [.paragraph(inlines: [nestedStrong(depth: 256, leaf: .text(content: "deep"))])],
            truncated: false
        )

        let display = MarkdownDisplayDocument(document: document)

        guard case .paragraph(let text) = display.blocks.first?.block else {
            Issue.record("expected a paragraph block")
            return
        }
        // The leaf text sits below the bound, so it is dropped entirely rather than the
        // renderer recursing through every wrapper to reach it.
        #expect(String(text.characters).isEmpty)
        #expect(display.truncated)
    }

    @MainActor
    @Test func deeplyNestedMarkdownListItemsMarkDocumentTruncated() async throws {
        let document = MarkdownDocumentFfi(
            blocks: [
                .listBlock(
                    kind: .bullet(marker: "-"),
                    tight: true,
                    items: [
                        MarkdownListItemFfi(
                            blocks: [
                                nestedBlockQuote(
                                    depth: 256,
                                    leaf: .paragraph(inlines: [.text(content: "deep")])
                                )
                            ],
                            checked: nil
                        )
                    ]
                )
            ],
            truncated: false
        )

        let display = MarkdownDisplayDocument(document: document)

        guard case .list(let items) = display.blocks.first?.block else {
            Issue.record("expected a list block")
            return
        }
        #expect(items.count == 1)
        #expect(display.truncated)
    }

    @MainActor
    @Test func deeplyNestedMarkdownTableCellsMarkDocumentTruncated() async throws {
        let document = MarkdownDocumentFfi(
            blocks: [
                .table(
                    alignments: [.left],
                    header: [
                        MarkdownTableCellFfi(
                            inlines: [nestedStrong(depth: 256, leaf: .text(content: "deep"))]
                        )
                    ],
                    rows: []
                )
            ],
            truncated: false
        )

        let display = MarkdownDisplayDocument(document: document)

        guard case .table(let header, _) = display.blocks.first?.block else {
            Issue.record("expected a table block")
            return
        }
        let headerCell = try #require(header.first)
        #expect(String(headerCell.text.characters).isEmpty)
        #expect(display.truncated)
    }

    @MainActor
    @Test func boundedNestedMarkdownStillStylesAndLinks() async throws {
        // Normal Markdown nesting (well within the bound) must keep its styles and links:
        // the depth guard only collapses the over-depth remainder.
        let document = MarkdownDocumentFfi(
            blocks: [
                nestedBlockQuote(
                    depth: 3,
                    leaf: .paragraph(inlines: [
                        .strong(children: [
                            .link(
                                dest: "https://example.com",
                                title: nil,
                                children: [.text(content: "link text")],
                                classification: .web,
                                verdict: .external(
                                    url: "https://example.com",
                                    displayHost: MarkdownLinkDisplayHostFfi(
                                        ascii: "example.com", unicode: "example.com"
                                    ),
                                    confirmationReasons: [.labelNotUrl]
                                )
                            )
                        ])
                    ])
                )
            ],
            truncated: false
        )

        let display = MarkdownDisplayDocument(document: document)

        guard let paragraph = firstParagraph(in: display.blocks) else {
            Issue.record("expected a nested paragraph block")
            return
        }
        #expect(String(paragraph.characters) == "link text")
        let run = paragraph.runs.first
        #expect(run?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        #expect(run?.link == URL(string: "https://example.com"))
        #expect(!display.truncated)
    }

    @MainActor
    @Test func markdownDisplayPreservesCoreTruncationFlag() async throws {
        let display = MarkdownDisplayDocument(
            document: MarkdownDocumentFfi(blocks: [], truncated: true)
        )

        #expect(display.truncated)
    }

    @MainActor
    @Test func transcriptRowStackLayoutPerformanceGuard() async throws {
        let messages = performanceMessageItems(count: 160)
        let state = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        let warmHost = NSHostingView(rootView: TranscriptPerformanceRows(messages: messages).environment(state))
        warmHost.frame = NSRect(x: 0, y: 0, width: 760, height: 9_000)
        let warmSize = warmHost.fittingSize
        #expect(warmSize.height > 1_000)

        var accumulatedHeight: CGFloat = 0
        let layoutMilliseconds = measuredMilliseconds {
            for _ in 0..<3 {
                let host = NSHostingView(rootView: TranscriptPerformanceRows(messages: messages).environment(state))
                host.frame = NSRect(x: 0, y: 0, width: 760, height: 9_000)
                host.invalidateIntrinsicContentSize()
                accumulatedHeight += host.fittingSize.height
            }
        }

        #expect(accumulatedHeight > 3_000)
        print("PERF transcript_row_stack_layout_ms=\(formatMilliseconds(layoutMilliseconds)) rows=\(messages.count)")
        #expect(layoutMilliseconds < 4_000 * performanceSlack)
    }

    @MainActor
    @Test func timelineStoreProjectionApplyPerformanceGuard() async throws {
        let messages = performanceMessageItems(count: 200)
        let store = MessageTimelineStore.loaded(with: messages)
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)

        let projectionMilliseconds = measuredMilliseconds {
            for index in 0..<2_000 {
                let messageIndex = index % messages.count
                let updated = MessageItem(
                    id: "perf-\(messageIndex)",
                    groupIdHex: "perf-group",
                    senderAccountIdHex: messageIndex.isMultiple(of: 2) ? "self" : "alice",
                    senderName: messageIndex.isMultiple(of: 2) ? "Jeff" : "Alice",
                    body: "Edited projection body \(index)",
                    contentMarkdown: nil,
                    sentAt: sentAt.addingTimeInterval(TimeInterval(messageIndex)),
                    timelineAt: UInt64(1_800_000_000 + messageIndex),
                    isOutgoing: messageIndex.isMultiple(of: 2)
                )
                _ = store.applyProjection(
                    upserts: [updated],
                    removals: [],
                    anchoredToNewest: true,
                    windowLimit: WorkspaceState.timelineWindowLimit
                )
            }
        }

        print("PERF timeline_projection_apply_ms=\(formatMilliseconds(projectionMilliseconds)) updates=2000")
        #expect(store.messageIDs.count == 200)
        #expect(store.messages[199].body == "Edited projection body 1999")
        #expect(projectionMilliseconds < 1_500 * performanceSlack)
    }

    @MainActor
    @Test func messageActionEligibilityTracksOwnershipAndState() async throws {
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        let outgoing = MessageItem(
            id: "outgoing",
            senderName: "Jeff",
            body: "Ship it",
            sentAt: sentAt,
            isOutgoing: true
        )
        let incoming = MessageItem(
            id: "incoming",
            senderName: "Alice",
            body: "Looks good",
            sentAt: sentAt,
            isOutgoing: false
        )
        let deleted = MessageItem(
            id: "deleted",
            senderName: "Jeff",
            body: "Message deleted",
            sentAt: sentAt,
            isDeleted: true,
            isOutgoing: true
        )
        let failed = MessageItem(
            id: "failed",
            senderName: "Jeff",
            body: "Never left",
            sentAt: sentAt,
            invalidationStatus: "local_publish_failed",
            isOutgoing: true
        )
        let systemNotice = MessageItem(
            id: "system",
            senderName: "System",
            body: "Member added",
            sentAt: sentAt,
            isOutgoing: false,
            presentation: .groupSystem
        )
        // Regression for whitenoise-mac#361: a media-only bubble (no caption, no reply
        // context) carries no bubble content, yet must still be reactable/replyable so the
        // hover bar and context menu surface those actions.
        let incomingMediaOnly = MessageItem(
            id: "incoming-media-only",
            senderName: "Alice",
            body: "",
            sentAt: sentAt,
            isOutgoing: false,
            mediaAttachments: [
                MessageMediaAttachment(
                    id: "photo",
                    reference: mediaAttachmentReference(mediaType: "image/png", fileName: "photo.png")
                )
            ]
        )

        #expect(outgoing.supportsChatActions)
        #expect(outgoing.canCopyText)
        #expect(outgoing.canReact)
        #expect(outgoing.canReply)
        #expect(outgoing.canDelete)

        #expect(incoming.supportsChatActions)
        #expect(incoming.canCopyText)
        #expect(incoming.canReact)
        #expect(incoming.canReply)
        #expect(!incoming.canDelete)

        #expect(!incomingMediaOnly.hasBubbleContent)
        #expect(incomingMediaOnly.supportsChatActions)
        #expect(!incomingMediaOnly.canCopyText)
        #expect(incomingMediaOnly.canReact)
        #expect(incomingMediaOnly.canReply)
        #expect(!incomingMediaOnly.canDelete)

        #expect(!deleted.supportsChatActions)
        #expect(!deleted.canCopyText)
        #expect(!deleted.canReact)
        #expect(!deleted.canReply)
        #expect(!deleted.canDelete)

        // An invalidated row keeps every action a live one has. It is drawn with its own content
        // and its own failure marker, so to the reader it is a failed message like any other, and
        // a failed message the app refuses to act on is a bubble the user is stuck with.
        #expect(failed.supportsChatActions)
        #expect(failed.canCopyText)
        #expect(failed.canReact)
        #expect(failed.canReply)
        #expect(failed.canDelete)
        // Including the one a failure actually asks for.
        #expect(failed.canRetryDelivery(at: sentAt))

        #expect(!systemNotice.supportsChatActions)
        #expect(systemNotice.canCopyText)
        #expect(!systemNotice.canReact)
        #expect(!systemNotice.canReply)
        #expect(!systemNotice.canDelete)
    }

    @MainActor
    @Test func timelineMappingClassifiesAgentAndGroupSystemRows() async throws {
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "activity",
                    groupIdHex: "group",
                    sender: "agent",
                    plaintext: #"{"v":1,"status":"thinking","text":"Thinking"}"#,
                    kind: 1201,
                    recordedAt: 1_700_000_001
                ),
                timelineMessage(
                    id: "operation",
                    groupIdHex: "group",
                    sender: "agent",
                    plaintext:
                        #"{"v":1,"event_type":"tool_call","status":"started","name":"search","preview":"glp-1"}"#,
                    kind: 1202,
                    recordedAt: 1_700_000_002
                ),
                timelineMessage(
                    id: "system",
                    groupIdHex: "group",
                    sender: "",
                    plaintext: #"{"v":1,"system_type":"group_renamed","text":"Group renamed"}"#,
                    kind: 1210,
                    recordedAt: 1_700_000_003
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: "self"
        )

        #expect(
            messages.map(\.presentation) == [
                .agentActivity,
                .agentOperation,
                .groupSystem,
            ])
        #expect(
            messages.map(\.body) == [
                "Thinking",
                "glp-1",
                "Group renamed",
            ])
        #expect(messages.allSatisfy { !$0.supportsChatActions })
        #expect(messages.allSatisfy { $0.statusLabel == nil })
    }

    @MainActor
    @Test func timelineMappingRendersSystemEventsFromStructuredFields() async throws {
        let alice = String(repeating: "a", count: 64)
        let bob = String(repeating: "b", count: 64)
        let carol = String(repeating: "c", count: 64)
        let profiles = [
            alice: ChatPeerProfile(accountIdHex: alice, publishedName: "Alice", pictureURL: nil),
            bob: ChatPeerProfile(accountIdHex: bob, publishedName: "Bob", pictureURL: nil),
            carol: ChatPeerProfile(accountIdHex: carol, publishedName: "Carol", pictureURL: nil),
        ]

        func systemMessage(
            _ id: String,
            systemType: String,
            text: String,
            actor: String? = nil,
            subject: String? = nil,
            name: String? = nil,
            oldName: String? = nil,
            oldRetentionSeconds: UInt64? = nil,
            newRetentionSeconds: UInt64? = nil,
            recordedAt: UInt64
        ) -> TimelineMessageRecordFfi {
            timelineMessage(
                id: id,
                groupIdHex: "group",
                sender: "",
                plaintext: "",
                kind: 1210,
                recordedAt: recordedAt,
                groupSystem: groupSystemEvent(
                    systemType: systemType,
                    text: text,
                    actorAccountIdHex: actor,
                    subjectAccountIdHex: subject,
                    name: name,
                    oldName: oldName,
                    oldRetentionSeconds: oldRetentionSeconds,
                    newRetentionSeconds: newRetentionSeconds
                )
            )
        }

        let page = TimelinePageFfi(
            messages: [
                systemMessage(
                    "member-added",
                    systemType: "member_added",
                    text: "Member added",
                    actor: alice,
                    subject: bob,
                    recordedAt: 1_700_000_000
                ),
                systemMessage(
                    "member-removed",
                    systemType: "member_removed",
                    text: "Member removed",
                    actor: alice,
                    subject: bob,
                    recordedAt: 1_700_000_001
                ),
                systemMessage(
                    "member-left",
                    systemType: "member_left",
                    text: "Member left",
                    subject: carol,
                    recordedAt: 1_700_000_002
                ),
                systemMessage(
                    "admin-added",
                    systemType: "admin_added",
                    text: "Admin added",
                    actor: alice,
                    subject: bob,
                    recordedAt: 1_700_000_003
                ),
                systemMessage(
                    "admin-added-self-without-actor",
                    systemType: "admin_added",
                    text: "Admin added",
                    subject: bob,
                    recordedAt: 1_700_000_004
                ),
                systemMessage(
                    "admin-removed",
                    systemType: "admin_removed",
                    text: "Admin removed",
                    actor: bob,
                    subject: carol,
                    recordedAt: 1_700_000_005
                ),
                systemMessage(
                    "group-renamed",
                    systemType: "group_renamed",
                    text: "Group renamed",
                    actor: alice,
                    name: "Team Two",
                    oldName: "Team One",
                    recordedAt: 1_700_000_006
                ),
                systemMessage(
                    "group-avatar-changed",
                    systemType: "group_avatar_changed",
                    text: "Group avatar changed",
                    actor: bob,
                    recordedAt: 1_700_000_007
                ),
                systemMessage(
                    "disappearing-timer-changed",
                    systemType: "disappearing_timer_changed",
                    text: "Disappearing timer changed",
                    actor: alice,
                    oldRetentionSeconds: 0,
                    newRetentionSeconds: 604_800,
                    recordedAt: 1_700_000_008
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let remoteMessages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: "self",
            senderProfiles: profiles
        )
        let aliceLocalMessages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: alice,
            senderProfiles: profiles
        )
        let bobLocalMessages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: bob,
            senderProfiles: profiles
        )
        let remoteRenameBody =
            #"\#(isolated("Alice")) renamed the group from "\#(isolated("Team One"))" "#
            + #"to "\#(isolated("Team Two"))""#
        let aliceRenameBody =
            #"You renamed the group from "\#(isolated("Team One"))" "#
            + #"to "\#(isolated("Team Two"))""#

        #expect(
            remoteMessages.map(\.body) == [
                "\(isolated("Alice")) added \(isolated("Bob"))",
                "\(isolated("Alice")) removed \(isolated("Bob"))",
                "\(isolated("Carol")) left",
                "\(isolated("Alice")) made \(isolated("Bob")) an admin",
                "\(isolated("Bob")) was made an admin",
                "\(isolated("Bob")) removed \(isolated("Carol")) as admin",
                remoteRenameBody,
                "\(isolated("Bob")) changed the group avatar",
                "\(isolated("Alice")) changed disappearing messages from off to 1 week",
            ])
        #expect(aliceLocalMessages[0].body == "You added \(isolated("Bob"))")
        #expect(aliceLocalMessages[3].body == "You made \(isolated("Bob")) an admin")
        #expect(aliceLocalMessages[4].body == "\(isolated("Bob")) was made an admin")
        #expect(aliceLocalMessages[6].body == aliceRenameBody)
        #expect(aliceLocalMessages[8].body == "You changed disappearing messages from off to 1 week")
        #expect(bobLocalMessages[0].body == "\(isolated("Alice")) added you")
        #expect(bobLocalMessages[1].body == "You were removed from the group by \(isolated("Alice"))")
        #expect(bobLocalMessages[3].body == "\(isolated("Alice")) made you an admin")
        #expect(bobLocalMessages[4].body == "You were made an admin")
        #expect(bobLocalMessages[5].body == "You removed \(isolated("Carol")) as admin")
        #expect(bobLocalMessages[7].body == "You changed the group avatar")
    }

    @MainActor
    @Test func timelineMappingKeepsVerbAgreementForActorlessSelfSystemEvents() async throws {
        let bob = String(repeating: "b", count: 64)
        let profiles = [bob: ChatPeerProfile(accountIdHex: bob, publishedName: "Bob", pictureURL: nil)]

        func selfEvent(_ id: String, systemType: String, text: String, recordedAt: UInt64)
            -> TimelineMessageRecordFfi
        {
            timelineMessage(
                id: id,
                groupIdHex: "group",
                sender: "",
                plaintext: "",
                kind: 1210,
                recordedAt: recordedAt,
                groupSystem: groupSystemEvent(
                    systemType: systemType,
                    text: text,
                    actorAccountIdHex: nil,
                    subjectAccountIdHex: bob
                )
            )
        }

        let page = TimelinePageFfi(
            messages: [
                selfEvent("added", systemType: "member_added", text: "Member added", recordedAt: 1),
                selfEvent(
                    "removed",
                    systemType: "member_removed",
                    text: "Member removed",
                    recordedAt: 2
                ),
                selfEvent(
                    "demoted",
                    systemType: "admin_removed",
                    text: "Admin removed",
                    recordedAt: 3
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        // Without an actor the subject is the sentence subject, so "You" must take a
        // second-person verb: "You was removed" is what these events used to read.
        let localMessages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: bob,
            senderProfiles: profiles
        )
        #expect(
            localMessages.map(\.body) == [
                "You were added",
                "You were removed",
                "You are no longer an admin",
            ])

        let remoteMessages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: String(repeating: "a", count: 64),
            senderProfiles: profiles
        )
        #expect(
            remoteMessages.map(\.body) == [
                "\(isolated("Bob")) was added",
                "\(isolated("Bob")) was removed",
                "\(isolated("Bob")) is no longer an admin",
            ])
    }

    @MainActor
    @Test func timelineMappingGivesEveryYouAdminEventItsOwnSentence() async throws {
        let alice = String(repeating: "a", count: 64)
        let bob = String(repeating: "b", count: 64)
        let profiles = [
            alice: ChatPeerProfile(accountIdHex: alice, publishedName: "Alice", pictureURL: nil),
            bob: ChatPeerProfile(accountIdHex: bob, publishedName: "Bob", pictureURL: nil),
        ]

        func adminEvent(_ id: String, _ systemType: String, actor: String?, subject: String?, at: UInt64)
            -> TimelineMessageRecordFfi
        {
            timelineMessage(
                id: id,
                groupIdHex: "group",
                sender: "",
                plaintext: "",
                kind: 1210,
                recordedAt: at,
                groupSystem: groupSystemEvent(
                    systemType: systemType,
                    text: "Admin changed",
                    actorAccountIdHex: actor,
                    subjectAccountIdHex: subject
                )
            )
        }

        let page = TimelinePageFfi(
            messages: [
                adminEvent("promoted-other", "admin_added", actor: alice, subject: bob, at: 1),
                adminEvent("promoted-self", "admin_added", actor: alice, subject: alice, at: 2),
                adminEvent("promoted-unknown", "admin_added", actor: alice, subject: nil, at: 3),
                adminEvent("demoted-other", "admin_removed", actor: alice, subject: bob, at: 4),
                adminEvent("stepped-down", "admin_removed", actor: alice, subject: alice, at: 5),
                adminEvent("demoted-unknown", "admin_removed", actor: alice, subject: nil, at: 6),
                adminEvent("promoted-by-bob", "admin_added", actor: bob, subject: alice, at: 7),
                adminEvent("demoted-by-bob", "admin_removed", actor: bob, subject: alice, at: 8),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        // "You" must never be spliced into a third-person template: in Spanish
        // "%@ made %@ an admin" with "You" reads "Tú nombró administrador a Bob". On an English
        // host the spliced and the dedicated sentence are identical, so this checks the wording,
        // not which sentence was chosen.
        let messages = MessageItem.timeline(from: page, activeAccountIdHex: alice, senderProfiles: profiles)
        #expect(
            messages.map(\.body) == [
                String(format: L10n.string("You made %@ an admin"), isolated("Bob")),
                L10n.string("You became an admin"),
                L10n.string("You added an admin"),
                String(format: L10n.string("You removed %@ as admin"), isolated("Bob")),
                L10n.string("You stepped down as admin"),
                L10n.string("You removed an admin"),
                String(format: L10n.string("%@ made you an admin"), isolated("Bob")),
                String(format: L10n.string("You were removed as admin by %@"), isolated("Bob")),
            ])

        let bystander = MessageItem.timeline(
            from: page, activeAccountIdHex: String(repeating: "c", count: 64), senderProfiles: profiles)
        #expect(
            bystander.map(\.body) == [
                String(format: L10n.string("%@ made %@ an admin"), isolated("Alice"), isolated("Bob")),
                String(format: L10n.string("%@ became an admin"), isolated("Alice")),
                String(format: L10n.string("%@ added an admin"), isolated("Alice")),
                String(format: L10n.string("%@ removed %@ as admin"), isolated("Alice"), isolated("Bob")),
                String(format: L10n.string("%@ stepped down as admin"), isolated("Alice")),
                String(format: L10n.string("%@ removed an admin"), isolated("Alice")),
                String(format: L10n.string("%@ made %@ an admin"), isolated("Bob"), isolated("Alice")),
                String(format: L10n.string("%@ removed %@ as admin"), isolated("Bob"), isolated("Alice")),
            ])
    }

    @MainActor
    @Test func timelineMappingGivesEveryYouMemberAndGroupEventItsOwnSentence() async throws {
        let alice = String(repeating: "a", count: 64)
        let bob = String(repeating: "b", count: 64)
        let profiles = [
            alice: ChatPeerProfile(accountIdHex: alice, publishedName: "Alice", pictureURL: nil),
            bob: ChatPeerProfile(accountIdHex: bob, publishedName: "Bob", pictureURL: nil),
        ]

        func event(
            _ id: String,
            _ systemType: String,
            actor: String?,
            subject: String? = nil,
            name: String? = nil,
            oldName: String? = nil,
            oldRetentionSeconds: UInt64? = nil,
            newRetentionSeconds: UInt64? = nil,
            at: UInt64
        ) -> TimelineMessageRecordFfi {
            timelineMessage(
                id: id,
                groupIdHex: "group",
                sender: "",
                plaintext: "",
                kind: 1210,
                recordedAt: at,
                groupSystem: groupSystemEvent(
                    systemType: systemType,
                    text: "Group changed",
                    actorAccountIdHex: actor,
                    subjectAccountIdHex: subject,
                    name: name,
                    oldName: oldName,
                    oldRetentionSeconds: oldRetentionSeconds,
                    newRetentionSeconds: newRetentionSeconds
                )
            )
        }

        let page = TimelinePageFfi(
            messages: [
                event("added-other", "member_added", actor: alice, subject: bob, at: 1),
                event("added-by-bob", "member_added", actor: bob, subject: alice, at: 2),
                event("joined", "member_added", actor: alice, subject: alice, at: 3),
                event("added-unknown", "member_added", actor: alice, at: 4),
                event("removed-other", "member_removed", actor: alice, subject: bob, at: 5),
                event("removed-self", "member_removed", actor: alice, subject: alice, at: 6),
                event("removed-unknown", "member_removed", actor: alice, at: 7),
                event("left-as-subject", "member_left", actor: nil, subject: alice, at: 8),
                event("left-as-actor", "member_left", actor: alice, at: 9),
                event("renamed-from", "group_renamed", actor: alice, name: "Team Two", oldName: "Team One", at: 10),
                event("renamed-to", "group_renamed", actor: alice, name: "Team Two", at: 11),
                event("avatar", "group_avatar_changed", actor: alice, at: 12),
                event(
                    "timer-from",
                    "disappearing_timer_changed",
                    actor: alice,
                    oldRetentionSeconds: 0,
                    newRetentionSeconds: 604_800,
                    at: 13
                ),
                event("timer-set", "disappearing_timer_changed", actor: alice, newRetentionSeconds: 604_800, at: 14),
                event("timer-changed", "disappearing_timer_changed", actor: alice, at: 15),
                event(
                    "nobody-renamed-from", "group_renamed", actor: nil, name: "Team Two", oldName: "Team One", at: 16),
                event("nobody-renamed-to", "group_renamed", actor: nil, name: "Team Two", at: 17),
                event("nobody-avatar", "group_avatar_changed", actor: nil, at: 18),
                event(
                    "nobody-timer-from",
                    "disappearing_timer_changed",
                    actor: nil,
                    oldRetentionSeconds: 0,
                    newRetentionSeconds: 604_800,
                    at: 19
                ),
                event(
                    "nobody-timer-set", "disappearing_timer_changed", actor: nil, newRetentionSeconds: 604_800, at: 20),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        // Same contract as the admin events: "You" is never spliced into a third-person
        // template ("Tú añadió a Bob", "Du hat Bob hinzugefügt"). On an English host the spliced
        // and the dedicated sentence are identical, so this checks the wording, not which
        // sentence was chosen.
        let off = L10n.string("off")
        let oneWeek = L10n.plural("%llu weeks", UInt64(1))
        let renamedFrom = [isolated("Team One"), isolated("Team Two")]
        let withoutAnActor = [
            String(format: L10n.string("The group was renamed from \"%@\" to \"%@\""), arguments: renamedFrom),
            String(format: L10n.string("The group was renamed to \"%@\""), isolated("Team Two")),
            L10n.string("The group avatar changed"),
            String(format: L10n.string("Disappearing messages changed from %@ to %@"), off, oneWeek),
            String(format: L10n.string("Disappearing messages set to %@"), oneWeek),
        ]
        let messages = MessageItem.timeline(from: page, activeAccountIdHex: alice, senderProfiles: profiles)
        #expect(
            messages.map(\.body) == [
                String(format: L10n.string("You added %@"), isolated("Bob")),
                String(format: L10n.string("%@ added you"), isolated("Bob")),
                L10n.string("You joined"),
                L10n.string("You added a member"),
                String(format: L10n.string("You removed %@"), isolated("Bob")),
                L10n.string("You left the group"),
                L10n.string("You removed a member"),
                L10n.string("You left"),
                L10n.string("You left"),
                String(format: L10n.string("You renamed the group from \"%@\" to \"%@\""), arguments: renamedFrom),
                String(format: L10n.string("You renamed the group to \"%@\""), isolated("Team Two")),
                L10n.string("You changed the group avatar"),
                String(format: L10n.string("You changed disappearing messages from %@ to %@"), off, oneWeek),
                String(format: L10n.string("You set disappearing messages to %@"), oneWeek),
                L10n.string("You changed disappearing messages"),
            ] + withoutAnActor)

        let bystander = MessageItem.timeline(
            from: page, activeAccountIdHex: String(repeating: "c", count: 64), senderProfiles: profiles)
        #expect(
            bystander.map(\.body) == [
                String(format: L10n.string("%@ added %@"), isolated("Alice"), isolated("Bob")),
                String(format: L10n.string("%@ added %@"), isolated("Bob"), isolated("Alice")),
                String(format: L10n.string("%@ joined"), isolated("Alice")),
                String(format: L10n.string("%@ added a member"), isolated("Alice")),
                String(format: L10n.string("%@ removed %@"), isolated("Alice"), isolated("Bob")),
                String(format: L10n.string("%@ left the group"), isolated("Alice")),
                String(format: L10n.string("%@ removed a member"), isolated("Alice")),
                String(format: L10n.string("%@ left"), isolated("Alice")),
                String(format: L10n.string("%@ left"), isolated("Alice")),
                String(
                    format: L10n.string("%@ renamed the group from \"%@\" to \"%@\""),
                    arguments: [isolated("Alice")] + renamedFrom),
                String(format: L10n.string("%@ renamed the group to \"%@\""), isolated("Alice"), isolated("Team Two")),
                String(format: L10n.string("%@ changed the group avatar"), isolated("Alice")),
                String(
                    format: L10n.string("%@ changed disappearing messages from %@ to %@"), isolated("Alice"), off,
                    oneWeek),
                String(format: L10n.string("%@ set disappearing messages to %@"), isolated("Alice"), oneWeek),
                String(format: L10n.string("%@ changed disappearing messages"), isolated("Alice")),
            ] + withoutAnActor)
    }

    @Test func spanishMemberAndGroupSentencesConjugateForYou() {
        let spanish = Locale(identifier: "es")
        #expect(L10n.string("You added %@", locale: spanish) == "Añadiste a %@")
        #expect(L10n.string("%@ added you", locale: spanish) == "%@ te añadió")
        #expect(L10n.string("You joined", locale: spanish) == "Te uniste")
        #expect(L10n.string("You left", locale: spanish) == "Saliste")
        #expect(L10n.string("You left the group", locale: spanish) == "Saliste del grupo")
        #expect(L10n.string("You removed %@", locale: spanish) == "Eliminaste a %@")
        #expect(L10n.string("You added a member", locale: spanish) == "Añadiste a un miembro")
        #expect(L10n.string("You removed a member", locale: spanish) == "Eliminaste a un miembro")
        #expect(
            L10n.string("You renamed the group to \"%@\"", locale: spanish) == "Cambiaste el nombre del grupo a «%@»")
        #expect(
            L10n.string("You renamed the group from \"%@\" to \"%@\"", locale: spanish)
                == "Cambiaste el nombre del grupo de «%@» a «%@»")
        #expect(L10n.string("You changed the group avatar", locale: spanish) == "Cambiaste la imagen del grupo")
        #expect(
            L10n.string("You set disappearing messages to %@", locale: spanish)
                == "Estableciste los mensajes temporales en %@")
        #expect(
            L10n.string("You changed disappearing messages from %@ to %@", locale: spanish)
                == "Cambiaste los mensajes temporales de %@ a %@")
        #expect(
            L10n.string("You changed disappearing messages", locale: spanish) == "Cambiaste los mensajes temporales")
    }

    @Test func spanishAdminSentencesConjugateForYou() {
        let spanish = Locale(identifier: "es")
        #expect(L10n.string("You made %@ an admin", locale: spanish) == "Nombraste administrador a %@")
        #expect(L10n.string("%@ made you an admin", locale: spanish) == "%@ te nombró administrador")
        #expect(L10n.string("You became an admin", locale: spanish) == "Ahora eres administrador")
        #expect(L10n.string("You added an admin", locale: spanish) == "Añadiste a un administrador")
        #expect(L10n.string("%@ added an admin", locale: spanish) == "%@ añadió a un administrador")
        #expect(L10n.string("You removed %@ as admin", locale: spanish) == "Eliminaste a %@ como administrador")
        #expect(L10n.string("You removed an admin", locale: spanish) == "Eliminaste a un administrador")
        #expect(L10n.string("%@ removed an admin", locale: spanish) == "%@ eliminó a un administrador")
    }

    @MainActor
    @Test func timelineMappingPreservesRuntimeWindowOrder() async throws {
        // Regression for #7: the runtime page already carries the authoritative
        // timeline order, including any hidden same-second tie-break from storage.
        // The client mapper must not re-sort the page by second-granular
        // `timelineAt`, or subscription refreshes can reshuffle colliding rows.
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "runtime-third",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "storage order 3",
                    recordedAt: 1_700_000_001
                ),
                timelineMessage(
                    id: "runtime-first",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "storage order 1",
                    recordedAt: 1_700_000_000
                ),
                timelineMessage(
                    id: "runtime-second",
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "storage order 2",
                    recordedAt: 1_700_000_000
                ),
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let messages = MessageItem.timeline(
            from: page,
            activeAccountIdHex: "self"
        )

        #expect(
            messages.map(\.id) == [
                "runtime-third",
                "runtime-first",
                "runtime-second",
            ])
    }

    @MainActor
    @Test func loadingMessagesAttachesReactionsToTheirTargetMessage() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.installMessages(
            [
                appMessage(
                    id: "parent",
                    groupIdHex: "group",
                    sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                    plaintext: "The launch plan is ready.",
                    kind: 9,
                    recordedAt: 1_700_000_000
                ),
                appMessage(
                    id: "reaction",
                    direction: "outbound",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "👍",
                    kind: 7,
                    tags: [MessageTagFfi(values: ["e", "parent"])],
                    recordedAt: 1_700_000_001
                ),
            ], groupIdHex: "group")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let page = try runtime.timelineMessages(
            accountRef: activeAccount.accountRef,
            query: TimelineMessageQueryFfi(
                groupIdHex: "group", search: nil, sender: nil, since: nil, until: nil,
                cursorGroupId: nil, before: nil, beforeMessageId: nil, after: nil, afterMessageId: nil, limit: 100
            )
        )
        await state.applyTimelineWindow(page, groupIdHex: "group", account: activeAccount, client: runtime)

        #expect(state.messagesByChat["group"]?.count == 1)
        #expect(state.messagesByChat["group"]?.first?.body == "The launch plan is ready.")
        #expect(
            state.messagesByChat["group"]?.first?.reactions == [
                MessageReaction(
                    emoji: "👍",
                    count: 1,
                    isOwn: true,
                    senders: ["abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890"]
                )
            ])
    }

    @MainActor
    @Test func loadingMessagesOmitsDeletedReactions() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        runtime.installGroup(messageGroup())
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "parent",
                    groupIdHex: "group",
                    sender: aliceId,
                    plaintext: "The launch plan is ready.",
                    kind: 9,
                    recordedAt: 1_700_000_000
                ),
                appMessage(
                    id: "reaction",
                    direction: "outbound",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "👍",
                    kind: 7,
                    tags: [MessageTagFfi(values: ["e", "parent"])],
                    recordedAt: 1_700_000_001
                ),
                appMessage(
                    id: "delete-reaction",
                    direction: "outbound",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "",
                    kind: 5,
                    tags: [MessageTagFfi(values: ["e", "reaction"])],
                    recordedAt: 1_700_000_002
                ),
            ], groupIdHex: "group")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let page = try runtime.timelineMessages(
            accountRef: activeAccount.accountRef,
            query: TimelineMessageQueryFfi(
                groupIdHex: "group", search: nil, sender: nil, since: nil, until: nil,
                cursorGroupId: nil, before: nil, beforeMessageId: nil, after: nil, afterMessageId: nil, limit: 100
            )
        )
        await state.applyTimelineWindow(page, groupIdHex: "group", account: activeAccount, client: runtime)

        #expect(state.messagesByChat["group"]?.count == 1)
        #expect(state.messagesByChat["group"]?.first?.reactions.isEmpty == true)
    }

    @MainActor
    @Test func loadingMessagesAddsReplyContextToReplyMessages() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        runtime.installGroup(messageGroup())
        runtime.installMessages(
            [
                appMessage(
                    id: "parent",
                    groupIdHex: "group",
                    sender: aliceId,
                    plaintext: "The launch plan is ready.",
                    kind: 9,
                    recordedAt: 1_700_000_000
                ),
                appMessage(
                    id: "reply",
                    direction: "outbound",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "Looks good to me.",
                    kind: 9,
                    tags: [
                        MessageTagFfi(values: ["e", "parent"]),
                        MessageTagFfi(values: ["q", "parent"]),
                    ],
                    recordedAt: 1_700_000_001
                ),
            ], groupIdHex: "group")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let page = try runtime.timelineMessages(
            accountRef: activeAccount.accountRef,
            query: TimelineMessageQueryFfi(
                groupIdHex: "group", search: nil, sender: nil, since: nil, until: nil,
                cursorGroupId: nil, before: nil, beforeMessageId: nil, after: nil, afterMessageId: nil, limit: 100
            )
        )
        await state.applyTimelineWindow(
            page,
            groupIdHex: "group",
            account: activeAccount,
            client: runtime,
            preparedSenderProfiles: [
                aliceId: ChatPeerProfile(accountIdHex: aliceId, publishedName: "Alice", pictureURL: nil)
            ]
        )

        let messages = state.messagesByChat["group"] ?? []
        #expect(messages.map(\.id) == ["parent", "reply"])
        #expect(
            messages.last?.replyContext
                == MessageReplyContext(
                    targetMessageId: "parent",
                    senderName: "Alice",
                    body: "The launch plan is ready.",
                    senderAccountIdHex: aliceId
                ))
    }

    @MainActor
    @Test func timelineWindowReplacementUpdatesVisibleMessages() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "stale",
                        groupIdHex: "direct-group",
                        sender: aliceId,
                        plaintext: "This should disappear.",
                        recordedAt: 1_700_000_000
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        #expect(state.messagesByChat["direct-group"]?.map(\.id) == ["stale"])

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "stream",
                        groupIdHex: "direct-group",
                        sender: account.accountIdHex,
                        plaintext: "Streaming…",
                        recordedAt: 1_700_000_010
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        #expect(state.messagesByChat["direct-group"]?.map(\.id) == ["stream"])
        #expect(state.messagesByChat["direct-group"]?.first?.body == "Streaming…")
    }

    @MainActor
    @Test func selectedMessagesObservationIgnoresUnselectedChatMutations() async throws {
        // Regression for #176: observing the visible transcript must not subscribe the
        // conversation view to the whole messagesByChat dictionary. A background-chat
        // timeline delta should leave the selected transcript's observation token alone,
        // while a selected-chat replacement must still invalidate it.
        let account = AccountItem.samples[0]
        let selectedChat = ChatItem.samples[0]
        let backgroundChat = ChatItem.samples[1]
        let selectedMessage = MessageItem(
            id: "selected-1",
            groupIdHex: selectedChat.id,
            senderName: "Alice",
            body: "Visible",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )
        let backgroundMessage = MessageItem(
            id: "background-1",
            groupIdHex: backgroundChat.id,
            senderName: "Bob",
            body: "Background",
            sentAt: Date(timeIntervalSince1970: 1_700_000_001),
            isOutgoing: false
        )
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [selectedChat, backgroundChat]],
            messagesByChat: [
                selectedChat.id: [selectedMessage],
                backgroundChat.id: [backgroundMessage],
            ],
            clientFactory: { FakeMarmotRuntime(accounts: []) }
        )
        state.activeAccountId = account.id
        state.selection = .chat(selectedChat.id)

        #expect(state.selectedMessages.map(\.id) == ["selected-1"])

        let backgroundInvalidated = ObservationInvalidationFlag()
        withObservationTracking {
            _ = state.selectedMessages.map(\.id)
        } onChange: {
            backgroundInvalidated.markInvalidated()
        }

        let backgroundUpdatedMessage = MessageItem(
            id: "background-2",
            groupIdHex: backgroundChat.id,
            senderName: "Bob",
            body: "Background update",
            sentAt: Date(timeIntervalSince1970: 1_700_000_002),
            isOutgoing: false
        )
        let backgroundTimelineStore = state.ensureMessageTimelineStore(for: backgroundChat.id)
        state.cachedMessageChatIds.insert(backgroundChat.id)
        backgroundTimelineStore.replace(with: [backgroundUpdatedMessage])

        #expect(!backgroundInvalidated.value)
        #expect(backgroundTimelineStore.messages.map(\.id) == ["background-2"])
        #expect(state.selectedMessages.map(\.id) == ["selected-1"])

        let selectedInvalidated = ObservationInvalidationFlag()
        withObservationTracking {
            _ = state.selectedMessages.map(\.id)
        } onChange: {
            selectedInvalidated.markInvalidated()
        }

        state.replaceMessages(
            [
                MessageItem(
                    id: "selected-2",
                    groupIdHex: selectedChat.id,
                    senderName: "Alice",
                    body: "Visible update",
                    sentAt: Date(timeIntervalSince1970: 1_700_000_003),
                    isOutgoing: false
                )
            ],
            groupIdHex: selectedChat.id
        )

        #expect(selectedInvalidated.value)
        #expect(state.selectedMessages.map(\.id) == ["selected-2"])
    }

    @MainActor
    @Test func timelineMessageResolvesFromStoreLookup() async throws {
        // The per-chat id → message lookup lives on `MessageTimelineStore` (not a parallel
        // `messageLookupByChat` dict); `timelineMessage(groupIdHex:messageId:)` resolves through
        // it and stays in sync across window replacements.
        let account = AccountItem.samples[0]
        let chat = ChatItem.samples[0]
        let first = MessageItem(
            id: "m1",
            groupIdHex: chat.id,
            senderName: "Alice",
            body: "First",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [chat]],
            messagesByChat: [chat.id: [first]],
            clientFactory: { FakeMarmotRuntime(accounts: []) }
        )
        state.activeAccountId = account.id
        state.selection = .chat(chat.id)

        #expect(state.timelineMessage(groupIdHex: chat.id, messageId: "m1")?.body == "First")
        #expect(state.timelineMessage(groupIdHex: chat.id, messageId: "missing") == nil)

        let second = MessageItem(
            id: "m2",
            groupIdHex: chat.id,
            senderName: "Alice",
            body: "Second",
            sentAt: Date(timeIntervalSince1970: 1_700_000_001),
            isOutgoing: false
        )
        state.replaceMessages([second], groupIdHex: chat.id)
        #expect(state.timelineMessage(groupIdHex: chat.id, messageId: "m2")?.body == "Second")
        #expect(state.timelineMessage(groupIdHex: chat.id, messageId: "m1") == nil)
    }

    @MainActor
    @Test func selectedMessageIDsCacheStaysInSyncAcrossTimelineMutations() async throws {
        // Regression for #44: selectedMessageIDs is served from the selected timeline
        // store's cached id array. Verify the cached ids always equal the live message ids
        // before and after the timeline window is replaced.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let m1 = timelineMessage(
            id: "m1", groupIdHex: "direct-group", sender: aliceId, plaintext: "First.", recordedAt: 1_700_000_000)
        let m2 = timelineMessage(
            id: "m2", groupIdHex: "direct-group", sender: aliceId, plaintext: "Second.", recordedAt: 1_700_000_001)
        let projected = timelineMessage(
            id: "stream", groupIdHex: "direct-group", sender: account.accountIdHex, plaintext: "Streaming…",
            recordedAt: 1_700_000_010)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(messages: [m1, m2], hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        #expect(state.selectedMessageIDs == state.selectedMessages.map(\.id))
        #expect(state.selectedMessageIDs == ["m1", "m2"])

        await state.applyTimelineWindow(
            TimelinePageFfi(messages: [m2, projected], hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        #expect(state.selectedMessageIDs == state.selectedMessages.map(\.id))
        #expect(state.selectedMessageIDs == ["m2", "stream"])
    }

    @Test func failedReadMarkerRollbackUsesLastConfirmedMarker() {
        let committed = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            messageId: "m0"
        )
        let firstAttempt = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_010),
            messageId: "m1"
        )
        let secondAttempt = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_020),
            messageId: "m2"
        )

        #expect(
            ReadMarker.afterFailedOptimisticAdvance(
                current: secondAttempt,
                attempted: firstAttempt,
                confirmed: committed
            ) == secondAttempt
        )
        #expect(
            ReadMarker.afterFailedOptimisticAdvance(
                current: secondAttempt,
                attempted: secondAttempt,
                confirmed: committed
            ) == committed
        )
        #expect(
            ReadMarker.afterFailedOptimisticAdvance(
                current: nil,
                attempted: firstAttempt,
                confirmed: committed
            ) == nil
        )
        #expect(
            ReadMarker.afterFailedOptimisticAdvance(
                current: firstAttempt,
                attempted: firstAttempt,
                confirmed: nil
            ) == nil
        )
    }

    @Test func successfulReadMarkerCommitAdvancesConfirmedMarkerAndPreservesNewerOptimisticSlot() {
        let committed = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            messageId: "m0"
        )
        let firstAttempt = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_010),
            messageId: "m1"
        )
        let secondAttempt = ReadMarker(
            sentAt: Date(timeIntervalSince1970: 1_700_000_020),
            messageId: "m2"
        )

        let restoredAfterNewerFailure = ReadMarker.afterSuccessfulCommit(
            current: committed,
            confirmed: committed,
            attempted: firstAttempt
        )
        #expect(restoredAfterNewerFailure.current == firstAttempt)
        #expect(restoredAfterNewerFailure.confirmed == firstAttempt)

        let newerStillInFlight = ReadMarker.afterSuccessfulCommit(
            current: secondAttempt,
            confirmed: committed,
            attempted: firstAttempt
        )
        #expect(newerStillInFlight.current == secondAttempt)
        #expect(newerStillInFlight.confirmed == firstAttempt)

        let olderSuccessAfterNewerCommit = ReadMarker.afterSuccessfulCommit(
            current: secondAttempt,
            confirmed: secondAttempt,
            attempted: firstAttempt
        )
        #expect(olderSuccessAfterNewerCommit.current == secondAttempt)
        #expect(olderSuccessAfterNewerCommit.confirmed == secondAttempt)
    }

    @MainActor
    @Test func failedReadMarkerAfterNavigationRollsBackAndCanRetry() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        state.replaceMessages(
            [
                MessageItem(
                    id: "latest",
                    groupIdHex: "direct-group",
                    senderName: "Alice",
                    body: "Latest message",
                    sentAt: Date(timeIntervalSince1970: 1_700_000_010),
                    isOutgoing: false
                )
            ],
            groupIdHex: "direct-group"
        )
        let activeAccount = try #require(state.activeAccount)
        runtime.markTimelineMessageReadGateEnabled = true
        runtime.markTimelineMessageReadError = NSError(
            domain: "test.read-marker",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "read marker failed"]
        )
        async let firstMark: Void = state.markLatestVisibleMessageRead(
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        let didReachReadMarker = await waitFor { runtime.didReachMarkTimelineMessageReadGate }
        #expect(didReachReadMarker)

        state.selection = .settings(.overview)
        runtime.releaseMarkTimelineMessageReadGate()
        _ = await firstMark

        #expect(state.lastMarkedReadMarkers["direct-group"] == nil)
        #expect(state.lastConfirmedReadMarkers["direct-group"] == nil)
        #expect(state.backgroundStatus != "read marker failed")

        runtime.markTimelineMessageReadGateEnabled = false
        runtime.markTimelineMessageReadError = nil
        state.selection = .chat("direct-group")
        await state.markLatestVisibleMessageRead(
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        #expect(runtime.markedReadMessageIds == ["latest", "latest"])
        #expect(state.lastConfirmedReadMarkers["direct-group"]?.messageId == "latest")
    }

    @MainActor
    @Test func successfulReadMarkerAfterNavigationStillConfirmsPerGroupState() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        state.replaceMessages(
            [
                MessageItem(
                    id: "latest",
                    groupIdHex: "direct-group",
                    senderName: "Alice",
                    body: "Latest message",
                    sentAt: Date(timeIntervalSince1970: 1_700_000_010),
                    isOutgoing: false
                )
            ],
            groupIdHex: "direct-group"
        )
        let activeAccount = try #require(state.activeAccount)
        runtime.markTimelineMessageReadGateEnabled = true
        async let firstMark: Void = state.markLatestVisibleMessageRead(
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        let didReachReadMarker = await waitFor { runtime.didReachMarkTimelineMessageReadGate }
        #expect(didReachReadMarker)

        state.selection = .settings(.overview)
        runtime.releaseMarkTimelineMessageReadGate()
        _ = await firstMark

        #expect(state.lastMarkedReadMarkers["direct-group"]?.messageId == "latest")
        #expect(state.lastConfirmedReadMarkers["direct-group"]?.messageId == "latest")
    }

    @MainActor
    @Test func olderTimelineWindowUpdateDoesNotMoveReadMarkerBackward() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let older = timelineMessage(
            id: "older", groupIdHex: "direct-group", sender: aliceId, plaintext: "Earlier message",
            recordedAt: 1_700_000_000)
        let latest = timelineMessage(
            id: "latest", groupIdHex: "direct-group", sender: aliceId, plaintext: "Latest message",
            recordedAt: 1_700_000_010)
        let reprojectedOlder = timelineMessage(
            id: "older", groupIdHex: "direct-group", sender: aliceId, plaintext: "Earlier message edited by projection",
            recordedAt: 1_700_000_000)
        let state = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(messages: [older, latest], hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        await state.applyTimelineWindow(
            TimelinePageFfi(messages: [reprojectedOlder], hasMoreBefore: false, hasMoreAfter: true),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        #expect(
            state.messagesByChat["direct-group"]?.first(where: { $0.id == "older" })?.body
                == "Earlier message edited by projection")
        #expect(runtime.markedReadMessageIds == ["latest"])
    }

    @MainActor
    @Test func selectedChatDoesNotMarkReadWhileAppIsInactive() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        // App is backgrounded: a selected chat must NOT advance the read marker just
        // because a message is visible in the timeline window.
        let state = WorkspaceState(appActivityProvider: { false }, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "latest", groupIdHex: "direct-group", sender: aliceId, plaintext: "Latest message",
                        recordedAt: 1_700_000_010)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        #expect(state.messagesByChat["direct-group"]?.count == 1)
        #expect(runtime.markedReadMessageIds.isEmpty)
    }

    @MainActor
    @Test func selectedChatDoesNotMarkReadWhileConversationWindowIsHidden() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        // The app process can stay active while its only window is minimized or has no
        // key window; a selected chat is still not visible in that state.
        let state = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "latest", groupIdHex: "direct-group", sender: aliceId, plaintext: "Latest message",
                        recordedAt: 1_700_000_010)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        #expect(state.messagesByChat["direct-group"]?.count == 1)
        #expect(runtime.markedReadMessageIds.isEmpty)
    }

    /// MarmotKit counts membership changes as unread activity. A marker parked on the newest chat
    /// message left a group whose latest rows were member changes unread no matter how often it
    /// was opened; the marker must land on the newest row MarmotKit counts, and skip rows it
    /// does not (a rename is not activity, so marking it would not advance the marker at all).
    @MainActor
    @Test func readMarkerAdvancesPastTrailingMembershipChanges() async throws {
        let (state, runtime, account) = try await Self.loadedGroupForReadMarking()
        let alice = "alice1234567890alice1234567890alice1234567890alice1234567890"

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: Self.chatThenMembershipThenRename(sender: alice),
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: account,
            client: runtime
        )

        #expect(runtime.markedReadMessageIds.last == "member-added")
    }

    /// Any part of a row on screen makes it visible, so the bottom-most visible message may be only
    /// partly read (a tall message, or the next one peeking in). It counts once the reader reaches
    /// the foot; until then the rows above it do.
    @Test func readableMessagesLeaveOutTheRowStillComingIntoView() {
        let window = ["a", "b", "c", "d"]

        #expect(
            timelineReadableMessageIds(visibleMessageIds: ["b", "c"], messageIDs: window, isAtBottom: false)
                == ["b"])
        #expect(
            timelineReadableMessageIds(visibleMessageIds: ["c", "d"], messageIDs: window, isAtBottom: true)
                == ["c", "d"])
        // A single message taller than the viewport is read once its end is reached.
        #expect(timelineReadableMessageIds(visibleMessageIds: ["d"], messageIDs: window, isAtBottom: false).isEmpty)
        #expect(timelineReadableMessageIds(visibleMessageIds: ["d"], messageIDs: window, isAtBottom: true) == ["d"])
    }

    /// At the foot: load newer while the window ends before the newest message; re-attach a
    /// window that ends at it but retains an anchor, so arrivals keep coming in.
    @Test func reachingTheFootReattachesARetainedWindow() {
        #expect(timelineFootAction(isAtBottom: false, hasMoreAfter: true, isFollowingTail: false) == .none)
        #expect(timelineFootAction(isAtBottom: true, hasMoreAfter: true, isFollowingTail: false) == .loadNewer)
        #expect(timelineFootAction(isAtBottom: true, hasMoreAfter: false, isFollowingTail: false) == .returnToLatest)
        #expect(timelineFootAction(isAtBottom: true, hasMoreAfter: false, isFollowingTail: true) == .none)
    }

    /// The conversation projection marks read from what is on screen, not from what is loaded: a
    /// window opened at the first unread row holds every unread message below the divider, and
    /// loading them must not clear them. Only the visible messages are candidates.
    @MainActor
    @Test func readMarkerReachesOnlyTheVisibleMessages() async throws {
        let (state, runtime, account) = try await Self.loadedGroupForReadMarking()
        let alice = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let markedBefore = runtime.markedReadMessageIds

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: Self.chatThenMembershipThenRename(sender: alice),
                hasMoreBefore: false,
                hasMoreAfter: true
            ),
            groupIdHex: "group",
            account: account,
            client: runtime,
            marksLatestRowRead: false
        )
        #expect(runtime.markedReadMessageIds == markedBefore)

        await state.handleConversationVisibilityChange(visibleMessageIds: [])
        #expect(runtime.markedReadMessageIds == markedBefore)

        await state.markLatestVisibleMessageRead(
            groupIdHex: "group",
            account: account,
            client: runtime,
            within: ["chat", "member-added", "renamed"]
        )
        #expect(runtime.markedReadMessageIds.last == "member-added")
    }

    /// Mirrors MarmotKit's activity rule: chat and polls always, membership and admin changes only
    /// in a chat MarmotKit classifies as a group, nothing else.
    @Test func readActivityMatchesMarmotKitUnreadRows() {
        func row(_ presentation: MessagePresentation, systemType: String? = nil) -> MessageItem {
            MessageItem(
                id: "row",
                senderName: "Alice",
                body: "",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false,
                presentation: presentation,
                groupSystemType: systemType
            )
        }

        #expect(row(.chat).countsAsReadActivity(inAuthoritativeGroup: false))
        #expect(row(.poll).countsAsReadActivity(inAuthoritativeGroup: false))
        #expect(row(.groupSystem, systemType: "member_left").countsAsReadActivity(inAuthoritativeGroup: true))
        #expect(row(.groupSystem, systemType: "admin_removed").countsAsReadActivity(inAuthoritativeGroup: true))
        #expect(!row(.groupSystem, systemType: "member_added").countsAsReadActivity(inAuthoritativeGroup: false))
        #expect(!row(.groupSystem, systemType: "group_renamed").countsAsReadActivity(inAuthoritativeGroup: true))
        #expect(!row(.groupSystem).countsAsReadActivity(inAuthoritativeGroup: true))
        #expect(!row(.agentActivity).countsAsReadActivity(inAuthoritativeGroup: true))
    }

    @MainActor
    private static func loadedGroupForReadMarking() async throws -> (WorkspaceState, FakeMarmotRuntime, AccountItem) {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.installMessages(
            [
                appMessage(
                    id: "chat",
                    groupIdHex: "group",
                    sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                    plaintext: "Welcome",
                    kind: 9,
                    recordedAt: 1_700_000_000
                )
            ], groupIdHex: "group")
        let state = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "chat",
                        groupIdHex: "group",
                        sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                        plaintext: "Welcome",
                        recordedAt: 1_700_000_000
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )
        return (state, runtime, activeAccount)
    }

    private static func chatThenMembershipThenRename(sender: String) -> [TimelineMessageRecordFfi] {
        [
            timelineMessage(
                id: "chat",
                groupIdHex: "group",
                sender: sender,
                plaintext: "Welcome",
                recordedAt: 1_700_000_000
            ),
            timelineMessage(
                id: "member-added",
                groupIdHex: "group",
                sender: sender,
                plaintext: "",
                kind: 1210,
                recordedAt: 1_700_000_001,
                groupSystem: groupSystemEvent(systemType: "member_added", text: "Member added")
            ),
            timelineMessage(
                id: "renamed",
                groupIdHex: "group",
                sender: sender,
                plaintext: "",
                kind: 1210,
                recordedAt: 1_700_000_002,
                groupSystem: groupSystemEvent(systemType: "group_renamed", text: "Group renamed")
            ),
        ]
    }

    @MainActor
    @Test func regainingFocusFlushesDeferredReadMarking() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installMessages(
            [
                appMessage(
                    id: "latest",
                    groupIdHex: "direct-group",
                    sender: aliceId,
                    plaintext: "Latest message",
                    kind: 9,
                    recordedAt: 1_700_000_010
                )
            ], groupIdHex: "direct-group")
        // Start inactive so the initial open defers marking, then flip to active and
        // simulate the app regaining focus.
        let isActive = MutableFlag(false)
        let state = WorkspaceState(
            appActivityProvider: { isActive.value },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "latest", groupIdHex: "direct-group", sender: aliceId, plaintext: "Latest message",
                        recordedAt: 1_700_000_010)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        #expect(runtime.markedReadMessageIds.isEmpty)

        isActive.value = true
        await state.handleConversationVisibilityChange()

        #expect(runtime.markedReadMessageIds == ["latest"])
    }

    @MainActor
    @Test func restoringConversationWindowFlushesDeferredReadMarking() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let isWindowVisible = MutableFlag(false)
        let state = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { isWindowVisible.value },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "latest", groupIdHex: "direct-group", sender: aliceId, plaintext: "Latest message",
                        recordedAt: 1_700_000_010)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        #expect(runtime.markedReadMessageIds.isEmpty)

        isWindowVisible.value = true
        await state.handleConversationVisibilityChange()

        #expect(runtime.markedReadMessageIds == ["latest"])
    }

    @MainActor
    @Test func bootstrapSelectsMostRecentChat() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        runtime.installMessages(
            [
                appMessage(
                    id: "group-old",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "Older group message",
                    kind: 9,
                    recordedAt: 1_700_000_000
                )
            ], groupIdHex: "group")
        runtime.installMessages(
            [
                appMessage(
                    id: "direct-new",
                    groupIdHex: "direct-group",
                    sender: account.accountIdHex,
                    plaintext: "Newest direct message",
                    kind: 9,
                    recordedAt: 1_700_000_100
                )
            ], groupIdHex: "direct-group")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        #expect(state.selection == .chat("direct-group"))
    }

    @MainActor
    @Test func selectingChatsKeepsOnlyCurrentTranscriptInMemory() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        guard let group = state.activeChats.first(where: { $0.id == "group" }),
            let direct = state.activeChats.first(where: { $0.id == "direct-group" })
        else {
            Issue.record("Expected both test chats")
            return
        }

        state.selectChat(group)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "group-message", groupIdHex: "group", sender: account.accountIdHex,
                        plaintext: "Group cache candidate", recordedAt: 1_700_000_000)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )
        #expect(state.messagesByChat["group"]?.map(\.id) == ["group-message"])
        #expect(Set(state.messagesByChat.keys) == ["group"])

        state.selectChat(direct)
        #expect(state.messagesByChat["group"] == nil)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "direct-message", groupIdHex: "direct-group", sender: account.accountIdHex,
                        plaintext: "Direct cache candidate", recordedAt: 1_700_000_010)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )
        #expect(state.messagesByChat["direct-group"]?.map(\.id) == ["direct-message"])
        #expect(Set(state.messagesByChat.keys) == ["direct-group"])
    }

    @MainActor
    @Test func selectingUncachedChatTracksInitialTimelineLoadUntilSnapshotApplies() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        runtime.installMessages(
            [
                appMessage(
                    id: "direct-message",
                    groupIdHex: "direct-group",
                    sender: account.accountIdHex,
                    plaintext: "Most recent chat",
                    kind: 9,
                    recordedAt: 1_700_000_010
                )
            ], groupIdHex: "direct-group")
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        #expect(state.selection == .chat("direct-group"))
        #expect(state.messagesByChat["group"] == nil)
        guard let group = state.activeChats.first(where: { $0.id == "group" }) else {
            Issue.record("Expected group chat")
            return
        }

        state.selectChat(group)

        #expect(state.selectedTimelineIsLoadingInitialPage)
        #expect(state.selectedMessages.isEmpty)
        #expect(state.messagesByChat["group"] == nil)

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "group-message", groupIdHex: "group", sender: account.accountIdHex,
                        plaintext: "Group history should not look empty while loading", recordedAt: 1_700_000_000)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )
        #expect(!state.selectedTimelineIsLoadingInitialPage)
        #expect(state.selectedMessages.map(\.id) == ["group-message"])
    }

    /// History loads from which messages are on screen: older when a visible message is near the
    /// window's first row, newer near its last, older first when both are due, and the top
    /// visible message is always the anchor reported to MarmotKit. Nothing loads mid-window.
    @Test func pageRequestFollowsTheVisibleMessages() {
        let window = (0..<100).map { "m\($0)" }
        func request(_ visible: [Int], before: Bool = true, after: Bool = true) -> TimelinePageRequest? {
            timelinePageRequest(
                visibleMessageIds: Set(visible.map { "m\($0)" }),
                messageIDs: window,
                hasMoreBefore: before,
                hasMoreAfter: after
            )
        }

        #expect(request([40, 41, 42]) == nil)
        #expect(request([5, 6, 7]) == TimelinePageRequest(direction: .older, visibleAnchorMessageId: "m5"))
        #expect(request([90, 91, 92]) == TimelinePageRequest(direction: .newer, visibleAnchorMessageId: "m90"))
        #expect(request([90, 91, 92], after: false) == nil)
        #expect(request([5, 6, 7], before: false) == nil)
        // A short window can be near both edges at once; older goes first.
        #expect(
            timelinePageRequest(
                visibleMessageIds: ["a", "b", "c"],
                messageIDs: ["a", "b", "c"],
                hasMoreBefore: true,
                hasMoreAfter: true
            ) == TimelinePageRequest(direction: .older, visibleAnchorMessageId: "a"))
        #expect(request([]) == nil)
    }

    @MainActor
    @Test func peerProfileRefreshGateRefreshesAnUnnameableSenderOncePerGateWindow() async throws {
        // Repeated requests covering the same unresolved peer must not put a relay round-trip on
        // every pass: `PeerProfileRefreshGate` dedupes in-flight work and backs off after a miss,
        // while a peer already nameable in the local directory costs no relay hop at all.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let bobId = "bob1234567890bob1234567890bob1234567890bob1234567890bob1"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles.insert(bobId)
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.requestPeerProfileRefresh([bobId, aliceId])
        await state.settlePeerProfileRefreshQueue()
        state.requestPeerProfileRefresh([bobId, aliceId])
        await state.settlePeerProfileRefreshQueue()

        // Bob has no published profile, so he is fetched once across repeated passes because the
        // gate dedupes and then backs off.
        #expect(runtime.refreshedProfileIds.filter { $0 == bobId }.count == 1)
        // Alice is already nameable from the local directory, so she costs no relay hop at all.
        #expect(!runtime.refreshedProfileIds.contains(aliceId))
    }

    @MainActor
    @Test func incompletePeerProfileLookupIsNotPinnedForTheSession() async throws {
        // Regression for #8: an incomplete first peer-profile lookup (relay has not propagated the
        // profile yet, or the lookup failed) must not be cached as a terminal answer. A later pass
        // that has the data available must re-resolve and pick up the real name.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles.insert(aliceId)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let firstPass = await state.resolvedPeerFFI(
            accountIdHex: aliceId,
            activeAccount: activeAccount,
            client: runtime
        )
        #expect(firstPass?.profileDisplayName == nil)
        #expect(state.peerProfileFFICache[aliceId]?.isComplete != true)

        // The profile becomes available; a subsequent lookup must re-resolve it.
        runtime.accountIdsMissingProfiles.remove(aliceId)
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Cooper",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let secondPass = await state.resolvedPeerFFI(
            accountIdHex: aliceId,
            activeAccount: activeAccount,
            client: runtime
        )
        #expect(secondPass?.profileDisplayName == "Alice Cooper")
    }

    @MainActor
    @Test func lateArrivingPeerMetadataRelabelsDirectChatRow() async throws {
        // When a peer's kind:0 lands after the chat list was hydrated, profile re-projection
        // re-titles the direct-chat sidebar row and updates its picture URL.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        // Blank roster name and no profile: the npub fallback is the only name available.
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "",
            otherProfile: UserProfileMetadataFfi(
                name: nil,
                displayName: nil,
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.accountIdsMissingProfiles.insert(aliceId)
        let clock = MutableClock(now: Date(timeIntervalSince1970: 2_000_000_000))
        let state = WorkspaceState(nowProvider: { clock.now }, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        _ = await state.cachedGroupMembers(groupIdHex: "direct-group", account: activeAccount, client: runtime)
        await state.settlePeerProfileRefreshQueue()

        // The relays were asked, which is what eventually makes the metadata available.
        #expect(runtime.refreshedProfileIds.contains(aliceId))

        // Alice's kind:0 lands. Advance past the gate's first backoff rung so the peer is
        // admitted again.
        runtime.accountIdsMissingProfiles.remove(aliceId)
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Cooper",
                about: nil,
                picture: "https://example.com/alice.png",
                nip05: nil,
                lud16: nil
            )
        )
        clock.now = clock.now.addingTimeInterval(PeerProfileRefreshGate.retryCooldown + 1)
        state.requestPeerProfileRefresh([aliceId])
        await state.settlePeerProfileRefreshQueue()
        await state.runPeerProfileReprojectionForTesting()

        // The sidebar row for the direct chat picks the peer up.
        #expect(state.activeChats.first?.title == "Alice Cooper")
        #expect(state.activeChats.first?.pictureURL == "https://example.com/alice.png")
    }

    /// A mention is baked into the bubble's attributed string when the window is projected, so
    /// nicknaming someone the open conversation mentions has to reach rows already on screen.
    /// Every earlier message has to change, including ones no live delta would ever revisit, and
    /// clearing the nickname has to give the published name back.
    @MainActor
    @Test func nicknamingAMentionedMemberRepaintsTheOpenTranscript() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let aliceNpub = "npub1alyce"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice Cooper",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Cooper",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let mentionTokens = MarkdownDocumentFfi(
            blocks: [
                .paragraph(inlines: [
                    .text(content: "ping "),
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: aliceNpub)),
                ])
            ],
            truncated: false
        )
        let baseTime: UInt64 = 1_700_000_000
        let records = (0..<3).map { index in
            timelineMessage(
                id: "message-\(index)",
                groupIdHex: "direct-group",
                sender: aliceId,
                plaintext: "ping @\(aliceNpub)",
                recordedAt: baseTime + UInt64(index),
                contentTokens: mentionTokens
            )
        }
        let nicknames = isolatedContactNicknameStore()
        defer { try? FileManager.default.removeItem(at: nicknames.directoryURL) }
        let state = WorkspaceState(contactNicknameStore: nicknames.store, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        _ = await state.cachedGroupMembers(groupIdHex: "direct-group", account: activeAccount, client: runtime)
        await state.applyTimelineWindow(
            TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime
        )

        func renderedMentions() -> [String] {
            (state.messagesByChat["direct-group"] ?? []).map { message in
                message.contentMarkdown?.inlineParagraph.map { String($0.characters) } ?? ""
            }
        }

        #expect(renderedMentions() == Array(repeating: "ping @Alice Cooper", count: 3))
        let projectedIds = (state.messagesByChat["direct-group"] ?? []).map(\.id)

        state.setContactNickname("Mum", forContactAccountIdHex: aliceId)

        #expect(renderedMentions() == Array(repeating: "ping @Mum", count: 3))
        // Relabeled, not reloaded: the same rows in the same order.
        #expect((state.messagesByChat["direct-group"] ?? []).map(\.id) == projectedIds)

        state.setContactNickname(nil, forContactAccountIdHex: aliceId)

        #expect(renderedMentions() == Array(repeating: "ping @Alice Cooper", count: 3))
    }

    /// The regression behind "I renamed a member, came back to the chat, and the old mentions still
    /// showed the old name; it only fixed itself after I navigated away and back".
    ///
    /// A rename must reach the mentions in a materialized window with no live timeline
    /// subscription to snapshot — the state between a listener teardown and its next subscribe,
    /// during a reconnect, or whenever the runtime has no window to hand back. The transcript is
    /// still on screen throughout, and re-selecting the conversation (which re-projects from
    /// scratch) is exactly the workaround this test forbids. It also has to be free of FFI: the
    /// rows are rewritten in place, not re-fetched.
    @MainActor
    @Test func nicknamingAMentionedGroupMemberRelabelsWithoutReplayingTheWindow() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let bobId = "bob1234567890bob1234567890bob1234567890bob1234567890bob1"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: account.accountIdHex))
        // Alice publishes the name the roster carries. Without it the fake answers a peer-profile
        // read with its default "Desktop Account" profile, and a profile read that lands before
        // the first assertion would outrank the roster name and relabel the mentions with it.
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice", displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil)
        )
        let mentionTokens = MarkdownDocumentFfi(
            blocks: [
                .paragraph(inlines: [
                    .text(content: "ping "),
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: "npub1alyce")),
                ])
            ],
            truncated: false
        )
        let baseTime: UInt64 = 1_700_000_000
        let records = (0..<3).map { index in
            timelineMessage(
                id: "message-\(index)",
                groupIdHex: "group",
                sender: bobId,
                plaintext: "ping @npub1alyce",
                recordedAt: baseTime + UInt64(index),
                contentTokens: mentionTokens
            )
        }
        let nicknames = isolatedContactNicknameStore()
        defer { try? FileManager.default.removeItem(at: nicknames.directoryURL) }
        let state = WorkspaceState(contactNicknameStore: nicknames.store, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        _ = await state.cachedGroupMembers(groupIdHex: "group", account: activeAccount, client: runtime)
        await state.applyTimelineWindow(
            TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )

        func renderedMentions() -> [String] {
            (state.messagesByChat["group"] ?? []).map { message in
                message.contentMarkdown?.inlineParagraph.map { String($0.characters) } ?? ""
            }
        }

        #expect(renderedMentions() == Array(repeating: "ping @Alice", count: 3))
        let projectedIds = (state.messagesByChat["group"] ?? []).map(\.id)

        runtime.clearSyncCallThreadRecords()
        runtime.clearTimelineMessageQueries()
        let buildsBefore = state.messageTimelineStores["group"]?.displayItemsBuildCount ?? 0

        state.setContactNickname("Mum", forContactAccountIdHex: aliceId)

        // Landed on the gesture, with no window fetched and no re-anchoring of the window.
        #expect(renderedMentions() == Array(repeating: "ping @Mum", count: 3))
        #expect((state.messagesByChat["group"] ?? []).map(\.id) == projectedIds)
        #expect(runtime.timelineMessageQueries.isEmpty)
        #expect(state.messageTimelineStores["group"]?.displayItemsBuildCount == buildsBefore + 1)

        // The mention keeps everything the projection gave it besides the label: it is still a
        // tappable `nostr:` reference to the same person, still un-underlined, still uncolored.
        let relabeled = try #require((state.messagesByChat["group"] ?? []).first?.contentMarkdown?.inlineParagraph)
        let mentionRun = relabeled.runs.first { $0.link != nil }
        #expect(mentionRun?.link == MarkdownLinkPolicy.nostrURL(for: "npub1alyce"))
        #expect(mentionRun?.underlineStyle == nil)
        #expect(mentionRun?.foregroundColor == nil)

        // Renaming somebody this conversation neither mentions nor lists must not touch a row.
        let buildsAfterRename = state.messageTimelineStores["group"]?.displayItemsBuildCount ?? 0
        state.setContactNickname("Carol", forContactAccountIdHex: String(repeating: "c0", count: 32))
        #expect(state.messageTimelineStores["group"]?.displayItemsBuildCount == buildsAfterRename)

        // Renaming the *sender* relabels their name above the bubble (`relabelTimelineSenders`)
        // and must leave the mention inside it alone.
        state.setContactNickname("Bobby", forContactAccountIdHex: bobId)
        #expect(renderedMentions() == Array(repeating: "ping @Mum", count: 3))
        #expect((state.messagesByChat["group"] ?? []).allSatisfy { $0.senderName == "Bobby" })

        // Clearing hands the label back to the name the member published.
        state.setContactNickname(nil, forContactAccountIdHex: aliceId)
        #expect(renderedMentions() == Array(repeating: "ping @Alice", count: 3))
    }

    /// The in-place relabel has to agree with what a full re-projection of the same window would
    /// produce, or the label would flip back on the next update. Renaming in place and then
    /// re-projecting the window must land on the same text.
    @MainActor
    @Test func mentionRelabelMatchesTheNextReprojectionOfTheWindow() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let bobId = "bob1234567890bob1234567890bob1234567890bob1234567890bob1"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: account.accountIdHex))
        let mentionTokens = MarkdownDocumentFfi(
            blocks: [
                .paragraph(inlines: [
                    .text(content: "ping "),
                    .nostrMention(entity: MarkdownNostrEntityFfi(hrp: .npub, bech32: "npub1alyce")),
                ])
            ],
            truncated: false
        )
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "message-0",
                    groupIdHex: "group",
                    sender: bobId,
                    plaintext: "ping @npub1alyce",
                    recordedAt: 1_700_000_000,
                    contentTokens: mentionTokens
                )
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )
        let nicknames = isolatedContactNicknameStore()
        defer { try? FileManager.default.removeItem(at: nicknames.directoryURL) }
        let state = WorkspaceState(contactNicknameStore: nicknames.store, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        _ = await state.cachedGroupMembers(groupIdHex: "group", account: activeAccount, client: runtime)
        await state.applyTimelineWindow(page, groupIdHex: "group", account: activeAccount, client: runtime)

        func renderedMention() -> String? {
            (state.messagesByChat["group"] ?? []).first?.contentMarkdown?.inlineParagraph
                .map { String($0.characters) }
        }

        state.setContactNickname("Mum", forContactAccountIdHex: aliceId)
        let afterRelabel = renderedMention()
        #expect(afterRelabel == "ping @Mum")

        await state.applyTimelineWindow(page, groupIdHex: "group", account: activeAccount, client: runtime)
        #expect(renderedMention() == afterRelabel)
    }

    @MainActor
    @Test func steadyStatePeerProfileRefreshMakesNoRequestsForResolvedPeers() async throws {
        // Projection paths call `requestPeerProfileRefresh` unconditionally, so the completeness
        // short-circuit is what keeps them affordable. With a peer already nameable in the cache,
        // repeated windows and refresh requests must admit nothing at all.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Cooper",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        _ = await state.resolvedPeerFFI(accountIdHex: aliceId, activeAccount: activeAccount, client: runtime)
        await state.settlePeerProfileRefreshQueue()

        let settledRequestCount = state.peerProfileRefreshRequestCount
        state.requestPeerProfileRefresh([aliceId])
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "message-000", groupIdHex: "direct-group", sender: aliceId, plaintext: "Message 0",
                        recordedAt: 1_700_000_000)
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: activeAccount,
            client: runtime,
            preparedReactions: [
                "message-000": PreparedMessageReactions(
                    reactions: [MessageReaction(emoji: "👍", count: 1, isOwn: false, senders: [aliceId])],
                    totalCount: 1,
                    omittedKinds: 0
                )
            ]
        )
        await state.settlePeerProfileRefreshQueue()

        #expect(state.peerProfileRefreshRequestCount == settledRequestCount)
        #expect(!runtime.refreshedProfileIds.contains(aliceId))
    }

    /// Prepared reactors are queued from `applyTimelineWindow` itself, while `reactionReactorDisplay`
    /// stays a pure read on the render path.
    @MainActor
    @Test func preparedWindowReactorProfilesAreRequestedFromTheWindowApply() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let reactorId = "carol1234567890carol1234567890carol1234567890carol1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.accountIdsMissingProfiles.insert(reactorId)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.settlePeerProfileRefreshQueue()
        #expect(!runtime.refreshedProfileIds.contains(reactorId))
        let accountItem = try #require(state.activeAccount)

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "message-000",
                        groupIdHex: "direct-group",
                        sender: aliceId,
                        plaintext: "Hello",
                        recordedAt: 1_700_000_000
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: accountItem,
            client: runtime,
            preparedSenderProfiles: [:],
            preparedReactions: [
                "message-000": PreparedMessageReactions(
                    reactions: [MessageReaction(emoji: "👍", count: 1, isOwn: false, senders: [reactorId])],
                    totalCount: 1,
                    omittedKinds: 0
                )
            ]
        )
        await state.settlePeerProfileRefreshQueue()

        #expect(runtime.refreshedProfileIds.contains(reactorId))
        #expect(state.messagesByChat["direct-group"]?.first?.reactions.first?.senders == [reactorId])

        // Rendering her row asks for nothing: no admission, no queue, no relay hop.
        let requestsBeforeRender = state.peerProfileRefreshRequestCount
        let reactor = state.reactionReactorDisplay(accountIdHex: reactorId)
        #expect(state.peerProfileRefreshRequestCount == requestsBeforeRender)
        #expect(state.queuedPeerProfileRefreshIds.isEmpty)
        #expect(reactor.accountIdHex == reactorId)
    }

    @MainActor
    @Test func peerProfileResolutionsWithinTheDebounceWindowCostOneReprojection() async throws {
        // A roster resolving one member at a time must repaint once, not once per member.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let baseline = state.peerProfileReprojectionCount
        state.schedulePeerProfileReprojection(ids: ["peer-a"])
        state.schedulePeerProfileReprojection(ids: ["peer-b"])
        state.schedulePeerProfileReprojection(ids: ["peer-c"])
        // Three bumps, one coalesced pass — and the generation still moves once per resolution
        // so view-level observers see each change.
        #expect(state.peerProfileGeneration >= 3)

        await state.runPeerProfileReprojectionForTesting()
        #expect(state.peerProfileReprojectionCount == baseline + 1)
        #expect(state.pendingPeerProfileReprojectionIds.isEmpty)
    }

    @MainActor
    @Test func clearingANicknameReArmsTheMetadataFetchTheCooldownWasHoldingOff() async throws {
        // Clearing a nickname hands the label back to whatever the peer published, so a missing
        // kind:0 starts mattering again at exactly that moment. The gate may be sitting on a
        // cooldown for this id — possibly the long one applied *because* it was nicknamed — and
        // without dropping that admission state the row keeps the npub until the cooldown ends.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: aliceId,
            otherDisplayName: "",
            otherProfile: UserProfileMetadataFfi(
                name: nil,
                displayName: nil,
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.accountIdsMissingProfiles.insert(aliceId)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        await state.settlePeerProfileRefreshQueue()

        state.setContactNickname("Ali", forContactAccountIdHex: aliceId)
        #expect(state.activeChats.first?.title == "Ali")

        // Alice publishes while the nickname is in place, and the gate is holding a cooldown
        // from the run that already failed for her.
        runtime.accountIdsMissingProfiles.remove(aliceId)
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Cooper",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let requestsBefore = state.peerProfileRefreshRequestCount
        state.setContactNickname(nil, forContactAccountIdHex: aliceId)
        #expect(state.peerProfileRefreshRequestCount > requestsBefore)

        await state.settlePeerProfileRefreshQueue()
        await state.runPeerProfileReprojectionForTesting()

        // The row lands on the published name rather than sitting on the fallback.
        #expect(state.activeChats.first?.title == "Alice Cooper")
    }

    @MainActor
    @Test func peerProfileRefreshFetchesFromSeedAndAccountNip65Relays() async throws {
        // Seed relays alone miss a peer who publishes only to their own NIP-65 write relays.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let bobId = "bob1234567890bob1234567890bob1234567890bob1234567890bob1"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installAccountNip65Relays(["wss://alice.relay.example"])
        runtime.accountIdsMissingProfiles.insert(bobId)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.requestPeerProfileRefresh([bobId])
        await state.settlePeerProfileRefreshQueue()

        let relays = runtime.lastProfileRefreshRelays
        #expect(relays.contains("wss://alice.relay.example"))
        #expect(MarmotClient.seedRelays.allSatisfy { relays.contains($0) })
        // Deduped: the seed relays also appear in the account's bootstrap list.
        #expect(relays.count == Set(relays).count)
    }

    @MainActor
    @Test func editingRelaysRebuildsThePeerProfileLookupUnion() async throws {
        // `peerProfileLookupRelays(for:)` memoizes the seed + NIP-65 union for the session, so
        // editing relays in Settings would otherwise keep searching the pre-edit set for peer
        // kind:0 until the next account switch.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let bobId = "bob1234567890bob1234567890bob1234567890bob1234567890bob1"
        let carolId = "caro1234567890caro1234567890caro1234567890caro1234567890caro"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installAccountNip65Relays(["wss://old.relay.example"])
        runtime.accountIdsMissingProfiles.insert(bobId)
        runtime.accountIdsMissingProfiles.insert(carolId)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.requestPeerProfileRefresh([bobId])
        await state.settlePeerProfileRefreshQueue()
        #expect(runtime.lastProfileRefreshRelays.contains("wss://old.relay.example"))

        // The account-scoped settings model edits the profile relay set and its app-shell
        // callback invalidates the legacy profile lookup cache during this staged migration.
        let relayModel = RelaySettingsViewModel(accountRef: "Desktop Account", runtime: runtime) {
            state.peerProfileLookupRelaysByAccountId[account.label] = nil
        }
        await relayModel.load()
        await relayModel.addRelay("wss://new.relay.example", roles: [.profile])
        await relayModel.setRole(.profile, isEnabled: false, forRelay: "wss://old.relay.example")

        state.requestPeerProfileRefresh([carolId])
        await state.settlePeerProfileRefreshQueue()

        let relays = runtime.lastProfileRefreshRelays
        #expect(relays.contains("wss://new.relay.example"))
        #expect(!relays.contains("wss://old.relay.example"))
        // The seed relays are still folded in, and the union is still deduped.
        #expect(MarmotClient.seedRelays.allSatisfy { relays.contains($0) })
        #expect(relays.count == Set(relays).count)
    }

    @MainActor
    @Test func anAbortedRefreshHandsBackItsGateSlotInsteadOfStrandingThePeer() async throws {
        // `tryStart` marks the id in flight, and the abort paths in `refreshPeerProfile` return
        // without recording an outcome. Leaving the slot held would make the gate refuse that
        // id for the life of the process — the peer's name could never resolve again.
        //
        // Reachable: `restoreOrSelectFirstAccount` and the preferred-account login path both
        // move `activeAccountId` without going through `resetActiveAccountUIState`, so they
        // never call `clearPeerProfileRefreshState` to sweep the slot on their way past.
        let first = AccountSummaryFfi(
            label: "First Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let second = AccountSummaryFfi(
            label: "Second Account",
            accountIdHex: "1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcd",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let bobId = "bob1234567890bob1234567890bob1234567890bob1234567890bob1"
        let runtime = FakeMarmotRuntime(accounts: [first, second])
        runtime.accountIdsMissingProfiles.insert(bobId)
        // Park the attempt inside the relay round-trip so the account can move underneath it.
        let refreshGate = AsyncFfiGate()
        refreshGate.isEnabled = true
        defer { refreshGate.release() }
        runtime.onRefreshProfile = { accountIdHex in
            if accountIdHex == bobId {
                await refreshGate.passIfArmed()
            }
        }
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let startingAccountId = try #require(state.activeAccountId)
        state.requestPeerProfileRefresh([bobId])
        try #require(await waitFor(attempts: 200) { refreshGate.didReach })
        #expect(state.peerProfileRefreshGate.inFlightCountForTesting == 1)

        // Exactly what `restoreOrSelectFirstAccount` does — move the active account without
        // going anywhere near `clearPeerProfileRefreshState`.
        let otherAccountId = try #require(state.accounts.first { $0.id != startingAccountId }?.id)
        state.activeAccountId = otherAccountId
        refreshGate.release()

        await state.settlePeerProfileRefreshQueue()

        // The aborted attempt handed its slot back rather than stranding the peer.
        #expect(state.peerProfileRefreshGate.inFlightCountForTesting == 0)

        // Proof that it is really usable again: with the account restored, the same peer is
        // admitted and actually fetched instead of being refused for the rest of the session.
        state.activeAccountId = startingAccountId
        runtime.clearRefreshedProfileIds()
        runtime.onRefreshProfile = nil
        state.requestPeerProfileRefresh([bobId])
        await state.settlePeerProfileRefreshQueue()

        #expect(runtime.refreshedProfileIds.contains(bobId))
    }

    @MainActor
    @Test func peerProfileRefreshStateIsDroppedOnAccountSwitch() async throws {
        // Admission cooldowns, the queue, and the relay-set cache are all scoped to the active
        // account's directory view, exactly like `peerProfileFFICache` (#8/#9).
        let first = AccountSummaryFfi(
            label: "First Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let second = AccountSummaryFfi(
            label: "Second Account",
            accountIdHex: "fedcba0987654321fedcba0987654321fedcba0987654321fedcba0987654321",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let bobId = "bob1234567890bob1234567890bob1234567890bob1234567890bob1"
        let runtime = FakeMarmotRuntime(accounts: [first, second])
        runtime.accountIdsMissingProfiles.insert(bobId)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.requestPeerProfileRefresh([bobId])
        #expect(!state.queuedPeerProfileRefreshIds.isEmpty || state.peerProfileRefreshTask != nil)

        guard let secondAccount = state.accounts.first(where: { $0.accountIdHex == second.accountIdHex }) else {
            Issue.record("second account missing")
            return
        }
        state.prepareForActiveAccountSwitch(to: secondAccount, preservingMessageCacheFor: nil)

        #expect(state.queuedPeerProfileRefreshIds.isEmpty)
        #expect(state.peerProfileRefreshTask == nil)
        #expect(state.peerProfileFFICache.isEmpty)
        // The cooldown from the previous account must not suppress the new account's first ask.
        var gate = state.peerProfileRefreshGate
        let admittedUnderNewAccount = gate.tryStart(bobId, now: Date(timeIntervalSince1970: 1_000))
        #expect(admittedUnderNewAccount)

        // The switch cancels any in-flight re-projection debounce. Releasing that slot on
        // cancellation is what keeps re-projection alive: a wedged slot would make the
        // `peerProfileReprojectionTask == nil` guard swallow every later resolution.
        state.schedulePeerProfileReprojection(ids: ["peer-after-switch"])
        #expect(state.peerProfileReprojectionTask != nil)
    }

    @MainActor
    @Test func completePeerProfileIsRefreshedAfterCacheTTLExpires() async throws {
        // Regression for #8: a complete peer-profile lookup is cached, but the cache is
        // not a permanent "seen" flag. Once the TTL elapses the profile is re-resolved so
        // a contact's later display-name change is picked up within the same session.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        // Drive the cache clock from the test so TTL expiry is deterministic.
        let clock = MutableClock(now: Date(timeIntervalSince1970: 2_000_000_000))
        let state = WorkspaceState(nowProvider: { clock.now }, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let initial = await state.resolvedPeerFFI(accountIdHex: aliceId, activeAccount: activeAccount, client: runtime)
        #expect(initial?.profileDisplayName == "Alice")

        // Alice renames herself. A lookup inside the TTL keeps the cached name.
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice Renamed",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        clock.now = clock.now.addingTimeInterval(60)
        let withinTTL = await state.resolvedPeerFFI(
            accountIdHex: aliceId, activeAccount: activeAccount, client: runtime)
        #expect(withinTTL?.profileDisplayName == "Alice")

        // Once the TTL elapses, the next lookup re-resolves and reflects the new name.
        clock.now = clock.now.addingTimeInterval(600)
        let afterTTL = await state.resolvedPeerFFI(
            accountIdHex: aliceId, activeAccount: activeAccount, client: runtime)
        #expect(afterTTL?.profileDisplayName == "Alice Renamed")
    }

    @MainActor
    @Test func freshlyResolvedPeerProfileIsStampedAfterTheFfiBatch() async throws {
        // Regression for #181: `resolvedPeerFFI` must stamp newly-resolved cache entries with a
        // timestamp sampled *after* the off-main FFI resolution, not before it, so a slow lookup
        // is not born already expired.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: aliceId,
            profile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )

        let clock = ConcurrentClock(now: Date(timeIntervalSince1970: 2_000_000_000))
        let slowBatchSeconds = WorkspaceState.peerProfileCacheTTL + 100
        let state = WorkspaceState(nowProvider: { clock.now }, clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        state.peerProfileFFICache.removeAll()
        runtime.onUserProfileLookup = { [clock] _ in
            clock.advance(by: slowBatchSeconds)
        }
        let resolved = await state.resolvedPeerFFI(accountIdHex: aliceId, activeAccount: activeAccount, client: runtime)
        #expect(resolved?.profileDisplayName == "Alice")

        let resolvedAt = try #require(state.peerProfileFFICache[aliceId]?.resolvedAt)
        #expect(resolvedAt.timeIntervalSince1970 >= 2_000_000_000 + slowBatchSeconds)

        runtime.onUserProfileLookup = nil
        let userProfileCallsAfterFirstResolve = runtime.userProfileCallCount
        let cached = await state.resolvedPeerFFI(accountIdHex: aliceId, activeAccount: activeAccount, client: runtime)
        #expect(cached?.profileDisplayName == "Alice")
        #expect(runtime.userProfileCallCount == userProfileCallsAfterFirstResolve)
    }

    @MainActor
    @Test func messageActionsDoNotRestartLiveSubscriptions() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let message = MessageItem(
            id: "parent",
            senderName: "Desktop Account",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: true
        )

        await state.bootstrap()
        let chatListSubscriptionCount = runtime.chatListSubscriptionCount

        await state.react(to: message, emoji: "👍")
        await state.deleteForEveryone(message)

        #expect(runtime.chatListSubscriptionCount == chatListSubscriptionCount)
    }

    @MainActor
    @Test func replyingToMessageSendsDraftAsReplyAndClearsReplyTarget() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.startReply(
            to: MessageItem(
                id: "parent",
                senderName: "Alice",
                body: "The launch plan is ready.",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false
            ))
        state.draftText = "Looks good to me."
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)

        #expect(
            runtime.repliedMessage
                == SentReply(
                    groupIdHex: "direct-group",
                    targetMessageId: "parent",
                    text: "Looks good to me."
                ))
        #expect(state.replyDraftContext == nil)
        #expect(state.draftText.isEmpty)
    }

    @MainActor
    @Test func editingMessageUsesComposerAndRestoresPreservedDraft() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let preservedReplyTarget = MessageItem(
            id: "reply-target",
            senderName: "Alice",
            body: "Keep this reply queued.",
            sentAt: Date(timeIntervalSince1970: 1_699_999_900),
            isOutgoing: false
        )
        state.startReply(to: preservedReplyTarget)
        state.draftText = "Preserved draft"
        let originalWireText = "Hi nostr:npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq0l5v8"
        state.startEditingMessage(
            MessageItem(
                id: "message-to-edit",
                senderName: "You",
                body: "Hi @Alex",
                wireBody: originalWireText,
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: true
            ))

        #expect(state.editingMessageContext?.targetMessageId == "message-to-edit")
        #expect(state.draftText == originalWireText)
        let originalChat = state.selection
        state.selection = nil
        #expect(state.editingMessageContext == nil)
        state.selection = originalChat
        #expect(state.editingMessageContext?.originalWireBody == originalWireText)
        #expect(state.draftText == originalWireText)
        #expect(state.replyDraftContext == nil)

        state.startEditingMessage(
            MessageItem(
                id: "replacement-edit",
                senderName: "You",
                body: "Do not replace the active edit",
                sentAt: Date(timeIntervalSince1970: 1_700_000_100),
                isOutgoing: true
            ))

        #expect(state.editingMessageContext?.targetMessageId == "message-to-edit")
        #expect(state.draftText == originalWireText)

        state.draftText = "Updated text"
        await state.sendDraft()

        #expect(
            runtime.editedMessage
                == EditedMessage(
                    groupIdHex: "direct-group",
                    targetMessageId: "message-to-edit",
                    content: "Updated text"
                ))
        #expect(state.editingMessageContext == nil)
        #expect(state.draftText == "Preserved draft")
        #expect(state.replyDraftContext?.targetMessageId == preservedReplyTarget.id)
    }

    @MainActor
    @Test func cancellingMessageEditRestoresPreservedReplyAndDraft() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let replyTarget = MessageItem(
            id: "reply-target",
            senderName: "Alice",
            body: "Reply later",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )
        state.startReply(to: replyTarget)
        state.draftText = "Unsent draft"
        state.startEditingMessage(
            MessageItem(
                id: "message-to-edit",
                senderName: "You",
                body: "Original text",
                sentAt: Date(timeIntervalSince1970: 1_700_000_100),
                isOutgoing: true
            ))

        state.cancelEditingMessage()

        #expect(state.editingMessageContext == nil)
        #expect(state.draftText == "Unsent draft")
        #expect(state.replyDraftContext?.targetMessageId == replyTarget.id)
    }

    /// Editing a caption sends only the new text, and a file staged for the next message neither
    /// goes out with the edit nor is lost to it.
    @MainActor
    @Test func editingAMediaCaptionSendsTheTextAndRestoresStagedAttachments() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)
        let staged = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("next message".utf8),
            dim: nil
        )
        state.appendPendingMediaAttachment(staged, for: draftKey)

        state.startEditingMessage(
            MessageItem(
                id: "photo-message",
                senderName: "You",
                body: "Old caption",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: true,
                mediaAttachments: [
                    MessageMediaAttachment(
                        id: "photo",
                        reference: MediaAttachmentReferenceFfi(
                            locators: [MediaLocatorFfi(kind: "blossom", value: "https://media.example/photo.png")],
                            ciphertextSha256: "ciphertext",
                            plaintextSha256: "plaintext",
                            nonceHex: "00",
                            fileName: "photo.png",
                            mediaType: "image/png",
                            version: .v1,
                            sourceEpoch: 1,
                            dim: nil,
                            thumbhash: nil
                        ))
                ]
            ))
        #expect(state.editingMessageContext?.targetMessageId == "photo-message")
        #expect(state.draftText == "Old caption")
        #expect(state.pendingMediaAttachments.isEmpty)

        state.draftText = "New caption"
        await state.sendDraft()

        #expect(
            runtime.editedMessage
                == EditedMessage(
                    groupIdHex: "direct-group", targetMessageId: "photo-message", content: "New caption"))
        #expect(state.editingMessageContext == nil)
        #expect(state.pendingMediaAttachments.map(\.id) == [staged.id])
    }

    @MainActor
    @Test func mediaSentWithAReplyOpenGoesOutAsThatReply() async throws {
        // MarmotKit 0.16.0 keeps a `send: true` upload's reply target, so the reply banner and
        // staged media no longer cancel each other (#399): whichever the user starts first, the
        // media goes out as the reply, tagged the way MDK's own replies are.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let attachment = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("hello media".utf8),
            dim: nil
        )
        let parent = MessageItem(
            id: "parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )

        await state.bootstrap()
        guard let draftKey = state.selectedComposerDraftKey else {
            Issue.record("Expected a composer draft key")
            return
        }

        state.startReply(to: parent)
        state.appendPendingMediaAttachment(attachment, for: draftKey)
        state.draftText = "Photo caption"

        #expect(state.replyDraftContext?.targetMessageId == "parent")
        #expect(state.pendingMediaAttachments.count == 1)

        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        #expect(runtime.replyToMessageCallCount == 0)
        #expect(runtime.sentMediaAttachments.last?.caption == "Photo caption")
        let sent = try #require(runtime.tokenizedMediaSubmissions.last { $0.request.send })
        #expect(sent.request.messageTags == [["e", "parent"], ["q", "parent"]])
        #expect(state.replyDraftContext == nil)
        #expect(state.pendingMediaAttachments.isEmpty)

        // The other order: media staged first, then a reply started, keeps both.
        state.appendPendingMediaAttachment(attachment, for: draftKey)
        state.startReply(to: parent)
        #expect(state.pendingMediaAttachments.count == 1)
        #expect(state.replyDraftContext?.targetMessageId == "parent")
    }

    /// Media sent with no reply open carries no reply tags.
    @MainActor
    @Test func mediaSentWithoutAReplyCarriesNoReplyTags() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let attachment = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("hello media".utf8),
            dim: nil
        )
        let parent = MessageItem(
            id: "parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )

        await state.bootstrap()
        guard let draftKey = state.selectedComposerDraftKey else {
            Issue.record("Expected a composer draft key")
            return
        }

        state.appendPendingMediaAttachment(attachment, for: draftKey)
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let sent = try #require(runtime.tokenizedMediaSubmissions.last { $0.request.send })
        #expect(sent.request.messageTags.isEmpty)
        _ = parent
    }

    /// A failed media reply retried later is still the reply it was.
    @MainActor
    @Test func retryingAFailedMediaReplyKeepsItsReplyTarget() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let attachment = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("hello media".utf8),
            dim: nil
        )
        let parent = MessageItem(
            id: "parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )

        await state.bootstrap()
        guard let draftKey = state.selectedComposerDraftKey else {
            Issue.record("Expected a composer draft key")
            return
        }

        runtime.sendMediaAttachmentsError = MarmotKitError.Publish(details: "relay down")
        state.startReply(to: parent)
        state.appendPendingMediaAttachment(attachment, for: draftKey)
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let failed = try #require(state.selectedPendingOutgoingMediaMessages.first)
        #expect(failed.state == .failed)
        #expect(failed.replyContext?.targetMessageId == "parent")

        runtime.sendMediaAttachmentsError = nil
        state.retryPendingOutgoingMediaMessage(failed.id)
        await Self.settlePendingOutgoingMediaSends(state)

        let sends = runtime.tokenizedMediaSubmissions.filter { $0.request.send }
        #expect(sends.count == 2)
        #expect(sends.allSatisfy { $0.request.messageTags == [["e", "parent"], ["q", "parent"]] })
        #expect(sends.map(\.clientToken) == [failed.clientToken, failed.clientToken])
    }

    @MainActor
    @Test func messageActionsPublishReactionAndDelete() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let message = MessageItem(
            id: "parent",
            senderName: "Desktop Account",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: true
        )

        await state.bootstrap()
        await state.react(to: message, emoji: "👍")
        await state.deleteForEveryone(message)

        #expect(
            runtime.reactedMessage
                == SentReaction(
                    groupIdHex: "direct-group",
                    targetMessageId: "parent",
                    emoji: "👍"
                ))
        #expect(
            runtime.deletedMessage
                == DeletedMessage(
                    groupIdHex: "direct-group",
                    targetMessageId: "parent"
                ))
    }

    @MainActor
    @Test func mediaAttachmentEnablesSendAndUploadsWithCaption() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let attachmentURL = directory.appendingPathComponent("notes.txt")
        try Data("hello media".utf8).write(to: attachmentURL)

        await state.bootstrap()
        await state.addMediaAttachments(from: [attachmentURL])
        state.draftText = "Project notes"

        #expect(state.pendingMediaAttachments.count == 1)
        // Staging keeps the attachment locally without uploading to Blossom; Send performs the
        // single atomic upload-and-admit call.
        #expect(state.canSend)
        #expect(runtime.uploadMediaCallCount == 0)

        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.uploadMediaCallCount == 1)
        #expect(runtime.uploadedMedia?.groupIdHex == "direct-group")
        #expect(runtime.uploadedMedia?.request.send == true)
        #expect(runtime.uploadedMedia?.request.caption == "Project notes")
        #expect(runtime.uploadedMedia?.request.attachments.first?.fileName == "notes.txt")
        #expect(runtime.uploadedMedia?.request.attachments.first?.mediaType == "text/plain")
        #expect(runtime.uploadedMedia?.request.attachments.first?.plaintext == Data("hello media".utf8))
        #expect(runtime.sendTextCallCount == 0)
        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        #expect(runtime.sentMediaAttachments.last?.groupIdHex == "direct-group")
        #expect(runtime.sentMediaAttachments.last?.caption == "Project notes")
        #expect(runtime.sentMediaAttachments.last?.fileNames == ["notes.txt"])
        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(state.draftText.isEmpty)
    }

    /// A finished recording as `finishVoiceRecording()` stages it.
    private func recordedVoiceMessage(fileName: String = "voice-note.m4a") -> PendingMediaAttachment {
        PendingMediaAttachment(
            fileName: fileName,
            mediaType: "audio/mp4",
            data: Data("recorded audio".utf8),
            dim: nil,
            durationSeconds: 4,
            waveformSamples: [0.2, 0.7, 0.4],
            isVoiceMessage: true
        )
    }

    @MainActor
    @Test func stagedRecordingTakesTheComposerOverInsteadOfJoiningTheMediaStrip() async throws {
        // A recording is a whole message, not an attachment: it stands alone in the composer, and
        // nothing else can be staged next to it until it is sent or discarded.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let photo = PendingMediaAttachment(
            fileName: "photo.png",
            mediaType: "image/png",
            data: Data("photo".utf8),
            dim: "10x10"
        )
        state.appendPendingMediaAttachment(photo, for: draftKey)
        #expect(state.stagedVoiceMessage == nil)

        // With a photo staged the mic is off — recording would have to discard it.
        #expect(!state.canRecordVoiceMessage)
        #expect(await state.startVoiceRecording() == .sentAlone)
        #expect(!state.isRecordingVoiceMessage)

        let recording = recordedVoiceMessage()
        state.appendPendingMediaAttachment(recording, for: draftKey)

        #expect(state.stagedVoiceMessage?.id == recording.id)
        #expect(state.pendingMediaAttachments.map(\.id) == [recording.id])

        // Every other staging path is refused while the recording is staged.
        #expect(!state.canBeginMediaAttachmentSelection())
        #expect(state.pendingMediaAttachments.map(\.id) == [recording.id])
    }

    @MainActor
    @Test func recordingIsRefusedWhileTheComposerHoldsText() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        #expect(state.canRecordVoiceMessage)

        state.draftText = "half-written message"
        #expect(!state.canRecordVoiceMessage)

        let notice = await state.startVoiceRecording()

        // The typed text survives: the recording never started rather than replacing it.
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecorder == nil)
        #expect(state.draftText == "half-written message")
        #expect(notice == .sentAlone)
    }

    @MainActor
    @Test func stagedRecordingSendsAsAudioOnly() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(recordedVoiceMessage(), for: draftKey)
        #expect(state.canSend)

        await state.sendDraft()
        // The composer is free the moment Send is pressed; the publish finishes behind it.
        #expect(state.stagedVoiceMessage == nil)
        #expect(state.pendingMediaAttachments.isEmpty)
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        #expect(runtime.sentMediaAttachments.last?.fileNames == ["voice-note.m4a"])
        #expect(runtime.sentMediaAttachments.last?.caption == nil)
    }

    @MainActor
    @Test func sendingScrollsTheTranscriptToTheLiveEdgeFromThePressItself() async throws {
        // The transcript jumps to the bottom off this generation rather than off the message the
        // send produces. A recording is the case that needs it: its pending bubble is appended
        // below the timeline window, so nothing about `messageIDs` moves when Send is pressed, and
        // a send made while the user was reading history stayed off the bottom edge until the
        // publish landed seconds later.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)
        let beforeAnySend = state.outgoingSendScrollGeneration

        // An empty composer sends nothing, so it must not move the transcript either.
        await state.sendDraft()
        #expect(state.outgoingSendScrollGeneration == beforeAnySend)

        state.appendPendingMediaAttachment(recordedVoiceMessage(), for: draftKey)
        await state.sendDraft()
        let afterRecording = state.outgoingSendScrollGeneration
        #expect(afterRecording == beforeAnySend &+ 1)
        await Self.settlePendingOutgoingMediaSends(state)
        #expect(runtime.sendMediaAttachmentsCallCount == 1)

        state.draftText = "and one typed after it"
        await state.sendDraft()
        #expect(state.outgoingSendScrollGeneration == afterRecording &+ 1)
        await Self.settleOutgoingTextSends(state)
        #expect(runtime.publishedTexts.map(\.text) == ["and one typed after it"])
    }

    @MainActor
    @Test func editingAMessageLeavesTheTranscriptWhereItIs() async throws {
        // An edit rewrites a row in place — possibly one well up in the history the user is
        // reading — so it is the one composer send that must not scroll to the live edge.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let beforeEdit = state.outgoingSendScrollGeneration

        state.startEditingMessage(
            MessageItem(
                id: "message-to-edit",
                senderName: "You",
                body: "Original text",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: true
            ))
        state.draftText = "Updated text"
        await state.sendDraft()

        #expect(runtime.editedMessage?.targetMessageId == "message-to-edit")
        #expect(state.outgoingSendScrollGeneration == beforeEdit)
    }

    @MainActor
    @Test func recordingSentBeforeItsUploadLandsFreesTheComposerToRecordAgain() async throws {
        // Where "a recording is a whole message" meets the hybrid send: the recording keeps
        // uploading from its own bubble, and because the composer empties on the press, the user
        // can start the next recording immediately instead of waiting for Blossom.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        await runtime.uploadReleaseGate.hold("voice-note.m4a")
        state.appendPendingMediaAttachment(recordedVoiceMessage(), for: draftKey)
        #expect(state.canSend)

        await state.sendDraft()

        // Composer handed back straight away — including the "record from an empty composer"
        // gate, which the in-flight message no longer occupies.
        #expect(state.stagedVoiceMessage == nil)
        #expect(state.canRecordVoiceMessage)
        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        let pending = try #require(state.selectedPendingOutgoingMediaMessages.first)
        #expect(pending.state == .uploading)
        #expect(pending.attachments.first?.isVoiceMessage == true)
        // Audio goes out on its own, so the bubble carries no caption to render either.
        #expect(pending.caption.isEmpty)

        await runtime.uploadReleaseGate.release("voice-note.m4a")
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        #expect(runtime.sentMediaAttachments.last?.fileNames == ["voice-note.m4a"])
        #expect(runtime.sentMediaAttachments.last?.caption == nil)
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.publishing])
    }

    @MainActor
    @Test func pendingBubbleGivesWayTheMomentItsPublishedRowLands() async throws {
        // The core commits an own send locally *inside* `sendMediaAttachments`, so the real row can
        // reach the transcript through the timeline subscription while the relay round-trip is
        // still in flight. The pending bubble is only dropped once that call returns, so for the
        // length of the publish the same voice note rendered twice — one loading bubble stacked
        // under the real one. The projected client token retires exactly the placeholder that row
        // became, without guessing from attachment bytes.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let recording = recordedVoiceMessage()
        state.appendPendingMediaAttachment(recording, for: draftKey)

        // Arm the gate only now, so it holds the publish rather than the upload.
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }
        let pending = try #require(state.selectedPendingOutgoingMediaMessages.first)
        #expect(pending.state == .uploading)
        let publishedReference = try #require(runtime.sentMediaAttachments.last?.attachments.first)

        // Matching content is not matching identity. A different token must leave this send's
        // optimistic row alone even if every attachment byte is identical.
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "different-send",
                        clientToken: "some-other-send",
                        direction: "outbound",
                        groupIdHex: "group",
                        sender: account.accountIdHex,
                        plaintext: "",
                        recordedAt: 1_699_999_999,
                        media: [publishedReference]
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.clientToken) == [pending.clientToken])

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "published-voice",
                        clientToken: pending.clientToken,
                        direction: "outbound",
                        groupIdHex: "group",
                        sender: account.accountIdHex,
                        plaintext: "",
                        recordedAt: 1_700_000_000,
                        media: [publishedReference]
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )

        // One bubble, not two: the real row is on screen and the loading one is already gone, even
        // though the publish has not returned yet.
        #expect(state.selectedMessages.map(\.id) == ["published-voice"])
        #expect(state.selectedPendingOutgoingMediaMessages.isEmpty)
        #expect(state.pendingOutgoingMediaMessagesByConversation[draftKey] == nil)

        runtime.releaseMessageActionGate()
        await Self.settlePendingOutgoingMediaSends(state)
        #expect(state.pendingOutgoingMediaMessagesByConversation.isEmpty)
    }

    @MainActor
    @Test func timelineWindowRetiresMatchingPendingOutgoingMediaAndTextBubbles() async throws {
        // Conversation window snapshots must retire matching optimistic bubbles in the same pass
        // that installs the projected rows, so the UI never shows both at once.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let draftKey = try #require(state.selectedComposerDraftKey)

        let attachment = PendingMediaAttachment(
            fileName: "photo.png",
            mediaType: "image/png",
            data: Data("photo".utf8),
            dim: "20x20"
        )
        let pendingMedia = PendingOutgoingMediaMessage(attachments: [attachment], caption: "")
        let unrelatedMedia = PendingOutgoingMediaMessage(attachments: [attachment], caption: "other")
        let pendingText = PendingOutgoingTextMessage(text: "hello")
        state.pendingOutgoingMediaMessagesByConversation[draftKey] = [pendingMedia, unrelatedMedia]
        state.pendingOutgoingTextMessagesByConversation[draftKey] = [pendingText]

        let mediaRef = MediaAttachmentReferenceFfi(
            locators: [MediaLocatorFfi(kind: "blossom", value: "https://example.com/photo")],
            ciphertextSha256: "cipher-photo",
            plaintextSha256: attachment.plaintextSHA256,
            nonceHex: "000000000000000000000001",
            fileName: "photo.png",
            mediaType: "image/png",
            version: .v1,
            sourceEpoch: 1,
            dim: "20x20",
            thumbhash: nil
        )
        let projectedMedia = timelineMessage(
            id: "projected-media",
            clientToken: pendingMedia.clientToken,
            direction: "outbound",
            groupIdHex: "group",
            sender: account.accountIdHex,
            plaintext: "",
            recordedAt: 1_700_000_001,
            media: [mediaRef]
        )
        let projectedText = timelineMessage(
            id: "projected-text",
            clientToken: pendingText.clientToken,
            direction: "outbound",
            groupIdHex: "group",
            sender: account.accountIdHex,
            plaintext: "hello",
            recordedAt: 1_700_000_002
        )

        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [projectedMedia, projectedText],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )

        #expect(state.selectedMessages.map(\.id) == ["projected-media", "projected-text"])
        #expect(state.selectedPendingOutgoingTextMessages.isEmpty)
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.id) == [unrelatedMedia.id])
        let projectedMessage = try #require(state.selectedMessages.first { $0.id == "projected-media" })
        let projectedAttachment = try #require(projectedMessage.mediaAttachments.first)
        if case .loaded = state.mediaDownloadStateStore(
            for: projectedMessage,
            attachment: projectedAttachment
        ).state {
            // Primed synchronously from the pending bubble before removal.
        } else {
            Issue.record("Expected projected media attachment to be primed on the first frame")
        }
    }

    @MainActor
    @Test func admittedOutgoingSendsRetireWhenConversationIsNotSelectedOrLeftBeforeSnapshot() async throws {
        // Switching away mid-upload or after durable admission leaves no visible transcript to
        // flash; keeping an admitted placeholder parked makes it linger as a ghost bubble if the
        // chat later reopens away from the tail.
        let account = desktopAccount()
        let secondaryAccount = AccountSummaryFfi(
            label: "Second Account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account, secondaryAccount])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let secondAccountItem = try #require(state.accounts.first { $0.id == secondaryAccount.label })
        let chatA = try #require(state.activeChats.first { $0.id == "group" })
        let chatB = try #require(state.activeChats.first { $0.id == "direct-group" })
        state.selectChat(chatA)
        let chatAKey = try #require(state.selectedComposerDraftKey)

        // Case 1: User switches away while the upload is still in flight; durable admission
        // finishes off-screen and retires the placeholder immediately.
        await runtime.uploadReleaseGate.hold("photo.png")
        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "photo.png",
                mediaType: "image/png",
                data: Data("photo".utf8),
                dim: "20x20"
            ),
            for: chatAKey
        )
        await state.sendDraft()
        #expect(state.pendingOutgoingMediaMessagesByConversation[chatAKey]?.map(\.state) == [.uploading])

        state.selectChat(chatB)
        // Still uploading, so switching away must not discard it prematurely.
        #expect(state.pendingOutgoingMediaMessagesByConversation[chatAKey]?.map(\.state) == [.uploading])

        await runtime.uploadReleaseGate.release("photo.png")
        await Self.settlePendingOutgoingMediaSends(state)
        #expect(state.pendingOutgoingMediaMessagesByConversation[chatAKey] == nil)

        // Case 2: Already admitted (`.publishing`) while waiting on the selected chat's snapshot;
        // switching away retires it, while a `.failed` bubble survives so the user can still retry.
        state.selectChat(chatA)
        let publishing = PendingOutgoingMediaMessage(
            attachments: [
                PendingMediaAttachment(
                    fileName: "sent.png",
                    mediaType: "image/png",
                    data: Data("sent".utf8),
                    dim: "10x10"
                )
            ],
            caption: "",
            state: .publishing
        )
        let failed = PendingOutgoingMediaMessage(
            attachments: [
                PendingMediaAttachment(
                    fileName: "failed.png",
                    mediaType: "image/png",
                    data: Data("failed".utf8),
                    dim: "10x10"
                )
            ],
            caption: "",
            state: .failed
        )
        state.pendingOutgoingMediaMessagesByConversation[chatAKey] = [publishing, failed]

        state.selectChat(chatB)
        #expect(state.pendingOutgoingMediaMessagesByConversation[chatAKey]?.map(\.id) == [failed.id])

        // Case 3: Text sends follow the same rule — in-flight sends survive switching away and
        // retire on off-screen admission, and already-admitted text sends retire when leaving.
        state.selectChat(chatA)
        runtime.messageActionGateEnabled = true
        state.draftText = "in-flight text"
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }
        state.selectChat(chatB)
        #expect(state.pendingOutgoingTextMessagesByConversation[chatAKey]?.map(\.text) == ["in-flight text"])
        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)
        #expect(state.pendingOutgoingTextMessagesByConversation[chatAKey] == nil)

        state.selectChat(chatA)
        state.draftText = "admitted text"
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)
        #expect(state.pendingOutgoingTextMessagesByConversation[chatAKey]?.map(\.state) == [.admitted])
        state.selectChat(chatB)
        #expect(state.pendingOutgoingTextMessagesByConversation[chatAKey] == nil)

        // Case 4: Switching accounts retires admitted placeholders for the departed conversation
        // through `leaveActiveConversation()`, even when both accounts share a group id.
        state.selectChat(chatA)
        state.pendingOutgoingMediaMessagesByConversation[chatAKey] = [publishing]
        state.draftText = "admitted before account switch"
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)
        #expect(state.pendingOutgoingTextMessagesByConversation[chatAKey]?.map(\.state) == [.admitted])
        state.selectAccount(secondAccountItem)
        #expect(state.pendingOutgoingMediaMessagesByConversation[chatAKey] == nil)
        #expect(state.pendingOutgoingTextMessagesByConversation[chatAKey] == nil)
    }

    @MainActor
    @Test func aPublishedOwnMediaRowRendersItsImageOnTheFirstFrame() async throws {
        // The bubble the send hands over already shows the picked image, so the row that replaces it
        // must show it too — immediately. Seeding only the encrypted disk cache was not enough: that
        // read is asynchronous (open the container, decrypt, verify the digest), so the published row
        // came up on a spinner and the sender watched their own photo blink from loaded back to
        // loading as the placeholder gave way to the real row.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let photo = PendingMediaAttachment(
            fileName: "photo.png",
            mediaType: "image/png",
            data: Data("photo bytes".utf8),
            dim: "120x80"
        )
        state.appendPendingMediaAttachment(photo, for: draftKey)

        // Arm the gate only now, so it holds the publish rather than the upload.
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }
        let pending = try #require(state.selectedPendingOutgoingMediaMessages.first)

        // The row the core commits locally inside the publish carries the reference the send just
        // published, which is what the held plaintext is keyed by.
        let publishedReference = try #require(runtime.sentMediaAttachments.last?.attachments.first)
        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "published-photo",
                        clientToken: pending.clientToken,
                        direction: "outbound",
                        groupIdHex: "group",
                        sender: account.accountIdHex,
                        plaintext: "",
                        recordedAt: 1_700_000_000,
                        media: [publishedReference]
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )

        let row = try #require(state.selectedMessages.first)
        let attachment = try #require(row.mediaAttachments.first)
        let downloadState = state.mediaDownloadStateStore(for: row, attachment: attachment)
        guard case .loaded(let download) = downloadState.state else {
            Issue.record("own send's published row must start loaded, not \(downloadState.state)")
            return
        }
        #expect(download.data == photo.data)
        #expect(download.fileName == "photo.png")
        // Nothing left to fetch: the bytes never went round-trip, so no spinner and no download.
        #expect(!downloadState.shouldStartAutomaticDownload)

        runtime.releaseMessageActionGate()
        await Self.settlePendingOutgoingMediaSends(state)

        // The plaintext is the outgoing message's own, so retiring the send lets it go — and the row
        // keeps rendering from the payload it was already handed.
        #expect(state.pendingOutgoingMediaMessagesByConversation.isEmpty)
        guard case .loaded = downloadState.state else {
            Issue.record("retiring the send must not walk its published row back to loading")
            return
        }
    }

    @MainActor
    @Test func aStagedAttachmentCarriesTheDigestItsPublishedReferenceIsKeyedBy() async throws {
        // What lets a published row find the plaintext the send is still holding: the digest the
        // composer stamped on the staged attachment is the same `plaintextSha256` the core puts in the
        // reference it publishes. Nothing else ties the two together, and a divergence would not fail
        // anywhere else — it would quietly put the spinner back.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let photo = PendingMediaAttachment(
            fileName: "photo.png",
            mediaType: "image/png",
            data: Data("photo bytes".utf8),
            dim: "120x80"
        )
        state.appendPendingMediaAttachment(photo, for: draftKey)
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let publishedReference = try #require(runtime.sentMediaAttachments.last?.attachments.first)
        #expect(photo.plaintextSHA256 == publishedReference.plaintextSha256.lowercased())
        // And it is the digest the disk cache verifies a plaintext it read back against.
        #expect(photo.plaintextSHA256 == MessageMediaDiskCacheKey.plaintextDigest(for: photo.data))
    }

    @MainActor
    @Test func thePlaceholderIsRetiredOnlyOnceTheWindowThatReplacesItIsBack() async throws {
        // The placeholder used to be dropped before the post-send re-window, which on the path where
        // no projection delta has arrived yet left a frame with neither row in it: the bubble the
        // user was looking at disappeared and the published one had not been windowed. Retiring it
        // after the window comes back means something is always on screen for the message.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "photo.png",
                mediaType: "image/png",
                data: Data("photo bytes".utf8),
                dim: "120x80"
            ),
            for: draftKey
        )
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }
        let pending = try #require(state.selectedPendingOutgoingMediaMessages.first)

        let publishedReference = try #require(runtime.sentMediaAttachments.last?.attachments.first)
        let publishedPage = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "published-photo",
                    clientToken: pending.clientToken,
                    direction: "outbound",
                    groupIdHex: "group",
                    sender: account.accountIdHex,
                    plaintext: "",
                    recordedAt: 1_700_000_000,
                    media: [publishedReference]
                )
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        runtime.releaseMessageActionGate()
        await Self.settlePendingOutgoingMediaSends(state)

        // Durable local admission moved the placeholder to `.publishing`, and it stays on screen
        // until the conversation projection delivers the published row with its client token.
        #expect(!state.selectedMessages.contains { $0.id == "published-photo" })
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.publishing])

        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(publishedPage, groupIdHex: "group", account: activeAccount, client: runtime)

        #expect(state.selectedMessages.map(\.id) == ["published-photo"])
        #expect(state.selectedPendingOutgoingMediaMessages.isEmpty)
        #expect(state.pendingOutgoingMediaMessagesByConversation.isEmpty)
    }

    @MainActor
    @Test func pendingBubbleStaysUpWhileADifferentAudioIsPublished() async throws {
        // The suppression is keyed on the blob the message actually uploaded. A neighbouring audio
        // row in the same transcript must not retire a bubble whose own publish is still climbing.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(recordedVoiceMessage(), for: draftKey)
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }

        let activeAccount = try #require(state.activeAccount)
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "someone-elses-voice",
                        groupIdHex: "group",
                        sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                        plaintext: "",
                        recordedAt: 1_700_000_000,
                        media: [
                            mediaAttachmentReference(
                                mediaType: "audio/mp4",
                                fileName: "other.m4a",
                                plaintextSha256: hexSHA256(Data("someone else".utf8))
                            )
                        ]
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "group",
            account: activeAccount,
            client: runtime
        )

        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.uploading])

        runtime.releaseMessageActionGate()
        await Self.settlePendingOutgoingMediaSends(state)
    }

    @Test func onlyAnAudioOnlyMessageCarriesItsLoadingStateInsideTheRow() {
        // The inline spinner lives in the well the play button lands in, which only exists on an
        // audio row. A message that also carries tiles or a document row has no such well, so it
        // keeps the centered overlay — and a message that had both would show one Send press two
        // loading indicators.
        let voice = PendingMediaAttachment(
            fileName: "voice-note.m4a",
            mediaType: "audio/mp4",
            data: Data("recorded audio".utf8),
            dim: nil,
            durationSeconds: 4,
            waveformSamples: [0.2, 0.7, 0.4],
            isVoiceMessage: true
        )
        let photo = PendingMediaAttachment(
            fileName: "photo.png",
            mediaType: "image/png",
            data: Data("png".utf8),
            dim: "120x80"
        )

        #expect(
            PendingOutgoingMediaMessage(attachments: [voice], caption: "")
                .inlineLoadingAudioAttachment == voice
        )
        #expect(
            PendingOutgoingMediaMessage(attachments: [voice, photo], caption: "")
                .inlineLoadingAudioAttachment == nil
        )
        #expect(
            PendingOutgoingMediaMessage(attachments: [photo], caption: "")
                .inlineLoadingAudioAttachment == nil
        )
    }

    @MainActor
    @Test func discardingAStagedRecordingClearsTheComposerWithoutUploading() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let recording = recordedVoiceMessage()
        state.appendPendingMediaAttachment(recording, for: draftKey)

        state.discardStagedVoiceMessage()

        #expect(state.stagedVoiceMessage == nil)
        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(!state.canSend)
        #expect(runtime.uploadMediaCallCount == 0)

        await state.sendDraft()
        #expect(runtime.sendMediaAttachmentsCallCount == 0)
    }

    @MainActor
    @Test func aRecordingStagedUnderAReplyIsSentAsThatReply() async throws {
        // A reply banner is not draft content, so it never blocks the mic. Since MarmotKit 0.16.0
        // a media send carries its reply target, so the recording keeps the banner and goes out as
        // the reply, like any other attachment.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.startReply(
            to: MessageItem(
                id: "parent",
                senderName: "Alice",
                body: "How did the launch go?",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false
            ))
        #expect(state.replyDraftContext?.targetMessageId == "parent")
        #expect(state.canRecordVoiceMessage)

        state.appendPendingMediaAttachment(recordedVoiceMessage(), for: draftKey)

        #expect(state.stagedVoiceMessage != nil)
        #expect(state.replyDraftContext?.targetMessageId == "parent")

        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.replyToMessageCallCount == 0)
        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        #expect(runtime.sentMediaAttachments.last?.fileNames == ["voice-note.m4a"])
        let sent = try #require(runtime.tokenizedMediaSubmissions.last { $0.request.send })
        #expect(sent.request.messageTags == [["e", "parent"], ["q", "parent"]])
    }

    @MainActor
    @Test func failedPublishParksTheMessageAsAFailedBubbleThatCanBeRetried() async throws {
        // A failed publish no longer rewinds the composer: the message has left it, so the failure
        // belongs to the bubble the user is looking at, complete with its own retry.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let attachment = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("hello media".utf8),
            dim: nil
        )
        state.appendPendingMediaAttachment(attachment, for: draftKey)

        state.draftText = "Project notes"
        runtime.sendMediaAttachmentsError = FakeMarmotRuntimeError.mediaUploadFailed
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        // The composer stays empty — the attachments and caption are held by the failed bubble.
        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(state.draftText.isEmpty)
        let failed = try #require(state.selectedPendingOutgoingMediaMessages.first)
        let clientToken = failed.clientToken
        #expect(failed.state == .failed)
        #expect(failed.attachments == [attachment])
        #expect(failed.caption == "Project notes")

        runtime.sendMediaAttachmentsError = nil
        let size = CGSize(width: 480, height: 180)
        let row = PendingOutgoingMessageBubble(
            message: failed, timestampReferenceDate: failed.createdAt, timestampLocale: Locale(identifier: "en")
        )
        .environment(state)
        .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
        state.selectedTimelineMessageIds = ["another-message"]
        let host = HostedViewWindow(row, size: size)
        defer { host.close() }
        let selecting = try #require(await host.settleDrawing { DrawnText.contains("Project notes", in: $0) })
        #expect(DrawnText.contains("Not delivered", in: selecting))
        #expect(!DrawnText.contains("Retry", in: selecting))
        state.selectedTimelineMessageIds.removeAll()
        let footer = try #require(await host.settleDrawing { DrawnText.contains("Retry", in: $0) })
        #expect(DrawnText.contains("Not delivered", in: footer))
        // The footer ends with Retry, just inside the bubble's trailing inset.
        host.click(at: CGPoint(x: size.width - 24, y: size.height - 7))
        await Self.settlePendingOutgoingMediaSends(state)

        // One upload on the failed send, one on the retry — no wasted stage-time pre-upload.
        #expect(runtime.uploadMediaCallCount == 2)
        #expect(runtime.sendMediaAttachmentsCallCount == 2)
        #expect(runtime.tokenizedMediaSubmissions.map(\.clientToken) == [clientToken, clientToken])
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.publishing])
    }

    @MainActor
    @Test func stagingAndSendingMultipleImagesUploadsEachImageOnce() async throws {
        // Staging must not pre-upload inline attachments with `send: false` when Send performs the
        // authoritative `uploadMediaWithClientToken(send: true)` upload itself; otherwise every
        // image is uploaded to Blossom twice with fresh nonces.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        for fileName in ["first.jpg", "second.jpg"] {
            state.appendPendingMediaAttachment(
                PendingMediaAttachment(
                    fileName: fileName,
                    mediaType: "image/jpeg",
                    data: Data(fileName.utf8),
                    dim: "100x100"
                ),
                for: draftKey
            )
        }
        await Task.yield()

        #expect(runtime.uploadMediaCallCount == 0)
        #expect(runtime.uploadedMediaRequests.isEmpty)

        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.uploadMediaCallCount == 1)
        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        #expect(runtime.sentMediaAttachments.last?.fileNames == ["first.jpg", "second.jpg"])
    }

    @MainActor
    @Test func retryingAnInFlightMediaSendIsSingleFlight() async throws {
        // A rapid double-click on Retry must not start a second concurrent upload for the same
        // pending message: MDK uploads to Blossom with fresh nonces before checking `client_token`.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let attachment = PendingMediaAttachment(
            fileName: "photo.png",
            mediaType: "image/png",
            data: Data("photo".utf8),
            dim: "40x40"
        )
        state.appendPendingMediaAttachment(attachment, for: draftKey)

        runtime.sendMediaAttachmentsError = FakeMarmotRuntimeError.mediaUploadFailed
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let failed = try #require(state.selectedPendingOutgoingMediaMessages.first)
        #expect(failed.state == .failed)

        runtime.sendMediaAttachmentsError = nil
        await runtime.uploadReleaseGate.hold("photo.png")
        state.retryPendingOutgoingMediaMessage(failed.id)
        // Second press before the UI hides Retry (or from the overflow menu) must be ignored.
        state.retryPendingOutgoingMediaMessage(failed.id)

        await Self.waitUntil { runtime.sendMediaAttachmentsCallCount >= 2 }
        await runtime.uploadReleaseGate.release("photo.png")
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.sendMediaAttachmentsCallCount == 2)
        #expect(runtime.uploadMediaCallCount == 2)
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.publishing])
    }

    @MainActor
    @Test func failedOutgoingMediaBubbleOffersRetryAndRemoveInItsOverflowMenu() async throws {
        // The staged-media bubble used to carry its recovery as a link row under itself and had no
        // ⋯ control at all, so it was the one failed row in the transcript whose actions lived
        // somewhere other than the overflow menu every other row uses.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "notes.txt",
                mediaType: "text/plain",
                data: Data("hello media".utf8),
                dim: nil
            ),
            for: draftKey
        )

        runtime.sendMediaAttachmentsError = FakeMarmotRuntimeError.mediaUploadFailed
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let failed = try #require(state.selectedPendingOutgoingMediaMessages.first)
        let actions = MessageRowAction.all(for: failed, workspace: state)
        #expect(actions.map(\.kind) == [.retry, .delete])
        // "Remove", not "Delete": nothing has been committed anywhere yet.
        #expect(actions.map(\.title) == [L10n.string("Retry"), L10n.string("Remove")])
        #expect(actions.last?.role == .destructive)

        runtime.sendMediaAttachmentsError = nil
        try #require(actions.first { $0.kind == .retry }).run()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.sendMediaAttachmentsCallCount == 2)
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.publishing])
    }

    @MainActor
    @Test func outgoingMediaBubbleOverflowMenuIsEmptyWhileTheSendIsStillGoingOut() async throws {
        // Nothing to retry and nothing to remove until it has failed: the core has no cancellation
        // story for a publish in flight, so both actions would be a lie.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let sending = PendingOutgoingMediaMessage(
            attachments: [
                PendingMediaAttachment(
                    fileName: "notes.txt",
                    mediaType: "text/plain",
                    data: Data("hello media".utf8),
                    dim: nil
                )
            ],
            caption: "",
            state: .uploading
        )

        #expect(MessageRowAction.all(for: sending, workspace: state).isEmpty)
    }

    @MainActor
    @Test func failedOutgoingMediaBubbleRoutesRemoveThroughTheOverflowMenu() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "notes.txt",
                mediaType: "text/plain",
                data: Data("hello media".utf8),
                dim: nil
            ),
            for: draftKey
        )

        runtime.sendMediaAttachmentsError = FakeMarmotRuntimeError.mediaUploadFailed
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let failed = try #require(state.selectedPendingOutgoingMediaMessages.first)
        var dismissed = false
        let actions = MessageRowAction.all(for: failed, workspace: state) { dismissed = true }
        try #require(actions.first { $0.kind == .delete }).run()

        #expect(dismissed)
        #expect(state.selectedPendingOutgoingMediaMessages.isEmpty)
        #expect(state.pendingOutgoingMediaMessagesByConversation.isEmpty)
    }

    @Test func failedOutgoingMediaBubbleCarriesRetryAndTheSharedMenu() throws {
        // Source contract: a failed staged send answers like a committed failed row — Retry alone on
        // hover, and Retry and Remove in the right-click menu built from the shared actions.
        let source = try SourceContract.source(of: .pendingOutgoingMessage)

        #expect(source.contains("MessageInlineActionIcon(systemName: \"arrow.clockwise\""))
        #expect(
            source.contains("MessageOverflowMenu(actions: MessageRowAction.all(for: message, workspace: workspace))"))
        // Remove belongs in the menu with the other destructive actions, never as a control of its
        // own on the bubble.
        #expect(!source.contains("discardPendingOutgoingMediaMessage"))
    }

    @MainActor
    @Test func rowMenuOffersForwardUntilAnOutgoingMessageMissesItsDeliveryDeadline() {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        let sentAt = Date(timeIntervalSince1970: 1_000)
        let pending = MessageItem(
            id: "outgoing", groupIdHex: "group", sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex, senderName: "Me", body: "A message in flight",
            sentAt: sentAt, isOutgoing: true
        )

        let deadline = sentAt.addingTimeInterval(MessageItem.pendingDeliveryGrace)
        let before = MessageRowAction.all(for: pending, workspace: state, now: deadline.addingTimeInterval(-1))
        let after = MessageRowAction.all(for: pending, workspace: state, now: deadline.addingTimeInterval(1))

        #expect(before.contains { $0.kind == .forward })
        #expect(!after.contains { $0.kind == .forward })
    }

    @MainActor
    @Test func invalidatedRowGetsTheSameOverflowMenuAsALiveOne() async throws {
        // An invalidated row used to have no ⋯ at all — `supportsChatActions` refused everything,
        // so a bubble wearing a failure marker offered nothing, not even Delete. It now carries the
        // whole menu. Retry is earned only by a real publish failure: a convergence-invalidated
        // row went out and wears the yellow warning, and the core's retry cannot revive it.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        func message(id: String, invalidationStatus: String?) -> MessageItem {
            MessageItem(
                id: id,
                groupIdHex: "group",
                sourceMessageIdHex: "source-\(id)",
                senderAccountIdHex: account.accountIdHex,
                senderName: "Desktop Account",
                body: "Meet at seven",
                sentAt: .now,
                invalidationStatus: invalidationStatus,
                isOutgoing: true
            )
        }

        let unpublished = message(id: "unpublished", invalidationStatus: "local_publish_failed")
        let invalidated = message(id: "invalidated", invalidationStatus: "LosingBranch")
        let live = message(id: "live", invalidationStatus: nil)
        let liveKinds = MessageRowAction.all(for: live, workspace: state).map(\.kind)

        #expect(unpublished.supportsChatActions)
        #expect(unpublished.canRetryDelivery(at: .now))
        // Nobody received it, so it keeps only what still works: Copy Text and its delete. No
        // Retry either — the core's convergence retry cannot revive a `local_publish_failed` row.
        #expect(!unpublished.offersDeliveryRetry(at: .now))
        #expect(MessageRowAction.all(for: unpublished, workspace: state).map(\.kind) == [.copy, .delete])

        #expect(invalidated.supportsChatActions)
        #expect(!invalidated.canRetryDelivery(at: .now))
        #expect(MessageRowAction.all(for: invalidated, workspace: state).map(\.kind) == liveKinds)

        // The destructive action is a real one, not a local-only consolation.
        #expect(state.messageDeletionCapability(unpublished).canDeleteForEveryone)
        #expect(state.messageDeletionCapability(invalidated).canDeleteForEveryone)
    }

    @MainActor
    @Test func unconfirmedRowRetryCallsGroupConvergence() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        // Still pending past the grace window: the one failed row the core can re-drive.
        let unconfirmed = MessageItem(
            id: "unconfirmed",
            groupIdHex: "group",
            sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "Meet at seven",
            sentAt: .now.addingTimeInterval(-(MessageItem.pendingDeliveryGrace + 1)),
            isOutgoing: true
        )

        let actions = MessageRowAction.all(
            for: unconfirmed, workspace: state,
            retryDelivery: { Task { await state.retryDelivery(of: unconfirmed) } })
        // Retry leads, then only what works on a message nobody received.
        #expect(actions.first?.kind == .retry)
        #expect(actions.contains { $0.kind == .copy })
        #expect(!actions.contains { [.forward, .edit, .info, .select].contains($0.kind) })
        let retry = try #require(actions.first { $0.kind == .retry })
        retry.run()
        await Self.waitUntil { runtime.retryGroupConvergenceCallCount == 1 }

        #expect(runtime.retryGroupConvergenceCallCount == 1)

        // An *incoming* invalidated row is nobody's send to re-drive.
        let incoming = MessageItem(
            id: "incoming-invalidated",
            groupIdHex: "group",
            sourceMessageIdHex: "source-incoming",
            senderAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890alic",
            senderName: "Alice",
            body: "Bring the keys",
            sentAt: .now,
            invalidationStatus: "LosingBranch",
            isOutgoing: false
        )
        #expect(!incoming.canRetryDelivery(at: .now))
        #expect(
            !MessageRowAction.all(for: incoming, workspace: state, retryDelivery: {}).contains { $0.kind == .retry })
    }

    @MainActor
    @Test func deletingASelectionDiscardsFailedSendsAndDeletesTheRest() async throws {
        // A failed send in a multi-select is discarded like the row menu's Remove; publishing a
        // delete for everyone would tell the group about a message nobody received.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        state.selectChat(chat)
        func own(_ id: String, invalidationStatus: String?) -> MessageItem {
            MessageItem(
                id: id, groupIdHex: "group", sourceMessageIdHex: nil, senderAccountIdHex: account.accountIdHex,
                senderName: "Desktop Account", body: id, sentAt: .now, invalidationStatus: invalidationStatus,
                isOutgoing: true)
        }
        state.messageTimelineStores["group"] = .loaded(with: [
            own("failed", invalidationStatus: "local_publish_failed"), own("delivered", invalidationStatus: nil),
        ])
        state.selectedTimelineMessageIds = ["failed", "delivered"]
        #expect(state.selectedTimelineMessagesForAction.count == 2)
        var discarded: [String] = []

        await state.deleteSelectedMessages(scope: .forEveryone) { discarded.append($0.id) }

        #expect(discarded == ["failed"])
        #expect(runtime.deletedMessage == DeletedMessage(groupIdHex: "group", targetMessageId: "delivered"))
    }

    @MainActor
    @Test func deleteForMeLeavesNoHideForAnAccountRemovedDuringTheDiscard() async throws {
        // Delete From This Device hides after awaiting the selection's failed-send discards. An account
        // removed in that time has had its hidden sets purged; the resumed hide must not write
        // them back, or the messages stay hidden if the same account is added again.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-hidden-removed-account-\(UUID().uuidString)", isDirectory: true)
        let hiddenMessageStore = HiddenMessageFileStore(directoryURL: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = WorkspaceState(hiddenMessageStore: hiddenMessageStore, clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        state.selectChat(chat)
        let removed = try #require(state.activeAccount)
        func own(_ id: String, invalidationStatus: String?) -> MessageItem {
            MessageItem(
                id: id, groupIdHex: "group", sourceMessageIdHex: nil, senderAccountIdHex: account.accountIdHex,
                senderName: "Desktop Account", body: id, sentAt: .now, invalidationStatus: invalidationStatus,
                isOutgoing: true)
        }
        state.messageTimelineStores["group"] = .loaded(with: [
            own("failed", invalidationStatus: "local_publish_failed"), own("delivered", invalidationStatus: nil),
        ])
        state.selectedTimelineMessageIds = ["failed", "delivered"]

        await state.deleteSelectedMessages(scope: .forMe) { _ in
            _ = await state.removeAccount(removed)
        }

        #expect(!state.accounts.contains { $0.id == removed.id })
        #expect(state.hiddenMessageIds(accountId: removed.id, groupIdHex: "group").isEmpty)
        #expect(try hiddenMessageStore.loadAll().keys.allSatisfy { $0.accountId != removed.id })
    }

    @MainActor
    @Test func switchingChatsEndsMessageSelection() {
        // The selection is per conversation; carrying it into another chat would leave the
        // toolbar acting on ids that are not in the transcript on screen.
        let state = WorkspaceState.preview()
        #expect(state.selectedChat?.id == ChatItem.samples[0].id)
        state.selectedTimelineMessageIds = ["design-parent"]
        #expect(state.isTimelineSelectionMode)

        state.selectChat(ChatItem.samples[1])

        #expect(!state.isTimelineSelectionMode)
    }

    @MainActor
    @Test func openingSettingsEndsMessageSelectionForGood() {
        // Settings unmounts the conversation, so the view's own chat-change reset never runs; the
        // selection must not be waiting for the user when they come back.
        let state = WorkspaceState.preview()
        let design = ChatItem.samples[0]
        state.selectedTimelineMessageIds = ["design-parent"]

        state.showSettings()
        #expect(!state.isTimelineSelectionMode)

        state.selectChat(design)
        #expect(state.selectedChat?.id == design.id)
        #expect(!state.isTimelineSelectionMode)
    }

    @MainActor
    @Test func switchingAccountsEndsMessageSelection() {
        let state = WorkspaceState.preview()
        state.selectedTimelineMessageIds = ["design-parent"]

        state.selectAccount(AccountItem.samples[1])
        #expect(state.activeAccountId == AccountItem.samples[1].id)
        #expect(!state.isTimelineSelectionMode)

        state.selectAccount(AccountItem.samples[0])
        #expect(!state.isTimelineSelectionMode)
    }

    @MainActor
    @Test func leavingTheConversationEndsMessageSelectionEvenWhenTheChatIdStays() {
        // Two of the user's accounts can share a group id, so an account switch can land on the
        // same `selection`; the conversation teardown ends the selection regardless.
        let state = WorkspaceState.preview()
        let selection = state.selection
        state.selectedTimelineMessageIds = ["design-parent"]

        state.leaveActiveConversation()

        #expect(state.selection == selection)
        #expect(!state.isTimelineSelectionMode)
    }

    @MainActor
    @Test func assigningSelectionDirectlyEndsMessageSelection() {
        // Landing on a created or existing chat (New Chat), the initial chat pick and account exit
        // assign `selection` without `leaveActiveConversation()`; the selection still ends.
        let state = WorkspaceState.preview()
        state.selectedTimelineMessageIds = ["design-parent"]

        state.selection = .chat(ChatItem.samples[1].id)

        #expect(!state.isTimelineSelectionMode)
    }

    @MainActor
    @Test func reselectingTheOpenChatEndsMessageSelection() throws {
        // Decided on purpose: re-selecting the chat on screen lands on its plain transcript, the
        // way it already closes the profile and details panes.
        let state = WorkspaceState.preview()
        let open = try #require(state.selectedChat)
        state.selectedTimelineMessageIds = ["design-parent"]

        state.selectChat(open)

        #expect(state.selectedChat?.id == open.id)
        #expect(!state.isTimelineSelectionMode)
    }

    @MainActor
    @Test func aFailedSendOffersRemoveInsteadOfDelete() async throws {
        // Nobody received a failed send, so the menu discards it here rather than publishing a
        // delete for everyone about a message the group never had.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let failed = MessageItem(
            id: "unpublished", groupIdHex: "group", sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex, senderName: "Desktop Account", body: "Meet at seven",
            sentAt: .now, invalidationStatus: "local_publish_failed", isOutgoing: true)
        var discarded = false

        let actions = MessageRowAction.all(for: failed, workspace: state, discardFailedSend: { discarded = true })
        let remove = try #require(actions.first { $0.kind == .delete })
        #expect(remove.title == L10n.string("Remove"))
        remove.run()

        #expect(discarded)
        #expect(state.messagePendingDeletion == nil)
        // A delivered row keeps Delete and its confirmation, closure or not.
        let delivered = MessageItem(
            id: "delivered", groupIdHex: "group", sourceMessageIdHex: "source",
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account", body: "Meet at seven", sentAt: .now, invalidationStatus: nil,
            isOutgoing: true)
        let deliveredDelete = try #require(
            MessageRowAction.all(for: delivered, workspace: state, discardFailedSend: {}).first { $0.kind == .delete })
        #expect(deliveredDelete.title == L10n.string("Delete…"))
    }

    @MainActor
    @Test func retryPutsTheRowBackToSendingInsteadOfHangingAProgressLineUnderIt() async throws {
        // A retry is a send going out again, so the row wears what a first attempt wears: the clock
        // in the bubble's own footer. It used to keep the failure marker and grow a "Retrying…"
        // line underneath instead, which is the one piece of the failure story rendered outside the
        // bubble. The recovery row rides on the same marker, so it stands down with it.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let sentAt = Date.now.addingTimeInterval(-(MessageItem.pendingDeliveryGrace + 1))
        let failed = MessageItem(
            id: "failed",
            groupIdHex: "group",
            sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "Say something while I work",
            sentAt: sentAt,
            isOutgoing: true
        )
        let delivered = MessageItem(
            id: "delivered",
            groupIdHex: "group",
            sourceMessageIdHex: "source-event",
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "This one landed",
            sentAt: sentAt,
            isOutgoing: true
        )

        #expect(state.deliveryIndicator(for: failed, at: .now) == .failed)

        runtime.messageActionGateEnabled = true
        let retry = Task { await state.retryDelivery(of: failed) }
        await Self.waitUntil { runtime.didReachMessageActionGate }

        #expect(state.deliveryIndicator(for: failed, at: .now) == .sending)
        // Group-scoped, like the core call it wraps: a second failed row in the same chat is being
        // carried by this same retry and goes back to "Sending" with it.
        let sibling = MessageItem(
            id: "sibling",
            groupIdHex: "group",
            sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "Me too",
            sentAt: sentAt,
            isOutgoing: true
        )
        #expect(state.deliveryIndicator(for: sibling, at: .now) == .sending)
        // A row that was never failed is untouched — the retry does not repaint the whole chat.
        #expect(state.deliveryIndicator(for: delivered, at: .now) == .delivered)

        runtime.releaseMessageActionGate()
        await retry.value

        // The row is still unconfirmed once the window closes, so the failure marker comes back
        // with its recovery row rather than the bubble being left on a clock forever.
        #expect(state.deliveryIndicator(for: failed, at: .now) == .failed)
    }

    @MainActor
    @Test func retriedOutgoingMediaBubbleStillOffersItsOverflowMenuAfterFailingAgain() async throws {
        // The reported shape of the bug: the ⋯ was missing on a message that had already been
        // retried, not only on one that had just failed. A retry walks the bubble back through
        // `.uploading`, so the menu has to come back with the failure rather than being a
        // first-failure-only affordance.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "notes.txt",
                mediaType: "text/plain",
                data: Data("hello media".utf8),
                dim: nil
            ),
            for: draftKey
        )

        runtime.sendMediaAttachmentsError = FakeMarmotRuntimeError.mediaUploadFailed
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let failed = try #require(state.selectedPendingOutgoingMediaMessages.first)
        let clientToken = failed.clientToken

        // Two failed retries, not one: the menu must survive every trip through `.uploading`, not
        // just the first.
        for _ in 0..<2 {
            let retry = try #require(
                MessageRowAction.all(for: failed, workspace: state).first { $0.kind == .retry }
            )
            retry.run()
            await Self.settlePendingOutgoingMediaSends(state)

            let retried = try #require(state.selectedPendingOutgoingMediaMessages.first)
            #expect(retried.state == .failed)
            #expect(MessageRowAction.all(for: retried, workspace: state).map(\.kind) == [.retry, .delete])
        }

        #expect(runtime.sendMediaAttachmentsCallCount == 3)
        #expect(Set(runtime.tokenizedMediaSubmissions.map(\.clientToken)) == Set([clientToken]))
    }

    @MainActor
    @Test func failedOutgoingMediaMessageCanBeDiscarded() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "notes.txt",
                mediaType: "text/plain",
                data: Data("hello media".utf8),
                dim: nil
            ),
            for: draftKey
        )

        runtime.sendMediaAttachmentsError = FakeMarmotRuntimeError.mediaUploadFailed
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let failed = try #require(state.selectedPendingOutgoingMediaMessages.first)
        state.discardPendingOutgoingMediaMessage(failed.id)

        #expect(state.selectedPendingOutgoingMediaMessages.isEmpty)
        #expect(state.pendingOutgoingMediaMessagesByConversation.isEmpty)
    }

    @MainActor
    @Test func composerEmptiesBeforeThePublishReturns() async throws {
        // Send hands the message off and returns, so the thumbnails must not sit in the composer
        // for the length of the relay round-trip looking like nothing happened.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "notes.txt",
                mediaType: "text/plain",
                data: Data("hello media".utf8),
                dim: nil
            ),
            for: draftKey
        )
        state.draftText = "Project notes"

        // Arm the gate only now: staging would otherwise block on it too.
        runtime.messageActionGateEnabled = true
        await state.sendDraft()

        // The composer is already empty and Send is usable again, with the publish still gated.
        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(state.draftText.isEmpty)
        #expect(!state.isSending)
        await Self.waitUntil { runtime.didReachMessageActionGate }
        #expect(runtime.sendMediaAttachmentsCallCount == 1)
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.uploading])

        runtime.releaseMessageActionGate()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(state.draftText.isEmpty)
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.publishing])
    }

    @MainActor
    @Test func textComposerEmptiesBeforeThePublishReturns() async throws {
        // A plain text send must empty the composer on hand-off, exactly like the media path.
        // Holding the text for the length of the relay round-trip left it sitting in the input
        // beside the bubble it had already become — the same content visible twice.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        state.draftText = "Project notes"
        runtime.messageActionGateEnabled = true
        await state.sendDraft()

        // Send returned with the publish still gated: the input is empty and the button is back.
        #expect(state.draftText.isEmpty)
        #expect(!state.isSending)
        await Self.waitUntil { runtime.didReachMessageActionGate }

        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)

        #expect(runtime.sentText == SentText(groupIdHex: "group", text: "Project notes"))
        #expect(state.draftText.isEmpty)
    }

    @MainActor
    @Test func replyComposerEmptiesBeforeThePublishReturns() async throws {
        // Same hand-off for the reply path: the quoted-reply bar goes with the text.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        state.replyDraftContext = MessageReplyContext(
            targetMessageId: "parent",
            senderName: "Alice",
            body: "The launch plan is ready."
        )
        state.draftText = "Looks good to me."
        runtime.messageActionGateEnabled = true
        await state.sendDraft()

        #expect(state.draftText.isEmpty)
        #expect(state.replyDraftContext == nil)
        #expect(!state.isSending)
        await Self.waitUntil { runtime.didReachMessageActionGate }

        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)

        #expect(
            runtime.repliedMessage
                == SentReply(groupIdHex: "group", targetMessageId: "parent", text: "Looks good to me.")
        )
        #expect(state.draftText.isEmpty)
    }

    @MainActor
    @Test func sendStaysAvailableWhileTheTextMessageIsStillPublishing() async throws {
        // Send must not sit in its loading state for the length of the relay round-trip. Once the
        // message has left the composer it is a bubble carrying its own delivery state, so the
        // button comes back and the user can write and send the next message behind it — the same
        // hybrid media already gets (#710). Repro: hold the publish at the FFI gate and use the
        // composer normally behind it.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        state.draftText = "first message"
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }

        // The first message has not published yet, and the composer is already usable again.
        #expect(runtime.publishedTexts.isEmpty)
        #expect(!state.isSending)
        #expect(state.canRecordVoiceMessage)

        state.draftText = "second message"
        #expect(state.canSend)
        await state.sendDraft()
        #expect(state.draftText.isEmpty)
        #expect(!state.isSending)

        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)

        // Both went out, and in the order Send was pressed — the second waits on the first rather
        // than overtaking it through the gate.
        #expect(runtime.sendTextCallCount == 2)
        #expect(runtime.publishedTexts.map(\.text) == ["first message", "second message"])
    }

    @MainActor
    @Test func failedTextSendKeepsTheMessageInAFailedBubble() async throws {
        // Emptying on hand-off must not cost the user their text when the publish fails. The text
        // stays in the transcript as a failed row that owns its retry — not back in the composer,
        // which is a slot the next message may already have taken.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        // Details, not a bare group: `canonicalizeMentions` bails on an empty roster, so with only
        // `installGroup` the mention below would be inert and the text would reach the row exactly
        // as typed — passing for the wrong reason.
        let details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        let alice = try #require(details.members.first { $0.npub == "npub1alyce" })
        // This peer has a roster name but no published profile.
        runtime.accountIdsMissingProfiles.insert(alice.memberIdHex)
        runtime.installGroupDetails(details)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        state.ensureMentionRosterLoaded()
        let didWarmRoster = await waitFor { !state.mentionRoster().isEmpty }
        #expect(didWarmRoster)

        state.replyDraftContext = MessageReplyContext(
            targetMessageId: "parent",
            senderName: "Alice",
            body: "The launch plan is ready."
        )
        state.draftText = "@Alice ping"
        state.composerMentionSelections = [
            ComposerMentionSelection(
                range: NSRange(location: 0, length: 6),
                displayText: "@Alice",
                npub: "npub1alyce"
            )
        ]
        runtime.replyToMessageError = NSError(
            domain: "test.reply",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "relay unreachable"]
        )
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)

        let failed = try #require(state.selectedPendingOutgoingTextMessages.first)
        #expect(failed.state == .failed)
        // The wire form, not what was typed: the bubble reads npubs back as names through
        // `MentionDisplayResolver`, which only works because this is what the row carries.
        #expect(failed.text == "@npub1alyce ping")
        // Carried so the retry re-sends it as the reply it was, not as a loose message.
        #expect(failed.replyContext?.targetMessageId == "parent")
        #expect(state.lastError == "relay unreachable")
        // The composer stays free: the failure has a home of its own now, so nothing is pushed back
        // into an input the user may already be typing their next message into.
        #expect(state.draftText.isEmpty)
        #expect(state.composerMentionSelections.isEmpty)
        #expect(state.replyDraftContext == nil)

        // Retry re-publishes that same row rather than minting a second one, and re-publishes the
        // canonicalized text — the composer that could have re-derived it is already empty.
        runtime.replyToMessageError = nil
        let size = CGSize(width: 480, height: 180)
        let row = PendingOutgoingTextBubble(
            message: failed, timestampReferenceDate: failed.createdAt, timestampLocale: Locale(identifier: "en")
        )
        .environment(state)
        .frame(width: size.width, height: size.height, alignment: .bottomTrailing)
        let host = HostedViewWindow(row, size: size)
        defer { host.close() }
        let drawing = try #require(await host.settleDrawing { DrawnText.contains("Retry", in: $0) })
        #expect(DrawnText.contains("Alice", in: drawing))
        #expect(!DrawnText.contains("npub1alyce", in: drawing))
        #expect(DrawnText.contains("Not delivered", in: drawing))
        // The footer ends with Retry, just inside the bubble's trailing inset.
        host.click(at: CGPoint(x: size.width - 24, y: size.height - 7))
        await Self.settlePendingOutgoingTextSends(state)
        #expect(state.selectedPendingOutgoingTextMessages.first?.state == .admitted)
        #expect(state.selectedPendingOutgoingTextMessages.first?.clientToken == failed.clientToken)
        #expect(runtime.repliedMessage?.text == "@npub1alyce ping")
    }

    @MainActor
    @Test func retryingAFailedTextSendTwiceInOneTurnPublishesOnce() async throws {
        // Both presses land in a single main-actor turn, which is the whole point: the row only
        // left `.failed` inside the publishing task, a hop later, so a second press read the same
        // failed row and started a second round-trip. Cancelling the first task did not stop it
        // either — nothing on that path consults the flag until after the send has gone out.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        runtime.sendTextError = NSError(
            domain: "test.send",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "relay unreachable"]
        )
        state.draftText = "ping"
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)

        let failed = try #require(state.selectedPendingOutgoingTextMessages.first)
        #expect(failed.state == .failed)
        #expect(runtime.sendTextCallCount == 1)

        runtime.sendTextError = nil
        state.retryPendingOutgoingTextMessage(failed.id)
        state.retryPendingOutgoingTextMessage(failed.id)
        // Read before any suspension point, so this is the synchronous transition itself and not
        // the task's: leaving `.failed` here is what makes the guard a single-flight lock.
        #expect(state.selectedPendingOutgoingTextMessages.first?.state == .publishing)

        await Self.settlePendingOutgoingTextSends(state)
        // The failed attempt plus one retry. Counted at the top of the fake's `sendText`, ahead of
        // its own error, so a second retry that got as far as the core would be visible here.
        #expect(runtime.sendTextCallCount == 2)
        #expect(state.selectedPendingOutgoingTextMessages.first?.state == .admitted)
        #expect(state.selectedPendingOutgoingTextMessages.first?.clientToken == failed.clientToken)
    }

    @MainActor
    @Test func retryingATextSendAfterRefusedNewMembersMintsANewClientTokenAndPreservesRejectedToken() async throws {
        let account = desktopAccount()
        let group = messageGroup()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(group)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        runtime.sendTextError = MarmotKitError.Publish(details: "new members joined")
        runtime.localSendStatusFallback = .refusedNewMembers
        state.draftText = "hello updated group"
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)

        let refused = try #require(state.selectedPendingOutgoingTextMessages.first)
        let firstToken = refused.clientToken
        #expect(refused.state == .failed)
        #expect(refused.needsFreshClientTokenOnRetry)
        #expect(runtime.sentTextClientTokens == [firstToken])

        // Retrying after `.refusedNewMembers` must mint a fresh client token because MDK treats the
        // refused token as final. If that retry then fails with `.rejected`, the new token stays
        // pinned so a subsequent retry does not create a duplicate semantic send.
        runtime.localSendStatusFallback = .rejected
        state.retryPendingOutgoingTextMessage(refused.id)
        let afterFirstRetry = try #require(state.selectedPendingOutgoingTextMessages.first)
        let secondToken = afterFirstRetry.clientToken
        #expect(afterFirstRetry.id == refused.id)
        #expect(secondToken != firstToken)
        #expect(!afterFirstRetry.needsFreshClientTokenOnRetry)
        #expect(afterFirstRetry.state == .publishing)

        await Self.settlePendingOutgoingTextSends(state)
        let rejected = try #require(state.selectedPendingOutgoingTextMessages.first)
        #expect(rejected.state == .failed)
        #expect(!rejected.needsFreshClientTokenOnRetry)
        #expect(rejected.clientToken == secondToken)

        runtime.sendTextError = nil
        runtime.localSendStatusFallback = nil
        state.retryPendingOutgoingTextMessage(rejected.id)
        await Self.settlePendingOutgoingTextSends(state)

        #expect(runtime.sentTextClientTokens == [firstToken, secondToken, secondToken])
        let admitted = try #require(state.selectedPendingOutgoingTextMessages.first)
        #expect(admitted.state == .admitted)
        #expect(admitted.clientToken == secondToken)
    }

    @MainActor
    @Test func interruptedTextSendAlreadyAdmittedDoesNotFailOrRotateClientToken() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        runtime.sendTextError = MarmotKitError.Publish(details: "interrupted await")
        runtime.localSendStatusFallback = .queued(messageIdHex: "admitted-1")
        state.draftText = "already queued"
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)

        let pending = try #require(state.selectedPendingOutgoingTextMessages.first)
        #expect(pending.state == .admitted)
        #expect(!pending.needsFreshClientTokenOnRetry)
        #expect(runtime.sentTextClientTokens == [pending.clientToken])
        // Retrying an admitted row is a no-op and never sends a duplicate.
        state.retryPendingOutgoingTextMessage(pending.id)
        await Self.settlePendingOutgoingTextSends(state)
        #expect(runtime.sentTextClientTokens == [pending.clientToken])
    }

    @MainActor
    @Test func retryingAMediaSendAfterRefusedNewMembersMintsANewClientTokenOnceAndPreservesRejectedToken() async throws
    {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        let attachment = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("hello media".utf8),
            dim: nil
        )
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        runtime.sendMediaAttachmentsError = MarmotKitError.Publish(details: "new members joined")
        runtime.localSendStatusFallback = .refusedNewMembers
        state.appendPendingMediaAttachment(attachment, for: draftKey)
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let refused = try #require(state.selectedPendingOutgoingMediaMessages.first)
        let firstToken = refused.clientToken
        #expect(refused.state == .failed)
        #expect(refused.needsFreshClientTokenOnRetry)

        // Two Retry presses in one turn stay single-flight and mint exactly one fresh client token.
        runtime.localSendStatusFallback = .rejected
        state.retryPendingOutgoingMediaMessage(refused.id)
        state.retryPendingOutgoingMediaMessage(refused.id)
        let afterFirstRetry = try #require(state.selectedPendingOutgoingMediaMessages.first)
        let secondToken = afterFirstRetry.clientToken
        #expect(afterFirstRetry.id == refused.id)
        #expect(secondToken != firstToken)
        #expect(!afterFirstRetry.needsFreshClientTokenOnRetry)
        #expect(afterFirstRetry.state == .uploading)

        await Self.settlePendingOutgoingMediaSends(state)
        let rejected = try #require(state.selectedPendingOutgoingMediaMessages.first)
        #expect(rejected.state == .failed)
        #expect(!rejected.needsFreshClientTokenOnRetry)
        #expect(rejected.clientToken == secondToken)

        // After `.rejected`, Retry reuses the second token so MDK deduplicates the submission.
        runtime.sendMediaAttachmentsError = nil
        runtime.localSendStatusFallback = nil
        state.retryPendingOutgoingMediaMessage(rejected.id)
        await Self.settlePendingOutgoingMediaSends(state)

        let sends = runtime.tokenizedMediaSubmissions.filter { $0.request.send }
        #expect(sends.map(\.clientToken) == [firstToken, secondToken, secondToken])
    }

    @MainActor
    @Test func interruptedMediaSendAlreadyAdmittedDoesNotFailOrRotateClientToken() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        let attachment = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("hello media".utf8),
            dim: nil
        )
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        runtime.sendMediaAttachmentsError = MarmotKitError.Publish(details: "interrupted await")
        runtime.localSendStatusFallback = .engineOwned(messageIdHex: "admitted-media-1")
        state.appendPendingMediaAttachment(attachment, for: draftKey)
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)

        let pending = try #require(state.selectedPendingOutgoingMediaMessages.first)
        #expect(pending.state == .publishing)
        #expect(!pending.needsFreshClientTokenOnRetry)
        let initialTokens = runtime.tokenizedMediaSubmissions.filter { $0.request.send }.map(\.clientToken)
        #expect(initialTokens == [pending.clientToken])

        state.retryPendingOutgoingMediaMessage(pending.id)
        await Self.settlePendingOutgoingMediaSends(state)
        let finalTokens = runtime.tokenizedMediaSubmissions.filter { $0.request.send }.map(\.clientToken)
        #expect(finalTokens == [pending.clientToken])
    }

    @MainActor
    @Test func textSendQueuedBehindAStuckSendIsVisibleWhileItWaits() async throws {
        // The reported bug: with the relay unreachable, the first send sits in its round-trip for as
        // long as the timeout lasts. The composer emptied on the Send press and the core has not been
        // called for the second message, so it used to be in neither place — the user watched their
        // message disappear. It is now a queued row in the transcript for that whole window.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        runtime.sendTextError = NSError(
            domain: "test.send",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "relay unreachable"]
        )
        runtime.messageActionGateEnabled = true
        state.draftText = "first message"
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }

        state.draftText = "second message"
        await state.sendDraft()
        state.draftText = "third message"
        await state.sendDraft()

        // Both later messages are on screen, in the order Send was pressed, while the first is still
        // stuck in the core.
        #expect(state.draftText.isEmpty)
        #expect(
            state.selectedPendingOutgoingTextMessages.map(\.text)
                == ["first message", "second message", "third message"]
        )
        #expect(state.selectedPendingOutgoingTextMessages.map(\.state) == [.publishing, .queued, .queued])

        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)

        // Nothing was dropped: every message that failed still holds its text and its own retry.
        // The old restore refilled the composer from the *first* failure and then discarded the rest
        // as "the composer is not empty".
        #expect(
            state.selectedPendingOutgoingTextMessages.map(\.text)
                == ["first message", "second message", "third message"]
        )
        #expect(state.selectedPendingOutgoingTextMessages.allSatisfy { $0.state == .failed })
        #expect(state.lastError == "relay unreachable")
    }

    @MainActor
    @Test func pendingTextAndMediaRowsInterleaveInTheOrderTheyWereSent() async throws {
        // The two pending lists wait on different things but share one stretch of transcript. Given
        // a `ForEach` each, every text row would sort ahead of every media row — a photo sent before
        // a sentence would appear after it.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let start = Date()
        func attachment(_ name: String) -> PendingMediaAttachment {
            PendingMediaAttachment(
                fileName: name,
                mediaType: "text/plain",
                data: Data(name.utf8),
                dim: nil
            )
        }

        state.pendingOutgoingTextMessagesByConversation[draftKey] = [
            PendingOutgoingTextMessage(text: "first", createdAt: start),
            PendingOutgoingTextMessage(text: "third", createdAt: start.addingTimeInterval(2)),
        ]
        state.pendingOutgoingMediaMessagesByConversation[draftKey] = [
            PendingOutgoingMediaMessage(
                attachments: [attachment("second.txt")],
                caption: "second",
                createdAt: start.addingTimeInterval(1)
            ),
            PendingOutgoingMediaMessage(
                attachments: [attachment("fourth.txt")],
                caption: "fourth",
                createdAt: start.addingTimeInterval(3)
            ),
        ]

        let rows = state.selectedPendingOutgoingMessageRows
        let labels = rows.map { row in
            switch row {
            case .text(let message): message.text
            case .media(let message): message.caption
            }
        }
        #expect(labels == ["first", "second", "third", "fourth"])
    }

    @MainActor
    @Test func queuedTextSendsStillPublishInTheOrderSendWasPressed() async throws {
        // Parking the messages must not cost the ordering the chain existed for.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        runtime.messageActionGateEnabled = true
        state.draftText = "first message"
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }
        state.draftText = "second message"
        await state.sendDraft()

        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)

        #expect(runtime.publishedTexts.map(\.text) == ["first message", "second message"])
        // Durable admission is not projection. Both rows keep their distinct stable tokens until
        // the authoritative conversation snapshot returns them.
        #expect(state.selectedPendingOutgoingTextMessages.count == 2)
        #expect(Set(state.selectedPendingOutgoingTextMessages.map(\.clientToken)).count == 2)
    }

    @MainActor
    @Test func aPublishingTextRowRetiresOnlyWhenItsClientTokenIsProjected() async throws {
        // An identical body is not identity. Only the token returned in the authoritative
        // conversation snapshot may retire this optimistic row.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let accountItem = try #require(state.activeAccount)
        let draftKey = try #require(state.selectedComposerDraftKey)
        let chatId = draftKey.chatId

        runtime.messageActionGateEnabled = true
        state.draftText = "ok"
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }

        let pending = try #require(state.selectedPendingOutgoingTextMessages.first)
        var unrelated = timelineMessage(
            id: "old",
            direction: "outbound",
            groupIdHex: chatId,
            sender: account.accountIdHex,
            plaintext: "ok",
            recordedAt: 1_800_000_000
        )
        unrelated.clientToken = "some-other-send"
        await state.applyTimelineWindow(
            TimelinePageFfi(messages: [unrelated], hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: chatId,
            account: accountItem,
            client: runtime,
            preparedSenderProfiles: [:]
        )
        #expect(state.selectedPendingOutgoingTextMessages.map(\.clientToken) == [pending.clientToken])

        var projected = timelineMessage(
            id: "new",
            direction: "outbound",
            groupIdHex: chatId,
            sender: account.accountIdHex,
            plaintext: "ok",
            recordedAt: 1_800_000_001
        )
        projected.clientToken = pending.clientToken
        await state.applyTimelineWindow(
            TimelinePageFfi(messages: [unrelated, projected], hasMoreBefore: false, hasMoreAfter: false),
            groupIdHex: chatId,
            account: accountItem,
            client: runtime,
            preparedSenderProfiles: [:]
        )
        #expect(state.selectedPendingOutgoingTextMessages.isEmpty)

        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)
    }

    @MainActor
    @Test func sendIsAvailableAgainImmediatelyWhileTheAttachmentIsStillUploading() async throws {
        // The point of the hybrid: staging starts the upload, but a Send pressed before it lands
        // still goes through — the composer empties, the wait moves to a loading bubble, and the
        // user can immediately type and send the next message.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        await runtime.uploadReleaseGate.hold("slow.txt")
        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "slow.txt",
                mediaType: "text/plain",
                data: Data("slow".utf8),
                dim: nil
            ),
            for: draftKey
        )
        state.draftText = "Look at this"
        #expect(state.canSend)

        await state.sendDraft()

        // Composer free, message parked, upload still held — and nothing published yet.
        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(state.draftText.isEmpty)
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.uploading])
        #expect(runtime.sendMediaAttachmentsCallCount == 1)

        // The next message does not have to wait behind it.
        state.draftText = "And this"
        #expect(state.canSend)
        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)
        #expect(runtime.sendTextCallCount == 1)

        // Releasing the upload lets the parked message finish on its own, carrying its caption.
        await runtime.uploadReleaseGate.release("slow.txt")
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.uploadMediaCallCount == 1)
        #expect(runtime.sentMediaAttachments.last?.fileNames == ["slow.txt"])
        #expect(runtime.sentMediaAttachments.last?.caption == "Look at this")
        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.publishing])
    }

    @MainActor
    @Test func messagesSentBackToBackPublishInThePressedOrder() async throws {
        // Two messages sent moments apart must arrive in that order even when the second one's
        // upload finishes first — the publish chain, not Blossom, decides the reading order.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        await runtime.uploadReleaseGate.hold("first.txt", "second.txt")
        for fileName in ["first.txt", "second.txt"] {
            state.appendPendingMediaAttachment(
                PendingMediaAttachment(
                    fileName: fileName,
                    mediaType: "text/plain",
                    data: Data(fileName.utf8),
                    dim: nil
                ),
                for: draftKey
            )
            await state.sendDraft()
            // Send empties the composer, so the next iteration starts from a clean strip.
            #expect(state.pendingMediaAttachments.isEmpty)
        }
        #expect(state.selectedPendingOutgoingMediaMessages.count == 2)

        await runtime.uploadReleaseGate.release("second.txt")
        await runtime.uploadReleaseGate.release("first.txt")
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(runtime.sentMediaAttachments.map(\.fileNames) == [["first.txt"], ["second.txt"]])
    }

    @MainActor
    @Test func clearingComposerDraftsCancelsStagedFileCopies() async throws {
        // Chat deletion, account removal and logout all drop drafts wholesale. In-flight draft
        // file copies for large attachments must be cancelled and reclaimed from
        // `pendingMediaUploadTasks` instead of running against a composer that no longer exists.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)
        runtime.stageDraftAttachmentFileGate.isEnabled = true

        func stageHeldLargeAttachment(_ fileName: String) -> PendingMediaAttachment {
            let attachment = PendingMediaAttachment(
                fileName: fileName,
                mediaType: "video/quicktime",
                data: Data(count: OutgoingMediaDraftProcessor.maxInlineAttachmentBytes + 1),
                dim: nil
            )
            state.appendPendingMediaAttachment(attachment, for: draftKey)
            return attachment
        }

        let perChat = stageHeldLargeAttachment("per-chat.mov")
        #expect(state.pendingMediaUploadTasks[perChat.id] != nil)
        state.clearComposerDrafts(for: [draftKey.chatId], accountId: draftKey.accountId)
        #expect(state.pendingMediaUploadTasks.isEmpty)

        let perAccount = stageHeldLargeAttachment("per-account.mov")
        #expect(state.pendingMediaUploadTasks[perAccount.id] != nil)
        state.clearComposerDrafts(forAccountId: draftKey.accountId)
        #expect(state.pendingMediaUploadTasks.isEmpty)

        let all = stageHeldLargeAttachment("all.mov")
        #expect(state.pendingMediaUploadTasks[all.id] != nil)
        state.clearAllComposerDrafts()
        #expect(state.pendingMediaUploadTasks.isEmpty)

        runtime.stageDraftAttachmentFileGate.release()
    }

    @MainActor
    @Test func attachmentStagedDuringSendSurvivesTheComposerClear() async throws {
        // The remove button is hidden while `isSending`, but *adding* is only gated on the draft key
        // and the free slot count — paste, drop and the importer all still work mid-publish. Clearing
        // the whole draft entry after the send therefore used to discard an attachment the user
        // staged while the publish was in flight, with no trace that it had ever been added.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        state.appendPendingMediaAttachment(
            PendingMediaAttachment(
                fileName: "sent.txt",
                mediaType: "text/plain",
                data: Data("sent".utf8),
                dim: nil
            ),
            for: draftKey
        )

        // Arm the gate only now: staging would otherwise block on it too.
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }
        #expect(state.pendingMediaAttachments.isEmpty)

        let staged = PendingMediaAttachment(
            fileName: "staged.txt",
            mediaType: "text/plain",
            data: Data("staged".utf8),
            dim: nil
        )
        state.appendPendingMediaAttachment(staged, for: draftKey)
        #expect(state.pendingMediaAttachments.map(\.fileName) == ["staged.txt"])

        runtime.releaseMessageActionGate()
        await Self.settlePendingOutgoingMediaSends(state)

        // The publish carried only what Send snapshotted, and the late arrival is still staged.
        #expect(runtime.sentMediaAttachments.last?.fileNames == ["sent.txt"])
        #expect(state.pendingMediaAttachments.map(\.fileName) == ["staged.txt"])
    }

    @MainActor
    @Test func failedSendDoesNotDisturbAttachmentsStagedMeanwhile() async throws {
        // The composer moved on the moment Send was pressed, so a publish that fails afterwards
        // must land entirely on its own bubble — never reach back into a strip the user has since
        // refilled.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)

        let sent = PendingMediaAttachment(
            fileName: "sent.txt",
            mediaType: "text/plain",
            data: Data("sent".utf8),
            dim: nil
        )
        state.appendPendingMediaAttachment(sent, for: draftKey)
        state.draftText = "Project notes"

        runtime.sendMediaAttachmentsError = FakeMarmotRuntimeError.mediaUploadFailed
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }

        let staged = PendingMediaAttachment(
            fileName: "staged.txt",
            mediaType: "text/plain",
            data: Data("staged".utf8),
            dim: nil
        )
        state.appendPendingMediaAttachment(staged, for: draftKey)
        state.draftText = "Second draft"

        runtime.releaseMessageActionGate()
        await Self.settlePendingOutgoingMediaSends(state)

        #expect(state.selectedPendingOutgoingMediaMessages.map(\.state) == [.failed])
        #expect(state.selectedPendingOutgoingMediaMessages.first?.attachments == [sent])
        #expect(state.pendingMediaAttachments.map(\.fileName) == ["staged.txt"])
        #expect(state.draftText == "Second draft")
    }

    @MainActor
    @Test func outgoingMediaRendersFromCacheWithoutDownloadingItBack() async throws {
        // The sender is holding the plaintext it just published, so its own bubble has no reason to
        // fetch the blob back from Blossom and decrypt it. Before this was cached at send time the
        // bubble sat in `.loading` and needed a manual retry once the media index caught up.
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-media-cache-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let plaintext = Data("hello media".utf8)
        let state = WorkspaceState(
            mediaDiskCache: messageMediaDiskCache(root: root),
            clientFactory: { runtime }
        )
        await state.bootstrap()
        let draftKey = try #require(state.selectedComposerDraftKey)
        state.appendPendingMediaAttachment(
            PendingMediaAttachment(fileName: "notes.txt", mediaType: "text/plain", data: plaintext, dim: nil),
            for: draftKey
        )
        state.draftText = "Project notes"
        await state.sendDraft()
        await Self.settlePendingOutgoingMediaSends(state)
        let active = try #require(state.activeAccount)
        let reference = try #require(runtime.sentMediaAttachments.last?.attachments.first)
        // The projected message carries whichever reference was actually published, so the bubble
        // looks the attachment up by the same key the send path cached it under.
        await state.applyTimelineWindow(
            TimelinePageFfi(
                messages: [
                    timelineMessage(
                        id: "media",
                        direction: "outbound",
                        groupIdHex: "direct-group",
                        sender: account.accountIdHex,
                        plaintext: "Project notes",
                        recordedAt: 1_700_000_010,
                        mediaJson: mediaJson(for: reference)
                    )
                ],
                hasMoreBefore: false,
                hasMoreAfter: false
            ),
            groupIdHex: "direct-group",
            account: active,
            client: runtime
        )

        let message = try #require(state.messagesByChat["direct-group"]?.first)
        let attachment = try #require(message.mediaAttachments.first)

        await state.loadMediaAttachment(attachment, for: message)

        guard case .loaded(let download) = state.mediaDownloadState(for: message, attachment: attachment) else {
            Issue.record("Expected the outgoing attachment to load straight from the cache")
            return
        }
        #expect(download.data == plaintext)
        #expect(download.fileName == "notes.txt")
        #expect(runtime.downloadMediaCallCount == 0)
    }

    @MainActor
    @Test func pastedImageAttachmentAppendsToComposer() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("whitenoise-macTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        defer { pasteboard.clearContents() }
        let item = NSPasteboardItem()
        #expect(item.setData(try Self.testPNGData(width: 36, height: 24), forType: .png))
        #expect(pasteboard.writeObjects([item]))
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.addPastedMediaAttachments(from: pasteboard)

        let attachment = try #require(state.pendingMediaAttachments.first)
        #expect(state.pendingMediaAttachments.count == 1)
        #expect(attachment.kind == .image)
        #expect(attachment.mediaType == "image/jpeg")
        #expect(attachment.dim == "36x24")
        #expect(attachment.fileName.hasPrefix("pasted-image-"))
        #expect(attachment.fileName.hasSuffix(".jpg"))

        // A pasted image is sendable straight away; its upload catches up in the bubble.
        #expect(state.canSend)
        #expect(state.canSend)
    }

    @MainActor
    @Test func pastedImageFileURLAppendsToComposerInsteadOfPathText() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("screenshot.png")
        try Self.testPNGData(width: 40, height: 28).write(to: imageURL)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("whitenoise-macTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        defer { pasteboard.clearContents() }
        let item = NSPasteboardItem()
        #expect(item.setString(imageURL.absoluteString, forType: .fileURL))
        #expect(item.setString(imageURL.path, forType: .string))
        #expect(pasteboard.writeObjects([item]))
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.addPastedMediaAttachments(from: pasteboard)

        let attachment = try #require(state.pendingMediaAttachments.first)
        #expect(state.pendingMediaAttachments.count == 1)
        #expect(attachment.kind == .image)
        #expect(attachment.mediaType == "image/jpeg")
        #expect(attachment.dim == "40x28")
        #expect(attachment.fileName == "screenshot.png.jpg")
        #expect(state.draftText.isEmpty)
    }

    @MainActor
    @Test func endedMembershipDisablesSendingWhileChatStaysListed() async throws {
        // A group the local account was removed from stays in the chat list so the
        // history remains readable, but the core rejects sends to it
        // (`invalid_transition`), so both `canSend` and `sendDraft` must gate on it.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        var removedGroup = messageGroup()
        removedGroup.selfMembership = .removed
        runtime.installGroups([removedGroup])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        // Launch opens no Left chat on its own; the user opens it from the Left filter.
        state.selectChat(try #require(state.activeChats.first { $0.id == "group" }))

        let chat = try #require(state.selectedChat)
        #expect(chat.id == "group")
        #expect(chat.selfMembership == .removed)
        #expect(chat.isNoLongerMember)

        state.draftText = "still there?"
        #expect(!state.canSend)

        await state.sendDraft()

        #expect(runtime.sendTextCallCount == 0)
        #expect(state.draftText == "still there?")

        // Attachments arriving via drag-and-drop / file import bypass the hidden
        // composer, so the state-level gate must refuse them too — otherwise they
        // accumulate invisibly behind the membership-ended notice.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let attachmentURL = directory.appendingPathComponent("notes.txt")
        try Data("dropped file".utf8).write(to: attachmentURL)

        await state.addMediaAttachments(from: [attachmentURL])

        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(!state.canSend)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("whitenoise-macTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        defer { pasteboard.clearContents() }
        let item = NSPasteboardItem()
        #expect(item.setData(try Self.testPNGData(width: 16, height: 16), forType: .png))
        #expect(pasteboard.writeObjects([item]))

        await state.addPastedMediaAttachments(from: pasteboard)

        #expect(state.pendingMediaAttachments.isEmpty)
        #expect(!state.canSend)
    }

    @MainActor
    @Test func preparedMediaAttachmentIsDiscardedWhenSelectionChangesDuringPrep() async throws {
        // Issue #245: media/voice prep captures the composer draft key before an async prep
        // step. If the user switches chats while prep is in flight, the finished attachment
        // must be discarded rather than filed under the chat they just left. The append is
        // gated by `appendPendingMediaAttachmentIfSelectionUnchanged`, which discards when the
        // live selection no longer matches the captured key.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        guard let chatA = state.activeChats.first(where: { $0.id == "group" }),
            let chatB = state.activeChats.first(where: { $0.id == "direct-group" })
        else {
            Issue.record("Expected both test chats")
            return
        }

        state.selectChat(chatA)
        guard let staleKey = state.selectedComposerDraftKey else {
            Issue.record("Expected a composer draft key for chat A")
            return
        }

        let attachment = PendingMediaAttachment(
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("hello media".utf8),
            dim: nil
        )

        // Simulate the user switching to chat B while prep is in flight, then the prep
        // completing with chat A's captured key.
        state.selectChat(chatB)
        let appended = state.appendPendingMediaAttachmentIfSelectionUnchanged(attachment, for: staleKey)

        #expect(!appended)
        // Nothing lands in the chat the user left, nor in the chat they are now viewing.
        #expect(state.pendingMediaAttachmentsByConversation[staleKey] == nil)
        #expect(state.pendingMediaAttachments.isEmpty)

        // Sanity check the positive path: with selection unchanged the attachment is appended.
        state.selectChat(chatA)
        let appendedAgain = state.appendPendingMediaAttachmentIfSelectionUnchanged(attachment, for: staleKey)
        #expect(appendedAgain)
        #expect(state.pendingMediaAttachments.map(\.fileName) == ["notes.txt"])
    }

    @MainActor
    @Test func sendDraftDropsOverlappingDuplicateInvocation() async throws {
        // Issue #78: sendDraft() must guard against reentrancy. Send hands the publish off and
        // returns, so the disabled-button window is gone entirely — what stops a second invocation
        // delivered by Return auto-repeat or a double event is that the composer was emptied
        // synchronously on hand-off (`!isSending` covers the narrower window before that lands).
        // Repro: hold the publish at the FFI gate, fire an overlapping second send, then release.
        // Only one text must be sent.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.draftText = "only once"

        // Arm the gate so the handed-off publish suspends inside sendText().
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }

        // Overlapping second invocation, with the first message still unpublished: it must find
        // the composer already empty and return without reaching the FFI.
        await state.sendDraft()
        #expect(runtime.sendTextCallCount == 1)

        // Release the gate and let the publish finish.
        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)

        #expect(runtime.sendTextCallCount == 1)
        #expect(runtime.sentText == SentText(groupIdHex: "direct-group", text: "only once"))
        #expect(state.draftText.isEmpty)
        #expect(state.isSending == false)
    }

    @MainActor
    @Test func retryDeliveryUsesConvergenceWithoutResendingText() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        // Sent far enough back that the row has already stopped reading as "Sending" — retry is
        // gated on the grace window having passed, so a fixed literal date would decide the
        // outcome by whichever side of it the test host's clock happens to be on.
        let pending = MessageItem(
            id: "pending",
            groupIdHex: "direct-group",
            sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "Do not duplicate me",
            sentAt: .now.addingTimeInterval(-(MessageItem.pendingDeliveryGrace + 1)),
            isOutgoing: true
        )
        await state.retryDelivery(of: pending)

        #expect(runtime.retryGroupConvergenceCallCount == 1)
        #expect(runtime.retriedGroupIdHex == "direct-group")
        #expect(runtime.sendTextCallCount == 0)
        #expect(state.inFlightMessageRetryScopes.isEmpty)
    }

    @MainActor
    @Test func retryDeliveryIsRefusedWhileTheSendIsStillInsideItsGraceWindow() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        // A send this young still shows the clock glyph, so neither the bubble's recovery row nor
        // the context menu offers Retry — and the workspace refuses it if one somehow fires.
        let justSent = MessageItem(
            id: "just-sent",
            groupIdHex: "direct-group",
            sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "Still on its way",
            sentAt: .now,
            isOutgoing: true
        )
        await state.retryDelivery(of: justSent)

        #expect(runtime.retryGroupConvergenceCallCount == 0)
    }

    @MainActor
    @Test func retryDeliveryMarksTheConversationRetryingWhileTheConvergenceRuns() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let pending = MessageItem(
            id: "pending",
            groupIdHex: "direct-group",
            sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "Say something while I work",
            sentAt: .now.addingTimeInterval(-(MessageItem.pendingDeliveryGrace + 1)),
            isOutgoing: true
        )

        #expect(MessageRowAction.all(for: pending, workspace: state, retryDelivery: {}).contains { $0.kind == .retry })

        // Hold the convergence at the FFI gate: this is the window the bubble spends showing
        // "Retrying…" instead of its Retry/Delete row, and it is the only feedback the click gets.
        runtime.messageActionGateEnabled = true
        let retry = Task { await state.retryDelivery(of: pending) }
        await Self.waitUntil { runtime.didReachMessageActionGate }

        #expect(state.isRetryingDelivery(of: pending))

        // The context menu and hover overflow drop Retry for that window too, rather than offering
        // a click `retryDelivery` would refuse.
        #expect(
            !MessageRowAction.all(for: pending, workspace: state, retryDelivery: {}).contains { $0.kind == .retry })

        // Group-scoped, like the core call it wraps: a second failed row in the same chat is being
        // carried by this same retry and says so.
        let sibling = MessageItem(
            id: "sibling",
            groupIdHex: "direct-group",
            sourceMessageIdHex: nil,
            senderAccountIdHex: account.accountIdHex,
            senderName: "Desktop Account",
            body: "Me too",
            sentAt: .now.addingTimeInterval(-(MessageItem.pendingDeliveryGrace + 1)),
            isOutgoing: true
        )
        #expect(state.isRetryingDelivery(of: sibling))

        // A second click during that window must not mint a second convergence.
        await state.retryDelivery(of: sibling)
        #expect(runtime.retryGroupConvergenceCallCount == 1)

        runtime.releaseMessageActionGate()
        await retry.value

        #expect(!state.isRetryingDelivery(of: pending))
        #expect(runtime.retryGroupConvergenceCallCount == 1)
        // Retry comes back once the window closes — the in-flight scope was what withheld it, not
        // the row losing its claim to a retry.
        #expect(MessageRowAction.all(for: pending, workspace: state, retryDelivery: {}).contains { $0.kind == .retry })
    }

    @MainActor
    @Test func sendDraftClearsOnlyTheSendingChatWhenSelectionChangesDuringSend() async throws {
        // Issue #239: sendDraft() captures the composer draft key on entry, then awaits the FFI
        // send. The post-send clears (draftText/replyDraftContext) must target that captured key,
        // not the *live* selection — otherwise switching chats while the send is in flight wipes
        // the newly selected conversation's composer state instead of the one we sent from.
        // Repro: draft + reply in chat A, hold its send in-flight at the FFI gate, switch to chat
        // B and draft/reply there, release the gate. Only chat A's composer state must be cleared.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        guard let chatA = state.activeChats.first(where: { $0.id == "group" }),
            let chatB = state.activeChats.first(where: { $0.id == "direct-group" })
        else {
            Issue.record("Expected both test chats")
            return
        }

        // Compose a draft + reply context in chat A, then send it.
        state.selectChat(chatA)
        guard let chatAKey = state.selectedComposerDraftKey else {
            Issue.record("Expected a composer draft key for chat A")
            return
        }
        state.draftText = "from chat A"
        state.replyDraftContext = MessageReplyContext(
            targetMessageId: "parent-a",
            senderName: "Alice",
            body: "original A"
        )

        // Arm the gate so the handed-off publish suspends inside the reply FFI call.
        runtime.messageActionGateEnabled = true
        await state.sendDraft()
        await Self.waitUntil { runtime.didReachMessageActionGate }

        // The user switches to chat B while the send is in flight and composes there.
        state.selectChat(chatB)
        guard let chatBKey = state.selectedComposerDraftKey else {
            Issue.record("Expected a composer draft key for chat B")
            return
        }
        state.draftText = "from chat B"
        state.replyDraftContext = MessageReplyContext(
            targetMessageId: "parent-b",
            senderName: "Bob",
            body: "original B"
        )

        // Release the gate and let the send finish while chat B is selected.
        runtime.releaseMessageActionGate()
        await Self.settleOutgoingTextSends(state)

        // Chat A carried a reply context, so the send routed through replyToMessage.
        #expect(runtime.replyToMessageCallCount == 1)
        #expect(
            runtime.repliedMessage
                == SentReply(groupIdHex: "group", targetMessageId: "parent-a", text: "from chat A")
        )

        // Chat A (the sending chat) is cleared; chat B (the live selection) is untouched.
        #expect(state.draftTextByConversation[chatAKey] == nil)
        #expect(state.replyDraftContextByConversation[chatAKey] == nil)
        #expect(state.draftTextByConversation[chatBKey] == "from chat B")
        #expect(state.replyDraftContextByConversation[chatBKey]?.targetMessageId == "parent-b")
        // And, from chat B's perspective, its composer still reads back its own draft/reply.
        #expect(state.draftText == "from chat B")
        #expect(state.replyDraftContext?.targetMessageId == "parent-b")
    }

    @MainActor
    @Test func reactDropsOverlappingDuplicateButAllowsDifferentEmoji() async throws {
        // Issue #78: react(to:emoji:) must drop a duplicate of the *same* in-flight reaction
        // (same target + emoji) while still allowing a different emoji on the same message.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let message = MessageItem(
            id: "parent",
            senderName: "Desktop Account",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: true
        )

        await state.bootstrap()

        // Hold the first react in-flight at the FFI gate.
        runtime.messageActionGateEnabled = true
        async let firstReact = state.react(to: message, emoji: "👍")
        while !runtime.didReachMessageActionGate {
            await Task.yield()
        }

        // Duplicate same-emoji react is dropped by the per-target guard.
        await state.react(to: message, emoji: "👍")
        #expect(runtime.reactToMessageCallCount == 1)

        // A different emoji on the same message is a legitimate, distinct action and is allowed.
        await state.react(to: message, emoji: "🎉")
        #expect(runtime.reactToMessageCallCount == 2)

        runtime.releaseMessageActionGate()
        _ = await firstReact

        #expect(runtime.reactToMessageCallCount == 2)
    }

    @MainActor
    @Test func deleteMessageDropsOverlappingDuplicateInvocation() async throws {
        // Issue #78: deleteMessage(_:) must drop a repeated delete of the same in-flight message.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let message = MessageItem(
            id: "parent",
            senderName: "Desktop Account",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: true
        )

        await state.bootstrap()

        runtime.messageActionGateEnabled = true
        async let firstDelete = state.deleteForEveryone(message)
        while !runtime.didReachMessageActionGate {
            await Task.yield()
        }

        // Overlapping repeated delete of the same message is dropped by the per-target guard.
        await state.deleteForEveryone(message)
        #expect(runtime.deleteMessageCallCount == 1)

        runtime.releaseMessageActionGate()
        _ = await firstDelete

        #expect(runtime.deleteMessageCallCount == 1)
    }

    @MainActor
    @Test func incomingMessageDeleteActionDoesNotPublishDeletion() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let message = MessageItem(
            id: "incoming-parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )

        await state.bootstrap()
        await state.deleteForEveryone(message)

        #expect(runtime.deletedMessage == nil)
    }

    @MainActor
    @Test func scopedDeletionTargetKeepsOriginatingConversationAfterChatSwitch() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let groupChat = try #require(state.activeChats.first { $0.id == "group" })
        let directChat = try #require(state.activeChats.first { $0.id == "direct-group" })
        state.selectChat(groupChat)
        let message = MessageItem(
            id: "scoped-delete",
            senderName: "Desktop Account",
            body: "Delete from the original group",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: true
        )
        let target = try #require(state.messageDeletionTarget(for: message))

        state.selectChat(directChat)
        await state.deleteForEveryone(target)

        #expect(
            runtime.deletedMessage
                == DeletedMessage(groupIdHex: groupChat.id, targetMessageId: message.id)
        )
    }

    @MainActor
    @Test func deleteForMeHidesLocallyAndPublishesNothing() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: false)
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-hidden-message-tests-\(UUID().uuidString)", isDirectory: true)
        let hiddenMessageStore = HiddenMessageFileStore(directoryURL: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hiddenDefaultsKey = AppPreferencesStore.Key.legacyHiddenMessages
        let state = WorkspaceState(hiddenMessageStore: hiddenMessageStore, clientFactory: { runtime })
        state.clearAllHiddenMessages()
        let message = MessageItem(
            id: "hide-on-this-device",
            senderName: "Alice",
            body: "Hide this just for me",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )

        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        await state.refreshConversationMetadata(for: chat)
        let accountId = try #require(state.activeAccountId)

        // A regular member may hide any message for themselves but not for everyone.
        let capability = state.messageDeletionCapability(message)
        #expect(capability.canDeleteForMe)
        #expect(!capability.canDeleteForEveryone)

        state.deleteForMe(message)

        // Publishes nothing, records the hide, and filters it from a full window replace so it
        // stays gone across reprojection and restart.
        #expect(runtime.deletedMessage == nil)
        #expect(state.hiddenMessageIds(accountId: accountId, groupIdHex: chat.id).contains(message.id))
        #expect(state.filterHiddenMessages([message], groupIdHex: chat.id).isEmpty)
        #expect(
            try hiddenMessageStore.loadAll()[
                HiddenMessageScope(accountId: accountId, groupIdHex: chat.id)
            ] == [message.id]
        )
        #expect(state.preferences.defaults.object(forKey: hiddenDefaultsKey) == nil)
    }

    @MainActor
    @Test func legacyHiddenMessagesMigrateToProtectedStore() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-hidden-message-migration-\(UUID().uuidString)", isDirectory: true)
        let hiddenMessageStore = HiddenMessageFileStore(directoryURL: directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let hiddenDefaultsKey = AppPreferencesStore.Key.legacyHiddenMessages
        let preferences = AppPreferencesStore.makeEphemeral()
        let scope = HiddenMessageScope(accountId: account.accountIdHex, groupIdHex: "group")
        preferences.defaults.set(
            ["\(scope.accountId)\u{1F}\(scope.groupIdHex)": ["legacy-hidden"]],
            forKey: hiddenDefaultsKey
        )

        let state = WorkspaceState(
            preferences: preferences,
            hiddenMessageStore: hiddenMessageStore,
            clientFactory: { runtime }
        )
        await state.bootstrap()

        #expect(state.hiddenMessageIds(accountId: scope.accountId, groupIdHex: scope.groupIdHex) == ["legacy-hidden"])
        #expect(try hiddenMessageStore.loadAll()[scope] == ["legacy-hidden"])
        #expect(preferences.defaults.object(forKey: hiddenDefaultsKey) == nil)
    }

    @MainActor
    @Test func groupAdminCanDeleteIncomingMessage() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: true)
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let message = MessageItem(
            id: "incoming-group-message",
            senderName: "Alice",
            body: "Remove this from the group",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )

        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        await state.refreshConversationMetadata(for: chat)

        let locale = Locale(identifier: "en")
        let host = HostedViewWindow(
            Color.clear.messageDeletionConfirmation(
                in: ConversationViewModel(
                    account: try #require(state.activeAccount), groupIdHex: chat.id, runtime: runtime)
            ).environment(state).environment(\.locale, locale),
            size: CGSize(width: 520, height: 360))
        defer {
            state.messagePendingDeletion = nil
            if let sheet = host.window.attachedSheet {
                host.window.endSheet(sheet, returnCode: .cancel)
            }
            host.close()
        }

        func button(named title: String, in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            for child in view.subviews {
                if let match = button(named: title, in: child) { return match }
            }
            return nil
        }

        let everyone = L10n.string("Delete for Everyone", locale: locale)
        let local = L10n.string("Delete From This Device", locale: locale)
        #expect(state.messageDeletionCapability(message).canDelete)
        let delete = try #require(MessageRowAction.all(for: message, workspace: state).first { $0.kind == .delete })
        delete.run()
        let adminAnswer = try #require(state.messagePendingDeletion)
        try #require(await host.settle { host.window.attachedSheet != nil })
        let adminAlert = try #require(host.window.attachedSheet?.contentView)
        #expect(button(named: everyone, in: adminAlert)?.hasDestructiveAction == true)
        #expect(button(named: local, in: adminAlert)?.hasDestructiveAction == false)

        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: false)
        )
        await state.refreshConversationMetadata(for: chat)
        try #require(await host.settle { host.window.attachedSheet == nil && state.messagePendingDeletion == nil })
        // The previously offered admin answer must still be harmless after dismissal.
        await adminAnswer.confirmDeletionForEveryone(in: state)
        #expect(runtime.deletedMessage == nil)

        // A menu that was already open now offers only the local hide in its confirmation.
        delete.run()
        try #require(await host.settle { host.window.attachedSheet != nil })
        let memberAlert = try #require(host.window.attachedSheet?.contentView)
        #expect(button(named: local, in: memberAlert) != nil)
        #expect(button(named: everyone, in: memberAlert) == nil)

        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: true)
        )
        await state.refreshConversationMetadata(for: chat)
        try #require(await host.settle { host.window.attachedSheet == nil && state.messagePendingDeletion == nil })
        delete.run()
        try #require(await host.settle { host.window.attachedSheet != nil })
        let currentAlert = try #require(host.window.attachedSheet?.contentView)
        let confirm = try #require(button(named: everyone, in: currentAlert))
        confirm.performClick(nil)
        try #require(await host.settle { host.window.attachedSheet == nil && runtime.deletedMessage != nil })
        #expect(
            runtime.deletedMessage
                == DeletedMessage(
                    groupIdHex: chat.id,
                    targetMessageId: message.id
                ))
    }

    /// MDK lets an admin remove another member's chat message, not their NIP-22 comment: a comment
    /// can still be hidden here, but not deleted for everyone.
    @MainActor
    @Test func groupAdminCannotDeleteAnIncomingCommentForEveryone() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: true)
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let comment = MessageItem(
            id: "incoming-group-comment",
            senderName: "Alice",
            body: "A comment",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            timelineKind: 1111,
            isOutgoing: false
        )

        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        await state.refreshConversationMetadata(for: chat)

        let capability = state.messageDeletionCapability(comment)
        #expect(capability.canDeleteForMe)
        #expect(!capability.canDeleteForEveryone)
    }

    @MainActor
    @Test func newerFailedConversationMetadataRefreshInvalidatesHeldOlderResult() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: true)
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        await state.refreshConversationMetadata(for: chat)
        #expect(state.conversationMetadataByChat[chat.id]?.isSelfAdmin == true)

        runtime.groupDetailsGateEnabled = true
        async let olderRefresh: Void = state.refreshConversationMetadata(for: chat)
        while !runtime.didReachGroupDetailsGate {
            await Task.yield()
        }

        runtime.groupDetailsFailureGroupIds.insert(chat.id)
        await state.refreshConversationMetadata(for: chat)
        #expect(state.conversationMetadataByChat[chat.id] == nil)

        runtime.releaseGroupDetailsGate()
        _ = await olderRefresh

        #expect(state.conversationMetadataByChat[chat.id] == nil)
    }

    @MainActor
    @Test func teardownInvalidatesHeldConversationMetadataRefreshAfterSameAccountReturns() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: account.accountIdHex))
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        let accountId = try #require(state.activeAccountId)
        state.conversationMetadataGenerationByChat[chat.id] = 0

        runtime.groupDetailsGateEnabled = true
        async let staleRefresh: Void = state.refreshConversationMetadata(for: chat)
        while !runtime.didReachGroupDetailsGate {
            await Task.yield()
        }

        state.resetActiveAccountUIState()
        state.activeAccountId = nil

        var currentDetails = groupDetailsFixture(
            selfAccountIdHex: account.accountIdHex,
            selfIsAdmin: false
        )
        currentDetails.group.disappearingMessageSecs = 120
        runtime.installGroupDetails(currentDetails)
        state.activeAccountId = accountId
        await state.refreshConversationMetadata(for: chat)

        let currentMetadata = try #require(state.conversationMetadataByChat[chat.id])
        #expect(currentMetadata.disappearingMessageSecs == 120)
        #expect(!currentMetadata.isSelfAdmin)

        runtime.releaseGroupDetailsGate()
        _ = await staleRefresh

        // A pre-teardown request must not regain ownership when the generation dictionary is
        // rebuilt for the same account and group. See #628 adversarial review.
        #expect(state.conversationMetadataByChat[chat.id] == currentMetadata)
    }

    @MainActor
    @Test func removedChatMetadataTeardownRejectsHeldRefreshAfterGroupIdReuse() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex, selfIsAdmin: true)
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.selectedChat)
        let accountId = try #require(state.activeAccountId)
        state.conversationMetadataByChat[chat.id] = ConversationMetadata(
            memberCount: 99,
            disappearingMessageSecs: 30,
            isSelfAdmin: true
        )

        runtime.groupDetailsGateEnabled = true
        async let staleRefresh: Void = state.refreshConversationMetadata(for: chat)
        while !runtime.didReachGroupDetailsGate {
            await Task.yield()
        }

        state.teardownRemovedChatPerChatState(groupIdHex: chat.id, accountId: accountId)
        #expect(state.conversationMetadataByChat[chat.id] == nil)
        #expect(state.conversationMetadataGenerationByChat[chat.id] == nil)

        var rejoinedDetails = groupDetailsFixture(
            selfAccountIdHex: account.accountIdHex,
            selfIsAdmin: false
        )
        rejoinedDetails.group.disappearingMessageSecs = 120
        runtime.installGroupDetails(rejoinedDetails)
        await state.refreshConversationMetadata(for: chat)

        let rejoinedMetadata = try #require(state.conversationMetadataByChat[chat.id])
        #expect(rejoinedMetadata.disappearingMessageSecs == 120)
        #expect(!rejoinedMetadata.isSelfAdmin)

        runtime.releaseGroupDetailsGate()
        _ = await staleRefresh

        #expect(state.conversationMetadataByChat[chat.id] == rejoinedMetadata)
    }

    @Test func reactionPickAddsAnEmojiTheViewerDoesNotHold() {
        let reactions = [
            MessageReaction(emoji: "👍", count: 2, isOwn: false),
            MessageReaction(emoji: "🎉", count: 1, isOwn: true),
        ]

        // Someone else's 👍 is not the viewer's: picking it reacts rather than retracting.
        #expect(MessageReactionPick.resolve(emoji: "👍", reactions: reactions) == .add("👍"))
        #expect(MessageReactionPick.resolve(emoji: "🔥", reactions: reactions) == .add("🔥"))
        #expect(MessageReactionPick.resolve(emoji: "🔥", reactions: []) == .add("🔥"))
    }

    @Test func reactionPickRemovesAnEmojiTheViewerAlreadyHolds() {
        let own = MessageReaction(emoji: "🎉", count: 3, isOwn: true)
        let reactions = [MessageReaction(emoji: "👍", count: 1, isOwn: false), own]

        #expect(MessageReactionPick.resolve(emoji: "🎉", reactions: reactions) == .remove(own))
    }

    /// `unreactFromMessage` retracts every reaction the account holds, so a pick that would take
    /// more than the emoji picked is confirmed first; a lone own reaction still goes in one click.
    @Test func reactionPickConfirmsOnlyARemovalThatMayTakeSeveralReactions() {
        func message(_ reactions: [MessageReaction], omitted: Int = 0) -> MessageItem {
            MessageItem(
                id: "parent",
                senderName: "Alice",
                body: "Ship it",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false,
                reactions: reactions,
                omittedReactionKinds: omitted
            )
        }
        let own = MessageReaction(emoji: "👍", count: 2, isOwn: true)
        let ownToo = MessageReaction(emoji: "❤️", count: 1, isOwn: true)
        let peer = MessageReaction(emoji: "🎉", count: 1, isOwn: false)

        let twoOwn = message([own, ownToo])
        #expect(MessageReactionPick.resolve(emoji: "👍", reactions: twoOwn.reactions).needsConfirmation(on: twoOwn))
        // Adding never retracts anything, however many reactions the viewer already holds.
        #expect(!MessageReactionPick.resolve(emoji: "🔥", reactions: twoOwn.reactions).needsConfirmation(on: twoOwn))

        let oneOwn = message([own, peer])
        #expect(!MessageReactionPick.resolve(emoji: "👍", reactions: oneOwn.reactions).needsConfirmation(on: oneOwn))

        // An omitted kind may be another of the viewer's own, so the removal is confirmed.
        let truncated = message([own, peer], omitted: 1)
        #expect(
            MessageReactionPick.resolve(emoji: "👍", reactions: truncated.reactions).needsConfirmation(on: truncated))
    }

    /// The dialog holds the pick from the moment of the click; by the time it is confirmed the
    /// reaction may be gone, or have changed shape, so "Remove all" re-resolves it.
    @Test func confirmedReactionRemovalReResolvesAgainstCurrentReactions() {
        let held = MessageReaction(emoji: "👍", count: 2, isOwn: true)
        let pick = MessageReactionPick.remove(held)

        let grown = MessageReaction(emoji: "👍", count: 3, isOwn: true)
        #expect(pick.confirmedRemoval(in: [grown]) == .remove(grown))

        // Taken back elsewhere: only someone else's 👍 is left, and the dialog must not add one.
        #expect(pick.confirmedRemoval(in: [MessageReaction(emoji: "👍", count: 1, isOwn: false)]) == nil)
        #expect(pick.confirmedRemoval(in: []) == nil)

        // An add is never a removal to confirm.
        #expect(MessageReactionPick.add("👍").confirmedRemoval(in: [held]) == nil)
    }

    @Test func reactionMenusMarkOnlyTheViewersOwnEmojiSelected() {
        let reactions = [
            MessageReaction(emoji: "👍", count: 4, isOwn: false),
            MessageReaction(emoji: "🎉", count: 1, isOwn: true),
            MessageReaction(emoji: "❤️", count: 2, isOwn: true),
        ]

        #expect(MessageReactionPick.selectedEmojis(in: reactions) == ["🎉", "❤️"])
        #expect(MessageReactionPick.selectedEmojis(in: []).isEmpty)
    }

    /// Re-sending an emoji the account already holds is an idempotent no-op in the core, so a
    /// second click on a selected emoji has to retract instead of reacting again.
    @MainActor
    @Test func pickingAnAlreadySelectedReactionRetractsItInsteadOfReactingAgain() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let message = MessageItem(
            id: "parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false,
            reactions: [MessageReaction(emoji: "👍", count: 1, isOwn: true)]
        )

        await state.bootstrap()
        await MessageReactionPick.resolve(emoji: "👍", reactions: message.reactions)
            .perform(on: message, in: state)

        #expect(runtime.unreactFromMessageCallCount == 1)
        #expect(runtime.unreactedMessage == UnreactedMessage(groupIdHex: "direct-group", targetMessageId: "parent"))
        #expect(runtime.reactToMessageCallCount == 0)

        await MessageReactionPick.resolve(emoji: "🎉", reactions: message.reactions)
            .perform(on: message, in: state)

        #expect(runtime.reactToMessageCallCount == 1)
        #expect(runtime.reactedMessage?.emoji == "🎉")
        #expect(runtime.unreactFromMessageCallCount == 1)
    }

    @MainActor
    @Test func messageActionsRemoveOwnReactionByUnreactingTargetMessage() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let ownReaction = MessageReaction(
            emoji: "👍",
            count: 1,
            isOwn: true
        )
        let message = MessageItem(
            id: "parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false,
            reactions: [ownReaction]
        )

        await state.bootstrap()
        await state.removeReaction(ownReaction, from: message)

        #expect(
            runtime.unreactedMessage
                == UnreactedMessage(
                    groupIdHex: "direct-group",
                    targetMessageId: "parent"
                ))
        #expect(runtime.unreactFromMessageCallCount == 1)
        #expect(runtime.deletedMessage == nil)
        #expect(runtime.reactedMessage == nil)
    }

    /// MDK answers `ReactionNotFound` when the reaction is already gone (removed on another device,
    /// or by a second click): the removal is done, not failed. Any other refusal still says so.
    @MainActor
    @Test func removingAReactionThatIsAlreadyGoneIsNotAnError() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(), selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice", displayName: "Alice", about: nil, picture: nil, nip05: nil, lud16: nil))
        let state = WorkspaceState(clientFactory: { runtime })
        let ownReaction = MessageReaction(emoji: "👍", count: 1, isOwn: true)
        let message = MessageItem(
            id: "parent", senderName: "Alice", body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000), isOutgoing: false, reactions: [ownReaction])
        await state.bootstrap()

        runtime.unreactFromMessageError = MarmotKitError.ReactionNotFound
        #expect(await state.removeReaction(ownReaction, from: message) == nil)
        #expect(runtime.unreactFromMessageCallCount == 1)
    }

    /// `unreactFromMessage` retracts every reaction the viewer holds on the target, so holding two
    /// emojis still costs exactly one message-wide call — the viewer's copy says so.
    @MainActor
    @Test func removingOneOfSeveralOwnReactionsRetractsThemInOneCall() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let thumbs = MessageReaction(emoji: "👍", count: 1, isOwn: true)
        let party = MessageReaction(emoji: "🎉", count: 1, isOwn: true)
        let message = MessageItem(
            id: "parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false,
            reactions: [thumbs, party]
        )

        await state.bootstrap()
        await state.removeReaction(thumbs, from: message)

        #expect(runtime.unreactFromMessageCallCount == 1)
        #expect(runtime.unreactedMessage == UnreactedMessage(groupIdHex: "direct-group", targetMessageId: "parent"))
        #expect(runtime.deletedMessage == nil)
    }

    @MainActor
    @Test func removingSomeoneElsesReactionSendsNothing() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        let peerReaction = MessageReaction(emoji: "👍", count: 1, isOwn: false)
        let message = MessageItem(
            id: "parent",
            senderName: "Alice",
            body: "The launch plan is ready.",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false,
            reactions: [peerReaction]
        )

        await state.bootstrap()
        await state.removeReaction(peerReaction, from: message)

        #expect(runtime.unreactFromMessageCallCount == 0)
        #expect(runtime.deletedMessage == nil)
    }

    @Test func reactionRemovalCapabilityFollowsOwnership() throws {
        #expect(MessageReaction(emoji: "👍", count: 1, isOwn: true).canRemoveOwnReaction)
        #expect(!MessageReaction(emoji: "👍", count: 3, isOwn: false).canRemoveOwnReaction)
    }

    @MainActor
    @Test func copyingMessageTextUsesConfiguredClipboardWriter() async throws {
        var copiedText = ""
        var copiedConcealed = false
        let state = WorkspaceState(copyTextHandler: {
            copiedText = $0
            copiedConcealed = $1
        })

        state.copyText(
            of: MessageItem(
                id: "message",
                senderName: "Alice",
                body: "Copy this",
                sentAt: Date(timeIntervalSince1970: 1_700_000_000),
                isOutgoing: false
            ))

        #expect(copiedText == "Copy this")
        // Decrypted message bodies are private content and must be marked concealed so
        // clipboard managers / Universal Clipboard treat them as transient.
        #expect(copiedConcealed)
    }

    @MainActor
    @Test func copyingTextDefaultsToConcealed() async throws {
        var copiedConcealed = false
        let state = WorkspaceState(copyTextHandler: { _, concealed in copiedConcealed = concealed })

        state.copyText("anything-copied-from-this-app")

        #expect(copiedConcealed)
    }

    @MainActor
    @Test func deletedAndFailedMessageTextDoesNotCopyPlaceholder() async throws {
        var copiedText = "initial"
        let state = WorkspaceState(copyTextHandler: { text, _ in copiedText = text })
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)

        state.copyText(
            of: MessageItem(
                id: "deleted",
                senderName: "Alice",
                body: "Message deleted",
                sentAt: sentAt,
                isDeleted: true,
                isOutgoing: false
            ))
        #expect(copiedText == "initial")

        // An invalidated row is not a placeholder — its body is what the sender actually wrote, so
        // it copies like any other message.
        state.copyText(
            of: MessageItem(
                id: "failed",
                senderName: "Alice",
                body: "Lost the branch",
                sentAt: sentAt,
                invalidationStatus: "signature-check-failed",
                isOutgoing: true
            ))

        #expect(copiedText == "Lost the branch")
    }

    @MainActor
    @Test func copyingPlainSettingsTextUsesConfiguredClipboardWriter() async throws {
        var copiedText = ""
        let state = WorkspaceState(copyTextHandler: { text, _ in copiedText = text })

        state.copyText("public-key-value")

        #expect(copiedText == "public-key-value")
    }

    @MainActor
    @Test func copyConfirmationShowsThenClearsItself() async throws {
        let confirmation = CopyConfirmation(duration: .milliseconds(30))

        #expect(!confirmation.isConfirming)
        confirmation.confirm()
        // macOS gives no system-level copy confirmation, so the checkmark is the only signal the
        // user gets that the click landed — it has to be up immediately, not after an await.
        #expect(confirmation.isConfirming)

        #expect(await waitFor { !confirmation.isConfirming })
    }

    @MainActor
    @Test func repeatedCopyRestartsTheConfirmationWindow() async throws {
        let confirmation = CopyConfirmation(duration: .milliseconds(200))

        confirmation.confirm()
        try await Task.sleep(for: .milliseconds(120))
        // Second copy mid-window: the first reset must not fire and blank the confirmation while
        // the user is still looking at the result of the newer copy.
        confirmation.confirm()
        try await Task.sleep(for: .milliseconds(120))

        #expect(confirmation.isConfirming)
    }

    @Test func conversationTranscriptExportWritesEveryPagedEventChronologically() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("whitenoise-transcript-export-tests-\(UUID().uuidString)", isDirectory: true)
        let scratchDirectory = root.appendingPathComponent("scratch", isDirectory: true)
        let destination = root.appendingPathComponent("complete-transcript.json")
        try fileManager.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.installMessages(
            (0..<1_005).map { index in
                appMessage(
                    id: String(format: "%064x", index + 1),
                    groupIdHex: "group",
                    sender: String(repeating: "a", count: 64),
                    plaintext: "message \(index)",
                    kind: 9,
                    recordedAt: UInt64(index + 1)
                )
            },
            groupIdHex: "group"
        )

        let result = try ConversationTranscriptExport.export(
            client: runtime,
            accountRef: "Desktop Account",
            groupIdHex: "group",
            groupName: "Test Group",
            to: destination,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            fileManager: fileManager,
            scratchDirectory: scratchDirectory
        )

        let json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any]
        )
        let events = try #require(json["events"] as? [[String: Any]])
        #expect(result.eventCount == 1_005)
        #expect(json["event_count"] as? Int == 1_005)
        #expect(events.count == 1_005)
        #expect(events.first?["content"] as? String == "message 0")
        #expect(events.last?["content"] as? String == "message 1004")
        #expect(events.compactMap { $0["index"] as? Int } == Array(0..<1_005))
        #expect(runtime.timelineMessageQueries.count >= 6)
        #expect(try fileManager.contentsOfDirectory(atPath: scratchDirectory.path).isEmpty)
    }

    @Test func conversationTranscriptExportPreservesDocumentAndEventSchema() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let firstId = String(repeating: "1", count: 64)
        let secondId = String(repeating: "2", count: 64)
        let records = [
            timelineMessage(
                id: firstId,
                groupIdHex: "group",
                sender: String(repeating: "b", count: 64),
                plaintext: "started",
                kind: 1311,
                tags: [MessageTagFfi(values: ["stream", "abcd"])],
                recordedAt: 1
            ),
            timelineMessage(
                id: secondId,
                groupIdHex: "group",
                sender: String(repeating: "a", count: 64),
                plaintext: "final answer",
                kind: 1111,
                tags: [MessageTagFfi(values: ["e", firstId]), MessageTagFfi(values: ["k", "1311"])],
                recordedAt: 2,
                thread: TimelineThreadRefFfi(rootMessageIdHex: firstId, parentMessageIdHex: firstId)
            ),
        ]
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: records, hasMoreBefore: false, hasMoreAfter: false)
        }

        _ = try ConversationTranscriptExport.export(
            client: runtime,
            accountRef: "Desktop Account",
            groupIdHex: "group",
            groupName: "Hermes 2",
            to: files.destination,
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            scratchDirectory: files.scratch
        )

        let json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: files.destination)) as? [String: Any]
        )
        let events = try #require(json["events"] as? [[String: Any]])
        #expect(json["v"] as? Int == 1)
        #expect(json["exported_at"] as? String == "2023-11-14T22:13:20Z")
        #expect(json["group_id_hex"] as? String == "group")
        #expect(json["group_name"] as? String == "Hermes 2")
        #expect(json["event_count"] as? Int == 2)
        #expect(events.compactMap { $0["message_id_hex"] as? String } == [firstId, secondId])
        #expect(events[0]["kind"] as? Int == 1311)
        #expect(events[1]["content"] as? String == "final answer")
        #expect(events[0]["thread_root_message_id_hex"] == nil)
        #expect(events[1]["thread_root_message_id_hex"] as? String == firstId)
        #expect(events[1]["thread_parent_message_id_hex"] as? String == firstId)
    }

    @Test func conversationTranscriptExportDeduplicatesAcrossPageBoundaries() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let oldest = timelineMessage(
            id: String(repeating: "1", count: 64),
            groupIdHex: "group",
            sender: String(repeating: "a", count: 64),
            plaintext: "oldest",
            recordedAt: 1
        )
        let boundary = timelineMessage(
            id: String(repeating: "2", count: 64),
            groupIdHex: "group",
            sender: String(repeating: "a", count: 64),
            plaintext: "boundary",
            recordedAt: 2
        )
        let newest = timelineMessage(
            id: String(repeating: "3", count: 64),
            groupIdHex: "group",
            sender: String(repeating: "a", count: 64),
            plaintext: "newest",
            recordedAt: 3
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { query in
            if query.before == nil {
                return TimelinePageFfi(
                    messages: [newest, boundary], hasMoreBefore: true, hasMoreAfter: false)
            }
            return TimelinePageFfi(
                messages: [boundary, oldest], hasMoreBefore: false, hasMoreAfter: true)
        }

        let result = try ConversationTranscriptExport.export(
            client: runtime,
            accountRef: "Desktop Account",
            groupIdHex: "group",
            groupName: "Test Group",
            to: files.destination,
            scratchDirectory: files.scratch
        )

        let json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: files.destination)) as? [String: Any]
        )
        let events = try #require(json["events"] as? [[String: Any]])
        #expect(result.eventCount == 3)
        #expect(events.compactMap { $0["content"] as? String } == ["oldest", "boundary", "newest"])
        #expect(events.compactMap { $0["index"] as? Int } == [0, 1, 2])
    }

    @Test func conversationTranscriptExportFailsWhenEmptyPageReportsMoreHistory() throws {
        // Regression for #139: an empty page returned with `hasMoreBefore == true` cannot
        // advance the `before` cursor, so the export must fail loudly rather than silently
        // truncating older history. The first page returns one message with more before it,
        // then the second page comes back empty while still claiming more history exists.
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let firstId = String(repeating: "1", count: 64)
        runtime.timelineMessagesHandler = { query in
            if query.before == nil {
                return TimelinePageFfi(
                    messages: [
                        timelineMessage(
                            id: firstId,
                            groupIdHex: "group",
                            sender: String(repeating: "a", count: 64),
                            plaintext: "newest",
                            recordedAt: 10
                        )
                    ],
                    hasMoreBefore: true,
                    hasMoreAfter: false
                )
            }
            return TimelinePageFfi(messages: [], hasMoreBefore: true, hasMoreAfter: false)
        }

        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        #expect(throws: ConversationTranscriptExport.ExportError.self) {
            try ConversationTranscriptExport.export(
                client: runtime,
                accountRef: "Desktop Account",
                groupIdHex: "group",
                groupName: "Test Group",
                to: files.destination,
                scratchDirectory: files.scratch
            )
        }
        #expect(!FileManager.default.fileExists(atPath: files.destination.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @Test func conversationTranscriptExportFailsWhenNonEmptyPageDoesNotAdvanceCursor() throws {
        // Regression for the sibling of #139: a *non-empty* page whose oldest message equals
        // the current `before` cursor while `hasMoreBefore == true` also cannot advance, so the
        // export must fail loudly rather than silently truncating older history. The first page
        // returns one message with more before it; the second page returns that same message
        // (same `timelineAt` + `messageIdHex`) while still claiming more history exists.
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let firstId = String(repeating: "1", count: 64)
        let boundary = timelineMessage(
            id: firstId,
            groupIdHex: "group",
            sender: String(repeating: "a", count: 64),
            plaintext: "newest",
            recordedAt: 10
        )
        // Every page returns only the boundary message, so after the first page the oldest
        // message always equals the current cursor and the loop can never make progress.
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [boundary], hasMoreBefore: true, hasMoreAfter: false)
        }

        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        #expect(throws: ConversationTranscriptExport.ExportError.self) {
            try ConversationTranscriptExport.export(
                client: runtime,
                accountRef: "Desktop Account",
                groupIdHex: "group",
                groupName: "Test Group",
                to: files.destination,
                scratchDirectory: files.scratch
            )
        }
        #expect(!FileManager.default.fileExists(atPath: files.destination.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @Test func conversationTranscriptExportStopsCleanlyWhenEmptyPageHasNoMoreHistory() throws {
        // The companion to the regression above: an empty page with `hasMoreBefore == false`
        // is genuinely done and must terminate the loop without throwing.
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let result = try ConversationTranscriptExport.export(
            client: runtime,
            accountRef: "Desktop Account",
            groupIdHex: "group",
            groupName: "Empty Group",
            to: files.destination,
            scratchDirectory: files.scratch
        )
        let json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: files.destination)) as? [String: Any]
        )
        #expect(result.eventCount == 0)
        #expect(json["event_count"] as? Int == 0)
        #expect((json["events"] as? [Any])?.isEmpty == true)
    }

    @Test func conversationTranscriptExportCancelsBeforeFetchingNextPage() async throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let firstId = String(repeating: "1", count: 64)
        let firstPageEntered = DispatchSemaphore(value: 0)
        let releaseFirstPage = DispatchSemaphore(value: 0)
        runtime.timelineMessagesHandler = { query in
            if query.before == nil {
                firstPageEntered.signal()
                _ = releaseFirstPage.wait(timeout: .now() + 5)
                return TimelinePageFfi(
                    messages: [
                        timelineMessage(
                            id: firstId,
                            groupIdHex: "group",
                            sender: String(repeating: "a", count: 64),
                            plaintext: "newest",
                            recordedAt: 10
                        )
                    ],
                    hasMoreBefore: true,
                    hasMoreAfter: false
                )
            }
            return TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        let exportTask = Task.detached { () throws -> Void in
            _ = try ConversationTranscriptExport.export(
                client: runtime,
                accountRef: "Desktop Account",
                groupIdHex: "group",
                groupName: "Test Group",
                to: files.destination,
                scratchDirectory: files.scratch
            )
        }
        #expect(await waitForSemaphore(firstPageEntered, timeout: .now() + 2) == .success)

        exportTask.cancel()
        releaseFirstPage.signal()

        do {
            try await exportTask.value
            Issue.record("Expected transcript export to throw CancellationError after cancellation")
        } catch is CancellationError {
            // Expected: cancellation should stop the pagination walk before the next FFI page.
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        #expect(runtime.timelineMessageQueries.count == 1)
        #expect(!FileManager.default.fileExists(atPath: files.destination.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @Test func conversationTranscriptExportCancelsAndCleansHighVolumeSpool() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let pageLimit = Int(ConversationTranscriptExport.pageLimit)
        let highVolumePageCount = 25
        let messageCount = pageLimit * highVolumePageCount
        let naturalExhaustionQueryCount = (messageCount + pageLimit - 1) / pageLimit
        let cancellationQueryCount = naturalExhaustionQueryCount - 1
        runtime.installMessages(
            (0..<messageCount).map { index in
                appMessage(
                    id: String(format: "%064x", index + 1),
                    groupIdHex: "group",
                    sender: String(repeating: "a", count: 64),
                    plaintext: "message \(index)",
                    kind: 9,
                    recordedAt: UInt64(index + 1)
                )
            },
            groupIdHex: "group"
        )

        #expect(throws: CancellationError.self) {
            _ = try ConversationTranscriptExport.export(
                client: runtime,
                accountRef: "Desktop Account",
                groupIdHex: "group",
                groupName: "Large Group",
                to: files.destination,
                scratchDirectory: files.scratch,
                checkCancellation: {
                    if runtime.timelineMessageQueries.count >= cancellationQueryCount {
                        throw CancellationError()
                    }
                }
            )
        }

        #expect(runtime.timelineMessageQueries.count == cancellationQueryCount)
        #expect(!FileManager.default.fileExists(atPath: files.destination.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @Test func conversationTranscriptExportSurfacesFileCreationFailureAndCleansScratch() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let missingDestination = files.root
            .appendingPathComponent("missing", isDirectory: true)
            .appendingPathComponent("transcript.json")
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        #expect(throws: ConversationTranscriptExport.ExportError.self) {
            try ConversationTranscriptExport.export(
                client: runtime,
                accountRef: "Desktop Account",
                groupIdHex: "group",
                groupName: "Test Group",
                to: missingDestination,
                scratchDirectory: files.scratch
            )
        }
        #expect(!FileManager.default.fileExists(atPath: missingDestination.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @Test func conversationTranscriptExportDoesNotStageBesideSelectedDestination() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        try Data("existing transcript".utf8).write(to: files.destination)
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        _ = try ConversationTranscriptExport.export(
            client: runtime,
            accountRef: "Desktop Account",
            groupIdHex: "group",
            groupName: "Test Group",
            to: files.destination,
            scratchDirectory: files.scratch,
            checkCancellation: {
                let names = try FileManager.default.contentsOfDirectory(atPath: files.root.path)
                if names.contains(where: { $0.hasSuffix(".partial") }) {
                    throw CancellationError()
                }
            }
        )
        let json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: files.destination)) as? [String: Any]
        )
        #expect(json["event_count"] as? Int == 0)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: files.root.path).sorted()
                == [files.destination.lastPathComponent, files.scratch.lastPathComponent].sorted()
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @Test func conversationTranscriptExportExcludesDecryptedScratchFromBackups() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        _ = try ConversationTranscriptExport.export(
            client: runtime,
            accountRef: "Desktop Account",
            groupIdHex: "group",
            groupName: "Test Group",
            to: files.destination,
            scratchDirectory: files.scratch,
            checkCancellation: {
                let scratchRoots = try FileManager.default.contentsOfDirectory(
                    at: files.scratch,
                    includingPropertiesForKeys: [.isExcludedFromBackupKey]
                )
                for scratchRoot in scratchRoots {
                    let values = try scratchRoot.resourceValues(forKeys: [.isExcludedFromBackupKey])
                    #expect(values.isExcludedFromBackup == true)
                }
            }
        )
    }

    @Test func conversationTranscriptExportAtomicallyReplacesExistingDestination() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        try Data("existing transcript".utf8).write(to: files.destination)
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        let result = try ConversationTranscriptExport.export(
            client: runtime,
            accountRef: "Desktop Account",
            groupIdHex: "group",
            groupName: "Test Group",
            to: files.destination,
            scratchDirectory: files.scratch
        )

        let json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: files.destination)) as? [String: Any]
        )
        #expect(result.eventCount == 0)
        #expect(json["event_count"] as? Int == 0)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: files.root.path).sorted()
                == [files.destination.lastPathComponent, files.scratch.lastPathComponent].sorted()
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @Test func conversationTranscriptExportPublishFailureRemovesPartialFile() throws {
        let files = try transcriptExportTestFiles()
        defer { try? FileManager.default.removeItem(at: files.root) }
        try FileManager.default.createDirectory(at: files.destination, withIntermediateDirectories: false)
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        runtime.timelineMessagesHandler = { _ in
            TimelinePageFfi(messages: [], hasMoreBefore: false, hasMoreAfter: false)
        }

        #expect(throws: ConversationTranscriptExport.ExportError.self) {
            try ConversationTranscriptExport.export(
                client: runtime,
                accountRef: "Desktop Account",
                groupIdHex: "group",
                groupName: "Test Group",
                to: files.destination,
                scratchDirectory: files.scratch
            )
        }
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: files.destination.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: files.root.path).sorted()
                == [files.destination.lastPathComponent, files.scratch.lastPathComponent].sorted()
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.scratch.path).isEmpty)
    }

    @MainActor
    @Test func messageDebugMetadataSummarizesTimelineKindAndId() async throws {
        let message = MessageItem(
            id: "abcdef0123456789abcdef0123456789",
            senderName: "Agent",
            body: "Working",
            sentAt: Date(timeIntervalSince1970: 1_800),
            timelineAt: 1_234,
            timelineKind: 12_345,
            isOutgoing: false,
            presentation: .agentOperation
        )

        #expect(message.debugTitle == "kind 12345 - agent-operation")
        #expect(message.debugDetail.hasSuffix(" - 1234"))
    }

    @MainActor
    @Test func messageDebugMetadataIncludesSourceAndReplyIdsWhenPresent() async throws {
        let sourceId = "sourceabcdef0123456789abcdef0123456789"
        let replyTargetId = "replyabcdef0123456789abcdef0123456789"
        let page = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "localabcdef0123456789abcdef0123456789",
                    sourceMessageIdHex: sourceId,
                    groupIdHex: "group",
                    sender: "alice",
                    plaintext: "Unsupported reply body",
                    kind: 12_345,
                    recordedAt: 1_700_000_000,
                    replyToMessageIdHex: replyTargetId
                )
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )

        let message = try #require(MessageItem.timeline(from: page, activeAccountIdHex: "self").first)

        #expect(message.presentation == .unsupported)
        #expect(message.replyContext == nil)
        #expect(message.debugDetail.contains("source \(DisplayText.short(sourceId, head: 10, tail: 8))"))
        #expect(message.debugDetail.contains("reply \(DisplayText.short(replyTargetId, head: 10, tail: 8))"))
    }

    @MainActor
    @Test func chatSwitchPreservesDraftTextPerConversation() async throws {
        let state = WorkspaceState.preview()
        let design = ChatItem.samples[0]
        let nvk = ChatItem.samples[1]

        #expect(state.selectedChat?.id == design.id)
        state.draftText = "Design reply in progress"

        state.selectChat(nvk)
        #expect(state.draftText.isEmpty)
        state.draftText = "NVK reply in progress"

        state.selectChat(design)
        #expect(state.draftText == "Design reply in progress")

        state.selectChat(nvk)
        #expect(state.draftText == "NVK reply in progress")
    }

    @MainActor
    @Test func chatSwitchPreservesReplyDraftContextPerConversation() async throws {
        let state = WorkspaceState.preview()
        let design = ChatItem.samples[0]
        let nvk = ChatItem.samples[1]
        let designReply = MessageItem(
            id: "design-parent",
            senderName: "NVK",
            body: "Design plan",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            isOutgoing: false
        )
        let nvkReply = MessageItem(
            id: "nvk-parent",
            senderName: "NVK",
            body: "Direct ping",
            sentAt: Date(timeIntervalSince1970: 1_700_000_010),
            isOutgoing: false
        )

        #expect(state.selectedChat?.id == design.id)
        state.startReply(to: designReply)

        state.selectChat(nvk)
        #expect(state.replyDraftContext == nil)
        state.startReply(to: nvkReply)

        state.selectChat(design)
        #expect(
            state.replyDraftContext
                == MessageReplyContext(
                    targetMessageId: "design-parent",
                    senderName: "NVK",
                    body: "Design plan"
                ))

        state.selectChat(nvk)
        #expect(
            state.replyDraftContext
                == MessageReplyContext(
                    targetMessageId: "nvk-parent",
                    senderName: "NVK",
                    body: "Direct ping"
                ))
    }

    @MainActor
    @Test func accountSwitchRestoresDraftTextWhenReturningToConversation() async throws {
        let state = WorkspaceState.preview()
        let design = ChatItem.samples[0]

        #expect(state.selectedChat?.id == design.id)
        state.draftText = "draft survives account hop"

        state.selectAccount(AccountItem.samples[1])
        #expect(state.activeAccountId == AccountItem.samples[1].id)
        #expect(state.draftText.isEmpty)

        state.selectAccount(AccountItem.samples[0])
        #expect(state.activeAccountId == AccountItem.samples[0].id)
        #expect(state.selectedChat?.id == design.id)
        #expect(state.draftText == "draft survives account hop")
    }

    @MainActor
    @Test func sharedConversationDraftsAreIsolatedPerAccount() async throws {
        let state = WorkspaceState.preview()
        let sharedChat = ChatItem.samples[1]

        state.selectChat(sharedChat)
        state.draftText = "primary account draft"

        state.selectAccount(AccountItem.samples[1])
        #expect(state.selectedChat?.id == sharedChat.id)
        #expect(state.draftText.isEmpty)
        state.draftText = "backup account draft"

        state.selectAccount(AccountItem.samples[0])
        state.selectChat(sharedChat)
        #expect(state.draftText == "primary account draft")

        state.selectAccount(AccountItem.samples[1])
        #expect(state.selectedChat?.id == sharedChat.id)
        #expect(state.draftText == "backup account draft")
    }

    @MainActor
    @Test func composerDraftChangesDebounceIntoLatestEncryptedBindingSave() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.selectedChat?.id == "group")
        runtime.clearSyncCallThreadRecords()

        state.draftText = "first"
        state.draftText = "latest"

        let didPersistLatest = await waitFor {
            runtime.storedMessageDraft(accountRef: account.label, groupIdHex: "group")?.content == "latest"
        }
        #expect(didPersistLatest)
        #expect(runtime.syncCallThreadRecord("saveMessageDraftInputsIfRevision") == [false])
    }

    @MainActor
    @Test func composerDraftRestoresTextMentionIdentityAndAttachmentAfterRestart() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(
            groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        )

        var firstState: WorkspaceState? = WorkspaceState(clientFactory: { runtime })
        await firstState?.bootstrap()
        #expect(firstState?.selectedChat?.id == "group")

        let visibleDraft = "Hi @Alice"
        firstState?.draftText = visibleDraft
        firstState?.composerMentionSelections = [
            ComposerMentionSelection(
                range: (visibleDraft as NSString).range(of: "@Alice"),
                displayText: "@Alice",
                npub: "npub1alyce"
            )
        ]
        let attachment = PendingMediaAttachment(
            id: UUID(uuidString: "4a31c735-b9cb-4af2-b8ef-85cf8fdc7711")!,
            fileName: "notes.txt",
            mediaType: "text/plain",
            data: Data("private notes".utf8),
            dim: nil
        )
        let firstDraftKey = try #require(firstState?.selectedComposerDraftKey)
        firstState?.appendPendingMediaAttachment(attachment, for: firstDraftKey)
        await firstState?.flushComposerDraftPersistence()

        let stored = try #require(
            runtime.storedMessageDraft(accountRef: account.label, groupIdHex: "group")
        )
        #expect(stored.content == "Hi @npub1alyce")
        #expect(stored.mediaAttachments.map(\.plaintext) == [Data("private notes".utf8)])
        firstState = nil

        let restoredState = WorkspaceState(clientFactory: { runtime })
        await restoredState.bootstrap()

        #expect(restoredState.draftText == visibleDraft)
        #expect(restoredState.composerMentionSelections.count == 1)
        #expect(restoredState.composerMentionSelections.first?.npub == "npub1alyce")
        #expect(restoredState.pendingMediaAttachments == [attachment])

        // Drafts persist plaintext, not Blossom references, and neither staging nor restore
        // pre-uploads to Blossom ahead of Send.
        await Task.yield()
        #expect(runtime.uploadMediaCallCount == 0)
        #expect(restoredState.canSend)
    }

    @MainActor
    @Test func liveComposerEditWinsOverHeldPersistentDraftRestore() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.installMessageDraft(
            MessageDraftFfi(
                groupIdHex: "group",
                content: "stale persisted text",
                replyToMessageIdHex: nil,
                mediaAttachments: [],
                createdAtMs: 1,
                updatedAtMs: 1
            ),
            accountRef: account.label
        )
        runtime.messageDraftReadGateEnabled = true
        let state = WorkspaceState(clientFactory: { runtime })

        let bootstrapTask = Task { await state.bootstrap() }
        let didReachRead = await waitFor { runtime.didReachMessageDraftReadGate }
        #expect(didReachRead)
        #expect(state.selectedChat?.id == "group")

        state.draftText = "new local text"
        runtime.releaseMessageDraftReadGate()
        await bootstrapTask.value

        #expect(state.draftText == "new local text")
        await state.flushComposerDraftPersistence()
        #expect(
            runtime.storedMessageDraft(accountRef: account.label, groupIdHex: "group")?.content
                == "new local text"
        )
    }

    @MainActor
    @Test func secondDraftRestoreCallerWaitsForTheInFlightRead() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.installMessageDraft(
            MessageDraftFfi(
                groupIdHex: "group",
                content: "saved text",
                replyToMessageIdHex: nil,
                mediaAttachments: [],
                createdAtMs: 1,
                updatedAtMs: 1
            ),
            accountRef: account.label
        )
        runtime.messageDraftReadGateEnabled = true
        let state = WorkspaceState(clientFactory: { runtime })

        let bootstrapTask = Task { await state.bootstrap() }
        let didReachRead = await waitFor { runtime.didReachMessageDraftReadGate }
        #expect(didReachRead)
        let accountId = try #require(state.activeAccountId)

        // The conversation focuses its composer after this returns, so it must not return while
        // the field is still empty.
        let secondCaller = Task { @MainActor in
            await state.restoreComposerDraftIfNeeded(accountId: accountId, groupIdHex: "group")
            return state.draftText
        }
        // Let the second caller reach the restore while the read is still held.
        await Task.yield()
        runtime.releaseMessageDraftReadGate()

        #expect(await secondCaller.value == "saved text")
        await bootstrapTask.value
    }

    @MainActor
    @Test func successfulSendDeletesPersistedComposerDraft() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        state.draftText = "send once"
        await state.flushComposerDraftPersistence()
        #expect(runtime.storedMessageDraft(accountRef: account.label, groupIdHex: "group") != nil)
        runtime.clearSyncCallThreadRecords()

        await state.sendDraft()
        await Self.settleOutgoingTextSends(state)

        #expect(runtime.sentText?.text == "send once")
        #expect(state.draftText.isEmpty)
        #expect(runtime.storedMessageDraft(accountRef: account.label, groupIdHex: "group") == nil)
        #expect(runtime.syncCallThreadRecord("clearMessageDraftIfRevision") == [false])
    }

    @MainActor
    @Test func reloadChatsPrunesDraftsForRemovedConversations() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup(), directGroup()])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let didLoadBothChats = await waitFor {
            Set(state.activeChats.map(\.id)) == ["group", "direct-group"]
        }
        #expect(didLoadBothChats)

        guard let groupChat = state.activeChats.first(where: { $0.id == "group" }) else {
            Issue.record("Expected group chat")
            return
        }
        state.selectChat(groupChat)
        state.draftText = "draft for removed group"

        runtime.installGroups([directGroup()])
        await state.reloadChats()
        #expect(state.activeChats.map(\.id) == ["direct-group"])

        runtime.installGroups([messageGroup(), directGroup()])
        await state.reloadChats()
        guard let restoredGroupChat = state.activeChats.first(where: { $0.id == "group" }) else {
            Issue.record("Expected restored group chat")
            return
        }
        state.selectChat(restoredGroupChat)

        #expect(state.draftText.isEmpty)
    }

    @MainActor
    @Test func newChatComposerOpensInChatColumnWithoutChangingDetailSelection() async throws {
        let state = WorkspaceState.preview()
        let selection = state.selection
        state.draftText = "half-written message"

        state.showNewChat()

        #expect(state.isNewChatComposerVisible)
        #expect(state.selection == selection)
        #expect(state.draftText == "half-written message")
    }

    @MainActor
    @Test func startVoiceRecordingIgnoresConcurrentInvocationWhilePreparing() async {
        // #391: a second mic tap during the permission await must not start another recorder.
        let state = WorkspaceState.preview()
        state.isPreparingVoiceRecording = true

        await state.startVoiceRecording()

        #expect(state.isPreparingVoiceRecording)
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecorder == nil)
        #expect(state.voiceRecordingURL == nil)
    }

    @MainActor
    @Test func startVoiceRecordingDoesNotResumeAfterNavigationDuringPermissionAwait() async throws {
        // #441: a suspended mic-permission await must not resume after navigation tears down the
        // composer, including when the user returns to the same chat before granting access.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup()])
        let microphoneGate = SuspendingMicrophoneAccessGate()
        let state = WorkspaceState(
            microphoneAccessProvider: { await microphoneGate.provider() },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        guard let chat = state.activeChats.first(where: { $0.id == "group" }) else {
            Issue.record("Expected group chat")
            return
        }
        state.selectChat(chat)

        let recordingTask = Task { await state.startVoiceRecording() }
        #expect(await microphoneGate.waitUntilRequested())
        #expect(state.isPreparingVoiceRecording)

        state.showSettings(.profile)
        state.selectChat(chat)

        microphoneGate.grantAccess()
        #expect(await recordingTask.value == nil)

        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecorder == nil)
        #expect(state.voiceRecordingURL == nil)
        #expect(state.voiceRecordingMeterTask == nil)

        // A denial that lands after the user left the chat has no composer to be said over.
        let deniedTask = Task { await state.startVoiceRecording() }
        #expect(await microphoneGate.waitUntilRequested())
        state.showSettings(.profile)
        microphoneGate.denyAccess()
        #expect(await deniedTask.value == nil)
    }

    @MainActor
    @Test func deniedMicrophoneIsReportedToTheComposerThatAsked() async throws {
        // The conversation pane never drew `lastError`, so a refused microphone looked like a dead
        // button. The refusal comes back to the composer instead, which says it with a way to fix it.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroups([messageGroup()])
        let microphoneGate = SuspendingMicrophoneAccessGate()
        let state = WorkspaceState(
            microphoneAccessProvider: { await microphoneGate.provider() },
            clientFactory: { runtime }
        )
        await state.bootstrap()
        let chat = try #require(state.activeChats.first(where: { $0.id == "group" }))
        state.selectChat(chat)

        let deniedTask = Task { await state.startVoiceRecording() }
        #expect(await microphoneGate.waitUntilRequested())
        microphoneGate.denyAccess()

        #expect(await deniedTask.value == .microphoneDenied)
        #expect(!state.isRecordingVoiceMessage)
        #expect(VoiceRecordingStartFailure.microphoneDenied.opensMicrophoneSettings)
    }

    @MainActor
    @Test func voiceRecordingDrawsItsTailButSendsTheWholeTakesWaveform() {
        // The live strip shows the last few seconds, so the window it draws is capped. The waveform
        // stored on the sent message is not that window: it is the shape of the whole recording, and
        // reading the capped window meant a two-minute voice note shipped with the waveform of its
        // final seconds. Both are fed from one metering tick, so this pins that the tail stays a
        // tail and the history keeps everything.
        let state = WorkspaceState.preview()
        let overrun = VoiceRecordingWaveform.maximumWindowSampleCount + 20
        let interval = VoiceRecordingLevelMeter.sampleIntervalSeconds

        for index in 0..<overrun {
            // Alternating levels, so a history that had silently become the window would show up as
            // a flat run rather than passing on count alone. One bar's worth of audio per call, so
            // each call owes exactly one bar.
            let quiet = index.isMultiple(of: 2)
            state.appendVoiceRecordingLevels(
                averagePower: quiet ? -44 : -14,
                peakPower: quiet ? -40 : -9,
                recordedSeconds: Double(index + 1) * interval
            )
        }

        #expect(state.voiceRecordingSamples.count == VoiceRecordingWaveform.maximumWindowSampleCount)
        #expect(state.voiceRecordingHistory.count == overrun)
        #expect(
            state.voiceRecordingSamples
                == Array(
                    state.voiceRecordingHistory.suffix(VoiceRecordingWaveform.maximumWindowSampleCount))
        )
        #expect(Set(state.voiceRecordingHistory).count > 2)

        // Teardown has to clear both, or the next recording starts with the last one's bars and sends
        // the last one's waveform.
        state.resetVoiceRecording(deleteFile: false)
        #expect(state.voiceRecordingSamples.isEmpty)
        #expect(state.voiceRecordingHistory.isEmpty)
    }

    @MainActor
    @Test func voiceRecordingStripAdvancesWithTheAudioNotWithTheMeteringTicks() {
        // The strip's horizontal speed is one bar per 40 ms of recorded sound. A metering tick that
        // arrives late owes the bars its silence earned, and one that fires twice for the same audio
        // owes none — so the waveform cannot speed up when the main actor is busy, which is what made
        // it accelerate when each wakeup appended exactly one bar and animated the travel.
        let state = WorkspaceState.preview()
        let interval = VoiceRecordingLevelMeter.sampleIntervalSeconds

        state.appendVoiceRecordingLevels(averagePower: -20, peakPower: -14, recordedSeconds: interval)
        #expect(state.voiceRecordingHistory.count == 1)

        // A duplicate tick for the same moment of audio adds nothing.
        state.appendVoiceRecordingLevels(averagePower: -20, peakPower: -14, recordedSeconds: interval)
        #expect(state.voiceRecordingHistory.count == 1)

        // A tick four intervals late catches the strip up to the audio exactly.
        state.appendVoiceRecordingLevels(averagePower: -20, peakPower: -14, recordedSeconds: interval * 5)
        #expect(state.voiceRecordingHistory.count == 5)

        // And one second of audio is always 25 bars, however many ticks delivered it.
        state.appendVoiceRecordingLevels(averagePower: -20, peakPower: -14, recordedSeconds: 1)
        #expect(state.voiceRecordingHistory.count == Int(1 / interval))

        state.resetVoiceRecording(deleteFile: false)
    }

    @MainActor
    @Test func showSettingsStopsInProgressVoiceRecording() throws {
        // #311: navigating to Settings removes the composer (its Stop/Cancel buttons) from the
        // hierarchy; it must also stop the recorder so the mic is not left hot with no control.
        let state = WorkspaceState.preview()
        let url = try armInProgressVoiceRecording(on: state)

        state.showSettings(.profile)

        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecorder == nil)
        #expect(state.voiceRecordingURL == nil)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(state.voiceRecordingSamples.isEmpty)
        #expect(state.voiceRecordingDurationSeconds == 0)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func showNewChatStopsInProgressVoiceRecording() throws {
        // #311: opening the new-chat composer also swaps out the conversation composer, so the
        // recorder must be torn down on this path too.
        let state = WorkspaceState.preview()
        let url = try armInProgressVoiceRecording(on: state)

        state.showNewChat()

        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func selectChatStopsInProgressVoiceRecording() throws {
        // Regression guard for the existing `selectChat` cancellation now routed through the
        // shared `leaveActiveConversation()` teardown (#311).
        let state = WorkspaceState.preview()
        let url = try armInProgressVoiceRecording(on: state)
        guard let otherChat = state.activeChats.first(where: { $0.id != state.selectedChat?.id }) else {
            Issue.record("Expected a second chat to switch to")
            return
        }

        state.selectChat(otherChat)

        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func decliningSelectedGroupInviteLeavesActiveConversation() async throws {
        let account = desktopAccount()
        var details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        details.group.pendingConfirmation = true
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(details)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let selectedChat = try #require(state.selectedChat)
        let recordingURL = try armInProgressVoiceRecording(on: state)
        defer { state.cancelVoiceRecording() }
        let transcriptExportTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        state.groupTranscriptExportTask = transcriptExportTask
        defer { transcriptExportTask.cancel() }

        await state.declineGroupInvite(for: selectedChat)

        #expect(state.selection != .chat(selectedChat.id))
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: recordingURL.path))
        #expect(transcriptExportTask.isCancelled)
        transcriptExportTask.cancel()
        await transcriptExportTask.value
    }

    @MainActor
    @Test func deletingSelectedGroupLocallyLeavesActiveConversation() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroupDetails(groupDetailsFixture(selfAccountIdHex: account.accountIdHex))
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let selectedChat = try #require(state.selectedChat)
        let recordingURL = try armInProgressVoiceRecording(on: state)
        defer { state.cancelVoiceRecording() }
        let transcriptExportTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        state.groupTranscriptExportTask = transcriptExportTask
        defer { transcriptExportTask.cancel() }

        await state.deleteGroupLocally(groupIdHex: selectedChat.id)

        #expect(runtime.locallyDeletedGroupIds == [selectedChat.id])
        #expect(state.selection != .chat(selectedChat.id))
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: recordingURL.path))
        #expect(transcriptExportTask.isCancelled)
        transcriptExportTask.cancel()
        await transcriptExportTask.value
    }

    @MainActor
    @Test func activeAccountNotificationResponseStopsInProgressVoiceRecordingBeforeChatSwitch() async throws {
        // #374: tapping a same-account notification is an implicit chat switch. It must run
        // the same conversation teardown as `selectChat` before the composer belongs to the
        // notified chat, or a live recording/transcript export from chat A can continue under
        // chat B.
        let state = WorkspaceState.preview()
        let account = try #require(state.activeAccount)
        let currentChatId = try #require(state.selectedChat?.id)
        let targetChat = try #require(state.activeChats.first { $0.id != currentChatId })
        let url = try armInProgressVoiceRecording(on: state)
        let transcriptExportTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        state.groupTranscriptExportTask = transcriptExportTask
        defer { transcriptExportTask.cancel() }

        state.handleNotificationResponse([
            "groupIdHex": targetChat.id,
            "accountIdHex": account.accountIdHex,
            "accountRef": account.accountRef,
        ])

        #expect(state.selection == .chat(targetChat.id))
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(transcriptExportTask.isCancelled)
        await transcriptExportTask.value
    }

    @MainActor
    @Test func unresolvableAccountNotificationResponseStopsInProgressVoiceRecordingForActiveChat() throws {
        // The fallback path for stale/missing notification account metadata still allows a chat
        // owned by the active account. That same-account switch must not bypass teardown either.
        let state = WorkspaceState.preview()
        let currentChatId = try #require(state.selectedChat?.id)
        let targetChat = try #require(state.activeChats.first { $0.id != currentChatId })
        let url = try armInProgressVoiceRecording(on: state)

        state.handleNotificationResponse(["groupIdHex": targetChat.id])

        #expect(state.selection == .chat(targetChat.id))
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func aSelectedChatGoneFromTheListStopsInProgressVoiceRecordingBeforeAutoReselection() async throws {
        // #362: a new chat list can come without the selected chat and auto-select a different
        // conversation. That implicit navigation must tear down active conversation resources
        // before the composer belongs to the new chat, or finishing would file chat A's audio
        // under chat B and transcript export pagination would continue after leaving chat A.
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var other = messageGroup()
        other.groupIdHex = "other-group"
        runtime.installGroups([messageGroup(), other])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let removedChatId = try #require(state.selectedChat?.id)
        let url = try armInProgressVoiceRecording(on: state)
        let transcriptExportTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        state.groupTranscriptExportTask = transcriptExportTask
        defer { transcriptExportTask.cancel() }

        runtime.installGroups([messageGroup(), other].filter { $0.groupIdHex != removedChatId })
        await state.reloadChats(forceFreshSnapshot: true)

        #expect(state.selection != .chat(removedChatId))
        #expect(state.selectedChat != nil)
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(transcriptExportTask.isCancelled)
        await transcriptExportTask.value
    }

    @MainActor
    @Test func removingLastSelectedChatClearsSelection() async throws {
        // A new chat list without the selected chat, and with no other to show, clears the selection.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.activeChats.first)
        #expect(state.selection == .chat(chat.id))

        runtime.installGroups([])
        await state.reloadChats(forceFreshSnapshot: true)

        #expect(state.activeChats.isEmpty)
        #expect(state.selectedChat == nil)
        #expect(state.selection == nil)
    }

    @MainActor
    @Test func archivingLastSelectedChatClearsSelection() async throws {
        // Incremental archive delta (`moveChatToArchived`) with no replacement chat clears selection.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let chat = try #require(state.activeChats.first)
        #expect(state.selection == .chat(chat.id))

        await state.applyChatRow(
            ChatListRowFfi(
                groupIdHex: chat.id,
                archived: true,
                pendingConfirmation: false,
                title: "Test Group",
                groupName: "Test Group",
                avatarUrl: nil,
                avatar: nil,
                lastMessage: ChatListMessagePreviewFfi(
                    messageIdHex: "preview",
                    sender: account.accountIdHex,
                    senderDisplayName: nil,
                    plaintext: "Only chat message",
                    contentTokens: emptyMarkdownDocument(),
                    kind: 9,
                    timelineAt: 1_700_000_000,
                    deleted: false
                ),
                unreadCount: 0,
                hasUnread: false,
                unreadMentionCount: 0,
                unreadMention: false,
                firstUnreadMessageIdHex: nil,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: nil,
                updatedAt: 1_700_000_000,
                selfMembership: .member
            ),
            account: activeAccount
        )

        #expect(state.activeChats.isEmpty)
        #expect(state.archivedChats.count == 1)
        #expect(state.selectedChat == nil)
        #expect(state.selection == nil)
    }

    @MainActor
    @Test func restoredReplyDraftHydratesRegardlessOfWindowArrivalOrder() async throws {
        // Restoring a persisted reply draft must hydrate its sender and body preview whether the
        // conversation window arrives after the draft restore or was already installed before it.
        let account = desktopAccount()
        let aliceId = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installGroup(messageGroup())
        runtime.installMessageDraft(
            MessageDraftFfi(
                groupIdHex: "group",
                content: "following up",
                replyToMessageIdHex: "target-msg",
                mediaAttachments: [],
                createdAtMs: 1,
                updatedAtMs: 1
            ),
            accountRef: account.label
        )
        let targetPage = TimelinePageFfi(
            messages: [
                timelineMessage(
                    id: "target-msg",
                    groupIdHex: "group",
                    sender: aliceId,
                    plaintext: "Original question",
                    recordedAt: 1_700_000_000
                )
            ],
            hasMoreBefore: false,
            hasMoreAfter: false
        )
        let senderProfiles = [
            aliceId: ChatPeerProfile(accountIdHex: aliceId, publishedName: "Alice", pictureURL: nil)
        ]

        // Order 1: draft restores first, then conversation window arrives.
        let draftFirst = WorkspaceState(clientFactory: { runtime })
        await draftFirst.bootstrap()
        let accountA = try #require(draftFirst.activeAccount)
        await draftFirst.restoreComposerDraftIfNeeded(accountId: accountA.id, groupIdHex: "group")
        #expect(draftFirst.replyDraftContext?.targetMessageId == "target-msg")
        #expect(draftFirst.replyDraftContext?.senderName == L10n.string("Reply"))

        await draftFirst.applyTimelineWindow(
            targetPage,
            groupIdHex: "group",
            account: accountA,
            client: runtime,
            preparedSenderProfiles: senderProfiles,
            marksLatestRowRead: false
        )
        #expect(
            draftFirst.replyDraftContext
                == MessageReplyContext(
                    targetMessageId: "target-msg",
                    senderName: "Alice",
                    body: "Original question"
                ))

        // Order 2: conversation window arrives first, then draft restores.
        let runtimeWindowFirst = FakeMarmotRuntime(accounts: [account])
        runtimeWindowFirst.installGroup(messageGroup())
        let windowFirst = WorkspaceState(clientFactory: { runtimeWindowFirst })
        await windowFirst.bootstrap()
        let accountB = try #require(windowFirst.activeAccount)
        // Clear the settled empty-restore marker so a freshly installed draft restores after the window.
        windowFirst.composerDraftRestores.removeAll()
        runtimeWindowFirst.installMessageDraft(
            MessageDraftFfi(
                groupIdHex: "group",
                content: "following up",
                replyToMessageIdHex: "target-msg",
                mediaAttachments: [],
                createdAtMs: 1,
                updatedAtMs: 1
            ),
            accountRef: account.label
        )
        await windowFirst.applyTimelineWindow(
            targetPage,
            groupIdHex: "group",
            account: accountB,
            client: runtimeWindowFirst,
            preparedSenderProfiles: senderProfiles,
            marksLatestRowRead: false
        )
        await windowFirst.restoreComposerDraftIfNeeded(accountId: accountB.id, groupIdHex: "group")
        #expect(
            windowFirst.replyDraftContext
                == MessageReplyContext(
                    targetMessageId: "target-msg",
                    senderName: "Alice",
                    body: "Original question"
                ))
    }

    @MainActor
    @Test func resetToNewInstallStateStopsInProgressVoiceRecording() throws {
        // #311: the full local-data teardown must also release the recorder so a wipe cannot
        // leave the microphone active or plaintext audio writes running in the old state.
        let state = WorkspaceState.preview()
        let url = try armInProgressVoiceRecording(on: state)

        state.resetToNewInstallState(storageRootPath: TestStorageRoot.isolated.resolvedPath())

        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func resetToNewInstallStateClearsComposeContacts() {
        let state = WorkspaceState.preview()
        state.composeContacts = [
            ComposeContact(
                accountIdHex: String(repeating: "2", count: 64),
                npub: "npub1accountacontact",
                displayName: "Account A contact",
                pictureURL: "https://example.com/account-a.png",
                lastActivity: Date()
            )
        ]
        state.isLoadingComposeContacts = true
        state.composeContactsGeneration = 41

        state.resetToNewInstallState(storageRootPath: TestStorageRoot.isolated.resolvedPath())

        #expect(state.composeContacts.isEmpty)
        #expect(!state.isLoadingComposeContacts)
        #expect(state.composeContactsGeneration == 42)
    }

    @MainActor
    @Test func resetToNewInstallStateClearsConversationMetadata() {
        let state = WorkspaceState.preview()
        state.conversationMetadataByChat["shared-group"] = ConversationMetadata(
            memberCount: 3,
            disappearingMessageSecs: 60,
            isSelfAdmin: true
        )
        state.conversationMetadataGenerationByChat["shared-group"] = 41

        state.resetToNewInstallState(storageRootPath: TestStorageRoot.isolated.resolvedPath())

        // A full local-data wipe must not retain metadata describing the departed identity's
        // group role, membership, or disappearing-message timer. See #628.
        #expect(state.conversationMetadataByChat.isEmpty)
        #expect(state.conversationMetadataGenerationByChat.isEmpty)
    }

    @MainActor
    @Test func endedMembershipRowUpdateStopsInProgressVoiceRecording() async throws {
        // A removal can land while the user is recording in that very chat. The
        // membership-ended notice then replaces the composer (and its Stop/Cancel
        // controls), so the chat-list row update must also tear down the recorder —
        // the mic must never stay hot with no visible way to stop it (#311).
        let state = WorkspaceState.preview()
        let account = AccountItem.samples[0]
        let selectedChatId = try #require(state.selectedChat?.id)
        let url = try armInProgressVoiceRecording(on: state)

        await state.applyChatRow(
            chatListRow(
                groupIdHex: selectedChatId,
                title: "Marmot Design",
                preview: "you were removed",
                sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                timelineAt: 1_700_000_000,
                selfMembership: .removed
            ),
            account: account
        )

        #expect(state.selectedChat?.selfMembership == .removed)
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func removedSelectedChatFullSnapshotStopsInProgressVoiceRecordingAndClearsPerChatState() async throws {
        // #507: a reconnect full snapshot can omit the selected chat entirely (not just flip
        // membership). applyChatRows must run the same per-chat teardown and selected-chat
        // transition as removeChat, or selection, recording, transcript export, and cached
        // timeline state can linger after the conversation disappears.
        let state = WorkspaceState.preview()
        let account = AccountItem.samples[0]
        let removedChatId = try #require(state.selectedChat?.id)
        let sender = "alice1234567890alice1234567890alice1234567890alice1234567890"
        let url = try armInProgressVoiceRecording(on: state)
        let transcriptExportTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        state.groupTranscriptExportTask = transcriptExportTask
        defer { transcriptExportTask.cancel() }

        state.cachedMessageChatIds.insert(removedChatId)
        let removedTimelineStore = try #require(state.messageTimelineStores[removedChatId])
        #expect(!removedTimelineStore.messages.isEmpty)
        state.timelinePagingByChat[removedChatId] = TimelinePagingState(
            hasMoreBefore: true,
            hasMoreAfter: false,
            isLoadingBefore: false,
            isLoadingAfter: false
        )
        state.timelineInitialLoadGroupId = removedChatId
        let marker = ReadMarker(sentAt: Date(), messageId: "m-removed")
        state.lastMarkedReadMarkers[removedChatId] = marker
        state.lastConfirmedReadMarkers[removedChatId] = marker

        await state.applyChatRows(
            [
                chatListRow(
                    groupIdHex: "chat-nvk",
                    title: "NVK",
                    preview: "Let's keep the left rail fast for account switching.",
                    sender: sender,
                    timelineAt: 1_700_000_001
                ),
                chatListRow(
                    groupIdHex: "chat-relays",
                    title: "Relay Ops",
                    preview: "EU and US White Noise relays both caught up on the last run.",
                    sender: sender,
                    timelineAt: 1_700_000_002
                ),
            ],
            account: account
        )

        #expect(state.selection != .chat(removedChatId))
        #expect(state.selection == .chat("chat-relays"))
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(transcriptExportTask.isCancelled)
        await transcriptExportTask.value
        #expect(!state.cachedMessageChatIds.contains(removedChatId))
        #expect(state.messageTimelineStores[removedChatId] == nil)
        #expect(removedTimelineStore.messages.isEmpty)
        #expect(state.timelinePagingByChat[removedChatId] == nil)
        #expect(state.timelineInitialLoadGroupId != removedChatId)
        #expect(state.lastMarkedReadMarkers[removedChatId] == nil)
        #expect(state.lastConfirmedReadMarkers[removedChatId] == nil)
    }

    @MainActor
    @Test func endedMembershipBulkRowsUpdateStopsInProgressVoiceRecording() async throws {
        // Sibling of the single-row test above for the bulk snapshot/reconnect path
        // (`applyChatRows`), which also carries membership flips (#311).
        let state = WorkspaceState.preview()
        let account = AccountItem.samples[0]
        let selectedChatId = try #require(state.selectedChat?.id)
        let url = try armInProgressVoiceRecording(on: state)

        await state.applyChatRows(
            [
                chatListRow(
                    groupIdHex: selectedChatId,
                    title: "Marmot Design",
                    preview: "you were removed",
                    sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                    timelineAt: 1_700_000_000,
                    selfMembership: .removed
                )
            ],
            account: account
        )

        #expect(state.selectedChat?.selfMembership == .removed)
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func remoteDisbandRowUpdateStopsInProgressVoiceRecording() async throws {
        // Another admin can end the group while this account is still a member and recording in
        // it. The lifecycle notice replaces the composer just as the membership-ended one does,
        // so the row update that carries `disbanding` must release the recorder too (#311).
        let state = WorkspaceState.preview()
        let account = AccountItem.samples[0]
        let selectedChatId = try #require(state.selectedChat?.id)
        let url = try armInProgressVoiceRecording(on: state)

        await state.applyChatRow(
            chatListRow(
                groupIdHex: selectedChatId,
                title: "Marmot Design",
                preview: "ending",
                sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                timelineAt: 1_700_000_000,
                disbanding: true
            ),
            account: account
        )

        #expect(state.selectedChat?.selfMembership == .member)
        #expect(state.selectedChat?.lifecycle == .ending)
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func endedGroupBulkRowsUpdateStopsInProgressVoiceRecording() async throws {
        // Bulk snapshot sibling of the test above, for a group that has already reached its
        // terminal state by the time a reconnect snapshot lands.
        let state = WorkspaceState.preview()
        let account = AccountItem.samples[0]
        let selectedChatId = try #require(state.selectedChat?.id)
        let url = try armInProgressVoiceRecording(on: state)

        await state.applyChatRows(
            [
                chatListRow(
                    groupIdHex: selectedChatId,
                    title: "Marmot Design",
                    preview: "ended",
                    sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                    timelineAt: 1_700_000_000,
                    lifecycleState: .disbanded
                )
            ],
            account: account
        )

        #expect(state.selectedChat?.lifecycle == .ended)
        #expect(!state.isRecordingVoiceMessage)
        #expect(state.voiceRecordingMeterTask == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test func anActiveGroupRowUpdateKeepsTheRecording() async throws {
        // Negative control: an ordinary row update for the chat being recorded in leaves the
        // recorder alone, so the widened guard is not simply cancelling on every update.
        let state = WorkspaceState.preview()
        let account = AccountItem.samples[0]
        let selectedChatId = try #require(state.selectedChat?.id)
        _ = try armInProgressVoiceRecording(on: state)

        await state.applyChatRow(
            chatListRow(
                groupIdHex: selectedChatId,
                title: "Marmot Design",
                preview: "still here",
                sender: "alice1234567890alice1234567890alice1234567890alice1234567890",
                timelineAt: 1_700_000_000
            ),
            account: account
        )

        #expect(state.isRecordingVoiceMessage)
        state.cancelVoiceRecording()
    }

    @MainActor
    @Test func archivingChatPreservesComposerDraftAcrossSnapshotReload() async throws {
        // #466: a chat moved active→archived through the full-snapshot reload (`applyChatRows`)
        // must not be treated as removed — its per-conversation composer draft has to survive.
        let state = WorkspaceState.preview()
        let account = AccountItem.samples[0]
        let chatId = "draft-survives-archive"
        let sender = "alice1234567890alice1234567890alice1234567890alice1234567890"

        await state.applyChatRows(
            [chatListRow(groupIdHex: chatId, title: "Planning", preview: "hi", sender: sender, timelineAt: 1)],
            account: account
        )
        let activeChat = try #require(state.chatsByAccount[account.id]?.first { $0.id == chatId })
        state.selectChat(activeChat)
        state.draftText = "see you at 6"
        let draftKey = WorkspaceState.ComposerDraftKey(accountId: account.id, chatId: chatId)
        #expect(state.draftTextByConversation[draftKey] == "see you at 6")

        // Same chat, now archived, via a fresh snapshot.
        await state.applyChatRows(
            [
                ChatListRowFfi(
                    groupIdHex: chatId,
                    archived: true,
                    pendingConfirmation: false,
                    title: "Planning",
                    groupName: "",
                    avatarUrl: nil,
                    avatar: nil,
                    lastMessage: ChatListMessagePreviewFfi(
                        messageIdHex: "preview",
                        sender: sender,
                        senderDisplayName: nil,
                        plaintext: "hi",
                        contentTokens: emptyMarkdownDocument(),
                        kind: 9,
                        timelineAt: 1,
                        deleted: false
                    ),
                    unreadCount: 0,
                    hasUnread: false,
                    unreadMentionCount: 0,
                    unreadMention: false,
                    firstUnreadMessageIdHex: nil,
                    lastReadMessageIdHex: nil,
                    lastReadTimelineAt: nil,
                    updatedAt: 1,
                    selfMembership: .member
                )
            ],
            account: account
        )

        #expect(state.archivedChatsByAccount[account.id]?.contains { $0.id == chatId } == true)
        #expect(state.draftTextByConversation[draftKey] == "see you at 6")
        #expect(state.selection == nil)
        #expect(state.selectedChat == nil)
        #expect(!state.cachedMessageChatIds.contains(chatId))
    }

    @MainActor
    @Test func forwardingUsesAUniqueDurableClientTokenForEveryMessage() async throws {
        let account = AccountItem.samples[0]
        let source = ChatItem.samples[0]
        let target = ChatItem.samples[1]
        let messages = [
            MessageItem(
                id: "forward-one",
                senderName: "Alice",
                body: "First",
                sentAt: Date(timeIntervalSince1970: 1),
                isOutgoing: false
            ),
            MessageItem(
                id: "forward-two",
                senderName: "Alice",
                body: "Second",
                sentAt: Date(timeIntervalSince1970: 2),
                isOutgoing: false
            ),
            MessageItem(
                id: "failed", groupIdHex: source.id, sourceMessageIdHex: nil, senderName: "Me",
                body: "Unpublished", sentAt: Date(timeIntervalSince1970: 3), isOutgoing: true
            ),
        ]
        let runtime = FakeMarmotRuntime(accounts: [])
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [source, target]],
            messagesByChat: [source.id: messages],
            clientFactory: { runtime }
        )
        state.client = runtime
        state.activeAccountId = account.id
        state.selection = .chat(source.id)
        state.startForwarding(messages)
        let model = try #require(MessageForwardViewModel.live(workspace: state))

        #expect(model.skippedMessages.map(\.id) == ["failed"])
        model.forward(to: target)
        await model.waitUntilIdle()

        #expect(runtime.publishedTexts.map(\.text) == ["First", "Second"])
        #expect(runtime.sentTextClientTokens.count == 2)
        #expect(Set(runtime.sentTextClientTokens).count == 2)
        #expect(!state.isForwardPickerPresented)
        #expect(state.forwardingMessageIds.isEmpty)
    }

    @MainActor
    @Test func forwardingAcceptsAnInterruptedSendAfterDurableLocalAdmission() async throws {
        let account = AccountItem.samples[0]
        let source = ChatItem.samples[0]
        let target = ChatItem.samples[1]
        let message = MessageItem(
            id: "forward",
            senderName: "Alice",
            body: "Forward me",
            sentAt: Date(timeIntervalSince1970: 1),
            isOutgoing: false
        )
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.sendTextError = FakeMarmotRuntimeError.unused
        runtime.localSendStatusFallback = .queued(messageIdHex: "queued")
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [source, target]],
            messagesByChat: [source.id: [message]],
            clientFactory: { runtime }
        )
        state.client = runtime
        state.activeAccountId = account.id
        state.selection = .chat(source.id)
        state.startForwarding([message])
        let model = try #require(MessageForwardViewModel.live(workspace: state))

        model.forward(to: target)
        await model.waitUntilIdle()

        #expect(runtime.sentTextClientTokens.count == 1)
        #expect(!state.isForwardPickerPresented)
        #expect(state.forwardingMessageIds.isEmpty)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func messageSelectionInfoAndCancelReplyTrackBubbleTargets() throws {
        let state = WorkspaceState.preview()
        let first = MessageItem(
            id: "bubble-1",
            senderName: "Alice",
            body: "First",
            sentAt: Date(timeIntervalSince1970: 10),
            isOutgoing: false
        )
        let second = MessageItem(
            id: "bubble-2",
            senderName: "Bob",
            body: "Second",
            sentAt: Date(timeIntervalSince1970: 20),
            isOutgoing: true
        )
        let system = MessageItem(
            id: "sys-1",
            senderName: "",
            body: "Alice joined",
            sentAt: Date(timeIntervalSince1970: 30),
            isOutgoing: false,
            presentation: .groupSystem
        )

        state.beginMessageSelection(system)
        #expect(!state.isTimelineSelectionMode)

        state.beginMessageSelection(first)
        #expect(state.isTimelineSelectionMode)
        #expect(state.selectedTimelineMessageIds == [first.id])

        state.toggleMessageSelection(system)
        #expect(state.selectedTimelineMessageIds == [first.id])

        state.toggleMessageSelection(second)
        #expect(state.selectedTimelineMessageIds == [first.id, second.id])

        state.toggleMessageSelection(first)
        #expect(state.selectedTimelineMessageIds == [second.id])

        state.toggleMessageSelection(second)
        #expect(!state.isTimelineSelectionMode)

        state.showMessageInfo(first)
        #expect(state.messageInfoTarget?.id == first.id)

        state.startReply(to: first)
        #expect(state.replyDraftContext?.targetMessageId == first.id)
        state.cancelReply()
        #expect(state.replyDraftContext == nil)
    }

    @MainActor
    @Test func messageDeletionScopeExplanationReflectsCapabilityAndOwnership() {
        let state = WorkspaceState.preview()
        let ownMessage = MessageItem(
            id: "own-msg",
            senderName: "Me",
            body: "Mine",
            sentAt: Date(timeIntervalSince1970: 10),
            isOutgoing: true
        )
        let peerMessage = MessageItem(
            id: "peer-msg",
            senderName: "Alice",
            body: "Hers",
            sentAt: Date(timeIntervalSince1970: 20),
            isOutgoing: false
        )

        let peerNonAdminTarget = MessageDeletionTarget(
            message: peerMessage,
            accountId: "acct",
            accountRef: "acct",
            groupIdHex: "g1",
            isDirectConversation: false,
            isSelfGroupAdmin: false
        )
        let ownTarget = MessageDeletionTarget(
            message: ownMessage,
            accountId: "acct",
            accountRef: "acct",
            groupIdHex: "g1",
            isDirectConversation: false,
            isSelfGroupAdmin: false
        )
        let peerAdminTarget = MessageDeletionTarget(
            message: peerMessage,
            accountId: "acct",
            accountRef: "acct",
            groupIdHex: "g1",
            isDirectConversation: false,
            isSelfGroupAdmin: true
        )

        #expect(
            state.messageDeletionScopeExplanation(peerNonAdminTarget)
                == L10n.string("This message will be hidden on this Mac only.")
        )
        #expect(
            state.messageDeletionScopeExplanation(ownTarget)
                == L10n.string("Remove this message for everyone, or hide it just for you.")
        )
        #expect(
            state.messageDeletionScopeExplanation(peerAdminTarget)
                == L10n.string("Remove this message for everyone in the group, or hide it just for you.")
        )
    }

    @MainActor
    @Test func deletingMessageClearsActiveReplyAndRestoresPreservedEditDraft() throws {
        let state = WorkspaceState.preview()
        let chat = try #require(state.selectedChat)
        let replyTarget = MessageItem(
            id: "reply-target",
            groupIdHex: chat.id,
            senderName: "Alice",
            body: "Reply to me",
            sentAt: Date(timeIntervalSince1970: 10),
            isOutgoing: false
        )
        let editableMessage = MessageItem(
            id: "edit-target",
            groupIdHex: chat.id,
            senderName: "Me",
            body: "Original text",
            sentAt: Date(timeIntervalSince1970: 20),
            isOutgoing: true
        )

        state.startReply(to: replyTarget)
        #expect(state.replyDraftContext?.targetMessageId == replyTarget.id)
        state.deleteForMe(replyTarget)
        #expect(state.replyDraftContext == nil)

        state.draftText = "Unfinished note"
        state.startEditingMessage(editableMessage)
        #expect(state.editingMessageContext?.targetMessageId == editableMessage.id)
        #expect(state.draftText == "Original text")

        state.deleteForMe(editableMessage)
        #expect(state.editingMessageContext == nil)
        #expect(state.draftText == "Unfinished note")
    }

    @MainActor
    @Test func deletingAnEditRestoresItsPreservedReplyOnlyWhenThatReplyTargetSurvives() throws {
        let state = WorkspaceState.preview()
        let chat = try #require(state.selectedChat)
        func message(_ id: String, at time: TimeInterval) -> MessageItem {
            MessageItem(
                id: id, groupIdHex: chat.id, senderName: "Me", body: id,
                sentAt: Date(timeIntervalSince1970: time), isOutgoing: true)
        }
        let deletedReplyTarget = message("deleted-reply-target", at: 10)
        let keptReplyTarget = message("kept-reply-target", at: 20)
        let firstEdit = message("first-edit", at: 30)
        let secondEdit = message("second-edit", at: 40)

        // The edit preserved a reply to a message deleted in the same batch: it must not come back.
        state.startReply(to: deletedReplyTarget)
        state.startEditingMessage(firstEdit)
        let batch = try [firstEdit, deletedReplyTarget].map { try #require(state.messageDeletionTarget(for: $0)) }
        state.deleteForMe(batch)
        #expect(state.editingMessageContext == nil)
        #expect(state.replyDraftContext == nil)

        // A preserved reply to a message outside the deleted set is restored.
        state.startReply(to: keptReplyTarget)
        state.startEditingMessage(secondEdit)
        state.deleteForMe(secondEdit)
        #expect(state.editingMessageContext == nil)
        #expect(state.replyDraftContext?.targetMessageId == keptReplyTarget.id)
    }

    @MainActor
    @Test func timelineStoreReordersExistingMessageWhenSortKeyChanges() {
        let store = MessageTimelineStore()
        let first = MessageItem(
            id: "m1",
            senderName: "Alice",
            body: "First",
            sentAt: Date(timeIntervalSince1970: 100),
            timelineAt: 100,
            isOutgoing: false
        )
        let second = MessageItem(
            id: "m2",
            senderName: "Bob",
            body: "Second",
            sentAt: Date(timeIntervalSince1970: 200),
            timelineAt: 200,
            isOutgoing: false
        )
        store.replace(with: [first, second])
        #expect(store.messageIDs == ["m1", "m2"])

        let movedFirst = MessageItem(
            id: "m1",
            senderName: "Alice",
            body: "First (re-ordered)",
            sentAt: Date(timeIntervalSince1970: 300),
            timelineAt: 300,
            isOutgoing: false
        )
        let result = store.applyProjection(
            upserts: [movedFirst],
            removals: [],
            editMutations: [],
            anchoredToNewest: true,
            windowLimit: 50
        )
        #expect(result.didChange)
        #expect(store.messageIDs == ["m2", "m1"])
        #expect(store.lookup["m1"]?.body == "First (re-ordered)")
    }

    @MainActor
    @Test func refreshTimelineDisplayItemsUpdatesDayDividerForNewReferenceDateAndLocale() throws {
        // 2023-11-14 22:13:20 UTC — a date whose formatted month name differs between English and French.
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let nextWeek = baseDate.addingTimeInterval(7 * 86_400)
        let message = MessageItem(
            id: "day-msg",
            senderName: "Alice",
            body: "Hello",
            sentAt: baseDate,
            timelineAt: UInt64(baseDate.timeIntervalSince1970),
            isOutgoing: false
        )
        let account = AccountItem.samples[0]
        let chat = ChatItem.samples[0]
        let state = WorkspaceState(
            accounts: [account],
            chatsByAccount: [account.id: [chat]],
            messagesByChat: [chat.id: [message]]
        )
        state.activeAccountId = account.id
        state.selection = .chat(chat.id)

        // Same-day reference date renders a relative "Today" label; advancing referenceDate replaces it.
        state.refreshTimelineDisplayItems(referenceDate: baseDate, locale: Locale(identifier: "en_US"))
        let sameDayLabel = try #require(state.selectedTimelineDisplayItems.first?.dayLabel)

        state.refreshTimelineDisplayItems(referenceDate: nextWeek, locale: Locale(identifier: "en_US"))
        let englishDateLabel = try #require(state.selectedTimelineDisplayItems.first?.dayLabel)
        #expect(englishDateLabel != sameDayLabel)

        // Keeping referenceDate fixed while switching only the locale re-formats the day divider.
        state.refreshTimelineDisplayItems(referenceDate: nextWeek, locale: Locale(identifier: "fr_FR"))
        let frenchDateLabel = try #require(state.selectedTimelineDisplayItems.first?.dayLabel)
        #expect(frenchDateLabel != englishDateLabel)
        #expect(
            frenchDateLabel
                == DisplayText.timelineDayLabel(
                    for: baseDate,
                    now: nextWeek,
                    calendar: .autoupdatingCurrent,
                    locale: Locale(identifier: "fr_FR")
                )
        )
    }

    @MainActor
    @Test func selectedTimelineContainsMessageTracksMaterializedStoreMembership() throws {
        let state = WorkspaceState.preview()
        let firstMessage = try #require(state.selectedMessages.first)
        #expect(state.selectedTimelineContainsMessage(firstMessage.id))
        #expect(!state.selectedTimelineContainsMessage("does-not-exist"))
    }

    @MainActor
    @Test func sweepExpiredRetentionClearsUnselectedPrunedTimelinePreservesSelectedAndPurgesMediaCache() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var selectedGroup = messageGroup()
        selectedGroup.groupIdHex = "group"
        var unselectedGroup = messageGroup()
        unselectedGroup.groupIdHex = "other-group"
        runtime.installGroups([selectedGroup, unselectedGroup])
        let cache = MessageMediaDiskCache.makeIsolated()
        let state = WorkspaceState(mediaDiskCache: cache, clientFactory: { runtime })
        await state.bootstrap()
        let activeAccount = try #require(state.activeAccount)
        let selectedChat = try #require(state.activeChats.first(where: { $0.id == "group" }))
        state.selectChat(selectedChat)

        let survivingSelected = MessageItem(
            id: "surviving-selected",
            groupIdHex: "group",
            senderName: "Alice",
            body: "Still in open chat",
            sentAt: Date(timeIntervalSince1970: 100),
            timelineAt: 100,
            isOutgoing: false
        )
        let prunedUnselected = MessageItem(
            id: "pruned-unselected",
            groupIdHex: "other-group",
            senderName: "Alice",
            body: "Secret photo",
            sentAt: Date(timeIntervalSince1970: 100),
            timelineAt: 100,
            isOutgoing: false
        )
        state.ensureMessageTimelineStore(for: "group").replace(with: [survivingSelected])
        state.ensureMessageTimelineStore(for: "other-group").replace(with: [prunedUnselected])

        let plaintext = Data("decrypted-bytes".utf8)
        let key = MessageMediaDiskCacheKey(
            accountId: activeAccount.id,
            groupIdHex: "other-group",
            reference: MediaAttachmentReferenceFfi(
                locators: [],
                ciphertextSha256: String(repeating: "ab", count: 32),
                plaintextSha256: MessageMediaDiskCacheKey.plaintextDigest(for: plaintext),
                nonceHex: String(repeating: "00", count: 12),
                fileName: "secret.txt",
                mediaType: "text/plain",
                version: .v1,
                sourceEpoch: 1,
                dim: nil,
                thumbhash: nil
            )
        )
        await cache.store(
            MessageMediaDownload(
                data: plaintext,
                fileName: "secret.txt",
                mediaType: "text/plain",
                sizeBytes: UInt64(plaintext.count),
                payloadId: "retention-payload"
            ),
            for: key
        )
        #expect(await cache.cachedDownload(for: key)?.data == plaintext)

        runtime.retentionSweepReports[account.label] = RetentionSweepReportFfi(
            groups: [
                RetentionSweepGroupOutcomeFfi(
                    groupIdHex: "group",
                    status: .pruned,
                    prunedMessages: 1,
                    secretsDeleted: 0,
                    mediaCiphertextSha256: [],
                    failureKind: nil
                ),
                RetentionSweepGroupOutcomeFfi(
                    groupIdHex: "other-group",
                    status: .pruned,
                    prunedMessages: 1,
                    secretsDeleted: 0,
                    mediaCiphertextSha256: [String(repeating: "ab", count: 32)],
                    failureKind: nil
                ),
            ]
        )

        _ = await state.sweepExpiredRetention(of: activeAccount)

        // Unselected pruned chat is cleared; the currently open chat's store is left to its live
        // conversation projection so post-sweep surviving rows are never blanked.
        #expect(state.messageTimelineStores["other-group"]?.messages.isEmpty == true)
        #expect(state.selectedMessages.map(\.id) == ["surviving-selected"])
        #expect(await cache.cachedDownload(for: key) == nil)
    }

    @MainActor
    @Test func replaceInvalidatesMediaForInWindowOutOfOrderArrivalButNotOlderPagedHistory() {
        let store = MessageTimelineStore()
        let oldest = MessageItem(
            id: "m-100",
            senderName: "Alice",
            body: "Oldest in window",
            sentAt: Date(timeIntervalSince1970: 100),
            timelineAt: 100,
            isOutgoing: false
        )
        let newest = MessageItem(
            id: "m-300",
            senderName: "Alice",
            body: "Newest in window",
            sentAt: Date(timeIntervalSince1970: 300),
            timelineAt: 300,
            isOutgoing: false
        )
        store.replace(with: [oldest, newest])

        let mediaAttachment = MessageMediaAttachment(
            id: "att-1",
            reference: mediaAttachmentReference(mediaType: "image/png", fileName: "photo.png")
        )

        // Older media paged into view strictly below the prior floor (100) must not invalidate (#631).
        let pagedOlderMedia = MessageItem(
            id: "m-050",
            senderName: "Alice",
            body: "",
            sentAt: Date(timeIntervalSince1970: 50),
            timelineAt: 50,
            isOutgoing: false,
            mediaAttachments: [mediaAttachment]
        )
        #expect(!store.replace(with: [pagedOlderMedia, oldest, newest]))

        // Out-of-order media arriving *within* the current window (between 50 and 300) must invalidate.
        let inWindowArrival = MessageItem(
            id: "m-200",
            senderName: "Alice",
            body: "",
            sentAt: Date(timeIntervalSince1970: 200),
            timelineAt: 200,
            isOutgoing: false,
            mediaAttachments: [mediaAttachment]
        )
        #expect(store.replace(with: [pagedOlderMedia, oldest, inWindowArrival, newest]))
    }
}
