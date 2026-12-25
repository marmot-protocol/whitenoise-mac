// coverage:ignore-file
//
//  DebugWindows.swift
//
//  The windows Debug Screens opens. The app keeps track of its one main window and its one Settings
//  window by itself; this keeps White Noise Dev's own two apart from the made-up ones.
//

#if DEBUG
    import AppKit
    import SwiftUI

    enum DebugWindows {
        enum Role { case picker, app, settings }

        private(set) static weak var picker: NSWindow?
        private(set) static weak var app: NSWindow?
        private(set) static weak var settings: NSWindow?
        private static weak var ownMainWindow: NSWindow?
        private static weak var ownSettingsWindow: NSWindow?
        private static var keyWindowObserver: NSObjectProtocol?

        /// Whether the app window is out of sight while it goes from one state to the next.
        static var isAppHidden = false {
            didSet { applyAppVisibility() }
        }

        /// Whether `window` is one of Debug Screens' windows, or a sheet on one.
        static func owns(_ window: NSWindow?) -> Bool {
            guard let window else { return false }
            return sequence(first: window, next: \.sheetParent).contains {
                $0 === picker || $0 === app || $0 === settings
            }
        }

        static func register(_ window: NSWindow, as role: Role) {
            switch role {
            case .picker: picker = window
            case .app: app = window
            case .settings: settings = window
            }
            rememberOwnWindows()
            applyAppVisibility()
            // The Settings view names its window as the app's while it joins it, in either order.
            if role == .settings { DispatchQueue.main.async { keepOwnSettingsWindow() } }
            guard keyWindowObserver == nil else { return }
            keyWindowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil
            ) { notification in
                let window = notification.object as? NSWindow
                MainActor.assumeIsolated { windowDidBecomeKey(window) }
            }
        }

        static func applyAppVisibility() {
            guard let app else { return }
            for window in sequence(first: app, next: \.attachedSheet) { window.alphaValue = isAppHidden ? 0 : 1 }
        }

        /// The app window is gone: White Noise Dev's own windows are the only ones again.
        static func appWindowDidClose() {
            rememberOwnWindows()
            ConversationWindowIdentity.window = ownMainWindow
            keepOwnSettingsWindow()
        }

        /// The app acts on the main window it knows of, so that is the one being used right now.
        private static func windowDidBecomeKey(_ window: NSWindow?) {
            guard let window, window !== picker else { return }
            rememberOwnWindows()
            ConversationWindowIdentity.window = owns(window) ? app : ownMainWindow
            keepOwnSettingsWindow()
        }

        /// Never the made-up one: closing it would make White Noise Dev's Settings close too.
        private static func keepOwnSettingsWindow() {
            rememberOwnWindows()
            SettingsWindowIdentity.window = ownSettingsWindow
        }

        private static func rememberOwnWindows() {
            if let window = ConversationWindowIdentity.window, window !== app { ownMainWindow = window }
            if let window = SettingsWindowIdentity.window, window !== settings { ownSettingsWindow = window }
        }
    }

    /// Tells `DebugWindows` which window it is in.
    struct DebugWindowRegistration: NSViewRepresentable {
        let role: DebugWindows.Role

        func makeNSView(context: Context) -> RegistrationView { RegistrationView(role: role) }
        func updateNSView(_ view: RegistrationView, context: Context) {}

        final class RegistrationView: NSView {
            private let role: DebugWindows.Role

            init(role: DebugWindows.Role) {
                self.role = role
                super.init(frame: .zero)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let window { DebugWindows.register(window, as: role) }
            }
        }
    }

    #Preview {
        Text(verbatim: "Registered").background { DebugWindowRegistration(role: .picker) }
    }
#endif
