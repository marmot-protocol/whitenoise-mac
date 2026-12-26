// coverage:ignore-file
#if DEBUG
    import AppKit

    enum DebugMarkTool: String, CaseIterable {
        case box, vertical, horizontal, pin

        /// The live panel and the saved picture both use a top-left origin, including the title bar.
        func rect(from start: CGPoint, to end: CGPoint, size: CGSize) -> CGRect? {
            guard size.width > 0, size.height > 0 else { return nil }
            func unit(_ point: CGPoint) -> CGPoint {
                CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
            }
            let a = unit(start)
            let b = unit(end)
            switch self {
            case .box:
                let width = abs(b.x - a.x)
                let height = abs(b.y - a.y)
                guard width * size.width >= 3, height * size.height >= 3 else { return nil }
                return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: width, height: height)
            case .vertical: return CGRect(x: b.x, y: 0, width: 0, height: 1)
            case .horizontal: return CGRect(x: 0, y: b.y, width: 1, height: 0)
            case .pin: return CGRect(origin: b, size: .zero)
            }
        }
    }

    struct DebugMarkGeometry: Equatable {
        let tool: DebugMarkTool
        let rect: CGRect
        let number: Int

        /// Compose the two unit rectangles exactly for an original picture, independent of
        /// today's pane widths. A sheet or floating panel can extend beyond its parent.
        static func picture(_ mark: DebugNoteMark, number: Int) -> Self? {
            guard let tool = DebugMarkTool(rawValue: mark.tool) else { return nil }
            return Self(tool: tool, rect: map(mark.rect, into: mark.targetRect), number: number)
        }

        static func map(_ rect: CGRect, into bounds: CGRect) -> CGRect {
            CGRect(
                x: bounds.minX + bounds.width * rect.minX, y: bounds.minY + bounds.height * rect.minY,
                width: bounds.width * rect.width, height: bounds.height * rect.height)
        }
    }

    /// The unit rectangle in a note always describes the entire target. When the mark
    /// fits a single column, also save its original horizontal span in window points.
    struct DebugMarkPanes: Equatable {
        let width: CGFloat
        var sidebar: CGFloat = 0
        var inspector: CGFloat = 0

        init(width: CGFloat, sidebar: CGFloat = 0, inspector: CGFloat = 0) {
            self.width = width
            self.sidebar = sidebar
            self.inspector = inspector
        }

        init(_ window: NSWindow) {
            self.init(width: window.frame.width)
            if let content = window.contentView { inspect(content, in: window) }
        }

        private mutating func inspect(_ view: NSView, in window: NSWindow) {
            guard !view.isHidden else { return }
            if let split = view as? NSSplitView, split.isVertical,
                let controller = split.delegate as? NSSplitViewController
            {
                for (item, column) in zip(controller.splitViewItems, split.arrangedSubviews)
                where !item.isCollapsed && !column.isHidden {
                    let rect = column.convert(column.bounds, to: nil)
                    guard rect.height >= window.frame.height * 0.5 && rect.width > 0 else { continue }
                    if item.behavior == .sidebar, rect.minX < 4 { sidebar = rect.maxX }
                    if item.behavior == .inspector, rect.maxX > width - 4 { inspector = width - rect.minX }
                }
            }
            // No split columns inside scrolling rows, text fields or image content.
            if view is NSScrollView || view is NSControl { return }
            for child in view.subviews { inspect(child, in: window) }
        }

        private func span(_ name: String) -> (start: CGFloat, length: CGFloat)? {
            switch name {
            case "sidebar" where sidebar > 0: (0, sidebar)
            case "inspector" where inspector > 0: (width - inspector, inspector)
            case "content" where width > sidebar + inspector: (sidebar, width - sidebar - inspector)
            default: nil
            }
        }

        func anchor(for rect: CGRect) -> String {
            guard sidebar > 0 || inspector > 0 else { return "window" }
            for name in ["sidebar", "inspector", "content"] {
                if let span = span(name), rect.minX * width >= span.start,
                    rect.maxX * width <= span.start + span.length
                {
                    return "\(name):\(span.start):\(span.length)"
                }
            }
            return "window"
        }

        /// Invert live placement when the window or its columns have changed size.
        /// For a move across columns, use the new column's proportion of the image.
        func stored(_ rect: CGRect, for mark: DebugNoteMark) -> (CGRect, String) {
            let next = anchor(for: rect)
            let key = next.split(separator: ":").first
            let old = mark.pane.split(separator: ":")
            let originalWidth = mark.originalSize.width
            guard let key, let current = span(String(key)), width > 0, originalWidth > 0 else {
                return (rect, "window")
            }
            guard old.count == 3, old.first == key, let start = Double(old[1]), let length = Double(old[2]),
                length > 0
            else {
                let ratio = originalWidth / width
                return (rect, "\(key):\(current.start * ratio):\(current.length * ratio)")
            }
            var saved = rect
            let position = (rect.minX * width - current.start) / current.length
            saved.origin.x = (start + length * position) / originalWidth
            saved.size.width = rect.width * width / current.length * length / originalWidth
            return (saved, mark.pane)
        }

        func live(_ mark: DebugNoteMark, number: Int) -> DebugMarkGeometry? {
            guard let tool = DebugMarkTool(rawValue: mark.tool) else { return nil }
            var rect = mark.rect
            let parts = mark.pane.split(separator: ":")
            if parts.count == 3, let start = Double(parts[1]), let length = Double(parts[2]),
                start.isFinite, length.isFinite, length > 0, width > 0, mark.originalSize.width > 0
            {
                // A hidden sidebar or inspector has no live surface for its marks.
                guard let current = span(String(parts[0])) else { return nil }
                let relative = (rect.minX * mark.originalSize.width - start) / length
                rect.origin.x = (current.start + relative * current.length) / width
                rect.size.width *= mark.originalSize.width / length * current.length / width
            }
            return DebugMarkGeometry(tool: tool, rect: rect, number: number)
        }
    }
#endif
