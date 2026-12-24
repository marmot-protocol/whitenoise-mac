import AppKit
import SwiftUI

/// Whether a transcript cell is on screen. A cell's `NSHostingView` sits in an AppKit scroll view,
/// so SwiftUI's `onScrollVisibilityChange` never fires inside it; the table reports each cell's
/// visibility through this object instead. Read through `onTranscriptVisibilityChange`.
@MainActor
@Observable
final class TranscriptCellVisibility {
    var isVisible = false
    /// Whether the row's middle, where its hover actions float, sits in a band the transcript
    /// fades out: under the toolbar at the top, or above the composer at the bottom. Hover actions
    /// are not offered there, so none floats half-faded beside the chrome.
    var isObscured = false
    /// Where the control floating over the transcript's corner (`TranscriptFloatingControl`)
    /// covers this cell, in the cell's `coordinateSpace`; nil while it covers none of it. Hover
    /// actions beneath it are withheld (`transcriptFloatingControlClearance`), while the rest of
    /// the row keeps them.
    var floatingControlFrame: CGRect?

    /// The cell's own coordinate space, its top-left corner at the origin.
    nonisolated static let coordinateSpace = "transcript.cell"
}

extension EnvironmentValues {
    /// The hosting table cell's visibility, when the view is inside one.
    @Entry var transcriptCellVisibility: TranscriptCellVisibility? = nil
}

/// A control floating over the transcript's bottom trailing corner: its size and its frame's
/// distance from the table's trailing and bottom edges.
struct TranscriptFloatingControl: Equatable {
    var size: CGSize
    var trailingInset: CGFloat
    var bottomInset: CGFloat
}

/// Hides a hover control while the transcript's floating control (the jump to the latest
/// message) covers it, so the two never stack. Only that control's own frame counts: a row beside
/// it keeps its hover actions. `isExempt` keeps a control whose popover is open in place.
struct TranscriptFloatingControlClearance: ViewModifier {
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    let isExempt: Bool
    @State private var frame: CGRect = .null

    func body(content: Content) -> some View {
        let isCovered =
            !isExempt && (cellVisibility?.floatingControlFrame.map { $0.intersects(frame) } ?? false)
        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(TranscriptCellVisibility.coordinateSpace))
            } action: { frame in
                self.frame = frame
            }
            .opacity(isCovered ? 0 : 1)
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
    }
}

extension View {
    /// `TranscriptFloatingControlClearance`.
    func transcriptFloatingControlClearance(isExempt: Bool = false) -> some View {
        modifier(TranscriptFloatingControlClearance(isExempt: isExempt))
    }
}

/// `onScrollVisibilityChange` for views that may be hosted in a transcript table cell: inside a
/// cell it follows the table's report of that cell, elsewhere SwiftUI's scroll visibility. The
/// table's off-screen sizing host has neither, so measuring a row never starts its downloads.
struct TranscriptVisibilityChangeModifier: ViewModifier {
    @Environment(\.transcriptCellVisibility) private var cellVisibility
    let threshold: Double
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        if let cellVisibility {
            content.onChange(of: cellVisibility.isVisible, initial: true) { _, isVisible in
                action(isVisible)
            }
        } else {
            content.onScrollVisibilityChange(threshold: threshold, action)
        }
    }
}

extension View {
    func onTranscriptVisibilityChange(threshold: Double = 0.01, _ action: @escaping (Bool) -> Void) -> some View {
        modifier(TranscriptVisibilityChangeModifier(threshold: threshold, action: action))
    }
}

/// What the transcript reports after it scrolls or its rows change: the rows on screen, in order,
/// and whether the viewport reaches the foot of the content.
nonisolated struct TranscriptViewport: Equatable {
    let visibleRowIds: [String]
    let isAtBottom: Bool
}

