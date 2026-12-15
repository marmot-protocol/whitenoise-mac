import AppKit
import Foundation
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

        // Multi-scalar Unicode emoji (skin-tone, ZWJ family, flag, keycap) are accepted as a single emoji.
        for candidate in ["👍🏽", "👨‍👩‍👧‍👦", "🇺🇸", "1️⃣"] {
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

        for invalid in ["", "   ", "a", "1", "hello", "👍🔥", ":party:", "★"] {
            #expect(!preference.setEmoji(invalid))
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
        #expect(removeTitle == "Remove reaction 🔥")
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
}
