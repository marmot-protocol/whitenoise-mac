import AppKit
import SwiftUI

/// The filter menu as the Filter control's own glass growing into a panel (M-106): New Chat and the
/// loupe fade out, and the capsule's glass grows from where it sits into the menu, keeping its top
/// edge, widening to either side as far as its rows need and growing down. Closing runs it back.
///
/// A toolbar item cannot draw past the toolbar, so the morph runs in a borderless child window laid
/// exactly over the toolbar controls (`SidebarToolbarMorphHost`): the toolbar hides its controls
/// while the window draws stand-ins in the same place, and shows them again once the glass is back.
/// The window never becomes key, so the main window keeps its active look and its first responder;
/// the menu's keys and clicks come through a local event monitor, as a menu's do.
///
/// macOS 26 and later only; earlier systems, and a control outside the toolbar pill, keep the
/// native pull-down.
@MainActor
final class ChatListFilterMorphPresenter {
    struct CloseDriver {
        var collapse:
            @MainActor (
                TimeInterval,
                @escaping @MainActor () -> Void,
                @escaping @MainActor () -> Void
            ) -> Void
        var fadeOut: @MainActor (NSPanel, TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void
        var fallbackGrace: Duration

        static let live = Self(
            collapse: { duration, changes, completion in
                withAnimation(.easeInOut(duration: duration), completionCriteria: .removed) {
                    changes()
                } completion: {
                    completion()
                }
            },
            fadeOut: { panel, duration, completion in
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = duration
                    panel.animator().alphaValue = 0
                } completionHandler: {
                    Task { @MainActor in completion() }
                }
            },
            fallbackGrace: .milliseconds(150)
        )
    }

    private let closeDriver: CloseDriver
    private var panel: NSPanel?
    private var model: ChatListFilterMorphModel?
    private weak var host: SidebarToolbarMorphHost?
    private weak var parent: NSWindow?
    private var onSelect: ((ChatListFilter) -> Void)?
    private var locale = AppLanguage.currentLocale
    private var reduceMotion = false
    private var monitor: Any?
    private var parentCloseObserver: NSObjectProtocol?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var parentAcceptedMouseMoves: Bool?
    private var escapeOverlayToken: UUID?
    private weak var escapeOverlayWindow: NSWindow?
    private var closeFallbackTask: Task<Void, Never>?
    private var teardownFallbackTask: Task<Void, Never>?
    private var isClosing = false
    private var isTearingDown = false

    init(closeDriver: CloseDriver = .live) {
        self.closeDriver = closeDriver
    }

