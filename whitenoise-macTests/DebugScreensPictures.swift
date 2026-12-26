//
//  DebugScreensPictures.swift
//

import AppKit
import Testing

@testable import whitenoise_mac

/// Not a check: draws every state of Debug Screens to a file, to look through many at once. It runs only
/// when asked, with a folder to put the pictures in and, for a few sections only, their titles:
///
///     TEST_RUNNER_DEBUG_SCREENS_PICTURES=/some/folder TEST_RUNNER_DEBUG_SCREENS_SECTIONS="Photos,Polls" \\
///         just test-only DebugScreensPictures
///
/// `TEST_RUNNER_DEBUG_SCREENS_SIZE="1180x2400"` draws a taller window, for long chats.
///
/// Glass draws as nothing, because it needs a window on screen.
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
        var waiting = DebugParts.all.flatMap(\.sections).filter { wanted?.contains($0.title) ?? true }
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
        // Whatever the state does next, and its pictures and files.
        try? await Task.sleep(for: .seconds(2.5))
        let name = screen.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: " -")
        for (suffix, shown) in [
            ("", window.main), (" (sheet)", window.main.attachedSheet), (" (settings)", window.settings),
            (" (settings sheet)", window.settings?.attachedSheet), (" (popover)", window.main.childWindows?.last),
        ] {
            guard let picture = shown.flatMap(Self.picture) else { continue }
            try? picture.write(to: folder.appendingPathComponent(name + suffix + ".png"))
        }
    }

    private static func picture(of window: NSWindow) -> Data? {
        guard let view = window.contentView, let layer = view.layer else { return nil }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard
            let picture = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width), pixelsHigh: Int(view.bounds.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: picture)?.cgContext
        else { return nil }
        context.setFillColor(.white)
        context.fill(view.bounds)
        if view.isFlipped {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        func glass(in layer: CALayer) -> [CALayer] {
            let kind = NSStringFromClass(type(of: layer))
            if kind.contains("Backdrop") || kind.contains("SDF") { return [layer] }
            return (layer.sublayers ?? []).flatMap(glass)
        }
        let hidden = glass(in: layer).filter { !$0.isHidden }
        for layer in hidden { layer.isHidden = true }
        layer.render(in: context)
        for layer in hidden { layer.isHidden = false }
        return picture.representation(using: .png, properties: [:])
    }
}
