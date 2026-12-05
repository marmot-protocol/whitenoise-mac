//
//  ChatInfoFloatingPanel.swift
//  whitenoise-mac
//
//  A small glass panel that drops from a Chat Info quick action, as its menu does, with no popover
//  tail (M-164). Used for Disappearing's Custom….
//

import AppKit
import SwiftUI

/// Shows one panel at a time under an anchor view. `NSPopover` always draws an arrow and has no
/// public way to hide it, so the panel is a borderless child window placed just below the anchor,
/// drawing its own glass. It becomes key so its default and cancel buttons answer Return and
/// Escape, and closes on a click anywhere outside it or when its window stops being key, as a
/// transient popover would. Not on the panel losing key: its own pop-up buttons' menus take it.
@MainActor
final class ChatInfoFloatingPanel {
    private var panel: NSPanel?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    var isOpen: Bool { panel != nil }

    /// Opens `content` centred under `anchor`. Does nothing when the anchor isn't in a window.
    func open(below anchor: NSView?, locale: Locale, @ViewBuilder content: () -> some View) {
        close()
        guard let anchor, let parent = anchor.window else { return }
        let anchorFrame = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))

        let hosting = NSHostingView(
            rootView: ChatInfoFloatingPanelSurface { content() }
                .environment(\.locale, locale)
                .fixedSize()
        )
        let size = hosting.fittingSize
        let margin = ChatInfoActionMorphMetrics.panelShadowMargin
        let frame = CGRect(
            x: anchorFrame.midX - size.width / 2 - margin,
            y: anchorFrame.minY - ChatInfoActionMorphMetrics.panelGap - size.height - margin,
            width: size.width + margin * 2,
            height: size.height + margin * 2
        ).integral

        let panel = ChatInfoFloatingPanelWindow(contentRect: frame)
        panel.appearance = parent.effectiveAppearance
        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        hosting.frame = NSRect(x: margin, y: margin, width: size.width, height: size.height)
        container.addSubview(hosting)
        panel.contentView = container

        parent.addChildWindow(panel, ordered: .above)
        panel.makeKey()
        self.panel = panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, event.window !== panel else { return }
                self.close()
            }
            return event
        }
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        // The panel taking key from its window is not a reason to close.
                        guard let self, NSApp.keyWindow !== self.panel else { return }
                        self.close()
                    }
                })
        }
    }

    func close() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        guard let panel else { return }
        self.panel = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

private final class ChatInfoFloatingPanelWindow: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // The surface draws its own shadow inside the margin.
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The panel's face: glass on macOS 26, as the system's menus are, a menu material before.
struct ChatInfoFloatingPanelSurface<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ChatInfoActionMorphMetrics.panelCornerRadius)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.9)), in: shape)
                .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 16, y: 4)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .shadow(color: Color(nsColor: .shadowColor).opacity(0.18), radius: 16, y: 4)
        }
    }
}

/// Hands the AppKit view behind a SwiftUI view to whoever needs its place on screen.
struct ChatInfoPanelAnchor: NSViewRepresentable {
    let box: ChatInfoPanelAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

@MainActor
final class ChatInfoPanelAnchorBox {
    weak var view: NSView?
}

#Preview("Panel surface") {
    ChatInfoFloatingPanelSurface {
        Text(verbatim: "Custom…")
            .padding()
    }
    .padding(40)
}