    /// Starts the morph. Returns `false`, having changed nothing, when it cannot run here (before
    /// macOS 26, or the toolbar controls are not laid out in a window).
    func open(
        host: SidebarToolbarMorphHost,
        selection: ChatListFilter,
        locale: Locale,
        reduceMotion: Bool,
        onSelect: @escaping (ChatListFilter) -> Void
    ) -> Bool {
        if isClosing {
            // The toolbar can receive another click while the previous panel is fading out.
            dismissImmediately()
        } else if panel != nil {
            close()
            return true
        }
        guard #available(macOS 26.0, *),
            let parent = host.capsuleView?.window,
            let capsule = SidebarToolbarMorphHost.screenFrame(of: host.capsuleView)
        else { return false }
        let newChat = SidebarToolbarMorphHost.screenFrame(of: host.newChatView)

        // The rows' natural size, so the glass knows where it is going on its first frame.
        let rowsSize = NSHostingView(
            rootView: ChatListFilterMorphRows(selection: selection, highlighted: nil, onRowFrame: { _, _ in })
                .environment(\.locale, locale)
                .fixedSize()
        ).fittingSize
        // Centred on the capsule, never past New Chat's trailing edge (the column's trailing inset)
        // nor the column's leading inset; the top edge stays the capsule's.
        let width = max(rowsSize.width, capsule.width)
        let trailingLimit = (newChat ?? capsule).maxX
        let leadingLimit = parent.frame.minX + ChatListFilterMorphMetrics.columnInset
        let minX = max(leadingLimit, min(capsule.midX - width / 2, trailingLimit - width))
        let menu = CGRect(x: minX, y: capsule.maxY - rowsSize.height, width: width, height: rowsSize.height)

        var union = capsule.union(menu)
        if let newChat { union = union.union(newChat) }
        let frame = union.insetBy(dx: -ChatListFilterMorphMetrics.margin, dy: -ChatListFilterMorphMetrics.margin)
            .integral
        // SwiftUI's coordinates in the window: origin at the top left.
        func local(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }

        let model = ChatListFilterMorphModel(
            selection: selection,
            showsSearch: host.showsSearch,
            capsule: local(capsule),
            newChat: newChat.map(local),
            menu: local(menu)
        )
        let panel = ChatListFilterMorphPanel(contentRect: frame)
        panel.appearance = parent.effectiveAppearance
        let hosting = NSHostingView(
            rootView: ChatListFilterMorphView(
                model: model,
                reduceMotion: reduceMotion,
                onSelect: { [weak self] filter in self?.choose(filter) }
            )
            .environment(\.locale, locale)
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        )
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        panel.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        self.panel = panel
        self.model = model
        self.host = host
        self.parent = parent
        self.onSelect = onSelect
        self.locale = locale
        self.reduceMotion = reduceMotion

        // The stand-ins are drawn before the toolbar hides, so the swap shows no gap.
        parent.addChildWindow(panel, ordered: .above)
        host.isHandedOff = true
        installMonitors()
        // On the next pass, once the stand-ins are on screen, grow the glass.
        DispatchQueue.main.async { [weak self, weak model] in
            guard let self, let model, self.model === model, !self.isClosing else { return }
            withAnimation(self.animation) { model.isExpanded = true }
        }
        return true
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)
    }

    private func choose(_ filter: ChatListFilter) {
        guard let model, let select = onSelect, !isClosing else { return }
        isClosing = true
        removeMonitors()
        onSelect = nil
        model.selection = filter
        select(filter)
        // A filter other than Chats names itself on the control, which changes the capsule's width:
        // let the hidden toolbar lay out, then fold the glass back to where the capsule now is.
        DispatchQueue.main.async { [weak self, weak model] in
            guard let self, let model, self.model === model, let panel = self.panel else { return }
            if let capsule = SidebarToolbarMorphHost.screenFrame(of: self.host?.capsuleView) {
                model.capsule = Self.local(capsule, in: panel.frame)
            }
            self.animateClose(model)
        }
    }

    private static func local(_ rect: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Folds the glass back into the capsule, then hands the controls back to the toolbar.
    func close() {
        guard let model, !isClosing else { return }
        isClosing = true
        removeMonitors()
        animateClose(model)
    }

    private func animateClose(_ model: ChatListFilterMorphModel) {
        // A timed curve, not a spring: it ends exactly on the capsule, with no tail still moving
        // when the toolbar takes over.
        let duration: TimeInterval = reduceMotion ? 0.15 : 0.25
        closeDriver.collapse(
            duration,
            { model.isExpanded = false },
            { [weak self, weak model] in
                guard let self, let model, self.model === model else { return }
                self.teardown()
            }
        )
        // SwiftUI's `.removed` completion can stall when the window is occluded or WindowServer
        // is not actively compositing (e.g. offscreen or sleeping-display runs).
        guard self.model === model, !isTearingDown else { return }
        closeFallbackTask?.cancel()
        let fallbackDelay = Duration.seconds(duration) + closeDriver.fallbackGrace
        closeFallbackTask = Task { @MainActor [weak self, weak model] in
            try? await Task.sleep(for: fallbackDelay)
            guard !Task.isCancelled, let self, let model, self.model === model else { return }
            self.teardown()
        }
    }

    func dismissImmediately() {
        closeFallbackTask?.cancel()
        closeFallbackTask = nil
        teardownFallbackTask?.cancel()
        teardownFallbackTask = nil
        removeMonitors()
        if let parentCloseObserver { NotificationCenter.default.removeObserver(parentCloseObserver) }
        parentCloseObserver = nil
        if let panel {
            parent?.removeChildWindow(panel)
            AppKitResponderTeardown.closePanel(panel, restoreParentKey: false)
        }
        host?.isHandedOff = false
        panel = nil
        model = nil
        onSelect = nil
        isClosing = false
        isTearingDown = false
    }

    private func teardown() {
        guard let panel, !isTearingDown else { return }
        isTearingDown = true
        closeFallbackTask?.cancel()
        closeFallbackTask = nil
        host?.isHandedOff = false
        panel.ignoresMouseEvents = true
        guard panel.isVisible else {
            dismissImmediately()
            return
        }
        let duration = ChatListFilterMorphMetrics.handBackDelay
        closeDriver.fadeOut(panel, duration) { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel else { return }
            self.dismissImmediately()
        }
        // `NSWindow.animator().alphaValue` completions can stall when WindowServer is not
        // compositing the window; guarantee detachment once the fade window elapses.
        guard self.panel === panel else { return }
        teardownFallbackTask?.cancel()
        let fallbackDelay = Duration.seconds(duration) + closeDriver.fallbackGrace
        teardownFallbackTask = Task { @MainActor [weak self, weak panel] in
            try? await Task.sleep(for: fallbackDelay)
            guard !Task.isCancelled, let self, let panel, self.panel === panel else { return }
            self.dismissImmediately()
        }
    }

    // MARK: Menu keys and clicks

    private func installMonitors() {
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
        guard let parent else { return }
        escapeOverlayToken = WindowEscapeKeyMonitor.registerTransientOverlay(in: parent)
        escapeOverlayWindow = parent
        // Mouse moves go to the key window, which stays the main window, so it reports them while
        // the menu is open; they drive the rows' highlight.
        parentAcceptedMouseMoves = parent.acceptsMouseMovedEvents
        parent.acceptsMouseMovedEvents = true
        let center = NotificationCenter.default
        for name in [
            NSWindow.didResignKeyNotification, NSWindow.didResizeNotification,
            NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification,
            NSWindow.didChangeScreenNotification,
        ] {
            let token = center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
            observers.append((center, token))
        }
        // The parent may close after input has been handed back but before the child detaches.
        parentCloseObserver = center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main)
        {
            [weak self] _ in
            MainActor.assumeIsolated { self?.dismissImmediately() }
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let token = workspaceCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        observers.append((workspaceCenter, token))
    }

    private func removeMonitors() {
        WindowEscapeKeyMonitor.unregisterTransientOverlay(escapeOverlayToken, in: escapeOverlayWindow)
        escapeOverlayToken = nil
        escapeOverlayWindow = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        if let parentAcceptedMouseMoves { parent?.acceptsMouseMovedEvents = parentAcceptedMouseMoves }
        parentAcceptedMouseMoves = nil
    }

    /// Returns `true` when the event was the menu's and is consumed.
    private func handle(_ event: NSEvent) -> Bool {
        guard let model, let panel else { return false }
        switch event.type {
        case .keyDown:
            guard event.window === parent || event.window === panel else { return false }
            return handleKey(event, model: model)
        case .mouseMoved:
            let point = Self.pointerPoint(in: panel)
            if model.isExpanded { model.highlighted = model.row(at: point) }
            return false
        default:
            // Found from where the pointer is, whichever window the event went to: the menu window
            // never becomes key, and a click on it may reach the main window first.
            let point = Self.pointerPoint(in: panel)
            if model.menu.contains(point) {
                // A click on a row chooses it; anywhere else in the glass does nothing.
                if event.type == .leftMouseDown, let row = model.row(at: point) { choose(row) }
                return true
            }
            // A click outside closes the menu; in its own window it is consumed, as a menu consumes
            // it, so it doesn't also act on what it landed on.
            close()
            return event.window === parent || event.window === panel
        }
    }

    /// The pointer in the child window's content coordinates (origin at the top left).
    private static func pointerPoint(in panel: NSPanel) -> CGPoint {
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x - panel.frame.minX, y: panel.frame.maxY - location.y)
    }

    private func handleKey(_ event: NSEvent, model: ChatListFilterMorphModel) -> Bool {
        // Command shortcuts close the menu and go on to the app, as with a menu.
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            close()
            return false
        }
        switch event.keyCode {
        case 125: model.moveHighlight(by: 1)  // ↓
        case 126: model.moveHighlight(by: -1)  // ↑
        case 49 where model.extendPrefixWithSpace(locale: locale): break
        case 36, 76, 49:  // Return, Enter, Space
            if let row = model.highlighted { choose(row) }
        case 53: close()  // Escape
        default:
            if let characters = event.charactersIgnoringModifiers, !characters.isEmpty {
                model.typeSelect(characters, locale: locale)
            }
        }
        return true
    }
}

