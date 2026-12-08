//
//  DisappearingCustomDuration.swift
//  whitenoise-mac
//
//  The custom timer the Disappearing menu's Custom… popover picks: an amount and a time frame.
//

import Foundation

/// The units the custom timer offers, each with the counts that stay below the next unit up.
/// Separate from `DisappearingMessageDurationUnit`, which spells existing timers of any length.
nonisolated enum DisappearingCustomDurationUnit: String, CaseIterable, Identifiable, Sendable {
    case secondsOnly
    case hours
    case days
    case weeks
    case months

    var id: String { rawValue }

    /// A month is 30 days, as the "1 month" preset (`DisappearingMessageOption.oneMonth`).
    var seconds: UInt64 {
        switch self {
        case .secondsOnly: 1
        case .hours: 3_600
        case .days: 86_400
        case .weeks: 604_800
        case .months: 2_592_000
        }
    }

    /// The counts the editor lists for this unit.
    var counts: ClosedRange<UInt64> {
        switch self {
        case .secondsOnly: 1...1
        case .hours: 1...23
        case .days: 1...6
        case .weeks: 1...4
        case .months: 1...12
        }
    }

    var label: String {
        switch self {
        case .secondsOnly:
            let formatter = MeasurementFormatter()
            formatter.locale = AppLanguage.currentLocale
            formatter.unitStyle = .long
            return formatter.string(from: UnitDuration.seconds)
        case .hours: return L10n.string("Hours")
        case .days: return L10n.string("Days")
        case .weeks: return L10n.string("Weeks")
        case .months: return L10n.string("Months")
        }
    }

    func localizedDuration(_ count: UInt64) -> String {
        switch self {
        case .secondsOnly: L10n.plural("%llu seconds", count)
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
        guard seconds > 0,
            let unit = allCases.reversed().first(where: { $0 != .secondsOnly && seconds.isMultiple(of: $0.seconds) })
        else { return DisappearingMessageOption.humanDuration(seconds) }
        return unit.localizedDuration(seconds / unit.seconds)
    }
}

/// The popover's choice: an amount in one time frame.
nonisolated struct DisappearingCustomDuration: Equatable, Sendable {
    private let initialUnit: DisappearingCustomDurationUnit
    private let initialCount: UInt64
    var count: UInt64
    var unit: DisappearingCustomDurationUnit {
        didSet {
            if unit == .secondsOnly {
                count = initialCount
            } else if !counts.contains(count) {
                count = min(count, unit.counts.upperBound)
            }
        }
    }

    init(seconds: UInt64) {
        let duration = seconds == 0 ? DisappearingCustomDurationUnit.days.seconds : seconds
        let unit =
            DisappearingCustomDurationUnit.allCases.reversed().first { duration.isMultiple(of: $0.seconds) }
            ?? .secondsOnly
        self.unit = unit
        initialUnit = unit
        initialCount = duration / unit.seconds
        count = initialCount
    }

    var units: [DisappearingCustomDurationUnit] {
        DisappearingCustomDurationUnit.allCases.filter { $0 != .secondsOnly || initialUnit == .secondsOnly }
    }

    var counts: [UInt64] {
        if unit == .secondsOnly { return [initialCount] }
        var choices = Array(unit.counts)
        if unit == initialUnit && !unit.counts.contains(initialCount) { choices.append(initialCount) }
        return choices
    }

    var seconds: UInt64 { count * unit.seconds }
}
