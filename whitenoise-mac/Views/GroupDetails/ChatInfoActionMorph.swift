//
//  ChatInfoActionMorph.swift
//  whitenoise-mac
//
//  Chat Info's quick actions as glass icon circles, and the menu Disappearing messages opens: on
//  macOS 26 the circle's own glass grows into the menu and shrinks back into it, as the chat list's
//  Filter control does (M-106); before that a native pull-down. Mute opens a native menu
//  (`ChatInfoGlassMenu`).
//
//  The circles sit in a `Form` section header, which cannot draw past its row, so the open menu
//  is drawn by an overlay over the whole pane (`ChatInfoActionMorphOverlay`). While a menu is open
//  its circle is hidden and the overlay draws a stand-in in the same place, so the glass the menu
//  grows from is the circle's.
//

import AppKit
import SwiftUI

/// One row of a quick-action menu.
struct ChatInfoMenuItem: Identifiable {
    let id: String
    let title: String
    var systemImage: String? = nil
    var isChecked = false
    var isEnabled = true
    let action: () -> Void
}

/// Which quick-action menu is open, where its circle is, and what it lists.
@MainActor @Observable
final class ChatInfoActionMorphHost {
    struct Presentation {
        let id: String
        let symbol: String
        /// The circle is drawn filled (`ChatInfoGlassIconButton.isFilled`), so its stand-in is too.
        let isFilled: Bool
        /// Groups of rows, divided by separators.
        let sections: [[ChatInfoMenuItem]]
        let menuSize: CGSize
    }

    private(set) var presentation: Presentation?
    /// The glass is the menu rather than the circle.
    private(set) var isExpanded = false
    /// Each circle's frame in the window (`.global`), by action id.
    var circleFrames: [String: CGRect] = [:]

    func isHidingCircle(_ id: String) -> Bool { presentation?.id == id }

    func open(
        id: String, symbol: String, isFilled: Bool = false, sections: [[ChatInfoMenuItem]], locale: Locale,
        reduceMotion: Bool
    ) {
        guard presentation == nil else { return }
        let menuSize = NSHostingView(
            rootView: ChatInfoMorphMenuRows(sections: sections, highlighted: nil, onChoose: { _ in })
                .environment(\.locale, locale)
                .fixedSize()
        ).fittingSize
        presentation = Presentation(
            id: id, symbol: symbol, isFilled: isFilled, sections: sections, menuSize: menuSize)
        // The stand-in lands first, with no animation, then grows on the next turn.
        DispatchQueue.main.async { [weak self] in
            withAnimation(reduceMotion ? nil : ChatInfoActionMorphMetrics.animation) { self?.isExpanded = true }
        }
    }

    func close(reduceMotion: Bool) {
        guard presentation != nil, isExpanded else { return }
        withAnimation(reduceMotion ? nil : ChatInfoActionMorphMetrics.animation) {
            isExpanded = false
        } completion: { [weak self] in
            guard let self, !self.isExpanded else { return }
            self.presentation = nil
        }
    }

    /// Gone at once, as when the pane closes or the chat changes.
    func reset() {
        presentation = nil
        isExpanded = false
    }
}

enum ChatInfoActionMorphMetrics {
    static let animation = Animation.smooth(duration: 0.3)
    static let menuCornerRadius: CGFloat = 20
    /// Between the menu's edge and its rows' highlight, which stays concentric with the corners.
    static let inset: CGFloat = 4
    static let symbolColumnWidth: CGFloat = 20
    /// The pane's side margin, which the open menu never crosses.
    static let paneMargin: CGFloat = 16
    /// The symbol's square inside a circle. With the large control's padding it makes the circle
    /// as wide as the toolbar's glass ✕ over the pane (36 pt on macOS 26); at 22 pt the circles
    /// measured 2 pt smaller than the ✕ beside them.
    static let glyphSize: CGFloat = 24
    /// The whole circle: what the large glass button draws around `glyphSize`, for the one circle
    /// that has to draw its own glass (a menu's label, which `.buttonStyle(.glass)` leaves flat).
    static let circleDiameter: CGFloat = 36
    /// Between neighbouring quick actions' columns.
    static let actionSpacing: CGFloat = 12
    /// Between a circle and its caption (M-159).
    static let captionSpacing: CGFloat = 4
    /// How far a caption shrinks before it truncates, as iOS's quick actions.
    static let captionMinimumScaleFactor: CGFloat = 0.8
}