/// The morph's state, in the child window's coordinates (origin at the top left).
@MainActor @Observable
final class ChatListFilterMorphModel {
    var isExpanded = false
    var selection: ChatListFilter
    /// The row under the pointer or the arrow keys; the filter in use when the menu opens.
    var highlighted: ChatListFilter?
    @ObservationIgnored private var typedPrefix = ""
    @ObservationIgnored private var lastKeyTime: TimeInterval = 0
    let showsSearch: Bool
    /// Where the capsule's glass sits in the toolbar; updated after a choice renames the control.
    var capsule: CGRect
    let newChat: CGRect?
    let menu: CGRect
    /// Where each row is once the menu is open. Not observed: only events read it.
    @ObservationIgnored var rowFrames: [ChatListFilter: CGRect] = [:]

    func row(at point: CGPoint) -> ChatListFilter? {
        rowFrames.first { $0.value.contains(point) }?.key
    }

    init(selection: ChatListFilter, showsSearch: Bool, capsule: CGRect, newChat: CGRect?, menu: CGRect) {
        self.selection = selection
        self.highlighted = selection
        self.showsSearch = showsSearch
        self.capsule = capsule
        self.newChat = newChat
        self.menu = menu
    }

    func moveHighlight(by step: Int) {
        typedPrefix = ""
        let filters = ChatListFilter.allCases
        guard let highlighted, let index = filters.firstIndex(of: highlighted) else {
            self.highlighted = step > 0 ? filters.first : filters.last
            return
        }
        self.highlighted = filters[(index + step + filters.count) % filters.count]
    }

