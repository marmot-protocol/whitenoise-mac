import AppKit

/// A field editor can be reused by the next control. Style only the active editor
/// of a registered White Noise window, its sheets or its child panels.
@MainActor
final class TextSelectionAppearance: NSObject {
    static let shared = TextSelectionAppearance()

    private let roots = NSHashTable<NSWindow>.weakObjects()
    private weak var keyWindow: NSWindow?
    private var focus: NSKeyValueObservation?
    private var editability: NSKeyValueObservation?
    private weak var editor: NSTextView?
    private var original: [NSAttributedString.Key: Any] = [:]

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification, object: nil)
    }

    /// Register each editable app scene at its root. Owned sheets and child panels inherit it.
    func register(_ window: NSWindow) {
        roots.add(window)
        if window.isKeyWindow { follow(window) }
    }

    @objc private func becameKey(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        // Decorative child windows can echo their parent's key notification
        // without taking keyboard focus from its editor.
        if window.parent != nil, !window.canBecomeKey { return }
        for owner in sequence(first: window, next: { $0.sheetParent ?? $0.parent }) {
            if owner is NSSavePanel { return }
            if roots.contains(owner) {
                follow(window)
                return
            }
        }
    }

    @objc private func resignedKey(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === keyWindow else { return }
        focus = nil
        keyWindow = nil
        track(nil)
    }

    private func follow(_ window: NSWindow) {
        guard window !== keyWindow else { return }
        keyWindow = window
        // Selection notifications arrive at mouse-up, too late for the first drag.
        focus = window.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                self?.track(window.firstResponder as? NSTextView)
            }
        }
    }

    private func track(_ view: NSTextView?) {
        editability = nil
        guard let view else {
            select(nil)
            return
        }
        // A field editor can change roles without giving up focus.
        editability = view.observe(\.isEditable, options: [.initial, .new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                self?.select(view.isEditable ? view : nil)
            }
        }
    }

    private func select(_ next: NSTextView?) {
        guard next !== editor else { return }
        if let editor { editor.selectedTextAttributes = original }
        editor = nil
        original = [:]
        guard let next else { return }
        editor = next
        original = next.selectedTextAttributes
        var attributes = original
        attributes[.backgroundColor] = WNNSColor.textSelectionBackground
        attributes[.foregroundColor] = WNNSColor.textSelectionForeground
        next.selectedTextAttributes = attributes
    }
}
