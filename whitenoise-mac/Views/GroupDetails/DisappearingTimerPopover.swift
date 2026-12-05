//
//  DisappearingTimerPopover.swift
//  whitenoise-mac
//
//  Choosing a group's disappearing-message timer: a pop-up of presets, and a custom count and unit
//  in a small sheet. The macOS counterpart of the iOS client's `GroupRetentionEditorSheet`.
//

import SwiftUI

/// The disappearing-message timer as a settings row: the name leading and a native pop-up
/// trailing (M-27), listing the presets with the current one checked, then "Custom…", which opens
/// the count-and-unit sheet.
///
/// Choosing a preset commits it at once; the sheet commits on Set. Both go through `onSelect`.
struct DisappearingTimerPicker: View {
    let currentSeconds: UInt64
    let onSelect: (UInt64) -> Void

    @Environment(\.locale) private var locale
    @State private var isCustomPresented = false

    var body: some View {
        // `nil` stands for "Custom…". The selection never reads as nil, so choosing it always
        // reaches the setter, even while a custom duration is the current one.
        Picker(
            selection: Binding<UInt64?>(
                get: { currentSeconds },
                set: { choice in
                    guard let choice else {
                        isCustomPresented = true
                        return
                    }
                    // Choosing the duration already in force changes nothing.
                    if choice != currentSeconds { onSelect(choice) }
                }
            )
        ) {
            ForEach(DisappearingMessageOption.options(for: currentSeconds)) { option in
                Text(DisappearingCustomDurationUnit.durationLabel(seconds: option.seconds))
                    .tag(UInt64?.some(option.seconds))
            }
            Divider()
            Text(L10n.string("Custom…")).tag(UInt64?.none)
        } label: {
            Label(L10n.string("Disappearing messages"), systemImage: "timer")
        }
        .pickerStyle(.menu)
        .sheet(isPresented: $isCustomPresented) {
            DisappearingCustomDurationSheet(currentSeconds: currentSeconds) { seconds in
                isCustomPresented = false
                onSelect(seconds)
            }
            // A sheet is hosted outside this hierarchy; hand the app-language locale over again.
            .environment(\.locale, locale)
        }
    }
}

/// Custom duration: a count pop-up and a unit pop-up side by side, then Cancel and Set. Both lists
/// are fixed, so whatever they show is a valid timer; changing the unit moves the count into the
/// new unit's list. A compact sheet fitted to its content, as the app's other small choices.
struct DisappearingCustomDurationSheet: View {
    let onSet: (UInt64) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var duration: DisappearingCustomDuration

    init(currentSeconds: UInt64, onSet: @escaping (UInt64) -> Void) {
        self.onSet = onSet
        _duration = State(initialValue: DisappearingCustomDuration(seconds: currentSeconds))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("Custom duration", locale: locale))
                .font(.headline)
                // Presented from a captioned circle, whose secondary caption style would carry over.
                .foregroundStyle(.primary)

            HStack(spacing: 8) {
                // Each keeps a real name for VoiceOver; the pop-ups show only their values.
                Picker(L10n.string("Duration value", locale: locale), selection: $duration.count) {
                    ForEach(duration.unit.counts, id: \.self) { count in
                        Text(count, format: .number).tag(count)
                    }
                }
                .labelsHidden()
                .fixedSize()

                Picker(L10n.string("Duration unit", locale: locale), selection: $duration.unit) {
                    ForEach(DisappearingCustomDurationUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .pickerStyle(.menu)

            HStack(spacing: 8) {
                Spacer()
                Button(L10n.string("Cancel", locale: locale), role: .cancel) { dismiss() }
                    .wnSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("Set", locale: locale)) { onSet(duration.seconds) }
                    .wnPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .fixedSize()
    }
}

#Preview("Pop-up") {
    Form {
        Section {
            DisappearingTimerPicker(currentSeconds: 86_400) { _ in }
            DisappearingTimerPicker(currentSeconds: 2 * 2_592_000) { _ in }
        }
    }
    .formStyle(.grouped)
    .frame(width: 320, height: 140)
}

#Preview("Custom duration") {
    DisappearingCustomDurationSheet(currentSeconds: 2 * 604_800) { _ in }
}