    func extendPrefixWithSpace(locale: Locale) -> Bool {
        guard !typedPrefix.isEmpty, ProcessInfo.processInfo.systemUptime - lastKeyTime <= NSEvent.doubleClickInterval,
            ChatListFilter.allCases.contains(where: {
                $0.title(locale: locale).range(
                    of: typedPrefix + " ", options: [.anchored, .caseInsensitive, .diacriticInsensitive], locale: locale
                ) != nil
            })
        else { return false }
        typeSelect(" ", locale: locale)
        return true
    }

    /// Type-select, as in a menu: the next filter after the highlighted one whose name starts with
    /// the typed text, ignoring case and accents.
    func typeSelect(_ characters: String, locale: Locale) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastKeyTime > NSEvent.doubleClickInterval || typedPrefix == characters { typedPrefix = "" }
        let extending = !typedPrefix.isEmpty
        typedPrefix += characters
        lastKeyTime = now
        let filters = ChatListFilter.allCases
        let start = highlighted.flatMap { filters.firstIndex(of: $0) }.map { extending ? $0 : $0 + 1 } ?? 0
        let ordered = Array(filters[start...]) + Array(filters[..<start])
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if let exact = ordered.first(where: {
            $0.title(locale: locale).compare(typedPrefix, options: options, locale: locale) == .orderedSame
        }) {
            highlighted = exact
            return
        }
        let match = ordered.first { filter in
            filter.title(locale: locale).range(
                of: typedPrefix,
                options: [.anchored, .caseInsensitive, .diacriticInsensitive],
                locale: locale
            ) != nil
        }
        if let match { highlighted = match }
    }
}

private enum ChatListFilterMorphMetrics {
    /// Room around the glass in the child window for its rim and shadow (16 pt blur, 4 pt drop).
    static let margin: CGFloat = 48
    /// The rows' own coordinates (origin at their top left), for their frames.
    static let coordinateSpace = "chatListFilterMorph"
    /// How long the stand-ins take to fade out over the toolbar once it shows its controls again:
    /// long enough for the toolbar to have drawn, short enough not to read as a second animation.
    static let handBackDelay: TimeInterval = 0.08
    /// The chat list column's leading inset (the rows' and the traffic lights' edge), which the open
    /// menu never crosses.
    static let columnInset: CGFloat = 16
    /// The open menu's corners: the profile switcher panel's, so the sidebar's glass panels match.
    static let menuCornerRadius: CGFloat = 20
    /// Between the menu's edge and its rows' highlight, which stays concentric with the corners.
    static let inset: CGFloat = 4
    /// One column for the filters' symbols, which differ in width, so every name starts together.
    static let symbolColumnWidth: CGFloat = 20
    /// The capsule's glyph cells and their gap, as the toolbar pill lays them out.
    static let glyphCell: CGFloat = 28
    static let glyphSpacing: CGFloat = 8
}

