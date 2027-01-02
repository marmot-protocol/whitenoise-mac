// coverage:ignore-file
#if DEBUG
    import AppKit

    /// Keep an inert picture of each outgoing fixture window until its replacement has laid out.
    /// No window is captured outside this process, and nothing is saved to disk.
    final class DebugFixtureCover {
        private var panels: [NSWindow: CoverPanel] = [:]
        private var monitor: Any?

        private final class CoverPanel: NSPanel {
            override var canBecomeKey: Bool { false }
            override var canBecomeMain: Bool { false }
        }

        func hold(_ main: NSWindow, settings: NSWindow?, media: NSWindow?) async {
            let roots = [main, settings, media].compactMap { $0 }
            // An interrupted switch may have opened another window since the previous hold.
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [
                    .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                    .keyDown, .scrollWheel,
                ]
            ) { event in
                guard let target = event.window else { return event }
                if event.type == .keyDown, Self.isWindowCommand(event) { return event }
                for owner in sequence(first: target, next: { $0.sheetParent ?? $0.parent })
                where roots.contains(owner) {
                    return nil
                }
                return event
            }
            // A new selection can interrupt capture between two windows.
            for root in roots where panels[root] == nil {
                guard !Task.isCancelled else { return }
                await holdPicture(of: root)
            }
        }

        private func holdPicture(of root: NSWindow) async {
            // A sheet or child panel can appear or close as the picker takes focus.
            for _ in 0..<3 {
                guard !Task.isCancelled, root.isVisible, !root.isMiniaturized, root.alphaValue > 0 else { return }
                let picture: DebugWindowPicture
                do {
                    picture = try await DebugWindowPicture.capture(root)
                } catch DebugWindowPicture.Failure.changed {
                    continue
                } catch {
                    return
                }
                guard !Task.isCancelled, let image = NSImage(data: picture.png) else { return }
                let layers = DebugWindowPicture.layers(of: root)
                guard let top = layers.last, layers.count == picture.windows.count,
                    layers.allSatisfy({ picture.windows[$0.windowNumber] == $0.frame })
                else { continue }
                show(image, in: picture.frame, above: top, for: root)
                return
            }
        }

        private static func isWindowCommand(_ event: NSEvent) -> Bool {
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags == [.control, .option, .command] {
                return event.charactersIgnoringModifiers?.lowercased() == "t"
            }
            if flags == [.command, .option] {
                return event.specialKey == .upArrow || event.specialKey == .downArrow
                    || event.charactersIgnoringModifiers?.lowercased() == "r"
            }
            return flags == .command && ["q", "w", "h"].contains(event.charactersIgnoringModifiers?.lowercased() ?? "")
        }

        private func show(_ image: NSImage, in frame: NSRect, above window: NSWindow, for root: NSWindow) {
            let cover = CoverPanel(
                contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            cover.level = window.level
            cover.isReleasedWhenClosed = false
            cover.isExcludedFromWindowsMenu = true
            cover.isRestorable = false
            cover.hasShadow = root.hasShadow
            cover.isOpaque = false
            cover.backgroundColor = .clear
            cover.hidesOnDeactivate = false
            cover.isMovable = false
            cover.animationBehavior = .none
            cover.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
            let view = NSImageView(image: image)
            view.imageScaling = .scaleAxesIndependently
            cover.contentView = view
            panels[root] = cover
            cover.order(.above, relativeTo: window.windowNumber)
            cover.displayIfNeeded()
        }

        func clear() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            for panel in panels.values { panel.orderOut(nil) }
            panels.removeAll()
        }

        isolated deinit { clear() }
    }
#endif
