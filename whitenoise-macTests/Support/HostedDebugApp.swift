//
//  HostedDebugApp.swift
//

import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// A debug app's two windows, offscreen.
@MainActor
final class HostedDebugApp {
    static let cardSize = NSSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)

    let app: DebugApp
    let main: NSWindow
    private(set) var settings: NSWindow?
    private(set) var settingsHasAppeared = false
    private var hasAppeared = false
    private var lastFrame = NSRect.null
    private var steadyLooks = 0

    init(_ app: DebugApp, size: NSSize = NSSize(width: 1_180, height: 780)) {
        self.app = app
        main = Self.makeWindow(size: size)
        app.window = main
        show(DebugAppContent(app: app), in: main) { [weak self] in self?.hasAppeared = true }
    }

    /// The app is on screen and its window has stopped changing. It takes the card's size, or gets the
    /// chats' back, over a few layout passes. For `settle(until:)`, which looks again and again.
    var hasSettled: Bool {
        steadyLooks = hasAppeared && main.frame == lastFrame ? steadyLooks + 1 : 0
        lastFrame = main.frame
        return steadyLooks >= 6
    }

    func openSettings(at page: SettingsPage) {
        // Instead of the test host's own Settings window.
        app.settings.installPresentationActions(showSettings: { [weak self] in self?.showSettings() }, showMain: {})
        app.settings.open(at: page)
    }

    private func showSettings() {
        guard settings == nil else { return }
        let window = Self.makeWindow(size: MessagesLayout.settingsWindowSize)
        settings = window
        app.settingsWindow = window
        show(
            SettingsWindowView(coordinator: app.settings, workspace: app.workspace, session: app.session), in: window
        ) { [weak self] in self?.settingsHasAppeared = true }
    }

    func close() {
        app.finish()
        for window in [settings, main].compactMap(\.self) {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
    }

    /// Looks for at least fifteen seconds, and longer while the other suites keep the main actor busy: what
    /// is waited for needs its turns there as well.
    func settle(until predicate: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            main.contentView?.layoutSubtreeIfNeeded()
            settings?.contentView?.layoutSubtreeIfNeeded()
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return predicate()
    }

    private static func makeWindow(size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // See `HostedViewWindow`: an animated offscreen window never finishes.
        window.animationBehavior = .none
        return window
    }

    private func show(_ view: some View, in window: NSWindow, onAppear: @escaping () -> Void) {
        // The app names its main and Settings windows as they are put on screen, which happens before this
        // returns. Other tests rely on theirs.
        let identities = (ConversationWindowIdentity.window, SettingsWindowIdentity.window)
        defer { (ConversationWindowIdentity.window, SettingsWindowIdentity.window) = identities }
        let host = NSHostingView(
            rootView: view.onAppear(perform: onAppear).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
    }
}

extension HostedDebugApp {
    /// Opens every state of these sections and checks that the app gets there, as each one says. All of
    /// a part's sections when none are named.
    static func openEveryState(of part: DebugPart, in sections: [String]? = nil) async {
        let found = part.sections.filter { sections?.contains($0.title) ?? true }
        if let sections { #expect(found.map(\.title).sorted() == sections.sorted()) }
        var waiting = found.flatMap(\.screens)[...]
        await withTaskGroup(of: Void.self) { group in
            func openNext() {
                guard let screen = waiting.popFirst() else { return }
                guard let check = screen.check else {
                    Issue.record("\(screen.name) doesn’t say when it is reached")
                    return openNext()
                }
                group.addTask { @MainActor in await open(screen, checking: check) }
            }
            for _ in 0..<6 { openNext() }
            while await group.next() != nil { openNext() }
        }
    }

    static func open(_ screen: DebugScreen, checking check: DebugCheck) async {
        let app = DebugApp(screen.scenario)
        await app.open()
        let window = HostedDebugApp(app)
        defer { window.close() }
        guard await window.settle(until: { window.hasSettled }) else {
            Issue.record("\(screen.name) never appeared")
            return
        }
        if let page = screen.scenario.settingsPage { window.openSettings(at: page) }
        app.begin()
        var isInPlace = false
        var isReached = false
        // Both at once, and for a while: a state the app only passes through isn't one to look at.
        var steadyLooks = 0
        let stays = await window.settle {
            isInPlace = window.shows(in: check.place)
            isReached = check.isReached(app)
            steadyLooks = isInPlace && isReached ? steadyLooks + 1 : 0
            return steadyLooks >= 10
        }
        #expect(stays, "\(screen.name): shown as \(check.place): \(isInPlace), app in that state: \(isReached)")
    }

    private func shows(in place: DebugPlace) -> Bool {
        let isCard = main.frame.size == Self.cardSize
        let showsSheet = main.attachedSheet != nil
        let showsSettings = !isCard && !showsSheet && app.settings.isPresented && settingsHasAppeared
        return switch place {
        case .card: isCard && !showsSheet
        case .cardWithAlert: isCard && showsSheet
        case .window: !isCard && !showsSheet
        case .sheet: !isCard && showsSheet
        case .settings: showsSettings && settings?.attachedSheet == nil
        case .settingsSheet: showsSettings && settings?.attachedSheet != nil
        }
    }
}
