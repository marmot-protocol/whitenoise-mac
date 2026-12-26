//
//  DisappearingTimerPopover.swift
//  whitenoise-mac
//
//  Choosing a group's disappearing-message timer: the Disappearing circle's native menu of presets,
//  and Custom…, a panel dropped from the same circle with a time frame and an amount (M-164).
//  The macOS counterpart of the iOS client's `GroupRetentionEditorSheet`.
//

import AppKit
import MarmotKit
import SwiftUI

/// A menu command or detached editor can outlive the inspector state that offered it.
@MainActor
struct ChatInfoTimerAction {
    let workspace: WorkspaceState
    let session: SessionState
    let accountID: String?
    let groupID: String
    let capabilities: () -> ConversationCapabilitiesFfi?

    var canSet: Bool {
        guard let accountID, workspace.activeAccountId == accountID,
            workspace.isGroupDetailsPresented, workspace.contactDetailsTarget == nil,
            !workspace.isTimelineSelectionMode,
            let chat = workspace.selectedChat, chat.id == groupID,
            let snapshot = workspace.groupDetailsSnapshot, snapshot.groupIdHex == groupID
        else { return false }
        let scope = session.accountScope
        guard
            !GroupCommitGuard.isInFlight(
                workspace: workspace, endingGroupIds: scope?.endingGroupIds ?? [],
                isBulkLeavingChats: scope?.chatListSelection.isLeaving == true)
        else { return false }
        return GroupDetailsPermissions(snapshot: snapshot, capabilities: capabilities(), isDirect: chat.isDirect)
            .canEditGroup
    }

    func set(_ seconds: UInt64) {
        Task {
            guard canSet, workspace.groupDetailsSnapshot?.disappearingMessageSecs != seconds else { return }
            await workspace.setDisappearingMessages(
                groupIdHex: groupID, seconds: seconds, advisory: session.accountScope?.groupChangeAdvisory)
        }
    }
}

/// The Disappearing menu's items. A preset commits at once. Custom… opens the duration editor.
/// Whoever may not change the timer sees the presets read-only (checked,
/// disabled) and no Custom….
struct DisappearingMenuItems: View {
    @Environment(\.locale) private var locale
    let currentSeconds: UInt64
    let timer: ChatInfoTimerAction
    let disappearingAnchor: ChatInfoPanelAnchorBox
    let customDurationPanel: ChatInfoFloatingPanel

    var body: some View {
        // A checkmarked choice list: the values carry no symbol, Custom… does (M-166).
        Group {
            ForEach(DisappearingMessageOption.options(for: currentSeconds)) { option in
                Toggle(
                    DisappearingCustomDurationUnit.durationLabel(seconds: option.seconds),
                    isOn: Binding(
                        get: { option.seconds == currentSeconds },
                        set: { _ in if option.seconds != currentSeconds { timer.set(option.seconds) } }
                    )
                )
                .disabled(!timer.canSet)
            }

            if timer.canSet {
                Divider()
                // An ellipsis: a panel follows (K03).
                Button(
                    L10n.string("Custom…", locale: locale), systemImage: "slider.horizontal.3",
                    action: presentCustomDuration)
            }
        }
        .menuLabelIcons()
    }

    private func presentCustomDuration() {
        // After the menu has closed, so the panel takes key from the window, not from the menu.
        DispatchQueue.main.async { [weak customDurationPanel, timer, disappearingAnchor, currentSeconds, locale] in
            guard timer.canSet else { return }
            customDurationPanel?.openCustomDuration(
                below: disappearingAnchor.view, locale: locale, currentSeconds: currentSeconds, timer: timer)
        }
    }
}

extension ChatInfoFloatingPanel {
    /// Custom…, dropped from the Disappearing circle. Cancel and Set both close it.
    func openCustomDuration(below anchor: NSView?, locale: Locale, currentSeconds: UInt64, timer: ChatInfoTimerAction) {
        open(below: anchor, locale: locale) {
            DisappearingCustomDurationPanel(currentSeconds: currentSeconds) { [weak self] in
                self?.close()
            } onSet: { [weak self] seconds in
                self?.close()
                timer.set(seconds)
            }
        }
    }
}