/// The chat transcript as an `NSTableView` hosting SwiftUI rows.
///
/// SwiftUI's `LazyVStack` keeps no row heights: it estimates rows it has not built and corrects
/// them on screen, so scrolling back through variable-height rows reflowed what the reader was
/// looking at and could spin the main thread for seconds (whitenoise-mac#205, and the scroll-up
/// hang the unread-divider work hit). A table view gives the transcript what native chat
/// timelines rely on:
///
/// - **Measured once, cached.** Each row is measured at the column width in one off-screen
///   `NSHostingView` the first time the table asks for its height, and cached against the row's
///   value and that width. A row whose content changes, or a new width, is a miss.
/// - **The reader stays put.** Before rows change, the coordinator records the first visible row
///   and its offset; after the table reloads, it moves the scroll origin so that row sits exactly
///   where it was, in the same pass, before anything draws. Older pages, edits above, and late
///   corrections therefore never move what is on screen. While following the live edge it pins
///   the foot instead.
/// - **Only visible rows are hosted.** Cells are reused, and while the window is being resized only
///   visible rows are re-measured; the rest catch up when the resize ends, under the same anchor.
///
/// On macOS 26 and later the conversation footer (composer and notices) can ride along as
/// `bottomBar`: it is hosted in a bottom split-item accessory, so AppKit draws its native scroll
/// edge effect where messages pass behind it (M-3, M-17). The table keeps reserving the footer's
/// height itself, through its foot row, exactly as with the floating overlay used before 26.
///
/// The table can also run under the window's toolbar (`topObscuredHeight`, macOS 26 and later), so
/// messages scroll beneath the toolbar's glass (M-20, M-38). The band under the toolbar is not part
/// of the viewport the table reports: a row there is not visible for read marking or paging, and
/// every landing puts its row below the band. On macOS 26 and later rows are hidden under the
/// toolbar, fade in over a short ramp below it, and fade out above the floating composer
/// (`TranscriptEdgeFadeContainer`), so a message never meets the title or the composer at full
/// contrast. The fade holds still while the reader scrolls: the pinned date floats over rows in
/// its own glass rather than pushing the fade further down.
struct TranscriptTableView<Row: Identifiable & Equatable, Cell: View>: NSViewControllerRepresentable
where Row.ID == String {
    let rows: [Row]
    /// Applied once per request `id`, after the rows of the same update.
    let scrollRequest: TranscriptScrollRequest?
    /// Whether the transcript should stay pinned to its foot when content changes while the
    /// reader is there. False keeps the top visible row where it is instead.
    let followsBottom: Bool
    let onViewportChanged: (TranscriptViewport) -> Void
    let onLiveScrollChanged: (Bool) -> Void
    /// The reader moved the viewport themselves (any scroll the table did not make, mouse wheel
    /// included, which posts no live-scroll notifications), for chrome shown only while scrolling.
    var onReaderScrolled: (() -> Void)? = nil
    let onScrollRequestApplied: (UUID) -> Void
    /// The conversation footer, hosted below the rows in a split-item accessory on macOS 26 and
    /// later so the system scroll edge effect sits behind it. Ignored before 26, where the caller
    /// keeps the footer as an overlay.
    var bottomBar: AnyView? = nil
    /// How far chrome reaches over the top of the table at rest: the window's toolbar when the
    /// table runs under it, plus `topFadeRampHeight`. The table keeps that much room above its
    /// first row, lands every target below it, leaves rows under it out of the reported viewport,
    /// and (macOS 26 and later) fades rows out across it. Zero before macOS 26.
    var topObscuredHeight: CGFloat = 0
    /// The lower part of `topObscuredHeight` over which rows fade in (macOS 26 and later); rows
    /// above it are hidden.
    var topFadeRampHeight: CGFloat = 0
    /// How far the floating composer reaches up from the bottom of the table (macOS 26 and later):
    /// rows are gone by its top edge. Zero fades only the last few points above the window's edge.
    var bottomObscuredHeight: CGFloat = 0
    /// A control floating over the transcript's bottom trailing corner (the jump to the latest
    /// message) while it shows, nil otherwise. Rows pass under it with the ordinary bottom fade,
    /// as under the composer; only a row's hover actions that would sit beneath it are withheld.
    var floatingControl: TranscriptFloatingControl? = nil
    /// Opens the conversation's Find for ⌘F pressed while the transcript (the table, or text
    /// selected in a message) has focus, returning whether it did. Those responders carry AppKit's
    /// own text Find, which would otherwise take the shortcut and do nothing.
    var onFind: (() -> Bool)? = nil
    /// The width a trailing pane (Chat Info) takes from the table while it shows. A change lays the
    /// rows out once, at the width they will have when the pane has finished sliding, and holds
    /// them there while it slides: the bubbles re-wrap a single time instead of on every step of
    /// the slide (M-148).
    var trailingPaneWidth: CGFloat = 0
    /// What the rows belong to (the chat). A new value starts the table over, as a fresh mount
    /// would, while the table, its scroll view and the footer host stay in place.
    var contentID: String? = nil
    /// Whether a row may anchor the reader's position. Chrome that does not travel with the
    /// messages (loading indicators, the foot) must not: an older page lands below a loading row,
    /// so holding that row still would move every message under it.
    var anchorsPosition: (Row) -> Bool = { _ in true }
    /// The row under the top edge of the viewport, and whether its top has scrolled above that
    /// edge. Reported only when either changes, for the floating date at the top of the transcript.
    var onTopRowChanged: ((Row?, Bool) -> Void)?
    /// Whether a row that changes from the first value to the second keeps its top where it is
    /// while it re-heights, even at the foot: it grows downward rather than pushing what is above it
    /// up. True for a message the reader opens with "Read more", so they continue reading from
    /// where the preview stopped.
    var holdsTop: (_ old: Row, _ new: Row) -> Bool = { _, _ in false }
    /// What every cell draws from besides its row (the conversation's download policy). The table
    /// only reconfigures the cells whose row changed, so a change to this reconfigures every cell
    /// on screen.
    var cellContext: AnyHashable? = nil
    @ViewBuilder let cell: (Row) -> Cell

    func makeCoordinator() -> TranscriptTableHost<Row, Cell> {
        TranscriptTableHost()
    }

    func makeNSViewController(context: Context) -> NSViewController {
        let host = context.coordinator
        host.contentID = contentID
        host.scrollerTopInset = topObscuredHeight
        host.scrollerBottomFallback = bottomObscuredHeight
        let scrollView = makeTable(for: host.table)
        host.scrollView = scrollView
        let tableController = NSViewController()
        if #available(macOS 26, *), let bottomBar {
            // The scroll view sits in a container so each chat can get its own while the
            // accessory, and the composer in it, stays (`updateNSViewController`).
            let container = TranscriptEdgeFadeContainer()
            tableController.view = container
            host.container = container
            applyFade(to: container, host: host)
            Self.install(scrollView, in: container)
            let controller = TranscriptSplitViewController()
            let item = NSSplitViewItem(viewController: tableController)
            controller.addSplitViewItem(item)
            // AppKit draws the bottom scroll edge effect under a split item's accessories, sized to
            // them as they grow and shrink (a reply, attachments, an edit), so the footer goes in
            // one rather than floating over the scroll view.
            let accessory = NSSplitViewItemAccessoryViewController()
            // The footer lays out its own margins.
            accessory.automaticallyAppliesContentInsets = false
            let footerHost = NSHostingView(
                rootView: Self.footer(bottomBar, environment: context.environment, width: host.footerWidth))
            footerHost.sizingOptions = [.intrinsicContentSize]
            // Keep the accessory's height pinned to the footer's intrinsic height so AppKit never
            // compresses or stretches it away from the composer's content while width still tracks
            // the split pane.
            footerHost.setContentCompressionResistancePriority(.required, for: .vertical)
            footerHost.setContentHuggingPriority(.required, for: .vertical)
            accessory.view = footerHost
            if #available(macOS 26.1, *) {
                accessory.preferredScrollEdgeEffectStyle = .soft
            }
            host.bottomBarHost = footerHost
            // The scroll knob ends above the footer, which grows and shrinks with it, and the
            // footer is measured at the width the pane gives it.
            footerHost.postsFrameChangedNotifications = true
            host.footerFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: footerHost, queue: .main
            ) { [weak host] _ in
                MainActor.assumeIsolated { host?.footerFrameChanged() }
            }
            item.addBottomAlignedAccessoryViewController(accessory)
            host.updateScrollerBand()
            return controller
        }
        tableController.view = scrollView
        host.updateScrollerBand()
        return tableController
    }

    func updateNSViewController(_ controller: NSViewController, context: Context) {
        let host = context.coordinator
        if let bottomBar, host.bottomBarHost != nil {
            host.scheduleFooterUpdate(
                Self.footer(bottomBar, environment: context.environment, width: host.footerWidth))
        }
        if let container = host.container as? TranscriptEdgeFadeContainer {
            applyFade(to: container, host: host)
        }
        host.scrollerTopInset = topObscuredHeight
        host.scrollerBottomFallback = bottomObscuredHeight
        // Where the table also hosts the footer it outlives a chat, and stands behind an empty
        // one. The transcript inside it still lives as it did when it was mounted per chat and
        // only with rows: another chat, or the last row going, replaces the scroll view, table
        // and coordinator with fresh ones (no position, request, heights or gesture carried
        // over), while the footer accessory stays.
        if let container = host.container,
            contentID != host.contentID || (rows.isEmpty && host.table.hasRows)
        {
            host.table.detach()
            host.contentID = contentID
            host.table = TranscriptTableCoordinator()
            let scrollView = makeTable(for: host.table)
            host.scrollView = scrollView
            container.subviews.forEach { $0.removeFromSuperview() }
            Self.install(scrollView, in: container)
            host.updateScrollerBand()
            return
        }
        host.updateScrollerBand()
        host.table.configuration = self
        host.table.apply(rows: rows, followsBottom: followsBottom, scrollRequest: scrollRequest)
    }

    static func dismantleNSViewController(_ controller: NSViewController, coordinator: TranscriptTableHost<Row, Cell>) {
        coordinator.stopObservingFooter()
        coordinator.table.detach()
    }

    private func applyFade(to container: TranscriptEdgeFadeContainer, host: TranscriptTableHost<Row, Cell>) {
        let ramp = min(max(0, topFadeRampHeight), max(0, topObscuredHeight))
        container.topHiddenHeight = max(0, topObscuredHeight) - ramp
        container.topRampHeight = ramp
        container.bottomFadeEnd = max(0, bottomObscuredHeight)
    }

    /// A fresh scroll view and table driven by `coordinator`, with this update's rows applied.
    private func makeTable(for coordinator: TranscriptTableCoordinator<Row, Cell>) -> TranscriptScrollView {
        coordinator.configuration = self
        let tableView = TranscriptNSTableView()
        // The table is not the representable's own view once it sits in a split item, so it
        // carries the identifier UI tests find it by (`app.tables["conversation.transcript"]`).
        tableView.setAccessibilityIdentifier("conversation.transcript")
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.usesAutomaticRowHeights = false
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.focusRingType = .none
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: TranscriptTableCoordinator<Row, Cell>.columnIdentifier)
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.onLiveResizeEnded = { [weak coordinator] in coordinator?.liveResizeEnded() }
        tableView.onFind = { [weak coordinator] in coordinator?.configuration?.onFind?() ?? false }

        // Always the thin overlay knob, kept between the toolbar and the footer (`TranscriptScroller`).
        let scrollView = TranscriptScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView
        scrollView.contentView.postsBoundsChangedNotifications = true
        coordinator.attach(scrollView: scrollView, tableView: tableView)
        coordinator.apply(rows: rows, followsBottom: followsBottom, scrollRequest: scrollRequest)
        return scrollView
    }

    /// Fills `container` with `scrollView`. The table places every row against the clip view's
    /// bounds with no insets, and its foot row already reserves the footer's height, so AppKit
    /// must not add an inset for the accessory on top of that.
    private static func install(_ scrollView: TranscriptScrollView, in container: NSView) {
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.frame = container.bounds
        scrollView.autoresizingMask = [.width, .height]
        container.addSubview(scrollView)
    }

    /// Transparent room above the footer's content for the composer's glass shadow. AppKit clips
    /// an accessory to its bounds, so with the field's top on the accessory's top edge the shadow
    /// was cut flat there, and the glass showed the cut as a dark band inside the field's top edge.
    static var footerShadowAllowance: CGFloat { 12 }

    /// The footer hosted in its own `NSHostingView` sees none of the conversation's environment
    /// unless it is handed over: the workspace, session, locale and the rest come from here.
    private static func footer(_ footer: AnyView, environment: EnvironmentValues, width: TranscriptFooterWidth)
        -> AnyView
    {
        AnyView(
            TranscriptFooterWidthPin(
                width: width,
                content: AnyView(footer.padding(.top, footerShadowAllowance).environment(\.self, environment))
            )
        )
    }
}

