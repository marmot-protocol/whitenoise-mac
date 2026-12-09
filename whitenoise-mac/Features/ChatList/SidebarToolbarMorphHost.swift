import AppKit
import SwiftUI

/// Lets a control inside the sidebar's toolbar glass grow the glass into a panel (the Filter
/// capsule morphing into the filter menu, M-106).
///
/// A toolbar item cannot draw past the toolbar, so the morph runs in a borderless child window laid
/// exactly over the toolbar controls. The toolbar pill provides this host: it hands over the AppKit
/// views behind its capsule and New Chat glass, so the morph starts from their real frames, and
/// hides itself while the child window draws its stand-ins. A control that finds no host (the pill
/// is not around it) keeps its plain presentation.
@MainActor @Observable
final class SidebarToolbarMorphHost {
    /// The AppKit view behind the Filter/Search capsule's glass, its exact bounds.
    @ObservationIgnored weak var capsuleView: NSView?
    /// The AppKit view behind the New Chat circle's glass, its exact bounds.
    @ObservationIgnored weak var newChatView: NSView?
    /// Whether the capsule shows the loupe beside Filter (search is closed).
    @ObservationIgnored var showsSearch = true
    /// While true the toolbar controls are hidden and a child window draws them.
    var isHandedOff = false

    /// A view's frame on screen (AppKit's coordinates, origin at the bottom left); `nil` until it is
    /// laid out in a window.
    static func screenFrame(of view: NSView?) -> CGRect? {
        guard let view, let window = view.window, !view.bounds.isEmpty else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

extension EnvironmentValues {
    /// The toolbar pill's morph host, for the controls inside it; `nil` anywhere else.
    @Entry var sidebarToolbarMorphHost: SidebarToolbarMorphHost?
}

/// A zero-content view behind one of the toolbar's glass shapes, handing its AppKit view to the
/// morph host so the shape's frame can be read when a morph starts.
struct SidebarToolbarMorphAnchor: NSViewRepresentable {
    enum Shape {
        case capsule
        case newChat
    }

    let host: SidebarToolbarMorphHost
    let shape: Shape

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        register(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        register(view)
    }

    private func register(_ view: NSView) {
        switch shape {
        case .capsule: host.capsuleView = view
        case .newChat: host.newChatView = view
        }
    }
}