/// Custom…: the time frame, then the amount, side by side as native pop-ups of one width, then
/// Cancel and Set. Both lists are fixed, so whatever they show is a valid timer; changing the time
/// frame moves the amount into its list. Shown in a panel dropped from the Disappearing circle.
struct DisappearingCustomDurationPanel: View {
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
        // The panel is sized to fit, so the notice takes the controls' width and wraps under them
        // instead of stretching the panel to one long line (#1370).
        ControlWidthStack(spacing: 12) {
            // Time frame first, then the amount; both as wide as the wider needs (the time frame,
            // whose longest name outmeasures any count), so the pair keeps its width as values change.
            // Each keeps a real name for VoiceOver; the pop-ups show only their values.
            EqualWidthRow(spacing: 8) {
                WidthFillingPopUpButton(
                    accessibilityName: L10n.string("Duration unit", locale: locale),
                    titles: duration.units.map(\.label),
                    selection: Binding(
                        get: { duration.units.firstIndex(of: duration.unit) ?? 0 },
                        set: { duration.unit = duration.units[$0] }
                    )
                )
                WidthFillingPopUpButton(
                    accessibilityName: L10n.string("Duration value", locale: locale),
                    titles: duration.counts.map { $0.formatted(.number.locale(locale)) },
                    selection: Binding(
                        get: { duration.counts.firstIndex(of: duration.count) ?? 0 },
                        set: { duration.count = duration.counts[$0] }
                    )
                )
            }

            HStack(spacing: 8) {
                Button(L10n.string("Cancel", locale: locale), role: .cancel, action: onCancel)
                    .wnSecondaryButtonStyle()
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("Set", locale: locale)) { onSet(duration.seconds) }
                    .wnPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
            }

            DisappearingMessagesNotice()
                .layoutValue(key: FollowsControlWidth.self, value: true)
        }
        .padding(16)
    }
}

/// Marks a `ControlWidthStack` subview that takes the stack's width instead of setting it.
private struct FollowsControlWidth: LayoutValueKey {
    static let defaultValue = false
}

/// A centred column as wide as its widest control, where text marked `FollowsControlWidth` wraps
/// to that width rather than widening the column to its own one-line length.
struct ControlWidthStack: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = controlWidth(subviews)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(subviews.count - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = controlWidth(subviews)
        var y = bounds.minY
        for subview in subviews {
            let child = ProposedViewSize(width: width, height: nil)
            subview.place(at: CGPoint(x: bounds.midX, y: y), anchor: .top, proposal: child)
            y += subview.sizeThatFits(child).height + spacing
        }
    }

    private func controlWidth(_ subviews: Subviews) -> CGFloat {
        subviews.filter { !$0[FollowsControlWidth.self] }.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    }
}

/// A native pop-up button that takes the width it is offered, which SwiftUI's menu `Picker` does
/// not: it keeps its own, so two of them can't be made one width. Sized to its widest item when
/// nothing is offered.
struct WidthFillingPopUpButton: NSViewRepresentable {
    let accessibilityName: String
    let titles: [String]
    @Binding var selection: Int

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        if button.itemTitles != titles {
            button.removeAllItems()
            button.addItems(withTitles: titles)
        }
        if button.indexOfSelectedItem != selection { button.selectItem(at: selection) }
        button.setAccessibilityLabel(accessibilityName)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: NSPopUpButton, context: Context) -> CGSize? {
        let natural = button.intrinsicContentSize
        guard let width = proposal.width, width.isFinite, width > natural.width else { return natural }
        return CGSize(width: width, height: natural.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<Int>
        init(selection: Binding<Int>) { self.selection = selection }

        @objc func changed(_ sender: NSPopUpButton) {
            selection.wrappedValue = sender.indexOfSelectedItem
        }
    }
}

/// Lays its views out in a row, every one as wide as the widest needs, so two pop-ups showing
/// values of different lengths still read as a pair.
struct EqualWidthRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let width = widest(subviews)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
        return CGSize(width: width * CGFloat(subviews.count) + spacing * CGFloat(subviews.count - 1), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = widest(subviews)
        var x = bounds.minX
        for subview in subviews {
            subview.place(
                at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                proposal: ProposedViewSize(width: width, height: nil))
            x += width + spacing
        }
    }

    private func widest(_ subviews: Subviews) -> CGFloat {
        subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    }
}

#Preview("Menu") {
    Menu("Disappearing") {
        DisappearingMenuItems(
            currentSeconds: 2 * 2_592_000,
            timer: ChatInfoTimerAction(
                workspace: WorkspaceState.preview(), session: SessionState(), accountID: "account", groupID: "group",
                capabilities: { nil }),
            disappearingAnchor: ChatInfoPanelAnchorBox(), customDurationPanel: ChatInfoFloatingPanel())
    }
    .padding()
}

#Preview("Custom…") {
    DisappearingCustomDurationPanel(currentSeconds: 2 * 604_800, onCancel: {}, onSet: { _ in })
}