/// A quick action: a clear glass circle (bordered before macOS 26) holding one symbol. Filled, it is
/// a solid disc in the text colour with the symbol cut out in the window's background colour, for an
/// action whose setting is on (Disappearing messages with a timer set); it inverts with the
/// appearance and keeps the clear circle's size.
struct ChatInfoGlassIconButton: View {
    let symbol: String
    let help: String
    var isFilled = false
    let action: () -> Void

    var body: some View {
        if isFilled {
            Button(action: action) {
                ChatInfoGlassIconGlyph(symbol: symbol, isFilled: true)
                    .chatInfoFilledCircle()
            }
            .buttonStyle(ChatInfoFilledCircleButtonStyle())
            .help(help)
            .accessibilityLabel(help)
        } else {
            let button = Button(action: action) {
                ChatInfoGlassIconGlyph(symbol: symbol)
            }
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .help(help)
            .accessibilityLabel(help)

            if #available(macOS 26.0, *) {
                button.buttonStyle(.glass)
            } else {
                button.buttonStyle(.bordered)
            }
        }
    }
}

struct ChatInfoGlassIconGlyph: View {
    let symbol: String
    /// Drawn on a filled disc: the symbol takes the window's background colour.
    var isFilled = false

    var body: some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(isFilled ? WNColor.fillContentPrimary : WNColor.textPrimary)
            .frame(width: ChatInfoActionMorphMetrics.glyphSize, height: ChatInfoActionMorphMetrics.glyphSize)
    }
}

extension View {
    /// The filled quick-action circle: a solid disc in the text colour, as large as the clear ones.
    fileprivate func chatInfoFilledCircle() -> some View {
        frame(width: ChatInfoActionMorphMetrics.circleDiameter, height: ChatInfoActionMorphMetrics.circleDiameter)
            .background(Circle().fill(WNColor.fillPrimary))
            .contentShape(Circle())
    }
}

/// The filled circle's press and disabled states, which a plain button leaves out.
private struct ChatInfoFilledCircleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// A quick action that opens a menu: the morph on macOS 26, a native pull-down before.
struct ChatInfoGlassMenuButton: View {
    let id: String
    let symbol: String
    let help: String
    /// Drawn as the filled circle, for a setting that is on.
    var isFilled = false
    let host: ChatInfoActionMorphHost
    let sections: [[ChatInfoMenuItem]]

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if #available(macOS 26.0, *) {
            ChatInfoGlassIconButton(symbol: symbol, help: help, isFilled: isFilled) {
                host.open(
                    id: id, symbol: symbol, isFilled: isFilled, sections: sections, locale: locale,
                    reduceMotion: reduceMotion)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { host.circleFrames[id] = $0 }
            // The overlay's stand-in draws it while its menu is open; the swap is instant both ways.
            .opacity(host.isHidingCircle(id) ? 0 : 1)
            .transaction(value: host.isHidingCircle(id)) { $0.animation = nil }
        } else {
            Menu {
                ForEach(sections.indices, id: \.self) { index in
                    if index > 0 { Divider() }
                    ForEach(sections[index]) { item in
                        Toggle(isOn: Binding(get: { item.isChecked }, set: { _ in item.action() })) {
                            if let systemImage = item.systemImage {
                                Label(item.title, systemImage: systemImage)
                            } else {
                                Text(item.title)
                            }
                        }
                        .disabled(!item.isEnabled)
                    }
                }
            } label: {
                if isFilled {
                    ChatInfoGlassIconGlyph(symbol: symbol, isFilled: true)
                        .chatInfoFilledCircle()
                } else {
                    ChatInfoGlassIconGlyph(symbol: symbol)
                }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .modifier(ChatInfoMenuCircleStyle(isFilled: isFilled))
            .fixedSize()
            .help(help)
            .accessibilityLabel(help)
        }
    }
}

/// The pull-down's circle before macOS 26: bordered when clear, the label's own disc when filled.
private struct ChatInfoMenuCircleStyle: ViewModifier {
    let isFilled: Bool

