//
//  TranscriptPinnedDateView.swift
//  whitenoise-mac
//
//  The one floating date at the top of the transcript, as on iOS: once the day header of the
//  messages at the top has scrolled away, their day stays pinned there in a glass capsule.
//

import SwiftUI

/// The day of the messages at the top of the transcript, or nil while that day's own header is
/// still on screen (or the top row is not a message).
///
/// Observed only by `TranscriptPinnedDateView`, so a row scrolling past the top edge does not
/// rebuild the conversation around it.
@MainActor
@Observable
final class TranscriptPinnedDate {
    var label: String?

    /// The label for a top row: hidden while the row carries its day's header and that header is
    /// still on screen, otherwise the row's day.
    nonisolated static func label(
        sentAt: Date?,
        beginsDay: Bool,
        startsAboveViewport: Bool,
        now: Date,
        locale: Locale
    ) -> String? {
        guard let sentAt else { return nil }
        if beginsDay && !startsAboveViewport { return nil }
        return DisplayText.timelineDayLabel(for: sentAt, now: now, locale: locale)
    }
}

struct TranscriptPinnedDateView: View {
    let model: TranscriptPinnedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let label = model.label {
                Text(label)
                    .font(MessageTypography.dayDivider)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .wnFloatingGlass(in: Capsule())
                    .accessibilityAddTraits(.isHeader)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.label)
        .allowsHitTesting(false)
    }
}

#if DEBUG
    #Preview("Pinned date") {
        let model = TranscriptPinnedDate()
        model.label = "Yesterday"
        return TranscriptPinnedDateView(model: model)
            .padding()
    }
#endif
