//
//  SettingsSearchTargetModifier.swift
//  whitenoise-mac
//
//  How a settings page answers a search result: the control the result names scrolls into view,
//  wears a quiet outline for a moment, and takes focus when the reader chose it with Return or
//  VoiceOver. The control itself is the real one, so its value is whatever it already was.
//

import SwiftUI

extension EnvironmentValues {
    /// The settings form's scroll proxy, so a control deep in a page can scroll itself into view.
    @Entry var settingsFormScrollProxy: ScrollViewProxy?
}

extension View {
    /// Marks this view as the control Settings search reveals for `target`.
    func settingsSearchTarget(_ target: SettingsSearchTarget) -> some View {
        modifier(SettingsSearchTargetModifier(target: target))
    }
}

private struct SettingsSearchTargetModifier: ViewModifier {
    // From the environment rather than `init`: the modifier marks controls on every settings page
    // (dozens of call sites, many in views that take no coordinator), and it is optional there.
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    @Environment(\.settingsFormScrollProxy) private var scrollProxy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let target: SettingsSearchTarget

    @FocusState private var isFocused: Bool
    @AccessibilityFocusState private var isAccessibilityFocused: Bool
    /// The reveal the outline is showing for, so choosing the result again while it shows
    /// restarts its timer.
    @State private var highlightID: UUID?

    /// How long the outline stays once the control is in view.
    private static let highlightDuration: Duration = .seconds(2)

    func body(content: Content) -> some View {
        let pending = settings?.searchReveal.flatMap { $0.target == target ? $0 : nil }
        content
            .focused($isFocused)
            .accessibilityFocused($isAccessibilityFocused)
            .overlay {
                SettingsSearchHighlight(isVisible: highlightID != nil)
            }
            .id(target)
            // Runs when the page draws the control, which can be after the page opened: a row that
            // waits on a load (the storage limits) is revealed once it appears.
            .task(id: pending?.id) {
                guard let pending else { return }
                // One layout pass first, so a page that has just replaced the previous one has
                // rows to scroll to.
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                if reduceMotion {
                    scrollProxy?.scrollTo(target, anchor: .center)
                } else {
                    withAnimation(.smooth) { scrollProxy?.scrollTo(target, anchor: .center) }
                }
                highlightID = pending.id
                if pending.movesFocus {
                    isFocused = true
                    isAccessibilityFocused = true
                }
                settings?.finishReveal(pending.id)
            }
            .task(id: highlightID) {
                guard highlightID != nil else { return }
                try? await Task.sleep(for: Self.highlightDuration)
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { highlightID = nil }
            }
    }
}

/// The outline a revealed control wears: the palette's primary border, so it stays monochrome in
/// both appearances and reads without colour. Decorative; the control keeps its own label.
private struct SettingsSearchHighlight: View {
    let isVisible: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(WNColor.borderPrimary, lineWidth: 2)
            .padding(-4)
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

#Preview("Settings search highlight") {
    VStack(spacing: 24) {
        Text("Revealed").padding(8).overlay { SettingsSearchHighlight(isVisible: true) }
        Text("Not revealed").padding(8).overlay { SettingsSearchHighlight(isVisible: false) }
    }
    .padding(24)
}
