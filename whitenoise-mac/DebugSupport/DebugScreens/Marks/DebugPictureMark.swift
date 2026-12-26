// coverage:ignore-file
#if DEBUG
    import SwiftUI

    /// Overlay the fitted image itself so letterboxing isn't counted as part of the capture.
    struct DebugPictureMark: NSViewRepresentable {
        let mark: DebugNoteMark
        let number: Int

        func makeNSView(context: Context) -> DebugMarkCanvas { DebugMarkCanvas() }

        func updateNSView(_ canvas: DebugMarkCanvas, context: Context) {
            canvas.marks = [DebugMarkGeometry.picture(mark, number: number)].compactMap { $0 }
        }
    }

    class DebugMarkCanvas: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        var marks: [DebugMarkGeometry] = [] {
            didSet { if marks != oldValue { needsDisplay = true } }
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
            for mark in marks { drawMark(mark) }
            if let preview { drawMark(preview) }
        }

        private func drawMark(_ mark: DebugMarkGeometry) {
            let rect = DebugMarkGeometry.map(mark.rect, into: bounds)
            guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return }
            let point = rect.origin
            let path = mark.tool == .box ? NSBezierPath(rect: rect) : NSBezierPath()
            var badge = point
            switch mark.tool {
            case .box:
                badge.x += 8
                badge.y -= 12
            case .vertical:
                path.move(to: point)
                path.line(to: CGPoint(x: point.x, y: rect.maxY))
                badge.y += 20
            case .horizontal:
                path.move(to: point)
                path.line(to: CGPoint(x: rect.maxX, y: point.y))
                badge.x += 20
            case .pin:
                badge.x += point.x < bounds.maxX - 32 ? 16 : -16
                badge.y += point.y > 32 ? -16 : 16
                path.move(to: point)
                path.line(to: badge)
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
            let label = NSAttributedString(
                string: mark.number > 0 ? String(mark.number) : "",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
                    .foregroundColor: NSColor.white,
                ])
            let size = label.size()
            let radius = max(10, ceil(size.width / 2) + 4)
            badge.x = min(bounds.maxX - radius - 2, max(radius + 2, badge.x))
            badge.y = min(bounds.maxY - 12, max(12, badge.y))
            let frame = CGRect(x: badge.x - radius, y: badge.y - 10, width: 2 * radius, height: 20)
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
