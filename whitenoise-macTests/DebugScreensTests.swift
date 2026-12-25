import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Opens every state of Debug Screens in the app's own main window and checks that it is where people
/// see it: the onboarding card as the window, a sheet over the chats, a page in Settings. A change to
/// the app's launch or window wiring that Debug Screens hasn't followed shows up here.
@Suite(.serialized) @MainActor struct DebugScreensTests {
    /// Where a state shows.
    private enum Place {
        /// The window is the onboarding card.
        case card
        /// The card, with an alert on it.
        case cardWithAlert
        /// The app's main window, with nothing over it.
        case window
        /// A sheet or an alert over the main window.
        case sheet
        /// The Settings window.
        case settings
    }

    private static let cards = [
        "Welcome", "Sign In", "Remote Signer", "Create Profile", "Setup", "Setup Profile", "Setup Relays",
        "Setup Message Inbox", "Setup Secure Messaging", "Setup Devices", "Setup Follows", "Setup Recovery",
    ]
    private static let linkingSheets = ["Linking Flow", "Link This Mac", "Approve a Device", "Link Warnings"]

    private static func place(of screen: DebugScreen, in section: String) -> Place {
        switch screen.name {
        case "Welcome: adding another profile", "Setup: loading", "Group Changes: chat may be out of date",
            "Group Changes: chat may be out of date, inviting", "Group Changes: last change not delivered":
            .sheet
        case "Sign In: this Mac was removed", "Remote Signer: this Mac was removed":
            .cardWithAlert
        default:
            switch section {
            case "Onboarding Flow": .card
            case "Unlink and Sign Out": .cardWithAlert
            case "Devices Settings", "Quarantined Groups": .settings
            case _ where cards.contains(section): .card
            case _ where linkingSheets.contains(section): .sheet
            default: .window
            }
        }
    }

    /// Screenshots and issues call a state by its name.
    @Test func everyStateHasItsOwnName() {
        let names = DebugParts.all.flatMap(\.sections).flatMap(\.screens).map(\.name)
        #expect(Set(names).count == names.count)
    }

    @Test func signingInOpensOnTheCard() async {
        await openEveryState(of: ["Onboarding Flow", "Launch", "Welcome", "Sign In", "Remote Signer"])
    }

    @Test func creatingAProfileAndSetupOpenOnTheCard() async {
        await openEveryState(of: ["Create Profile", "Setup", "Setup Profile", "Setup Relays"])
    }

    @Test func laterSetupStepsOpenOnTheCard() async {
        await openEveryState(of: [
            "Setup Message Inbox", "Setup Secure Messaging", "Setup Devices", "Setup Follows", "Setup Recovery",
        ])
    }

    @Test func recoveryShowsInTheAppAndItsSettings() async {
        await openEveryState(of: [
            "Missing History", "Catching Up", "Broken Chat", "Chat Recovery", "Group Changes", "Quarantined Groups",
        ])
    }

    @Test func linkingSheetsOpenOverTheChats() async {
        await openEveryState(of: Self.linkingSheets)
    }

    @Test func linkingNoticesShowInTheAppAndItsSettings() async {
        await openEveryState(of: [
            "Devices Settings", "Sidebar Notices", "Chats After Linking", "Linked Devices in Chat Info",
            "Unlink and Sign Out",
        ])
    }

    /// Several at a time: most of each is waiting for the app to settle.
    private func openEveryState(of sections: [String]) async {
        let found = DebugParts.all.flatMap(\.sections).filter { sections.contains($0.title) }
        #expect(found.map(\.title) == sections)
        var waiting = found.flatMap { section in
            section.screens.map { ($0, Self.place(of: $0, in: section.title)) }
        }[...]
        await withTaskGroup(of: Void.self) { group in
            func openNext() {
                guard let (screen, place) = waiting.popFirst() else { return }
                group.addTask { @MainActor in await open(screen, at: place) }
            }
            for _ in 0..<6 { openNext() }
            while await group.next() != nil { openNext() }
        }
    }

    private func open(_ screen: DebugScreen, at place: Place) async {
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
        let isInPlace = await window.settle {
            let isCard = window.main.frame.size == HostedDebugApp.cardSize
            let showsSheet = window.main.attachedSheet != nil
            return switch place {
            case .card: isCard && !showsSheet
            case .cardWithAlert: isCard && showsSheet
            case .window: !isCard && !showsSheet
            case .sheet: !isCard && showsSheet
            case .settings: !isCard && !showsSheet && app.settings.isPresented && window.settingsHasAppeared
            }
        }
        #expect(isInPlace, "\(screen.name) isn’t shown as \(place)")
    }
}

/// A debug app's two windows, offscreen.
@MainActor
private final class HostedDebugApp {
    static let cardSize = NSSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)

    let app: DebugApp
    let main: NSWindow
    private(set) var settings: NSWindow?
    private(set) var settingsHasAppeared = false
    private var hasAppeared = false
    private var lastFrame = NSRect.null
    private var steadyLooks = 0

    init(_ app: DebugApp) {
        self.app = app
        main = Self.makeWindow(size: NSSize(width: 1_180, height: 780))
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
        // Instead of White Noise Dev's own Settings window.
        app.settings.installPresentationActions(showSettings: { [weak self] in self?.showSettings() }, showMain: {})
        app.settings.open(at: page)
    }

    private func showSettings() {
        guard settings == nil else { return }
        let window = Self.makeWindow(size: MessagesLayout.settingsWindowSize)
        settings = window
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

    func settle(until predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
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
        let identities = (ConversationWindowIdentity.window, SettingsWindowIdentity.window)
        let host = NSHostingView(
            rootView: view.task {
                // The app names its two windows as it opens them; other tests rely on theirs.
                (ConversationWindowIdentity.window, SettingsWindowIdentity.window) = identities
                onAppear()
            }
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
    }
}
