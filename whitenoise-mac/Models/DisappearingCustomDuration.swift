//
//  DisappearingCustomDuration.swift
//  whitenoise-mac
//
//  The "Custom…" disappearing-message timer as it is being chosen: a count and a unit, each from a
//  fixed list, so every choice is a whole, valid duration.
//

import Foundation

/// The units the custom timer offers, each with the counts that stay below the next unit up.
/// Separate from `DisappearingMessageDurationUnit`, which spells existing timers of any length.
nonisolated enum DisappearingCustomDurationUnit: String, CaseIterable, Identifiable, Sendable {
    case hours
    case days
    case weeks
    case months

    var id: String { rawValue }

    /// A month is 30 days, as the "1 month" preset (`DisappearingMessageOption.oneMonth`).
    var seconds: UInt64 {
        switch self {
        case .hours: 3_600
        case .days: 86_400
        case .weeks: 604_800
        case .months: 2_592_000
        }
    }

    /// The counts the editor lists for this unit.
    var counts: ClosedRange<Int> {
        switch self {
        case .hours: 1...23
        case .days: 1...6
        case .weeks: 1...4
        case .months: 1...12
        }
    }

    var label: String {
        switch self {
        case .hours: L10n.string("Hours")
        case .days: L10n.string("Days")
        case .weeks: L10n.string("Weeks")
        case .months: L10n.string("Months")
        }
    }

    func localizedDuration(_ count: UInt64) -> String {
        switch self {
        case .hours: L10n.plural("%llu hours", count)
        case .days: L10n.plural("%llu days", count)
        case .weeks: L10n.plural("%llu weeks", count)
        case .months: L10n.plural("%llu months", count)
        }
    }

    /// A timer in words for Chat Info ("1 hour", "3 days", "2 months"): the largest of these units
    /// that divides it evenly, so multiples of 30 days read as months. Anything else, and Off, reads
    /// as the shared label does.
    static func durationLabel(seconds: UInt64) -> String {
        guard seconds > 0, let unit = allCases.reversed().first(where: { seconds.isMultiple(of: $0.seconds) })
        else { return DisappearingMessageOption.humanDuration(seconds) }
        return unit.localizedDuration(seconds / unit.seconds)
    }
}

/// A custom disappearing-message duration: a count from the unit's list, and the unit.
nonisolated struct DisappearingCustomDuration: Equatable, Sendable {
    var count = 1
    /// Changing the unit keeps the count, moved into the new unit's list.
    var unit = DisappearingCustomDurationUnit.days {
        didSet { count = min(max(count, unit.counts.lowerBound), unit.counts.upperBound) }
    }

    /// Prefilled from the current timer when one of the lists holds it exactly, in the largest
    /// unit, so a 2-week timer opens as "2 Weeks". Anything else, and Off, opens as one day.
    init(seconds: UInt64) {
        guard seconds > 0 else { return }
        for unit in DisappearingCustomDurationUnit.allCases.reversed() where seconds.isMultiple(of: unit.seconds) {
            let units = seconds / unit.seconds
            if units <= UInt64(unit.counts.upperBound) {
                self.unit = unit
                count = Int(units)
                return
            }
        }
    }

    /// The chosen duration in seconds.
    var seconds: UInt64 {
        UInt64(count) * unit.seconds
    }
}