/// The width AppKit last gave the footer accessory's host.
@MainActor
@Observable
final class TranscriptFooterWidth {
    var value: CGFloat = 0
}

/// Pins the footer's ideal width to the accessory's actual width.
///
/// The accessory takes its height from the host's intrinsic size, which SwiftUI reports at the
/// footer's ideal width: with nothing pinning it, every line of text is unwrapped. A reply quote
/// that wraps to two lines in the pane then measured as one, so the accessory came out shorter
/// than the footer laid out at its real width, and every line the draft grew squeezed the
/// composer further out of the accessory instead of growing it. Measured at the width it is laid
/// out at, the footer's height is the one it needs.
private struct TranscriptFooterWidthPin: View {
    let width: TranscriptFooterWidth
    let content: AnyView

    var body: some View {
        // Before the first layout there is no width yet; the ideal width stands in for one pass.
        content.frame(width: width.value > 0 ? width.value : nil)
    }
}

#Preview("Footer measured at the pane's width") {
    let width = TranscriptFooterWidth()
    width.value = 320
    return TranscriptFooterWidthPin(
        width: width,
        content: AnyView(
            Text("A reply quote long enough to wrap onto a second line at this width, as it does in the pane.")
                .lineLimit(2)
                .padding()
                .background(Color(nsColor: .secondarySystemFill))
        )
    )
    .padding()
}

/// Holds the transcript's scroll view on macOS 26 and later and fades rows out at both edges.
///
/// The toolbar's title has no glass behind it (M-20), so without a fade a message scrolled under
/// the toolbar reads straight through the chat's name; at the bottom, rows show through the
/// floating composer's glass and in the margin below it. The fade is a mask on this container, so
/// it moves with nothing: rows are hidden under the toolbar and fade in over a short ramp below it,
/// and fade out in the gap above the composer, gone by its top edge. While the pinned date shows,
/// its strip is added below the toolbar and rows are hidden under it; at rest the strip
/// is not reserved. A row at rest below the band, or the last row above the foot, is never faded
/// (M-51).
final class TranscriptEdgeFadeContainer: NSView {
    /// The gap the foot row keeps between the newest message and the composer's top edge; rows
    /// fade out across it, so the newest message at rest stays at full contrast. Long enough that
    /// a message passing under the composer fades with the lines above it rather than being cut
    /// with its sender's name still readable over it.
    static let composerClearance: CGFloat = 20
    /// How far above the window's bottom edge rows start to fade when no composer floats there.
    static let bottomFadeLength: CGFloat = 26

    /// Where rows are hidden, measured from the top: the toolbar's overlap, under which nothing
    /// shows.
    var topHiddenHeight: CGFloat = 0 {
        didSet {
            if topHiddenHeight != oldValue { needsLayout = true }
        }
    }

    /// The band below `topHiddenHeight` that landings keep rows out of at rest; rows reach full
    /// opacity across all of it, so a landed row and its sender name are never faded. Zero starts
    /// rows at full opacity right at that line.
    var topRampHeight: CGFloat = 0 {
        didSet {
            if topRampHeight != oldValue { needsLayout = true }
        }
    }

    /// How far the composer reaches up from the bottom: rows reach zero opacity at that line.
    /// Zero fades across `bottomFadeLength` at the window's edge instead.
    var bottomFadeEnd: CGFloat = 0 {
        didSet {
            if bottomFadeEnd != oldValue { needsLayout = true }
        }
    }

    /// The mask: one vertical fade across the full width.
    private let maskRoot = CALayer()
    private let fade = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        maskRoot.addSublayer(fade)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        updateFade()
    }

    private func updateFade() {
        guard let layer, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if layer.mask !== maskRoot { layer.mask = maskRoot }
        maskRoot.frame = layer.bounds
        fade.frame = maskRoot.bounds
        let height = bounds.height
        let topStart = min(max(0, topHiddenHeight), height)
        let topEnd = min(topStart + max(0, topRampHeight), height)
        let bottomReach = max(0, bottomFadeEnd)
        let bottomEnd = bottomReach > 0 ? max(topEnd, height - bottomReach) : height
        let bottomStart = max(
            topEnd, bottomEnd - (bottomReach > 0 ? Self.composerClearance : Self.bottomFadeLength))
        // (distance from the top, opacity)
        let stops: [(CGFloat, CGFloat)] = [
            (topStart, 0),
            (topStart + (topEnd - topStart) * 0.5, 0.35),
            (topEnd, 1),
            (bottomStart, 1),
            (bottomStart + (bottomEnd - bottomStart) * 0.5, 0.35),
            (bottomEnd, 0),
            (height, 0),
        ]
        fade.colors = stops.map { NSColor.black.withAlphaComponent($0.1).cgColor }
        fade.locations = stops.map { NSNumber(value: Double($0.0 / height)) }

        // The mask's unit space follows the layer tree's orientation, which AppKit may or may not
        // flip; run the gradients from whichever end is the top on screen.
        let topIsZero = layer.contentsAreFlipped()
        fade.startPoint = CGPoint(x: 0.5, y: topIsZero ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: topIsZero ? 1 : 0)
    }
}

/// Reports how far the window's toolbar (title bar included) reaches down over the view it is
/// placed behind, in points: zero when the view starts below it.
///
/// Measured against the window's `contentLayoutRect` rather than a safe-area inset, which a view
/// that ignores the top safe area does not report in full.
struct WindowToolbarOverlapReader: NSViewRepresentable {
    @Binding var overlap: CGFloat?

    func makeNSView(context: Context) -> WindowToolbarOverlapProbe {
        let probe = WindowToolbarOverlapProbe()
        probe.onChange = { overlap = $0 }
        return probe
    }

    func updateNSView(_ probe: WindowToolbarOverlapProbe, context: Context) {
        probe.onChange = { overlap = $0 }
    }
}