/// Never key or main: the main window keeps its active look and its first responder.
private final class ChatListFilterMorphPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own shadow; a window shadow would lag the animation.
        hasShadow = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Keeps the frame it is given. The shadow margin reaches above the toolbar, so with the window
    /// at the top of the screen AppKit would push the panel down below the menu bar, and the menu
    /// with it, off the capsule it grows from.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The child window's content: stand-ins for the toolbar controls, and the capsule's glass growing
/// into the menu. One glass surface changes its frame and corners, so its top edge never moves.
@available(macOS 26.0, *)
private struct ChatListFilterMorphView: View {
    let model: ChatListFilterMorphModel
    let reduceMotion: Bool
    let onSelect: (ChatListFilter) -> Void

    var body: some View {
        let expanded = model.isExpanded
        // Reduce Motion: the glass doesn't travel; the menu fades in over the capsule's place.
        let surface = expanded || reduceMotion ? model.menu : model.capsule
        let radius = expanded || reduceMotion ? ChatListFilterMorphMetrics.menuCornerRadius : model.capsule.height / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)

        ZStack(alignment: .topLeading) {
            if let newChat = model.newChat {
                ChatListFilterMorphNewChatStandIn()
                    .frame(width: newChat.width, height: newChat.height)
                    .glassEffect(.regular, in: Circle())
                    .opacity(expanded ? 0 : 1)
                    .offset(x: newChat.minX, y: newChat.minY)
            }

            if reduceMotion {
                ChatListFilterMorphCapsuleFace(selection: model.selection, showsSearch: model.showsSearch)
                    .frame(width: model.capsule.width, height: model.capsule.height, alignment: .leading)
                    .glassEffect(.regular, in: Capsule())
                    .opacity(expanded ? 0 : 1)
                    .offset(x: model.capsule.minX, y: model.capsule.minY)
            }

            ZStack(alignment: .topLeading) {
                if !reduceMotion {
                    // The capsule's face stays where the capsule is while the glass grows past it.
                    ChatListFilterMorphCapsuleFace(selection: model.selection, showsSearch: model.showsSearch)
                        .frame(height: model.capsule.height)
                        .opacity(expanded ? 0 : 1)
                        // Out at once when opening; back only near the end of closing, once the rows
                        // are gone, so the two never draw over each other.
                        .animation(
                            expanded ? .easeOut(duration: 0.08) : .easeIn(duration: 0.1).delay(0.14), value: expanded
                        )
                        .offset(x: model.capsule.minX - surface.minX)
                }
                ChatListFilterMorphRows(
                    selection: model.selection,
                    highlighted: model.highlighted,
                    onSelect: onSelect,
                    // In the rows' own space, whose origin is the menu's top left.
                    onRowFrame: { filter, frame in
                        model.rowFrames[filter] = frame.offsetBy(dx: model.menu.minX, dy: model.menu.minY)
                    }
                )
                .frame(width: model.menu.width, height: model.menu.height, alignment: .topLeading)
                .opacity(expanded ? 1 : 0)
                // In once the glass has room for them; out first when closing, before it shrinks
                // past them.
                .animation(expanded ? .easeIn(duration: 0.15).delay(0.1) : .easeOut(duration: 0.1), value: expanded)
                .offset(x: model.menu.minX - surface.minX)
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
            }
            .frame(width: surface.width, height: surface.height, alignment: .topLeading)
            .clipShape(shape)
            // Denser once open, so it reads as the profile switcher's panel does and its neutral
            // hover stands out. The panel's window is never key, which leaves its glass the darker,
            // inactive grey, so the tint is stronger than the switcher's 0.6.
            .glassEffect(
                expanded ? .regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.9)) : .regular,
                in: shape
            )
            .shadow(color: Color(nsColor: .shadowColor).opacity(expanded ? 0.18 : 0), radius: 16, y: 4)
            .opacity(reduceMotion && !expanded ? 0 : 1)
            .offset(x: surface.minX, y: surface.minY)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.list.filter.panel")
    }
}