    func body(content: Content) -> some View {
        if isFilled {
            content.buttonStyle(ChatInfoFilledCircleButtonStyle())
        } else {
            content
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.large)
        }
    }
}

/// Draws the open menu over the whole pane, growing out of its circle's glass (macOS 26).
struct ChatInfoActionMorphOverlay: View {
    let host: ChatInfoActionMorphHost

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var namespace
    @State private var paneFrame: CGRect = .zero
    @State private var highlighted: String?
    @FocusState private var isMenuFocused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if #available(macOS 26.0, *), let presentation = host.presentation,
                let circle = host.circleFrames[presentation.id]
            {
                let local = circle.offsetBy(dx: -paneFrame.minX, dy: -paneFrame.minY)
                let menu = menuFrame(size: presentation.menuSize, circle: local)
                GlassEffectContainer {
                    // Placed by padding, not `offset`, so the glass morphs between the real frames.
                    if host.isExpanded {
                        ChatInfoMorphMenuRows(sections: presentation.sections, highlighted: highlighted) { item in
                            choose(item)
                        }
                        .frame(width: menu.width, height: menu.height, alignment: .topLeading)
                        .glassEffect(
                            .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.6)).interactive(),
                            in: RoundedRectangle(cornerRadius: ChatInfoActionMorphMetrics.menuCornerRadius, style: .continuous)
                        )
                        .glassEffectID("menu", in: namespace)
                        .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 16, y: 4)
                        .padding(.leading, menu.minX)
                        .padding(.top, menu.minY)
                        .focusable()
                        .focusEffectDisabled()
                        .focused($isMenuFocused)
                        .onAppear { isMenuFocused = true }
                        .onKeyPress(.downArrow) { moveHighlight(by: 1, in: presentation); return .handled }
                        .onKeyPress(.upArrow) { moveHighlight(by: -1, in: presentation); return .handled }
                        .onKeyPress(.return) {
                            if let item = enabledItems(presentation).first(where: { $0.id == highlighted }) {
                                choose(item)
                            }
                            return .handled
                        }
                        .onExitCommand { close() }
                    } else {
                        ChatInfoGlassIconGlyph(symbol: presentation.symbol, isFilled: presentation.isFilled)
                            .frame(width: local.width, height: local.height)
                            .background {
                                if presentation.isFilled { Circle().fill(WNColor.fillPrimary) }
                            }
                            .glassEffect(.regular, in: Circle())
                            .glassEffectID("menu", in: namespace)
                            .padding(.leading, local.minX)
                            .padding(.top, local.minY)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                ChatInfoMorphOutsideClickMonitor(
                    menuFrameInWindow: menu.offsetBy(dx: paneFrame.minX, dy: paneFrame.minY),
                    onOutside: close
                )
                .frame(width: 0, height: 0)
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { paneFrame = $0 }
        .onChange(of: host.presentation?.id) { highlighted = nil }
        .onDisappear { host.reset() }
    }

    /// Top edge on the circle's; leading edge on the circle's, moved in so it stays inside the pane.
    private func menuFrame(size: CGSize, circle: CGRect) -> CGRect {
        let width = max(size.width, circle.width)
        let maxX = paneFrame.width - ChatInfoActionMorphMetrics.paneMargin - width
        let minX = max(ChatInfoActionMorphMetrics.paneMargin, min(circle.minX, maxX))
        return CGRect(x: minX, y: circle.minY, width: width, height: max(size.height, circle.height))
    }

    private func enabledItems(_ presentation: ChatInfoActionMorphHost.Presentation) -> [ChatInfoMenuItem] {
        presentation.sections.flatMap { $0 }.filter(\.isEnabled)
    }

    private func moveHighlight(by step: Int, in presentation: ChatInfoActionMorphHost.Presentation) {
        let items = enabledItems(presentation)
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == highlighted }
        let next = current.map { ($0 + step + items.count) % items.count } ?? (step > 0 ? 0 : items.count - 1)
        highlighted = items[next].id
    }

    private func choose(_ item: ChatInfoMenuItem) {
        guard item.isEnabled else { return }
        close()
        item.action()
    }

    private func close() {
        host.close(reduceMotion: reduceMotion)
    }
}

