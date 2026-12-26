// coverage:ignore-file
#if DEBUG
    import SwiftUI

    /// Overlay the fitted image itself so letterboxing isn't counted as part of the capture.
    struct DebugPictureMark: NSViewRepresentable {
        let mark: DebugNoteMark
        let number: Int
        var id: UUID?
        var session: DebugAnnotationSession?

        func makeNSView(context: Context) -> DebugMarkCanvas { DebugMarkCanvas() }

        func updateNSView(_ canvas: DebugMarkCanvas, context: Context) {
            guard let geometry = DebugMarkGeometry.picture(mark, number: number) else { return }
            canvas.marks = [geometry]
            if let session, let id, let tool = DebugMarkTool(rawValue: mark.tool) {
                canvas.items = [
                    DebugEditableMark(
                        id: id, original: mark, geometry: .init(tool: tool, rect: mark.rect, number: number), panes: nil
                    )
                ]
                canvas.selected = session.selected
                session.pictureCanvas = canvas
            }
        }
    }

    class DebugMarkCanvas: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        var marks: [DebugMarkGeometry] = [] {
            didSet { if marks != oldValue { needsDisplay = true } }
        }
        var items: [DebugEditableMark] = []
        var selected: UUID? {
            didSet { if selected != oldValue { needsDisplay = true } }
        }
        var adjustment: DebugMarkGeometry? {
            didSet { if adjustment != oldValue { needsDisplay = true } }
        }

        func hit(at point: CGPoint) -> DebugMarkEdit? {
            guard visibleRect.contains(point) else { return nil }
            for item in items.reversed() {
                if let hit = DebugMarkEdit(item: item, point: point, bounds: bounds, selected: selected == item.id) {
                    return hit
                }
            }
            return nil
        }

        var preview: DebugMarkGeometry? {
            didSet { if preview != oldValue { needsDisplay = true } }
        }
        static let ink = NSColor(srgbRed: 1, green: 0.055, blue: 0.58, alpha: 1)

        // Keep receiving the drag while WindowServer photographs the underlying glass.
        var drawing = false {
            didSet { if oldValue != drawing { needsDisplay = true } }
        }
        private var captures = 0
        func suppressInk(_ suppress: Bool) {
            captures += suppress ? 1 : -1
            needsDisplay = true
            displayIfNeeded()
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            dirtyRect.fill(using: .copy)
            guard captures == 0 else { return }
            if drawing {
                // WindowServer may pass a click through a fully clear pixel of a borderless panel.
                NSColor.black.withAlphaComponent(0.005).setFill()
                dirtyRect.fill()
            }
            for (index, mark) in marks.enumerated() {
                let active = items.indices.contains(index) && items[index].id == selected
                drawMark(active ? adjustment ?? mark : mark, selected: active)
            }
            if let preview { drawMark(preview) }
        }

        private func drawMark(_ mark: DebugMarkGeometry, selected: Bool = false) {
            let rect = DebugMarkGeometry.map(mark.rect, into: bounds)
            guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return }
            let point = rect.origin
            let path = mark.tool == .box ? NSBezierPath(rect: rect) : NSBezierPath()
            let frame = mark.badge(in: bounds)
            switch mark.tool {
            case .box: break
            case .vertical, .horizontal:
                path.move(to: point)
                path.line(to: CGPoint(x: rect.maxX, y: rect.maxY))
            case .pin:
                path.move(to: point)
                path.line(to: CGPoint(x: frame.midX, y: frame.midY))
            }
            path.lineJoinStyle = .round
            NSColor.white.withAlphaComponent(0.85).setStroke()
            path.lineWidth = 3
            path.stroke()
            Self.ink.setStroke()
            path.lineWidth = 1.5
            path.stroke()
            if mark.tool == .pin {
                let dot = NSBezierPath(ovalIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                Self.ink.setFill()
                dot.fill()
                NSColor.white.setStroke()
                dot.stroke()
            }
            if selected {
                let ring = NSBezierPath(roundedRect: frame.insetBy(dx: -3, dy: -3), xRadius: 13, yRadius: 13)
                NSColor.white.setStroke()
                ring.lineWidth = 4
                ring.stroke()
                Self.ink.setStroke()
                ring.lineWidth = 2
                ring.stroke()
                for (_, center) in mark.handles(in: bounds) {
                    let handle = NSBezierPath(rect: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
                    NSColor.white.setFill()
                    handle.fill()
                    handle.lineWidth = 1.5
                    handle.stroke()
                }
            }
            let label = mark.label
            let size = label.size()
            let shape = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
            Self.ink.setFill()
            shape.fill()
            NSColor.white.setStroke()
            shape.lineWidth = 1
            shape.stroke()
            label.draw(at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
    }

    #Preview("Picture mark") {
        DebugPictureMark(
            mark: DebugNoteMark(
                tool: "box", rect: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.5),
                targetRect: CGRect(x: 0, y: 0, width: 1, height: 1),
                originalSize: CGSize(width: 360, height: 200), pane: "window"),
            number: 12
        )
        .frame(width: 360, height: 200)
    }
#endif
