//
//  TranscriptPinnedDateView.swift
//  whitenoise-mac
//
//  The one floating date at the top of the transcript, as on iOS: once the day header of the
//  messages at the top has scrolled away, their day shows there in a glass capsule while the
//  reader scrolls, and fades out a moment after they stop.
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
    /// Whether the date shows at all: only while the reader scrolls and for a moment after, so at
    /// rest (an open, a jump, a landing) it never sits over a message.
    private(set) var isShown = false

    /// How long the date stays after the reader stops scrolling.
    static let lingerDuration: Duration = .seconds(1)

    @ObservationIgnored private var isLiveScrolling = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// The reader moved the transcript (a trackpad gesture, its momentum, or a mouse wheel, which
    /// posts no live-scroll notifications). Programmatic moves do not count.
    func readerScrolled() {
        isShown = true
        if !isLiveScrolling { scheduleHide() }
    }

    /// A live scroll began or ended: the date holds while it runs and lingers after it ends.
    func liveScrollChanged(_ isScrolling: Bool) {
        isLiveScrolling = isScrolling
        if isScrolling {
            hideTask?.cancel()
            hideTask = nil
            isShown = true
        } else {
            scheduleHide()
        }
    }

    /// Hides the date at once, for a fresh chat.
    func reset() {
        hideTask?.cancel()
        hideTask = nil
        isLiveScrolling = false
        isShown = false
        label = nil
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.lingerDuration)
            guard !Task.isCancelled else { return }
            self?.isShown = false
        }
    }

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
    /// The strip below the toolbar (or the Find bar) the date is centred in. On macOS 26 and later
    /// rows there are fully hidden while the date shows, and only then: at rest the
    /// strip is not reserved, so a resting row is never washed out under a date that is gone.
    static let bandHeight: CGFloat = 28
    /// The short ramp over which rows fade in below the date's strip while it shows.
    static let rampHeight: CGFloat = 12
    /// The ramp over which rows fade in below the toolbar at rest: long enough that the topmost
    /// partial row eases out rather than being cut under the subtitle. Every landing under the
    /// toolbar puts its row, sender name included, below the whole ramp.
    static let restingRampHeight: CGFloat = 18
    /// The hidden margin between the toolbar's lower edge and the resting ramp, so a row fading
    /// in never reads right under the chat's subtitle.
    static let toolbarGap: CGFloat = 6

    let model: TranscriptPinnedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.isShown, let label = model.label {
                // A new day replaces the old one outright: a cross-dissolve while the reader
                // scrolls reads as two dates printed over each other.
                Text(label)
                    .contentTransition(.identity)
                    .font(MessageTypography.dayDivider)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .wnFloatingGlass(in: Capsule())
                    .accessibilityAddTraits(.isHeader)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.isShown)
        .allowsHitTesting(false)
    }
}

#if DEBUG
    #Preview("Pinned date") {
        let model = TranscriptPinnedDate()
        model.label = "Yesterday"
        model.liveScrollChanged(true)
        return TranscriptPinnedDateView(model: model)
            .padding()
    }
#endif
