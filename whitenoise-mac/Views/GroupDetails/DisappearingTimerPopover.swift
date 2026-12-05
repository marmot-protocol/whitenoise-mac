//
//  DisappearingTimerPopover.swift
//  whitenoise-mac
//
//  Choosing a group's disappearing-message timer: the Disappearing circle's native menu of presets,
//  and Custom…, a popover from the same circle with an amount and a time frame (M-164).
//  The macOS counterpart of the iOS client's `GroupRetentionEditorSheet`.
//

import SwiftUI

/// The Disappearing menu's items. A preset commits at once through `onSelect`; Custom… asks for the
/// popover through `onCustom`. Whoever may not change the timer sees the presets read-only (checked,
/// disabled) and no Custom….
struct DisappearingMenuItems: View {
    @Environment(\.locale) private var locale
    let currentSeconds: UInt64
    let canEdit: Bool
    let onSelect: (UInt64) -> Void
    let onCustom: () -> Void

    var body: some View {
        // A checkmarked choice list: the values carry no symbol, Custom… does (M-166).
        Group {
            ForEach(DisappearingMessageOption.options(for: currentSeconds)) { option in
                Toggle(
                    DisappearingCustomDurationUnit.durationLabel(seconds: option.seconds),
                    isOn: Binding(
                        get: { option.seconds == currentSeconds },
                        set: { _ in if option.seconds != currentSeconds { onSelect(option.seconds) } }
                    )
                )
                .disabled(!canEdit)
            }

            if canEdit {
                Divider()
                // An ellipsis: a popover follows (K03).
                Button(L10n.string("Custom…", locale: locale), systemImage: "slider.horizontal.3", action: onCustom)
            }
        }
        .menuLabelIcons()
    }
}

/// Custom…: the amount over the time frame, each a native pop-up, then Cancel and Set. Both lists
/// are fixed, so whatever they show is a valid timer; changing the time frame moves the amount into
/// its list. Shown as a popover from the Disappearing circle, glass on macOS 26.
struct DisappearingCustomDurationPopover: View {
    let onCancel: () -> Void
    let onSet: (UInt64) -> Void

    @Environment(\.locale) private var locale
    @State private var duration: DisappearingCustomDuration

    init(currentSeconds: UInt64, onCancel: @escaping () -> Void, onSet: @escaping (UInt64) -> Void) {
        self.onCancel = onCancel
        self.onSet = onSet
        _duration = State(initialValue: DisappearingCustomDuration(seconds: currentSeconds))
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 8) {
                // Each keeps a real name for VoiceOver; the pop-ups show only their values.
                Picker(L10n.string("Duration value", locale: locale), selection: $duration.count) {
                    ForEach(duration.unit.counts, id: \.self) { count in
                        Text(count, format: .number).tag(count)
                    }
                }
                .frame(maxWidth: .infinity)
                Picker(L10n.string("Duration unit", locale: locale), selection: $duration.unit) {
                    ForEach(DisappearingCustomDurationUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .pickerStyle(.menu)
            .labelsHidden()

            HStack(spacing: 8) {
                Button(L10n.string("Cancel", locale: locale), role: .cancel, action: onCancel)
                    .wnSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("Set", locale: locale)) { onSet(duration.seconds) }
                    .wnPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        // As wide as the widest control needs; the pop-ups and buttons share it.
        .fixedSize()
    }
}

#Preview("Menu") {
    Menu("Disappearing") {
        DisappearingMenuItems(currentSeconds: 2 * 2_592_000, canEdit: true, onSelect: { _ in }, onCustom: {})
    }
    .padding()
}

#Preview("Custom…") {
    DisappearingCustomDurationPopover(currentSeconds: 2 * 604_800, onCancel: {}, onSet: { _ in })
}
