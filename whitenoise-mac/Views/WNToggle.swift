//
//  WNToggle.swift
//  whitenoise-mac
//
//  Native macOS toggle (switch or checkbox) with a scoped dark-safe monochrome
//  tint (`WNColor.switchOnTint`) so switches and checkboxes stay consistent in
//  windows, sheets, and popovers without tinting the whole window.
//

import SwiftUI

/// Native presentation style for `WNToggle` (C06).
///
/// Use `.switch` for immediate independent on/off rows inside grouped forms, and `.checkbox` for
/// grouped options or subordinate choices.
enum WNTogglePresentation: Sendable {
    case `switch`
    case checkbox
}

/// A native macOS boolean control with a scoped dark-safe monochrome tint (`WNColor.switchOnTint`).
///
/// Using `switchOnTint` rather than `fillPrimary` keeps the native white `NSSwitch` thumb clearly
/// visible in Dark appearance, and scoping the tint on the control itself keeps sheets and
/// popovers neutral without tinting the entire window.
struct WNToggle<Label: View>: View {
    @Binding var isOn: Bool
    var presentation: WNTogglePresentation = .switch
    @ViewBuilder let label: Label

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Group {
            switch presentation {
            case .switch:
                // A setting can disable itself while saving. Keep the switch in place and dim
                // only its knob. The system already dims the label (C01).
                LabeledContent {
                    Toggle(isOn: $isOn) { label }
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .opacity(isEnabled ? 1 : 0.5)
                } label: {
                    // Keep the label clickable. The switch owns the keyboard stop and name.
                    Button {
                        isOn.toggle()
                    } label: {
                        label
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityHidden(true)
                }
            case .checkbox:
                Toggle(isOn: $isOn) { label }.toggleStyle(.checkbox)
            }
        }
        .wnStateControlTint()
        // A control's label is not text to copy. Under the app-wide `.textSelection(.enabled)` a
        // switch's label became a selectable field — an I-beam beside the switch — and a selectable
        // field that is disabled or replaced mid-click hangs AppKit's selection tracking loop.
        .textSelection(.disabled)
    }
}

extension View {
    /// Scoped monochrome tint for a native state control: switch, checkbox, radio group,
    /// segmented picker or slider (M-22).
    ///
    /// On macOS the app's `AccentColor` reaches controls only when the user's system accent is
    /// Multicolor; any other choice repaints every untinted control in that hue. Tinting the
    /// control itself keeps its on, selected or filled state monochrome whatever the system accent
    /// is. `switchOnTint` rather than `fillPrimary` because the native thumb, check mark and radio
    /// dot are drawn white on top of the tint and would vanish on white in Dark appearance. Apply
    /// it to the control, never to a window or pane root, so focus rings, selection and links keep
    /// their system colors.
    func wnStateControlTint() -> some View {
        modifier(WNStateControlTint())
    }
}

private struct WNStateControlTint: ViewModifier {
    func body(content: Content) -> some View {
        content.tint(WNColor.switchOnTint)
    }
}

extension WNToggle where Label == SwiftUI.Label<Text, Image> {
    /// A title and its leading SF Symbol, used in grouped settings rows.
    init(
        _ title: String,
        systemImage: String,
        isOn: Binding<Bool>,
        presentation: WNTogglePresentation = .switch
    ) {
        self.init(isOn: isOn, presentation: presentation) {
            SwiftUI.Label(title, systemImage: systemImage)
        }
    }
}

extension WNToggle where Label == Text {
    /// A toggle with a plain text label.
    init(
        _ title: String,
        isOn: Binding<Bool>,
        presentation: WNTogglePresentation = .switch
    ) {
        self.init(isOn: isOn, presentation: presentation) {
            Text(title)
        }
    }
}

#Preview {
    @Previewable @State var withGlyph = true
    @Previewable @State var withoutGlyph = false
    @Previewable @State var checked = true
    @Previewable @State var unavailable = false

    Form {
        Section {
            WNToggle("Anonymous Telemetry", systemImage: "waveform.path.ecg", isOn: $withGlyph)
            WNToggle("Audit Logging", isOn: $withoutGlyph)
            WNToggle("Subordinate option", isOn: $checked, presentation: .checkbox)
        }
        Section {
            WNToggle("Local notifications", isOn: $unavailable)
            WNToggle("Native push", isOn: $withGlyph)
        }
        .disabled(true)
    }
    .formStyle(.grouped)
    .frame(width: 420)
}