/// The view behind `WindowToolbarOverlapReader`: re-measures when it moves or resizes, or when
/// the window's content layout area changes (the toolbar showing, hiding or resizing, full screen).
final class WindowToolbarOverlapProbe: NSView {
    var onChange: ((CGFloat) -> Void)?
    private var reported: CGFloat?
    private var layoutObservation: NSKeyValueObservation?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layoutObservation?.invalidate()
        layoutObservation = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
            DispatchQueue.main.async { self?.measure() }
        }
        measure()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        measure()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        measure()
    }

    override func layout() {
        super.layout()
        measure()
    }

    private func measure() {
        guard let window else { return }
        // Window coordinates run up from the bottom, so the larger y is the higher edge.
        let top = convert(bounds, to: nil).maxY
        let overlap = max(0, (top - window.contentLayoutRect.maxY).rounded())
        guard overlap != reported else { return }
        reported = overlap
        // Delivered on the next turn: the measurement can land during a SwiftUI update.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.reported == overlap else { return }
            self.onChange?(overlap)
        }
    }
}

#if DEBUG
    #Preview("Toolbar overlap reader") {
        @Previewable @State var overlap: CGFloat?
        Text(overlap.map { "\($0)" } ?? "–")
            .frame(width: 200, height: 120)
            .background { WindowToolbarOverlapReader(overlap: $overlap) }
    }
#endif

/// What `TranscriptTableView` keeps for its whole life: the coordinator of the table currently
/// shown, and, on macOS 26 and later, the container it sits in and the footer's host.
@MainActor
final class TranscriptTableHost<Row: Identifiable & Equatable, Cell: View> where Row.ID == String {
    var table = TranscriptTableCoordinator<Row, Cell>()
    /// The chat the current table belongs to; see `TranscriptTableView.contentID`.
    var contentID: String?
    weak var container: NSView?
    weak var bottomBarHost: NSHostingView<AnyView>?
    /// The current table's scroll view, whose knob keeps to the readable band.
    weak var scrollView: TranscriptScrollView?
    /// The band at the top the knob keeps out of: the toolbar's overlap (`topObscuredHeight`).
    var scrollerTopInset: CGFloat = 0
    /// Before macOS 26 the composer floats over the table rather than in a footer it hosts, so the
    /// knob keeps above the height it covers (`bottomObscuredHeight`) instead.
    var scrollerBottomFallback: CGFloat = 0
    var footerFrameObserver: NSObjectProtocol?
    /// The footer host's width, which the footer is measured at (`TranscriptFooterWidthPin`).
    let footerWidth = TranscriptFooterWidth()
    private var pendingFooterRootView: AnyView?
    private var footerUpdateScheduled = false

    /// Applies the updated footer `rootView` on the next main-queue turn so `updateNSViewController`
    /// never mutates the accessory's `NSHostingView` synchronously inside the outer SwiftUI render
    /// pass (which can trigger reentrant layout via `_bottomAccessoryViewHeight`).
    func scheduleFooterUpdate(_ rootView: AnyView) {
        pendingFooterRootView = rootView
        guard !footerUpdateScheduled else { return }
        footerUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.footerUpdateScheduled = false
            guard let rootView = self.pendingFooterRootView,
                let footerHost = self.bottomBarHost
            else { return }
            self.pendingFooterRootView = nil
            footerHost.rootView = rootView
        }
    }

    func footerFrameChanged() {
        if let width = bottomBarHost?.frame.width, width > 0, width != footerWidth.value {
            // Defer out of AppKit's synchronous frame-change notification so mutating `@Observable`
            // width state never reenters `footerHost` while it is being laid out.
            DispatchQueue.main.async { [weak self] in
                guard let self, let current = self.bottomBarHost?.frame.width,
                    current > 0, current != self.footerWidth.value
                else { return }
                self.footerWidth.value = current
            }
        }
        updateScrollerBand()
    }

    /// Keeps the scroll knob's travel between the toolbar and the footer, clear of the bands where
    /// rows pass under them.
    func updateScrollerBand() {
        let footerHeight =
            bottomBarHost.map {
                max(0, $0.frame.height - TranscriptTableView<Row, Cell>.footerShadowAllowance)
            } ?? 0
        scrollView?.setKnobBand(
            top: scrollerTopInset,
            bottom: footerHeight > 0
                ? footerHeight + TranscriptScroller.footerClearance
                : max(0, scrollerBottomFallback)
        )
    }

    func stopObservingFooter() {
        pendingFooterRootView = nil
        if let footerFrameObserver {
            NotificationCenter.default.removeObserver(footerFrameObserver)
        }
        footerFrameObserver = nil
    }
}

/// The one-pane split that hosts the footer accessory on macOS 26 and later.
///
/// `NSSplitViewController` implements `toggleSidebar(_:)` and `toggleInspector(_:)`. With the
/// caret in the composer this controller is the first split controller on the responder chain,
/// so native sidebar and inspector actions would reach this one-pane split and do nothing.
/// Declining both selectors lets AppKit pass them up to the split that owns those columns.
private final class TranscriptSplitViewController: NSSplitViewController {
    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(toggleSidebar(_:)) || selector == #selector(toggleInspector(_:)) {
            return false
        }
        return super.responds(to: selector)
    }
}

/// Reports the end of a live resize, so off-screen rows can be re-measured once rather than on
/// every frame of the drag.
final class TranscriptNSTableView: NSTableView {
    var onLiveResizeEnded: (() -> Void)?
    /// `TranscriptTableView.onFind`.
    var onFind: (() -> Bool)?

    // The window offers key equivalents to its views before the menu, so ⌘F reaches the
    // conversation's Find here while the table or a message's selectable text is first responder,
    // ahead of the text Find those responders would otherwise answer.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "f",
            let responder = window?.firstResponder as? NSView,
            responder === self || responder.isDescendant(of: self),
            onFind?() == true
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onLiveResizeEnded?()
    }

    // The transcript is not a selectable list; clicks belong to the rows' own controls.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }
}

