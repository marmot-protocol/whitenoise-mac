//
//  DebugScreensPictures.swift
//

import AppKit
import Testing

@testable import whitenoise_mac

/// Not a check: draws every state of Debug Screens to a file, to look through many at once. It runs only
/// when asked, with a folder to put the pictures in and, for a few parts or sections only, their titles:
///
///     TEST_RUNNER_DEBUG_SCREENS_PICTURES=/some/folder TEST_RUNNER_DEBUG_SCREENS_SECTIONS="Photos,Polls" \\
///         just test-only DebugScreensPictures
///
/// `TEST_RUNNER_DEBUG_SCREENS_SIZE="1180x2400"` draws a taller window, for long chats.
///
/// Glass is white here, because the real thing needs a window on screen.
@MainActor
@Suite(.serialized)
struct DebugScreensPictures {
    nonisolated private static let folder = ProcessInfo.processInfo.environment["DEBUG_SCREENS_PICTURES"]

    @Test(.enabled(if: folder != nil), .timeLimit(.minutes(30)))
    func drawEveryState() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wanted = ProcessInfo.processInfo.environment["DEBUG_SCREENS_SECTIONS"]?.split(separator: ",").map(
            String.init)
        var waiting = DebugParts.all.flatMap { part in
            part.sections.filter { section in
                wanted.map { $0.contains(part.title) || $0.contains(section.title) } ?? true
            }
        }
        .flatMap(\.screens)[...]
        // People's pictures come through one loader for the whole app.
        ProfileImageLoader.shared.install(runtime: DebugFixtures.makeRuntime(), accountRef: "pictures")
        defer { ProfileImageLoader.shared.install(runtime: nil, accountRef: nil) }
        await withTaskGroup(of: Void.self) { group in
            func drawNext() {
                guard let screen = waiting.popFirst() else { return }
                group.addTask { @MainActor in await draw(screen, in: folder) }
            }
            for _ in 0..<6 { drawNext() }
            while await group.next() != nil { drawNext() }
        }
    }

    private func draw(_ screen: DebugScreen, in folder: URL) async {
        let app = DebugApp(screen.scenario)
        await app.open()
        let size = ProcessInfo.processInfo.environment["DEBUG_SCREENS_SIZE"]?.split(separator: "x").compactMap {
            Int($0)
        }
        let window =
            size?.count == 2
            ? HostedDebugApp(app, size: NSSize(width: size![0], height: size![1])) : HostedDebugApp(app)
        defer { window.close() }
        guard await window.settle(until: { window.hasSettled }) else {
            Issue.record("\(screen.name) never appeared")
            return
        }
        if let page = screen.scenario.settingsPage { window.openSettings(at: page) }
        app.begin()
        if let check = screen.check,
            await !window.settle(until: { check.isReached(app) && window.shows(in: check.place) })
        {
            Issue.record("\(screen.name) was drawn before it was reached")
        }
        // Its pictures and files, and whatever still moves.
        try? await Task.sleep(for: .seconds(2.5))
        let name = screen.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: " -")
        // Settings is a window of its own, and then it is the one to look at.
        guard let picture = Self.picture(of: window.settings ?? window.main) else { return }
        try? picture.write(to: folder.appendingPathComponent(name + ".png"))
    }

    /// A window with the sheets and popovers over it, each in its place.
    private static func picture(of window: NSWindow) -> Data? {
        var windows = [window]
        var next = 0
        while next < windows.count {
            // AppKit lays an empty glass window over an alert, which would cover it.
            let children = (windows[next].childWindows ?? []).filter { !$0.className.contains("GlassEffect") }
            let sheet = [windows[next].attachedSheet].compactMap(\.self)
            windows += (children + sheet).filter { !windows.contains($0) }
            next += 1
        }
        let frames = windows.map { $0.convertToScreen($0.contentView?.frame ?? .zero) }
        let area = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
        guard
            let picture = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(area.width), pixelsHigh: Int(area.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: picture)?.cgContext
        else { return nil }
        for (window, frame) in zip(windows, frames) {
            context.saveGState()
            context.translateBy(x: frame.minX - area.minX, y: frame.minY - area.minY)
            let bounds = CGRect(origin: .zero, size: frame.size)
            if window !== windows[0] {
                context.setFillColor(.black.copy(alpha: 0.2)!)
                context.fill(bounds.insetBy(dx: -1, dy: -1))
            }
            context.setFillColor(.white)
            context.fill(bounds)
            context.clip(to: bounds)
            draw(window, in: context)
            context.restoreGState()
        }
        return picture.representation(using: .png, properties: [:])
    }

    private static func draw(_ window: NSWindow, in context: CGContext) {
        guard let view = window.contentView, let layer = view.layer else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        if view.isFlipped {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        // Glass draws as nothing outside a screen. What lies on a button or a menu of glass still can, over
        // white. The sidebar and popovers are glass behind their content, which would cover it.
        func isSmall(_ layer: CALayer) -> Bool {
            layer.bounds.width * layer.bounds.height < view.bounds.width * view.bounds.height / 5
        }
        var hidden: [CALayer] = []
        var backed: [CALayer] = []
        func prepare(_ layer: CALayer) {
            let kind = NSStringFromClass(type(of: layer))
            let inside = layer.sublayers ?? []
            if kind == "SwiftUI.SDFLayer", !inside.isEmpty, isSmall(layer) {
                if layer.backgroundColor == nil { backed.append(layer) }
            } else if kind.contains("Backdrop") || kind.contains("SDF") {
                if !layer.isHidden { hidden.append(layer) }
                return
            }
            inside.forEach(prepare)
        }
        prepare(layer)
        for layer in hidden { layer.isHidden = true }
        for layer in backed { layer.backgroundColor = .init(gray: 1, alpha: 0.94) }
        layer.render(in: context)
        for layer in hidden { layer.isHidden = false }
        for layer in backed { layer.backgroundColor = nil }
    }
}
