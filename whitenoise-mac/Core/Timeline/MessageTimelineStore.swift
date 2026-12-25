import Foundation
import Observation

/// Owns one conversation's materialized transcript: the loaded message window, as MDK last sent it,
/// and the day-grouped `displayItems` projection the transcript renders from.
///
/// It is a **store**, not a view model. It holds materialized state and its rendering projection,
/// is driven by the session rather than by a screen, and deliberately owns no drafts, no in-flight
/// flags, and no navigation — those belong to whatever presents it. Each chat gets a new instance
/// when it opens. `@ObservationIgnored` is used to keep bookkeeping out of a view's observation set;
/// each such property documents what it would cost to observe.
@MainActor
@Observable
final class MessageTimelineStore {
    private(set) var messages: [MessageItem] = []
    private(set) var messageIDs: [String] = []
    /// Day-grouped rendering projection. Rebuilt only when the materialized message window or
    /// its day/locale context changes, never from an unrelated `ConversationView.body` pass.
    private(set) var displayItems: [TimelineMessageDisplayItem] = []
    private(set) var paging = TimelinePagingState.empty
    /// The day/locale context `displayItems` was last grouped against, kept only to detect that a
    /// regrouping is needed. `@ObservationIgnored`: they are written in the same pass that rebuilds
    /// `displayItems`, so observing them would invalidate every view reading this store a second
    /// time for one change that `displayItems` already publishes.
    @ObservationIgnored private var displayReferenceDate: Date
    @ObservationIgnored private var displayCalendar: Calendar
    @ObservationIgnored private var displayLocale: Locale
    /// O(1) id → message map for non-UI lookups.
    /// `@ObservationIgnored`: it is never read from a view body — only `messages`/`messageIDs`
    /// drive rendering — so it must not enlarge a view's observation set. The store owns this
    /// (and `messageIDs`) so callers don't maintain parallel per-chat dictionaries.
    @ObservationIgnored private(set) var lookup: [String: MessageItem] = [:]
    /// False until MDK's first window is in: an empty transcript is still loading before that, and has
    /// no messages after.
    private(set) var isLoaded = false

    init(
        displayReferenceDate: Date = Date(),
        displayCalendar: Calendar = .autoupdatingCurrent,
        displayLocale: Locale = AppLanguage.currentLocale
    ) {
        self.displayReferenceDate = displayReferenceDate
        self.displayCalendar = displayCalendar
        self.displayLocale = displayLocale
    }

    func replace(with messages: [MessageItem], paging: TimelinePagingState = .empty) {
        show(messages)
        self.paging = paging
        isLoaded = true
    }

    func containsMessage(id: String) -> Bool {
        lookup[id] != nil
    }

    /// Takes messages out of the window without waiting for MDK's next one: Delete From This Device
    /// is this app's own, so no new window comes.
    func remove(_ ids: Set<String>) {
        guard !ids.isDisjoint(with: messageIDs) else { return }
        show(messages.filter { !ids.contains($0.id) })
    }

    /// Refreshes date-sensitive day labels after a calendar rollover or locale change. Calls made
    /// repeatedly within the same calendar day and locale are intentionally O(1).
    func refreshDisplayItems(
        referenceDate: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = AppLanguage.currentLocale
    ) {
        let dayChanged = !calendar.isDate(displayReferenceDate, inSameDayAs: referenceDate)
        guard dayChanged || displayCalendar != calendar || displayLocale != locale else { return }

        displayReferenceDate = referenceDate
        displayCalendar = calendar
        displayLocale = locale
        rebuildDisplayItems()
    }

    private func show(_ messages: [MessageItem]) {
        let messages = messages.uniquedLastWins(by: \.id)
        self.messages = messages
        messageIDs = messages.map(\.id)
        lookup = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        rebuildDisplayItems()
    }

    private func rebuildDisplayItems() {
        displayItems = TimelineMessageDisplayItem.make(
            from: messages,
            now: displayReferenceDate,
            calendar: displayCalendar,
            locale: displayLocale
        )
        #if DEBUG
            displayItemsBuildCount += 1
        #endif
    }

    #if DEBUG
        /// Test-only instrumentation proving unrelated view reads do not re-derive day grouping.
        @ObservationIgnored private(set) var displayItemsBuildCount = 0
    #endif
}