/// The toolbar capsule's content, drawn as the toolbar pill draws it: the filter control's face in
/// its cell, then the loupe while search is closed.
private struct ChatListFilterMorphCapsuleFace: View {
    let selection: ChatListFilter
    let showsSearch: Bool

    var body: some View {
        HStack(spacing: ChatListFilterMorphMetrics.glyphSpacing) {
            ChatListFilterLabel(filter: selection)
                .frame(minWidth: ChatListFilterMorphMetrics.glyphCell)
            if showsSearch {
                Image(systemName: "magnifyingglass")
                    .frame(width: ChatListFilterMorphMetrics.glyphCell, height: ChatListFilterMorphMetrics.glyphCell)
            }
        }
        .imageScale(.large)
        .fontWeight(.regular)
        .symbolRenderingMode(.monochrome)
        .foregroundStyle(.primary)
        .padding(.horizontal, 4)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// New Chat's glyph, as the toolbar draws it, while its glass fades out.
private struct ChatListFilterMorphNewChatStandIn: View {
    var body: some View {
        Image(systemName: "plus.bubble")
            .imageScale(.large)
            .fontWeight(.regular)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }
}

/// The menu's rows: Chats, Unread and Invites narrow the main list; Archived and Left Chats are
/// buckets of their own, so a separator keeps the two kinds apart.
private struct ChatListFilterMorphRows: View {
    let selection: ChatListFilter
    let highlighted: ChatListFilter?
    var onSelect: (ChatListFilter) -> Void = { _ in }
    /// Each row's frame in the rows' own space (origin at their top left), from which the presenter
    /// finds the row under the pointer.
    let onRowFrame: (ChatListFilter, CGRect) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ChatListFilter.allCases, id: \.self) { filter in
                ChatListFilterMorphRow(
                    filter: filter, isSelected: filter == selection, isHighlighted: filter == highlighted
                )
                .accessibilityAction { onSelect(filter) }
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(ChatListFilterMorphMetrics.coordinateSpace))
                } action: {
                    onRowFrame(filter, $0)
                }
                if filter == .invites {
                    Divider()
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                }
            }
        }
        .padding(ChatListFilterMorphMetrics.inset)
        .coordinateSpace(.named(ChatListFilterMorphMetrics.coordinateSpace))
    }
}

/// One filter: a checkmark column (the filter in use), the filter's monochrome symbol, its name, and
/// the profile switcher rows' quiet fill while the pointer or the arrow keys are on it.
private struct ChatListFilterMorphRow: View {
    @Environment(\.locale) private var locale
    let filter: ChatListFilter
    let isSelected: Bool
    let isHighlighted: Bool

    var body: some View {
        // Not a button: the window never becomes key, so the presenter takes the click and finds
        // the row from where it landed, as a menu does.
        HStack(spacing: 8) {
            // Kept in place but hidden on other rows, so every symbol and name shares a column.
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .opacity(isSelected ? 1 : 0)
                .accessibilityHidden(true)
            Image(systemName: filter.systemImage)
                .symbolRenderingMode(.monochrome)
                .frame(width: ChatListFilterMorphMetrics.symbolColumnWidth)
                .accessibilityHidden(true)
            Text(filter.title(locale: locale))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.body)
        .foregroundStyle(.primary)
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            if isHighlighted {
                RoundedRectangle(
                    cornerRadius: ChatListFilterMorphMetrics.menuCornerRadius - ChatListFilterMorphMetrics.inset,
                    style: .continuous
                )
                // A wash of the text colour rather than the switcher's opaque grey: this glass is
                // grey itself (its window is never key) and would swallow that grey. Same contrast
                // as the switcher's hover on its lighter glass, in light and dark.
                .fill(Color.primary.opacity(0.15))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(filter.title(locale: locale))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview("Filter menu rows") {
    ChatListFilterMorphRows(selection: .unread, highlighted: .invites, onRowFrame: { _, _ in })
        .fixedSize()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .padding()
}

#Preview("Capsule face") {
    ChatListFilterMorphCapsuleFace(selection: .active, showsSearch: true)
        .frame(height: 36)
        .background(.regularMaterial, in: Capsule())
        .padding()
}
