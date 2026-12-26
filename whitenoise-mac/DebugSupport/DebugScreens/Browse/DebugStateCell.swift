// coverage:ignore-file
#if DEBUG
    import AppKit

    /// Reused by the outline. Only visible rows create views, even when every group matches.
    final class DebugStateCell: NSView {
        private let title = NSTextField(labelWithString: "")
        private let detail = NSTextField(labelWithString: "")
        private let sun = NSImageView()
        private let moon = NSImageView()
        private let symbol = NSImageView()
        private let count = NSTextField(labelWithString: "")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            let stack = NSStackView(views: [title, detail, sun, moon, count, symbol])
            stack.spacing = 4
            stack.alignment = .centerY
            stack.distribution = .fill
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            title.lineBreakMode = .byTruncatingTail
            title.setContentHuggingPriority(.defaultLow, for: .horizontal)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let caption = NSFont.preferredFont(forTextStyle: .caption1)
            detail.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            count.font = .monospacedDigitSystemFont(
                ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
            count.textColor = DebugMarkCanvas.ink
            for image in [sun, moon, symbol] {
                image.contentTintColor = .secondaryLabelColor
                image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: caption.pointSize, weight: .regular)
            }
            sun.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: "Seen in Light")
            moon.image = NSImage(systemSymbolName: "moon", accessibilityDescription: "Seen in Dark")
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.45),
            ])
        }

        required init?(coder: NSCoder) { nil }

        func configure(_ node: DebugBrowserNode, status: DebugBrowserStatus?) {
            title.stringValue = node.title
            title.font = .preferredFont(forTextStyle: .body)
            title.textColor = .labelColor
            if case .group(let area, _) = node.id {
                title.font = .preferredFont(forTextStyle: .headline)
                title.stringValue = area == node.title ? area : "\(area) › \(node.title)"
            }
            if case .settled = node.id { title.textColor = .secondaryLabelColor }
            let value = status ?? DebugBrowserStatus()
            detail.stringValue = value.detail ?? node.progress ?? ""
            detail.isHidden = detail.stringValue.isEmpty
            sun.isHidden = !value.light
            moon.isHidden = !value.dark
            count.stringValue = String(value.open)
            count.isHidden = value.open == 0
            var hints = [node.name ?? title.stringValue]
            if let detail = value.detail { hints.append(detail) }
            if value.light { hints.append("Seen in Light") }
            if value.dark { hints.append("Seen in Dark") }
            symbol.image = nil
            if value.open > 0 {
                hints.append(value.open == 1 ? "1 open comment" : "\(value.open) open comments")
            } else if value.settled {
                symbol.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Settled")
                hints.append("Settled")
            } else if value.ready {
                symbol.image = NSImage(
                    systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Ready to check")
                hints.append("Ready to check")
            } else if value.review == .needsWork {
                symbol.image = NSImage(
                    systemSymbolName: "smallcircle.filled.circle", accessibilityDescription: "Needs work")
                hints.append("Needs work")
            }
            symbol.isHidden = symbol.image == nil
            toolTip = hints.joined(separator: "\n")
        }
    }
#endif
