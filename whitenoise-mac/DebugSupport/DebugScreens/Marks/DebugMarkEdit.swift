// coverage:ignore-file
#if DEBUG
    import AppKit

    /// Both the live window and the fitted picture present the same editable mark.
    /// On a picture the target can be just the sheet inside the full image.
    struct DebugEditableMark: Equatable {
        let id: UUID
        let original: DebugNoteMark
        let geometry: DebugMarkGeometry
        let panes: DebugMarkPanes?

        var target: CGRect { panes == nil ? original.targetRect : CGRect(x: 0, y: 0, width: 1, height: 1) }

        func display(_ rect: CGRect) -> DebugMarkGeometry {
            .init(tool: geometry.tool, rect: DebugMarkGeometry.map(rect, into: target), number: geometry.number)
        }

        func adjusted(_ rect: CGRect) -> DebugNoteMark {
            var saved = rect
            var pane = original.pane
            if let panes {
                (saved, pane) = panes.stored(rect, for: original)
            } else {
                // A mark moved out of its original column in the picture can no longer
                // be positioned relative to that column on a resized live window.
                let parts = pane.split(separator: ":")
                if parts.count == 3, let start = Double(parts[1]), let length = Double(parts[2]),
                    rect.minX * original.originalSize.width < start
                        || rect.maxX * original.originalSize.width > start + length
                {
                    pane = "window"
                }
            }
            return DebugNoteMark(
                tool: original.tool, rect: saved, targetRect: original.targetRect,
                originalSize: original.originalSize, pane: pane)
        }
    }

    extension DebugMarkGeometry {
        var label: NSAttributedString {
            NSAttributedString(
                string: number > 0 ? String(number) : "",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
                    .foregroundColor: NSColor.white,
                ])
        }

        func badge(in bounds: CGRect) -> CGRect {
            var point = Self.map(rect, into: bounds).origin
            switch tool {
            case .box:
                point.x += 8
                point.y -= 12
            case .vertical: point.y += 20
            case .horizontal: point.x += 20
            case .pin:
                point.x += point.x < bounds.maxX - 32 ? 16 : -16
                point.y += point.y > 32 ? -16 : 16
            }
            let radius = max(10, ceil(label.size().width / 2) + 4)
            point.x = min(bounds.maxX - radius - 2, max(radius + 2, point.x))
            point.y = min(bounds.maxY - 12, max(12, point.y))
            return CGRect(x: point.x - radius, y: point.y - 10, width: 2 * radius, height: 20)
        }

        func handles(in bounds: CGRect) -> [(NSCursor.FrameResizePosition, CGPoint)] {
            guard tool == .box else { return [] }
            let r = Self.map(rect, into: bounds)
            return [
                (.topLeft, r.origin), (.topRight, CGPoint(x: r.maxX, y: r.minY)),
                (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)), (.bottomRight, CGPoint(x: r.maxX, y: r.maxY)),
                (.top, CGPoint(x: r.midX, y: r.minY)), (.bottom, CGPoint(x: r.midX, y: r.maxY)),
                (.left, CGPoint(x: r.minX, y: r.midY)), (.right, CGPoint(x: r.maxX, y: r.midY)),
            ]
        }
    }

    struct DebugMarkEdit {
        let item: DebugEditableMark
        let start: CGPoint
        let bounds: CGRect
        let handle: NSCursor.FrameResizePosition?

        init?(item: DebugEditableMark, point: CGPoint, bounds: CGRect, selected: Bool) {
            let mark = item.display(item.geometry.rect)
            let frame = DebugMarkGeometry.map(mark.rect, into: bounds)
            let badge = mark.badge(in: bounds)
            let handles = selected ? mark.handles(in: bounds) : []
            func distance(_ p: CGPoint) -> CGFloat { hypot(p.x - point.x, p.y - point.y) }
            let nearest = handles.min { distance($0.1) < distance($1.1) }
            let edge = nearest.flatMap { distance($0.1) <= 7 ? $0.0 : nil }
            let stroke =
                frame.insetBy(dx: -5, dy: -5).contains(point)
                && (frame.width <= 10 || frame.height <= 10 || !frame.insetBy(dx: 5, dy: 5).contains(point))
            guard
                edge != nil || stroke || badge.insetBy(dx: -2, dy: -2).contains(point)
                    || (mark.tool == .pin && distance(frame.origin) <= 10)
            else { return nil }
            self.item = item
            start = point
            self.bounds = bounds
            handle = edge
        }

        var cursor: NSCursor {
            if let handle { return .frameResize(position: handle, directions: .all) }
            switch item.geometry.tool {
            case .vertical: return .resizeLeftRight
            case .horizontal: return .resizeUpDown
            default: return .openHand
            }
        }

        func rect(at point: CGPoint) -> CGRect {
            let area = DebugMarkGeometry.map(item.target, into: bounds)
            var rect = item.geometry.rect
            guard point != start, area.width > 0, area.height > 0 else { return rect }
            let dx = (point.x - start.x) / area.width
            let dy = (point.y - start.y) / area.height
            guard let handle else {
                rect.origin.x = min(1 - rect.width, max(0, rect.minX + dx))
                rect.origin.y = min(1 - rect.height, max(0, rect.minY + dy))
                return rect
            }
            let w = min(rect.width, 3 / area.width)
            let h = min(rect.height, 3 / area.height)
            if [.topLeft, .left, .bottomLeft].contains(handle) {
                let x = min(rect.maxX - w, max(0, rect.minX + dx))
                rect.size.width = rect.maxX - x
                rect.origin.x = x
            } else if [.topRight, .right, .bottomRight].contains(handle) {
                rect.size.width = min(1 - rect.minX, max(w, rect.width + dx))
            }
            if [.topLeft, .top, .topRight].contains(handle) {
                let y = min(rect.maxY - h, max(0, rect.minY + dy))
                rect.size.height = rect.maxY - y
                rect.origin.y = y
            } else if [.bottomLeft, .bottom, .bottomRight].contains(handle) {
                rect.size.height = min(1 - rect.minY, max(h, rect.height + dy))
            }
            return rect
        }
    }
#endif
