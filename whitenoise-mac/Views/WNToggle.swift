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
            case .switch where isEnabled:
                Toggle(isOn: $isOn) { label }.toggleStyle(.switch)
            case .switch:
                Toggle(isOn: $isOn) { label }.toggleStyle(WNDisabledSwitchToggleStyle())
            case .checkbox:
                Toggle(isOn: $isOn) { label }.toggleStyle(.checkbox)
            }
        }
        .wnStateControlTint()
    }
}

/// A disabled switch that dims as a whole.
///
/// The native switch keeps its thumb full white when disabled in Dark appearance, so a disabled
/// row read as dimmed text beside a stark knob. This lays the row out as the grouped form lays out
/// a switch (label leading, control trailing) and draws the native switch at half opacity. Only a
/// disabled `WNToggle` uses it; an enabled one stays the plain native switch.
private struct WNDisabledSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .labelsHidden()
                .opacity(0.5)
        } label: {
            configuration.label
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Scoped monochrome tint for a native state control: switch, checkbox, radio group or
    /// slider (M-22).
    ///
    /// On macOS the app's `AccentColor` reaches controls only when the user's system accent is
    /// Multicolor; any other choice repaints every untinted control in that hue. Tinting the
    /// control itself keeps its on, selected or filled state monochrome whatever the system accent
    /// is. `switchOnTint` rather than `fillPrimary` because the native thumb, check mark and radio
    /// dot are drawn white on top of the tint and would vanish on white in Dark appearance. Apply
    /// it to the control, never to a window or pane root, so focus rings, selection and links keep
    /// their system colors.
    ///
    /// Never on a segmented picker: use `wnSegmentedThumb()`, whose neutral thumb a solid ink
    /// segment would replace.
    func wnStateControlTint() -> some View {
        modifier(WNStateControlTint())
    }

    /// The segmented picker's selected segment as the native macOS 26 neutral thumb: white on the
    /// grey track in Light, the raised control grey in Dark (M-101). Untinted, the selected segment
    /// takes the app's black `AccentColor` whenever the system accent is Multicolor, so it is set
    /// to the system's own control colour instead (SwiftUI's tint is the segmented control's
    /// selected bezel colour); AppKit picks the label colour for contrast.
    func wnSegmentedThumb() -> some View {
        tint(Color(nsColor: .controlColor))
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
