// coverage:ignore-file
//
//  DebugHands.swift
//
//  Presses, types and scrolls in the app's windows the way a person does, for what a view keeps to
//  itself: a popover, a panel, a row that unfolds. Where the app has a model for it, use that instead.
//

#if DEBUG
    import AppKit
    import ApplicationServices

    extension DebugApp {
        /// Presses the control with this name or accessibility identifier, once it is there. `index` picks
        /// one of several, from the top. Never a menu: the app stands still while one is open.
        @discardableResult
        func press(_ name: String, at index: Int = 0) async -> Bool {
            guard let element = await find(name, at: index) else { return false }
            if element.accessibilityPerformPress?() == true { return true }
            return click(element)
        }

        /// Clicks whatever has this name with the mouse, for what isn't a control.
        @discardableResult
        func click(_ name: String, at index: Int = 0) async -> Bool {
            guard let element = await find(name, at: index) else { return false }
            return click(element)
        }

        /// Types into whatever has the keyboard, such as a field that takes it as it appears.
        func type(_ text: String) {
            let editor = openWindows.reversed().compactMap { $0.firstResponder as? NSTextView }.first
            editor?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        /// Whether something with this name or identifier shows, in any of the app's windows.
        func shows(_ name: String) -> Bool { !elements(named: name).isEmpty }

        /// Scrolls the open chat, from 0 at its first message to 1 at its last.
        func scrollChat(to part: CGFloat) async {
            await wait { (self.transcript?.numberOfRows ?? 0) > 0 }
            guard let table = transcript, let clip = table.enclosingScrollView?.contentView else { return }
            table.scroll(NSPoint(x: 0, y: max(0, table.bounds.height - clip.bounds.height) * part))
        }

        private var transcript: NSTableView? {
            var views = [window?.contentView].compactMap(\.self)
            while !views.isEmpty {
                let view = views.removeFirst()
                if let table = view as? NSTableView, table.accessibilityIdentifier() == "conversation.transcript" {
                    return table
                }
                views += view.subviews
            }
            return nil
        }

        // MARK: - Finding

        /// What is on screen by name, to find out what to press.
        var namesOnScreen: [String] {
            var names: [String] = []
            visitElements { element, own in
                names.append(([element.accessibilityRole?()?.rawValue ?? "?"] + own).joined(separator: " | "))
            }
            return names
        }

        private func find(_ name: String, at index: Int) async -> AnyObject? {
            for _ in 0..<100 {
                let found = elements(named: name)
                if found.count > index { return found[index] }
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return nil }
            }
            return nil
        }

        private func elements(named name: String) -> [AnyObject] {
            var found: [AnyObject] = []
            visitElements { if $1.contains(name) { found.append($0) } }
            return found
        }

        /// Goes through what the app tells assistive apps, from the front window to the back.
        private func visitElements(_ visit: (AnyObject, [String]) -> Void) {
            Self.wakeAccessibility
            var seen = Set<ObjectIdentifier>()
            func look(_ element: AnyObject) {
                guard seen.insert(ObjectIdentifier(element)).inserted else { return }
                visit(element, Self.names.compactMap { Self.text($0, of: element) }.filter { !$0.isEmpty })
                let rows = element.accessibilityVisibleRows?() ?? []
                for child in rows + (element.accessibilityChildren?() ?? []) { look(child as AnyObject) }
            }
            for window in openWindows.reversed() { look(window) }
        }

        private static let names = [
            "accessibilityIdentifier", "accessibilityLabel", "accessibilityTitle", "accessibilityValue",
        ].map(NSSelectorFromString)

        /// Asked this way because some controls answer with formatted text, whatever the declaration says.
        private static func text(_ name: Selector, of element: AnyObject) -> String? {
            guard let element = element as? NSObject, element.responds(to: name) else { return nil }
            let answer = element.perform(name)?.takeUnretainedValue()
            return (answer as? NSAttributedString)?.string ?? answer as? String
        }

        /// SwiftUI keeps its controls to itself until the first question from outside, which this is.
        private static let wakeAccessibility: Void = {
            var windows: CFTypeRef?
            AXUIElementCopyAttributeValue(
                AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
        }()

        /// The app window and everything open over it: sheets, popovers, and Settings.
        private var openWindows: [NSWindow] {
            var windows = [window, settingsWindow].compactMap(\.self)
            var next = 0
            while next < windows.count {
                let more = [windows[next].attachedSheet].compactMap(\.self) + (windows[next].childWindows ?? [])
                windows += more.filter { !windows.contains($0) }
                next += 1
            }
            return windows
        }

        // MARK: - The mouse

        private func click(_ element: AnyObject) -> Bool {
            guard let frame = element.accessibilityFrame?(), !frame.isEmpty,
                let window = openWindows.reversed().first(where: { $0.frame.intersects(frame) })
            else { return false }
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                if let event { window.sendEvent(event) }
            }
            return true
        }
    }
#endif