/// The menu's rows: one leading column for a checkmark or a symbol, the title, and the
/// text-colour wash under the pointer or the arrow keys, as the chat list's filter menu (M-106).
struct ChatInfoMorphMenuRows: View {
    let sections: [[ChatInfoMenuItem]]
    let highlighted: String?
    let onChoose: (ChatInfoMenuItem) -> Void

    @State private var hovered: String?

    private var hasSymbols: Bool { sections.joined().contains { $0.systemImage != nil } }
    private var hasChecks: Bool { sections.joined().contains(where: \.isChecked) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections.indices, id: \.self) { index in
                if index > 0 {
                    Divider()
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                }
                ForEach(sections[index]) { item in
                    Button {
                        onChoose(item)
                    } label: {
                        row(item)
                    }
                    .buttonStyle(.plain)
                    .disabled(!item.isEnabled)
                    .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
                    .accessibilityAddTraits(item.isChecked ? .isSelected : [])
                }
            }
        }
        .padding(ChatInfoActionMorphMetrics.inset)
    }

    private func row(_ item: ChatInfoMenuItem) -> some View {
        HStack(spacing: 8) {
            if hasChecks || hasSymbols {
                // One leading column, as a native menu draws it: the current value's checkmark, or a
                // command's symbol (Custom…). Two columns pushed every title far from its check.
                // Kept in place but hidden on other rows, so every title shares a column.
                Image(systemName: item.isChecked ? "checkmark" : (item.systemImage ?? "circle"))
                    .fontWeight(item.isChecked ? .semibold : nil)
                    .symbolRenderingMode(.monochrome)
                    .opacity(item.isChecked || item.systemImage != nil ? 1 : 0)
                    .frame(width: ChatInfoActionMorphMetrics.symbolColumnWidth)
                    .accessibilityHidden(true)
            }
            Text(item.title)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.body)
        .foregroundStyle(item.isEnabled ? .primary : .secondary)
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .background {
            if item.isEnabled, item.id == (hovered ?? highlighted) {
                RoundedRectangle(
                    cornerRadius: ChatInfoActionMorphMetrics.menuCornerRadius - ChatInfoActionMorphMetrics.inset,
                    style: .continuous
                )
                .fill(Color.primary.opacity(0.15))
            }
        }
    }
}

/// Closes the menu like a menu: a click outside it (which still goes through), a scroll, or the
/// window no longer being key.
private struct ChatInfoMorphOutsideClickMonitor: NSViewRepresentable {
    let menuFrameInWindow: CGRect
    let onOutside: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.menuFrameInWindow = menuFrameInWindow
        view.onOutside = onOutside
    }

    final class MonitorView: NSView {
        var menuFrameInWindow: CGRect = .zero
        var onOutside: (() -> Void)?
        private var monitor: Any?
        private var resignObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tearDown()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, let contentView = window.contentView else {
                        return event
                    }
                    if event.type == .scrollWheel || event.window !== window {
                        self.onOutside?()
                        return event
                    }
                    // `.global` SwiftUI coordinates run from the content view's top left.
                    let point = event.locationInWindow
                    let flipped = CGPoint(x: point.x, y: contentView.bounds.height - point.y)
                    if !self.menuFrameInWindow.contains(flipped) { self.onOutside?() }
                    return event
                }
            }
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onOutside?() }
            }
        }

        override func removeFromSuperview() {
            tearDown()
            super.removeFromSuperview()
        }

        private func tearDown() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
        }
    }
}

#Preview("Menu rows") {
    ChatInfoMorphMenuRows(
        sections: [
            [
                ChatInfoMenuItem(id: "off", title: "Off", isChecked: true, action: {}),
                ChatInfoMenuItem(id: "day", title: "1 day", action: {}),
            ],
            [ChatInfoMenuItem(id: "custom", title: "Custom…", action: {})],
        ],
        highlighted: "day",
        onChoose: { _ in }
    )
    .fixedSize()
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    .padding()
}

#Preview("Glass icon button") {
    HStack(spacing: 12) {
        ChatInfoGlassIconButton(symbol: "archivebox", help: "Archive Chat…", action: {})
        ChatInfoGlassIconButton(symbol: "timer", help: "Disappearing messages: 1 week", isFilled: true, action: {})
    }
    .padding()
}
