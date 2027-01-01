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

        /// Address the field in this window even when a different window has the keyboard.
        func replaceField(prompt: String, with value: String) async {
            let prompts = wordings(of: prompt)
            func input(in view: NSView) -> NSTextField? {
                if let text = view as? NSTextField, text.isEditable, let placeholder = text.placeholderString,
                    prompts.contains(placeholder)
                {
                    return text
                }
                for child in view.subviews where !child.isHidden {
                    if let match = input(in: child) { return match }
                }
                return nil
            }
            await wait {
                guard let sheet = self.settingsWindow?.attachedSheet ?? self.window?.attachedSheet ?? self.window,
                    let root = sheet.contentView, let text = input(in: root), sheet.makeFirstResponder(text),
                    let editor = text.currentEditor() as? NSTextView
                else { return false }
                editor.insertText(value, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                return true
            }
        }

        /// Whether something with this name or identifier shows, in any of the app's windows.
        func shows(_ name: String) -> Bool { !elements(named: name).isEmpty }

        /// Descriptions in an empty state share one label with the title.
        func showsText(_ text: String) -> Bool {
            let texts = wordings(of: text)
            var found = false
            visitElements { _, names in
                if names.contains(where: { name in texts.contains { name.contains($0) } }) { found = true }
            }
            return found
        }

        /// A form button can include its value or caption in its name.
        func pressDetailsButton(containing text: String) async {
            let texts = wordings(of: text)
            var target: AnyObject?
            visitElements { element, names in
                if target == nil, element.accessibilityRole?() == .button,
                    names.contains(where: { name in texts.contains { name.contains($0) } })
                {
                    target = element
                }
            }
            if let target, target.accessibilityPerformPress?() == true || click(target) { return }
            await press(text)
        }

        /// A disclosure or checkbox can have a count or an explanation in its label.
        func pressOption(containing text: String) async {
            let texts = wordings(of: text)
            await wait {
                var pressed = false
                self.visitElements { element, names in
                    guard !pressed, names.contains(where: { name in texts.contains { name.contains($0) } })
                    else { return }
                    pressed = element.accessibilityPerformPress?() == true
                }
                return pressed
            }
        }

        func canPress(_ name: String) -> Bool {
            elements(named: name).contains { $0.isAccessibilityEnabled?() == true }
        }

        /// Scrolls the open chat, from 0 at its first message to 1 at its last.
        func scrollChat(to part: CGFloat) async {
            await wait { (self.transcript?.numberOfRows ?? 0) > 0 }
            guard let table = transcript, let clip = table.enclosingScrollView?.contentView else { return }
            table.scroll(NSPoint(x: 0, y: max(0, table.bounds.height - clip.bounds.height) * part))
        }

        /// Scrolls the page in Settings to its end.
        func scrollSettingsToEnd() async { await scrollToEnd { $0.settingsWindow } }

        /// The error can be above the warning or after the last section on older builds.
        func showSettingsError(_ message: String) async {
            guard let window = settingsWindow else { return }
            let frame = await find(message, at: 0)?.accessibilityFrame?()
            if let frame, !frame.isEmpty, window.frame.contains(frame) { return }
            await scrollSettingsToEnd()
        }

        /// Scrolls the onboarding card to its end.
        func scrollCardToEnd() async { await scrollToEnd { $0.window } }

        private func scrollToEnd(of window: (DebugApp) -> NSWindow?) async {
            try? await Task.sleep(for: .milliseconds(350))
            guard let root = window(self)?.contentView else { return }
            var views = [root]
            while let view = views.popLast() {
                views += view.subviews
                if let scroll = view as? NSScrollView, scroll.bounds.width > 300, let doc = scroll.documentView {
                    doc.scroll(NSPoint(x: 0, y: max(0, doc.bounds.height - scroll.contentView.bounds.height)))
                }
            }
        }

        /// The table exposes its rows but not the controls inside each hosted message. Start at
        /// the visible cells themselves, so a chip named “More” can never open the toolbar menu.
        @discardableResult
        func pressInMessage(_ name: String, includingDetail: Bool = false) async -> Bool {
            for _ in 0..<80 {
                guard !Task.isCancelled else { return false }
                if let element = messageControl(named: name, includingDetail: includingDetail) {
                    return element.accessibilityPerformPress?() == true || click(element)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        func messageControl(named name: String, includingDetail: Bool = false) -> AnyObject? {
            let wanted = wordings(of: name)
            return findInMessages { element, names in
                guard includingDetail else { return !wanted.isDisjoint(with: names) }
                return element.accessibilityRole?() == .button
                    && names.contains { own in wanted.contains { own.contains($0) } }
            }
        }

        /// Whether a message on screen shows this text, whatever else is around it.
        func messageShows(_ text: String) -> Bool {
            let wanted = wordings(of: text)
            return findInMessages { _, names in
                names.contains { own in wanted.contains { own.contains($0) } }
            } != nil
        }

        private func findInMessages(_ matches: (AnyObject, [String]) -> Bool) -> AnyObject? {
            Self.wakeAccessibility
            func control(in element: AnyObject) -> AnyObject? {
                if matches(element, Self.names.compactMap { Self.text($0, of: element) }) { return element }
                for child in Self.list(NSSelectorFromString("accessibilityChildren"), of: element) {
                    if let match = control(in: child) { return match }
                }
                return nil
            }
            guard let table = transcript, let rows = Range(table.rows(in: table.visibleRect)) else { return nil }
            for row in rows {
                guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptHostingCell
                else { continue }
                if let match = control(in: cell.host.view) { return match }
            }
            return nil
        }

        /// The last message, or the last one still to be sent. A footer or a loading row can follow it.
        var lastChatCell: TranscriptHostingCell? {
            let pending = workspace.selectedOutgoingMessages.last.map { TranscriptRow.pending($0).id }
            guard let id = pending ?? workspace.transcript.messages.last?.id, let table = transcript,
                let rows = Range(table.rows(in: table.visibleRect))
            else { return nil }
            for index in rows.reversed() {
                if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? TranscriptHostingCell,
                    cell.rowId == id
                {
                    return cell
                }
            }
            return nil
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
            let names = wordings(of: name)
            var found: [AnyObject] = []
            visitElements { if !names.isDisjoint(with: $1) { found.append($0) } }
            return found
        }

        /// The states name controls in English. The app may be in another language.
        private func wordings(of name: String) -> Set<String> {
            [name, L10n.string(name, locale: workspace.preferredLocale)]
        }

        /// Goes through what the app tells assistive apps, from the front window to the back.
        private func visitElements(_ visit: (AnyObject, [String]) -> Void) {
            Self.wakeAccessibility
            var seen = Set<ObjectIdentifier>()
            func look(_ element: AnyObject) {
                guard seen.insert(ObjectIdentifier(element)).inserted else { return }
                visit(element, Self.names.compactMap { Self.text($0, of: element) }.filter { !$0.isEmpty })
                for inside in Self.insides { Self.list(inside, of: element).forEach(look) }
            }
            for window in openWindows.reversed() { look(window) }
        }

        private static let names = [
            "accessibilityIdentifier", "accessibilityLabel", "accessibilityTitle", "accessibilityValue",
        ].map(NSSelectorFromString)

        private static let insides = ["accessibilityVisibleRows", "accessibilityChildren"].map(NSSelectorFromString)

        /// Asked this way because a list's rows aren't the type the declaration says, which Swift stops at.
        private static func list(_ name: Selector, of element: AnyObject) -> [AnyObject] {
            guard let element = element as? NSObject, element.responds(to: name) else { return [] }
            let answer = element.perform(name)?.takeUnretainedValue() as? NSArray
            return answer?.map { $0 as AnyObject } ?? []
        }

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
            var windows = [window, settingsWindow, mediaLibraryWindow].compactMap(\.self)
            var next = 0
            while next < windows.count {
                let more = [windows[next].attachedSheet].compactMap(\.self) + (windows[next].childWindows ?? [])
                windows += more.filter { !windows.contains($0) }
                next += 1
            }
            return windows
        }

        // MARK: - The mouse

        func hover(_ name: String) async {
            guard let window, let root = window.contentView,
                let frame = await find(name, at: 0)?.accessibilityFrame?()
            else { return }
            // A growing editor can still report its previous frame. Use the tracking area
            // nearest in size to the named element, at its current position in the window.
            root.layoutSubtreeIfNeeded()
            var views = [root]
            var trackers: [ComposerHoverTracker.TrackingView] = []
            while let view = views.popLast() {
                views += view.subviews
                if let tracker = view as? ComposerHoverTracker.TrackingView {
                    trackers.append(tracker)
                }
            }
            guard
                let target = trackers.min(by: {
                    abs($0.bounds.width - frame.width) < abs($1.bounds.width - frame.width)
                })
            else { return }
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            let time = ProcessInfo.processInfo.systemUptime
            if let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: time, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 0, pressure: 0)
            {
                window.sendEvent(event)
            }
            guard
                let entered = NSEvent.enterExitEvent(
                    with: .mouseEntered, location: point,
                    modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, trackingNumber: 0, userData: nil)
            else { return }
            target.mouseEntered(with: entered)
        }

        func drop(_ urls: [URL], holding: Bool = false) {
            guard let window, let root = window.contentView, let transcript else { return }
            let box = transcript.convert(transcript.visibleRect, to: nil)
            let point = NSPoint(x: box.midX, y: box.midY)
            let drag = DebugDrop(urls, window: window, point: point)
            var views = [root]
            while let view = views.popLast() {
                views += view.subviews
                guard !view.registeredDraggedTypes.isEmpty, view.visibleRect.contains(view.convert(point, from: nil))
                else { continue }
                let operation = view.draggingEntered(drag)
                guard !operation.isEmpty else { continue }
                fileDrag = drag
                _ = view.draggingUpdated(drag)
                if !holding, view.prepareForDragOperation(drag) {
                    let accepted = view.performDragOperation(drag)
                    if accepted { view.concludeDragOperation(drag) }
                }
                return
            }
            drag.draggingPasteboard.releaseGlobally()
        }

        /// Send a pointer move to a SwiftUI hover target without moving the real pointer.
        func pointAt(_ name: String) async {
            guard let window, let frame = await find(name, at: 0)?.accessibilityFrame?() else { return }
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            guard
                let event = NSEvent.mouseEvent(
                    with: .mouseMoved, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            else { return }
            window.acceptsMouseMovedEvents = true
            window.sendEvent(event)
        }

        /// Hit the triangle immediately before the disclosure label, even when Settings isn’t key.
        func expandDeviceGroup(_ label: String) async {
            guard let window = settingsWindow, let frame = await find(label, at: 0)?.accessibilityFrame?() else {
                return
            }
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.minX - 8, y: frame.midY))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                if let event { window.sendEvent(event) }
            }
        }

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
