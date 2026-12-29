// coverage:ignore-file
#if DEBUG
    import AppKit
    import SwiftUI

    struct DebugCountBadge: View {
        let number: Int
        let review: DebugBrowser.Review

        init(number: Int, review: DebugBrowser.Review) {
            self.number = number
            self.review = review
        }

        init(number: Int, status: DebugNoteTargetStatus) {
            self.init(number: number, review: status == .open ? .needsWork : status == .ready ? .ready : .settled)
        }

        private var fill: Color {
            switch review {
            case .unreviewed: .gray
            case .needsWork: .red
            case .ready: .yellow
            case .settled: .green
            }
        }

        var body: some View {
            Text(verbatim: String(number))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, number < 10 ? 0 : 6)
                .frame(minWidth: 20, minHeight: 20)
                .background {
                    Capsule().fill(fill).brightness(review == .ready ? -0.32 : -0.18)
                }
                .fixedSize()
        }
    }

    private struct DebugCommentCounts: View {
        let counts: [DebugNoteTargetStatus: Int]

        var body: some View {
            HStack(spacing: 4) {
                ForEach([DebugNoteTargetStatus.open, .ready, .closed], id: \.self) { status in
                    if let number = counts[status] {
                        DebugCountBadge(number: number, status: status)
                    }
                }
            }
        }
    }

    #Preview("Comment badges") {
        DebugCommentCounts(counts: [.open: 1, .ready: 12, .closed: 123]).padding()
    }

    /// Reused by the outline. Only visible rows create views, even when every group matches.
    final class DebugStateCell: NSView {
        private let changeDot = NSImageView()
        private let title = NSTextField(labelWithString: "")
        private let detail = NSTextField(labelWithString: "")
        private let sun = NSImageView()
        private let moon = NSImageView()
        private let symbol = NSImageView()
        private let count = NSHostingView(rootView: DebugCommentCounts(counts: [:]))

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            let stack = NSStackView(views: [title, changeDot, detail, sun, moon, count, symbol])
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
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            changeDot.image = NSImage(
                systemSymbolName: "circle.fill", accessibilityDescription: "Changed on this branch")
            changeDot.contentTintColor = .labelColor
            changeDot.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 6, weight: .regular)
            changeDot.setContentCompressionResistancePriority(.required, for: .horizontal)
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

        func configure(
            _ node: DebugBrowserNode, status: DebugBrowserStatus?, counts: [DebugNoteTargetStatus: Int], changed: Bool
        ) {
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
            count.isHidden = counts.isEmpty
            if !counts.isEmpty { count.rootView = DebugCommentCounts(counts: counts) }
            var hints = [node.name ?? title.stringValue]
            changeDot.isHidden = !changed
            if changed { hints.append(node.name == nil ? "Contains changed states" : "Changed on this branch") }
            if let detail = value.detail { hints.append(detail) }
            if value.light { hints.append("Seen in Light") }
            if value.dark { hints.append("Seen in Dark") }
            symbol.image = nil
            if let open = counts[.open] { hints.append(open == 1 ? "1 open comment" : "\(open) open comments") }
            if let ready = counts[.ready] { hints.append("Ready to check: \(ready)") }
            if let closed = counts[.closed] { hints.append("Settled comments: \(closed)") }
            if value.settled {
                symbol.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Settled")
                hints.append("Settled")
            } else if value.ready {
                symbol.image = NSImage(
                    systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Ready to check")
                hints.append("Ready to check")
            } else if value.open == 0, value.review == .needsWork {
                symbol.image = NSImage(
                    systemSymbolName: "smallcircle.filled.circle", accessibilityDescription: "Needs work")
                hints.append("Needs work")
            }
            symbol.isHidden = symbol.image == nil
            toolTip = hints.joined(separator: "\n")
        }
    }
#endif