/// A reusable cell hosting one SwiftUI row.
final class TranscriptHostingCell: NSTableCellView {
    let host = NSHostingController(rootView: AnyView(EmptyView()))
    let visibility = TranscriptCellVisibility()
    /// The row this cell currently hosts.
    var rowId: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let content = host.view
        content.translatesAutoresizingMaskIntoConstraints = false
        // The table owns row heights; the hosted view fills whatever the row is given.
        host.sizingOptions = []
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

@MainActor
final class TranscriptTableCoordinator<Row: Identifiable & Equatable, Cell: View>: NSObject,
    NSTableViewDataSource, NSTableViewDelegate
where Row.ID == String {
    static var columnIdentifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("transcript") }
    private static var cellIdentifier: NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("transcript-cell")
    }

    var configuration: TranscriptTableView<Row, Cell>? {
        didSet {
            if configuration?.floatingControl != oldValue?.floatingControl { floatingControlChanged() }
        }
    }
    private weak var scrollView: NSScrollView?
    private weak var tableView: NSTableView?
    private var rows: [Row] = []
    /// Table row 0 is a filler that keeps a short transcript at the foot of the viewport, as a
    /// chat should be; data rows start at 1.
    private static var fillerRow: Int { 0 }
    private var heights: [String: CachedHeight] = [:]
    /// Rows that currently have a cell in the table, kept from the table's add/remove callbacks:
    /// AppKit forbids asking the table for a row's view from inside `heightOfRow`.
    private var liveCells: [String: TranscriptHostingCell] = [:]
    /// The `cellContext` the cells on screen were last configured with.
    private var appliedCellContext: AnyHashable?
    private let sizingHost = NSHostingView(rootView: AnyView(EmptyView()))
    private var appliedRequestId: UUID?
    /// The last requested position, re-applied after every change to the rows or their heights
    /// until the reader scrolls. A request can arrive before the table has a size (the
    /// conversation mounts the table in the same update as its opening position), and rows settle
    /// their heights after it lands (the column reaching its width, live cells reporting); holding
    /// the target keeps the reader on it through all of that instead of wherever the first
    /// layout's offset falls afterwards.
    ///
    /// This includes resizes: until the reader scrolls, a window resize or a growing composer keeps
    /// the requested row where it was requested (a reply jump stays centred) rather than holding
    /// the top visible row still, as the transcript does for any other change. That is deliberate:
    /// the request is still the reader's position until they move.
    private var heldTarget: TranscriptScrollTarget?
    /// A row growing downward from its top (`TranscriptTableView.holdsTop`): every relayout keeps
    /// its top where it is, until its cell has reported its new height, the reader scrolls, or the
    /// rows themselves change.
    private var topHeldRowId: String?
    /// Performed requests the SwiftUI side has not been told about yet, oldest first. Confirmation
    /// waits for a viewport with a size: the conversation starts reading and paging from the first
    /// confirmed position, which a zero-size viewport does not have. A request superseded before
    /// then is still confirmed, as applied or superseded: the conversation lands its open on that
    /// request's id, and an id that never comes back would leave the chat unlanded.
    private var unconfirmedRequestIds: [UUID] = []
    /// True while the coordinator itself moves the viewport, so only the reader's own scrolling
    /// releases `heldTarget`.
    private var isMovingProgrammatically = false
    private var lastClipBounds: NSRect = .zero
    private var followsBottom = false
    private var isAtBottom = false
    private var lastViewport: TranscriptViewport?
    private var lastTopRow: TopRow?
    /// The applied `topObscuredHeight`: the band at the top of the clip view under the toolbar.
    private var topInset: CGFloat = 0
    private var measuredWidth: CGFloat = 0
    /// The width is changing outside a live resize (Chat Info sliding in or out): off-screen rows
    /// keep their heights until it stops, as in a live resize, so each frame re-measures only what
    /// is on screen (M-148).
    private var isSettlingWidth = false
    private var widthSettle: DispatchWorkItem?
    /// The applied `trailingPaneWidth`.
    private var paneWidth: CGFloat = 0
    /// While a trailing pane slides, the column's width: the one the table will have once it ends.
    private var heldColumnWidth: CGFloat?
    private var heldColumnRelease: DispatchWorkItem?
    /// A pane width change waiting for the slide's first step, so the rows re-wrap as the pane
    /// starts to move, not while its content is still being built.
    private var pendingPaneChange: CGFloat?
    private var observers: [NSObjectProtocol] = []

    private struct CachedHeight {
        let row: Row
        let width: CGFloat
        let height: CGFloat
    }

    private struct TopRow: Equatable {
        let row: Row?
        let startsAbove: Bool
    }

    /// Rows whose live cells reported a new height, re-heighted together on the next turn.
    private var pendingReheightIds: Set<String> = []

    private struct Anchor {
        let id: String
        let offset: CGFloat
    }

    var hasRows: Bool { !rows.isEmpty }

    func attach(scrollView: NSScrollView, tableView: NSTableView) {
        self.scrollView = scrollView
        self.tableView = tableView
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.clipBoundsChanged() }
            })
        observers.append(
            center.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.containerResized() }
            })
        observers.append(
            center.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report { $0.onLiveScrollChanged(true) } }
            })
        observers.append(
            center.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report { $0.onLiveScrollChanged(false) } }
            })
        scrollView.contentView.postsFrameChangedNotifications = true
    }

    func detach() {
        lastTopRow = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        widthSettle?.cancel()
        widthSettle = nil
        heldColumnRelease?.cancel()
        heldColumnRelease = nil
    }

    // MARK: Data

    func apply(rows newRows: [Row], followsBottom: Bool, scrollRequest: TranscriptScrollRequest?) {
        self.followsBottom = followsBottom
        guard let tableView else { return }
        paneWidthChanged(to: max(0, configuration?.trailingPaneWidth ?? 0))
        let newTopInset = max(0, configuration?.topObscuredHeight ?? 0)
        if newTopInset != topInset {
            // The filler row carries the room above the first row; the reader stays where they were.
            relayout {
                topInset = newTopInset
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: Self.fillerRow))
            }
        }
        if newRows != rows {
            let sameIds = newRows.count == rows.count && zip(newRows, rows).allSatisfy { $0.id == $1.id }
            // A held foot covers rows settling, not rows arriving: holding it through a newer page
            // in a window that does not follow the tail would reach the foot again and page again.
            if !sameIds, heldTarget == .bottom { heldTarget = nil }
            if sameIds, let holdsTop = configuration?.holdsTop,
                let index = newRows.indices.first(where: { holdsTop(rows[$0], newRows[$0]) && isVisible(rows[$0].id) })
            {
                // The reader's own move, like a scroll: it ends any position held for them.
                topHeldRowId = newRows[index].id
                heldTarget = nil
            } else if !sameIds {
                topHeldRowId = nil
            }
            relayout {
                if sameIds {
                    let changed = IndexSet(newRows.indices.filter { newRows[$0] != rows[$0] }.map { $0 + 1 })
                    rows = newRows
                    for tableRow in changed {
                        if let cell = tableView.view(atColumn: 0, row: tableRow, makeIfNecessary: false)
                            as? TranscriptHostingCell
                        {
                            configure(cell, row: rows[tableRow - 1])
                        }
                    }
                    tableView.noteHeightOfRows(
                        withIndexesChanged: changed.union(IndexSet(integer: Self.fillerRow)))
                } else {
                    rows = newRows
                    let liveIds = Set(rows.map(\.id))
                    heights = heights.filter { liveIds.contains($0.key) }
                    tableView.reloadData()
                }
            }
        }
        if configuration?.cellContext != appliedCellContext {
            appliedCellContext = configuration?.cellContext
            let rowsById = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (id, cell) in liveCells {
                if let row = rowsById[id] { configure(cell, row: row) }
            }
        }
        if let scrollRequest, scrollRequest.id != appliedRequestId {
            appliedRequestId = scrollRequest.id
            heldTarget = holdsPosition(scrollRequest.target) ? scrollRequest.target : nil
            unconfirmedRequestIds.append(scrollRequest.id)
            moveProgrammatically {
                tableView.layoutSubtreeIfNeeded()
                if !perform(scrollRequest.target) { heldTarget = nil }
            }
            confirmRequestIfLaidOut()
        }
        viewportMoved()
    }

    /// Applies a change to the rows or their heights, then puts the reader back: at the foot while
    /// following it there, else on the held request's target, else with the first visible row
    /// exactly where it was.
    private func relayout(_ change: () -> Void) {
        guard let tableView else { return }
        let topHold = topHeldRowId.flatMap(anchor(forRowId:))
        let pinnedToBottom = topHold == nil && isAtBottom && followsBottom
        let anchor = topHold ?? (pinnedToBottom ? nil : currentAnchor())
        // Rows and the scroll origin move together, never animated: a resize that AppKit animates
        // (Chat Info sliding in) would otherwise animate the rows' frames behind the scroll origin,
        // clipping bubbles and moving the transcript up and down (M-148).
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            NSAnimationContext.endGrouping()
        }
        moveProgrammatically {
            change()
            tableView.layoutSubtreeIfNeeded()
            if pinnedToBottom {
                scrollToBottom()
                return
            }
            if let heldTarget {
                if perform(heldTarget) { return }
                // The target row left the window; from here the reader's row holds still.
                self.heldTarget = nil
            }
            if let anchor { restore(anchor) }
        }
    }

    /// Whether a target can stand for the reader's position: the foot, or a row that anchors it.
    /// Chrome (a loading row) does not travel with the messages, so holding it would move them.
    private func holdsPosition(_ target: TranscriptScrollTarget) -> Bool {
        let id: String
        switch target {
        case .bottom:
            return true
        case .top(let rowId, _), .center(let rowId):
            id = rowId
        }
        guard let row = rows.first(where: { $0.id == id }) else { return false }
        return configuration?.anchorsPosition(row) ?? true
    }

    private func moveProgrammatically(_ body: () -> Void) {
        let wasMoving = isMovingProgrammatically
        isMovingProgrammatically = true
        defer { isMovingProgrammatically = wasMoving }
        body()
    }

    private func confirmRequestIfLaidOut() {
        guard !rows.isEmpty, !unconfirmedRequestIds.isEmpty, let clip = scrollView?.contentView,
            clip.bounds.width > 0, clip.bounds.height > 0
        else { return }
        let ids = unconfirmedRequestIds
        unconfirmedRequestIds = []
        for id in ids {
            report { $0.onScrollRequestApplied(id) }
        }
    }

    /// The clip view's bounds changed. A move of the origin at an unchanged size that the
    /// coordinator did not make is the reader scrolling, which releases the held target. A resize
    /// posts no bounds change (only changes independent of the frame do), so `containerResized`
    /// records the new size itself; otherwise the reader's next scroll would compare against the
    /// old size, pass for a resize, and leave the target held.
    private func clipBoundsChanged() {
        if let bounds = scrollView?.contentView.bounds {
            if !isMovingProgrammatically, bounds.size == lastClipBounds.size, bounds.origin != lastClipBounds.origin {
                heldTarget = nil
                topHeldRowId = nil
                if configuration?.onReaderScrolled != nil {
                    report { $0.onReaderScrolled?() }
                }
            }
            lastClipBounds = bounds
        }
        viewportMoved()
    }

    // MARK: NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count + 1
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row == Self.fillerRow {
            let content = rows.reduce(CGFloat(0)) { $0 + height(of: $1) }
            // At least the band under the toolbar, so the first row can be scrolled clear of it.
            return max(1, topInset, (scrollView?.contentView.bounds.height ?? 0) - content)
        }
        return height(of: rows[row - 1])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row != Self.fillerRow else { return NSView() }
        let cell =
            tableView.makeView(withIdentifier: Self.cellIdentifier, owner: nil) as? TranscriptHostingCell
            ?? {
                let cell = TranscriptHostingCell()
                cell.identifier = Self.cellIdentifier
                return cell
            }()
        configure(cell, row: rows[row - 1])
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = NSTableRowView()
        rowView.isGroupRowStyle = false
        rowView.selectionHighlightStyle = .none
        return rowView
    }

    /// Hosts the row in a reused cell. The content takes the row's identity, so a cell recycled for
    /// another message starts fresh (its `@State`, `onAppear`/`onDisappear`) rather than carrying
    /// the previous message's. It is laid out at its natural height and reports that height:
    /// anything that resizes a row from inside, such as a GIF adopting its decoded aspect ratio,
    /// reaches the height cache that way, since the row's value does not change.
    private func configure(_ cell: TranscriptHostingCell, row: Row) {
        guard let configuration else { return }
        let id = row.id
        if let previous = cell.rowId, previous != id, liveCells[previous] === cell {
            liveCells.removeValue(forKey: previous)
            liveCells[id] = cell
        }
        cell.rowId = id
        cell.host.rootView = AnyView(
            configuration.cell(row)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { [weak self] height in
                    self?.cellReported(height: height, for: id)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .coordinateSpace(.named(TranscriptCellVisibility.coordinateSpace))
                .id(id)
                .environment(\.transcriptCellVisibility, cell.visibility)
        )
    }

    /// A visible cell's natural height differs from the cached one: adopt it and re-height the
    /// row on the next turn, under the same anchor or foot pin as any other change.
    private func cellReported(height: CGFloat, for id: String) {
        let height = max(1, ceil(height))
        guard let cached = heights[id] else { return }
        let width = columnWidth
        guard abs(cached.height - height) > 0.5 else {
            if cached.width != width {
                heights[id] = CachedHeight(row: cached.row, width: width, height: cached.height)
            }
            return
        }
        heights[id] = CachedHeight(row: cached.row, width: width, height: height)
        // Next run-loop turn: outside the geometry callback that reported it, so the table does not
        // re-tile in the middle of SwiftUI's update. Every cell that reports in this turn is
        // re-heighted in that one pass, so a resize settles in one step rather than one row at a
        // time across frames.
        // Deliberately not `DispatchQueue.main.async`: a run-loop block also runs inside a nested
        // run loop, which a main-queue block does not while another main-queue job is running.
        let isFirstPending = pendingReheightIds.isEmpty
        pendingReheightIds.insert(id)
        guard isFirstPending else { return }
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated { self?.reheightPendingRows() }
        }
    }

    private func reheightPendingRows() {
        let ids = pendingReheightIds
        pendingReheightIds = []
        guard let tableView, !ids.isEmpty else { return }
        var indexes = IndexSet(integer: Self.fillerRow)
        for (index, row) in rows.enumerated() where ids.contains(row.id) {
            indexes.insert(index + 1)
        }
        relayout {
            tableView.noteHeightOfRows(withIndexesChanged: indexes)
        }
        // The held row has grown to its new height; from here the transcript behaves as usual,
        // and reaching the foot again pins it.
        if let heldID = topHeldRowId, ids.contains(heldID) { topHeldRowId = nil }
    }

    // MARK: Heights

    private var columnWidth: CGFloat {
        tableView?.tableColumns.first?.width ?? scrollView?.contentView.bounds.width ?? 0
    }

    /// A live row measures its own content at the new column width, so wrapping and a loaded
    /// preview both survive a resize. For a change to the row's value, its live cell reports the
    /// new height if the content actually resizes. Rows without a cell use the off-screen host.
    private func height(of row: Row) -> CGFloat {
        let width = columnWidth
        if let cached = heights[row.id] {
            if let cell = liveCells[row.id], cached.row == row, cached.width != width, width > 0 {
                // Propose the new width directly to the live content, including any loaded preview.
                // A zero proposed height takes its natural fixed vertical size, without the row's filler.
                let size = cell.host.sizeThatFits(in: CGSize(width: width, height: 0))
                let height = max(1, ceil(size.height))
                heights[row.id] = CachedHeight(row: row, width: width, height: height)
                return height
            }
            if liveCells[row.id] != nil {
                if cached.row != row {
                    heights[row.id] = CachedHeight(row: row, width: cached.width, height: cached.height)
                }
                return cached.height
            }
            if cached.row == row {
                if cached.width == width { return cached.height }
                if tableView?.inLiveResize == true || isSettlingWidth, !isVisible(row.id) { return cached.height }
            }
        }
        let measured = measure(row, width: width)
        heights[row.id] = CachedHeight(row: row, width: width, height: measured)
        return measured
    }

    private func measure(_ row: Row, width: CGFloat) -> CGFloat {
        guard let configuration, width > 0 else { return 1 }
        // Fixing the content's width makes `fittingSize` report its height at that width.
        sizingHost.rootView = AnyView(configuration.cell(row).frame(width: width).id(row.id))
        return max(1, ceil(sizingHost.fittingSize.height))
    }

    private func isVisible(_ id: String) -> Bool {
        lastViewport?.visibleRowIds.contains(id) ?? false
    }

    private func containerResized() {
        guard let tableView else { return }
        if let change = pendingPaneChange, let clip = scrollView?.contentView.bounds.width,
            abs(clip - measuredWidth) >= 0.5
        {
            pendingPaneChange = nil
            holdColumn(changingBy: change)
        }
        if let held = heldColumnWidth, let clip = scrollView?.contentView.bounds.width, abs(clip - held) < 0.5 {
            // The slide has arrived: the column follows the table again, outside this notification.
            DispatchQueue.main.async { [weak self] in self?.releaseHeldColumn() }
        }
        let width = columnWidth
        relayout {
            if width != measuredWidth {
                if measuredWidth > 0, !tableView.inLiveResize { settleWidthLater() }
                measuredWidth = width
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
            } else {
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: Self.fillerRow))
            }
        }
        if let bounds = scrollView?.contentView.bounds { lastClipBounds = bounds }
        confirmRequestIfLaidOut()
        viewportMoved()
    }

    /// Re-measures the off-screen rows once the width has held still for a moment, under the same
    /// anchor or foot pin; the rows on screen already follow it frame by frame.
    private func settleWidthLater() {
        isSettlingWidth = true
        widthSettle?.cancel()
        let settle = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isSettlingWidth = false
                self.liveResizeEnded()
            }
        }
        widthSettle = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: settle)
    }

    /// On opening, narrow the rows once and hold them there while the pane slides in.
    /// On closing, the inspector collapses immediately and the column follows the clip view.
    /// Only the rows on screen are measured now; the rest follow once the slide is over, under the
    /// same anchor or foot pin.
    private func paneWidthChanged(to newWidth: CGFloat) {
        guard newWidth != paneWidth else { return }
        let change = newWidth - paneWidth
        paneWidth = newWidth
        if newWidth == 0 {
            // The native split may already have widened. A later window resize must not add the
            // space for the dismissed inspector a second time.
            pendingPaneChange = nil
            heldColumnRelease?.cancel()
            releaseHeldColumn()
            return
        }
        guard measuredWidth > 0 else { return }
        // A change before the last one's slide began cancels or adds to it.
        let pending = (pendingPaneChange ?? 0) + change
        pendingPaneChange = pending == 0 ? nil : pending
        // If the width never moves (no slide), nothing is held.
        heldColumnRelease?.cancel()
        let release = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingPaneChange = nil
                self?.releaseHeldColumn()
            }
        }
        heldColumnRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: release)
    }

    private func holdColumn(changingBy change: CGFloat) {
        guard let tableView, let column = tableView.tableColumns.first else { return }
        let target = max(1, (heldColumnWidth ?? measuredWidth) - change)
        heldColumnWidth = target
        widthSettle?.cancel()
        isSettlingWidth = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        relayout {
            measuredWidth = target
            column.width = target
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
        }
        viewportMoved()
        // In case the slide never reaches the target (the window resized under it).
        heldColumnRelease?.cancel()
        let release = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.releaseHeldColumn() }
        }
        heldColumnRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: release)
    }

    /// The column follows the table's width again, and the rows off screen catch up.
    private func releaseHeldColumn() {
        guard heldColumnWidth != nil, let tableView else { return }
        heldColumnWidth = nil
        heldColumnRelease?.cancel()
        heldColumnRelease = nil
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        if let column = tableView.tableColumns.first, let clip = scrollView?.contentView.bounds.width, clip > 0 {
            column.width = clip
        }
        isSettlingWidth = false
        containerResized()
        liveResizeEnded()
    }

    func liveResizeEnded() {
        guard let tableView else { return }
        relayout {
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
        }
    }

    // MARK: Scrolling

    private func currentAnchor() -> Anchor? {
        guard let tableView, let scrollView, !rows.isEmpty else { return nil }
        let visible = Self.readableRect(of: scrollView.contentView.bounds, topInset: topInset)
        guard !visible.isEmpty else { return nil }
        let range = tableView.rows(in: visible)
        guard range.length > 0 else { return nil }
        let anchorsPosition = configuration?.anchorsPosition ?? { _ in true }
        var fallback: Anchor?
        for tableRow in range.location..<(range.location + range.length) where tableRow != Self.fillerRow {
            let rect = tableView.rect(ofRow: tableRow)
            guard rect.maxY > visible.minY, tableRow - 1 < rows.count else { continue }
            let row = rows[tableRow - 1]
            let anchor = Anchor(id: row.id, offset: rect.minY - visible.minY)
            if anchorsPosition(row) { return anchor }
            if fallback == nil { fallback = anchor }
        }
        return fallback
    }

    /// The row's top, relative to the viewport's, while it has a place in the table.
    private func anchor(forRowId id: String) -> Anchor? {
        guard let tableView, let scrollView, let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        let visible = Self.readableRect(of: scrollView.contentView.bounds, topInset: topInset)
        guard !visible.isEmpty else { return nil }
        return Anchor(id: id, offset: tableView.rect(ofRow: index + 1).minY - visible.minY)
    }

    private func restore(_ anchor: Anchor) {
        guard let tableView, let scrollView, let index = rows.firstIndex(where: { $0.id == anchor.id }) else { return }
        let inset = min(topInset, scrollView.contentView.bounds.height)
        scroll(toY: tableView.rect(ofRow: index + 1).minY - anchor.offset - inset)
    }

    /// Scrolls to `target`. Returns false when its row is not in the transcript.
    @discardableResult
    private func perform(_ target: TranscriptScrollTarget) -> Bool {
        guard let tableView, let scrollView else { return false }
        switch target {
        case .bottom:
            scrollToBottom()
        case .top(let id, let inset):
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
            scroll(toY: tableView.rect(ofRow: index + 1).minY - inset - topInset)
        case .center(let id):
            guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
            let rect = tableView.rect(ofRow: index + 1)
            // Center a row that fits. A taller row starts immediately below the toolbar.
            let bottomInset = max(0, configuration?.bottomObscuredHeight ?? 0)
            let readableHeight = scrollView.contentView.bounds.height - topInset - bottomInset
            let spaceAboveRow = max(0, (readableHeight - rect.height) / 2)
            scroll(toY: rect.minY - topInset - spaceAboveRow)
        }
        return true
    }

    private func scrollToBottom() {
        guard let tableView, let scrollView else { return }
        scroll(toY: tableView.bounds.height - scrollView.contentView.bounds.height)
    }

    private func scroll(toY y: CGFloat) {
        guard let tableView, let scrollView else { return }
        let maxY = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        let clamped = min(max(0, y), maxY)
        moveProgrammatically {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: clamped))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    private func viewportMoved() {
        // An empty table has no viewport to speak of; it keeps a fresh table's state (not at the
        // foot) until rows arrive.
        guard !rows.isEmpty, let tableView, let scrollView else { return }
        let visible = scrollView.contentView.bounds
        let range = tableView.rows(in: visible)
        // Only rows above the composer's top and below the toolbar can contribute to read marking.
        var readable = Self.readableRect(of: visible, topInset: topInset)
        readable.size.height = max(0, readable.height - max(0, configuration?.bottomObscuredHeight ?? 0))
        let readableRange = readable.isEmpty ? NSRange() : tableView.rows(in: readable)
        var ids: [String] = []
        if readableRange.length > 0 {
            for tableRow in readableRange.location..<(readableRange.location + readableRange.length)
            where tableRow != Self.fillerRow {
                guard tableRow - 1 < rows.count else { continue }
                ids.append(rows[tableRow - 1].id)
            }
        }
        isAtBottom = tableView.bounds.height - visible.maxY <= 2
        updateCellVisibility(visibleRange: range)
        reportTopRow(in: visible, of: tableView, insetBy: scrollView.contentInsets.top + topInset)
        let viewport = TranscriptViewport(visibleRowIds: ids, isAtBottom: isAtBottom)
        guard viewport != lastViewport else { return }
        lastViewport = viewport
        report { $0.onViewportChanged(viewport) }
    }

    /// The row under the viewport's top edge, below any content inset, for the floating date.
    ///
    /// The row counts as starting above once its top has passed the line where the resting fade
    /// reaches zero, not the band's lower edge: until then its day header still shows, faded, in
    /// the ramp, and the floating date would repeat it.
    private func reportTopRow(in visible: NSRect, of tableView: NSTableView, insetBy topInset: CGFloat) {
        guard configuration?.onTopRowChanged != nil else { return }
        let topY = visible.minY + topInset
        let headerLine = topY - min(max(0, topInset), max(0, configuration?.topFadeRampHeight ?? 0))
        let tableRow = tableView.row(at: NSPoint(x: tableView.bounds.midX, y: topY))
        let row = tableRow > Self.fillerRow && tableRow - 1 < rows.count ? rows[tableRow - 1] : nil
        let startsAbove = row != nil && tableView.rect(ofRow: tableRow).minY < headerLine - 0.5
        let topRow = TopRow(row: row, startsAbove: startsAbove)
        guard topRow != lastTopRow else { return }
        lastTopRow = topRow
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastTopRow == topRow else { return }
            self.configuration?.onTopRowChanged?(topRow.row, topRow.startsAbove)
        }
    }

    /// The part of the clip view's bounds below the band the toolbar covers.
    static func readableRect(of visible: NSRect, topInset: CGFloat) -> NSRect {
        let inset = min(max(0, topInset), visible.height)
        return NSRect(x: visible.minX, y: visible.minY + inset, width: visible.width, height: visible.height - inset)
    }

    /// Hands a report to the SwiftUI side on the next main-queue turn. Reports raised while the
    /// table applies an update (including the bounds change its own scroll causes) would
    /// otherwise write SwiftUI state during a view update; the main queue keeps them in order.
    ///
    /// An empty table reports nothing: it only stands behind the caller's placeholder (and hosts
    /// its footer), and must not steer the conversation.
    private func report(_ send: @escaping (TranscriptTableView<Row, Cell>) -> Void) {
        guard !rows.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.rows.isEmpty, let configuration = self.configuration else { return }
            send(configuration)
        }
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        containerResized()
    }

    /// Marks each hosted cell visible or not, writing only on change so a cell's media views are
    /// told once when it enters or leaves the viewport.
    private func updateCellVisibility(visibleRange: NSRange) {
        guard let tableView else { return }
        tableView.enumerateAvailableRowViews { rowView, tableRow in
            guard let cell = rowView.view(atColumn: 0) as? TranscriptHostingCell else { return }
            let isVisible = NSLocationInRange(tableRow, visibleRange)
            if cell.visibility.isVisible != isVisible { cell.visibility.isVisible = isVisible }
            let isObscured = isInObscuredBand(tableView.rect(ofRow: tableRow))
            if cell.visibility.isObscured != isObscured { cell.visibility.isObscured = isObscured }
            updateFloatingControlFrame(of: cell)
        }
    }

    /// The floating control's frame in the table's coordinates, nil while none shows.
    private var floatingControlRect: NSRect? {
        guard let control = configuration?.floatingControl, let scrollView, let tableView else { return nil }
        let visible = scrollView.contentView.bounds
        let x =
            tableView.userInterfaceLayoutDirection == .leftToRight
            ? visible.maxX - control.trailingInset - control.size.width
            : visible.minX + control.trailingInset
        return NSRect(
            x: x, y: visible.maxY - control.bottomInset - control.size.height,
            width: control.size.width, height: control.size.height)
    }

    /// Tells a cell where the floating control covers it, writing only on change and only for the
    /// few cells it reaches, so scrolling does not touch every cell.
    private func updateFloatingControlFrame(of cell: TranscriptHostingCell) {
        var frame: CGRect?
        if let rect = floatingControlRect, let tableView {
            let local = cell.host.view.convert(rect, from: tableView)
            if local.intersects(cell.host.view.bounds) { frame = local }
        }
        if cell.visibility.floatingControlFrame != frame { cell.visibility.floatingControlFrame = frame }
    }

    /// Re-reports each cell's hover clearance after the floating control appears, goes or moves
    /// without the viewport moving.
    private func floatingControlChanged() {
        guard let tableView, let scrollView, !rows.isEmpty else { return }
        updateCellVisibility(visibleRange: tableView.rows(in: scrollView.contentView.bounds))
    }

    /// Half the height of a row's hover actions, which float centred on the row.
    private static var hoverActionHalfHeight: CGFloat { MessageInlineActionIcon.size / 2 }

    /// Whether any of the hover actions centred on a row at `rect` would sit in the faded band
    /// under the toolbar or above the composer.
    private func isInObscuredBand(_ rect: NSRect) -> Bool {
        guard let scrollView, let configuration else { return false }
        let visible = scrollView.contentView.bounds
        let topLine = visible.minY + topInset
        let bottomReach = max(0, configuration.bottomObscuredHeight)
        let bottomLine = visible.maxY - bottomReach
        return rect.midY - Self.hoverActionHalfHeight < topLine
            || (bottomReach > 0 && rect.midY + Self.hoverActionHalfHeight > bottomLine)
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard let cell = rowView.view(atColumn: 0) as? TranscriptHostingCell, let id = cell.rowId else { return }
        liveCells[id] = cell
        // The table can add a row view after the last viewport report (it tiles during layout,
        // after the bounds change that reported), so the cell learns its visibility here too.
        if let clip = scrollView?.contentView {
            let isVisible = NSLocationInRange(row, tableView.rows(in: clip.bounds))
            if cell.visibility.isVisible != isVisible { cell.visibility.isVisible = isVisible }
        }
        let isObscured = isInObscuredBand(tableView.rect(ofRow: row))
        if cell.visibility.isObscured != isObscured { cell.visibility.isObscured = isObscured }
        updateFloatingControlFrame(of: cell)
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        guard let cell = rowView.view(atColumn: 0) as? TranscriptHostingCell else { return }
        if let id = cell.rowId, liveCells[id] === cell { liveCells.removeValue(forKey: id) }
        if cell.visibility.isVisible { cell.visibility.isVisible = false }
    }
}

#Preview {
    struct PreviewRow: Identifiable, Equatable {
        let id: String
        let text: String
    }
    let rows = (0..<40).map { index in
        PreviewRow(
            id: "row-\(index)",
            text: String(repeating: "Message \(index). ", count: 1 + index % 6)
        )
    }
    return TranscriptTableView(
        rows: rows,
        scrollRequest: TranscriptScrollRequest(target: .bottom),
        followsBottom: true,
        onViewportChanged: { _ in },
        onLiveScrollChanged: { _ in },
        onScrollRequestApplied: { _ in },
        cell: { row in
            Text(row.text)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    )
    .frame(width: 480, height: 480)
}
