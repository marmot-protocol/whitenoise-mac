//
//  DisappearingTimerPopover.swift
//  whitenoise-mac
//
//  Choosing a group's disappearing-message timer: a pop-up of presets, and a custom count + unit.
//  The macOS counterpart of the iOS client's `GroupRetentionEditorSheet`.
//

import SwiftUI

/// The disappearing-message timer as a settings row: the name leading and a native pop-up
/// trailing (M-27), listing the presets with the current one checked, then "Custom…", which opens
/// the count-and-unit editor in a popover anchored to the row.
///
/// Choosing a preset commits it at once; the editor commits on Set. Both go through `onSelect`.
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
                Text(option.label).tag(UInt64?.some(option.seconds))
            }
            Divider()
            Text(L10n.string("Custom…")).tag(UInt64?.none)
        } label: {
            Label(L10n.string("Disappearing messages"), systemImage: "timer")
        }
        .pickerStyle(.menu)
        .popover(isPresented: $isCustomPresented, arrowEdge: .bottom) {
            DisappearingCustomDurationPopover(currentSeconds: currentSeconds) { seconds in
                isCustomPresented = false
                onSelect(seconds)
            }
            // A popover is hosted outside this hierarchy; hand the app-language locale over again.
            .environment(\.locale, locale)
        }
    }
}

/// The custom count and unit, on their own in a compact popover.
struct DisappearingCustomDurationPopover: View {
    let currentSeconds: UInt64
    let onSet: (UInt64) -> Void

    @State private var duration: DisappearingCustomDuration

    init(currentSeconds: UInt64, onSet: @escaping (UInt64) -> Void) {
        self.currentSeconds = currentSeconds
        self.onSet = onSet
        _duration = State(initialValue: DisappearingCustomDuration(seconds: currentSeconds))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.string("Custom duration"))
                .font(.headline)
            DisappearingCustomDurationEditor(duration: $duration) {
                if let seconds = duration.seconds { onSet(seconds) }
            }
        }
        .padding(16)
        .fixedSize()
    }
}

/// A count and a unit, and the Set button that commits them.
private struct DisappearingCustomDurationEditor: View {
    @Binding var duration: DisappearingCustomDuration
    let onSet: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                // Closure-based stepper: no range, so no stride arithmetic to trap on.
                Stepper {
                    TextField("", text: $duration.text)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                        .accessibilityLabel(L10n.string("Duration value"))
                } onIncrement: {
                    duration.increment()
                } onDecrement: {
                    duration.decrement()
                }
                // Real label for VoiceOver, hidden from the visual layout.
                Picker(L10n.string("Duration unit"), selection: $duration.unit) {
                    ForEach(DisappearingMessageDurationUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
            }
            HStack {
                Spacer()
                Button(L10n.string("Set"), action: onSet)
                    .keyboardShortcut(.defaultAction)
                    .wnPrimaryButtonStyle()
                    .disabled(duration.seconds == nil)
            }
        }
    }
}

#Preview("Pop-up") {
    Form {
        Section {
            DisappearingTimerPicker(currentSeconds: 86_400) { _ in }
            DisappearingTimerPicker(currentSeconds: 4 * 604_800) { _ in }
        }
    }
    .formStyle(.grouped)
    .frame(width: 320, height: 140)
}

#Preview("Custom duration") {
    DisappearingCustomDurationPopover(currentSeconds: 4 * 604_800) { _ in }
}
