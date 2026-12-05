//
//  DisappearingTimerPopover.swift
//  whitenoise-mac
//
//  Choosing a group's disappearing-message timer, as the items of the Disappearing circle's native
//  menu: the presets with the current one checked, then Custom with a submenu per unit (M-164).
//  The macOS counterpart of the iOS client's `GroupRetentionEditorSheet`.
//

import SwiftUI

/// The Disappearing menu's items. Every choice commits at once through `onSelect`; there is no
/// sheet and nothing typed, so whatever the menu lists is a valid timer. Whoever may not change the
/// timer sees the presets read-only (checked, disabled) and no Custom submenu.
struct DisappearingMenuItems: View {
    @Environment(\.locale) private var locale
    let currentSeconds: UInt64
    let canEdit: Bool
    let onSelect: (UInt64) -> Void

    var body: some View {
        // A checkmarked choice list: the values carry no symbol, Custom does (M-166).
        Group {
            ForEach(DisappearingMessageOption.options(for: currentSeconds)) { option in
                DisappearingMenuChoice(
                    title: DisappearingCustomDurationUnit.durationLabel(seconds: option.seconds),
                    seconds: option.seconds,
                    currentSeconds: currentSeconds,
                    canEdit: canEdit,
                    onSelect: onSelect
                )
            }

            if canEdit {
                Divider()
                Menu {
                    ForEach(DisappearingCustomDurationUnit.allCases) { unit in
                        Menu(unit.label) {
                            ForEach(unit.counts, id: \.self) { count in
                                DisappearingMenuChoice(
                                    title: unit.localizedDuration(UInt64(count)),
                                    seconds: UInt64(count) * unit.seconds,
                                    currentSeconds: currentSeconds,
                                    canEdit: canEdit,
                                    onSelect: onSelect
                                )
                            }
                        }
                    }
                } label: {
                    Label(L10n.string("Custom", locale: locale), systemImage: "slider.horizontal.3")
                }
            }
        }
        .menuLabelIcons()
    }
}

/// One value: checked while it is the timer in force; choosing it again changes nothing.
private struct DisappearingMenuChoice: View {
    let title: String
    let seconds: UInt64
    let currentSeconds: UInt64
    let canEdit: Bool
    let onSelect: (UInt64) -> Void

    var body: some View {
        Toggle(
            title,
            isOn: Binding(
                get: { seconds == currentSeconds },
                set: { _ in if seconds != currentSeconds { onSelect(seconds) } }
            )
        )
        .disabled(!canEdit)
    }
}

#Preview("Menu") {
    Menu("Disappearing") {
        DisappearingMenuItems(currentSeconds: 2 * 2_592_000, canEdit: true) { _ in }
    }
    .padding()
}
