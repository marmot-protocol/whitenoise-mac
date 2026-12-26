import AppKit
import Testing

@testable import whitenoise_mac

/// Opt in only. WindowServer has to draw these fixtures on a real display to check the glass.
@MainActor @Suite(.serialized)
struct DebugScreensCaptureTests {
    nonisolated private static let folder = ProcessInfo.processInfo.environment["DEBUG_CAPTURE_PROOF"]

    @Test(.enabled(if: folder != nil))
    func captureFixtureWindows() async throws {
        let destination = URL(fileURLWithPath: try #require(Self.folder))
        print("Screen capture access before proof: \(CGPreflightScreenCaptureAccess())")
        let sections = DebugParts.all.flatMap(\.sections)
        var names = [
            "Sign In: wrong key", "Welcome: adding another profile", "Link This Mac: offer",
            "Profile Settings: find a photo", "Media and Files: all chats",
        ]
        if #available(macOS 26, *) { names.append("Chat List Filters: panel open") }
        for name in names {
            do {
                let screen = try #require(sections.flatMap(\.screens).first { $0.name == name })
                let app = DebugApp(screen.scenario)
                await app.open()
                let host = HostedDebugApp(app)
                defer { host.close() }
                host.main.center()
                try #require(await host.settle { host.hasSettled })
                if let page = screen.scenario.settingsPage {
                    host.openSettings(at: page)
                    host.settings?.center()
                }
                host.begin()
                let check = DebugReadiness.check(for: screen, in: String(name.prefix { $0 != ":" }))
                try #require(await host.settle { check.isReached(app) && host.shows(in: check.place) })
                let root = host.mediaLibrary ?? host.settings ?? host.main
                if root === host.mediaLibrary { root.center() }
                try await Task.sleep(for: .milliseconds(700))
                print("Capturing \(name)", DebugWindowPicture.layers(of: root).map { ($0.className, $0.frame) })
                let picture = try await DebugWindowPicture.capture(root)
                if let sheet = root.attachedSheet { #expect(picture.windows[sheet.windowNumber] == sheet.frame) }
                let bitmap = try #require(NSBitmapImageRep(data: picture.png))
                #expect(bitmap.pixelsWide >= Int(root.frame.width * root.backingScaleFactor))
                try picture.png.write(to: destination.appendingPathComponent(name + ".png"))
            } catch {
                Issue.record("Capture failed for \(name): \(error)")
            }
        }
    }
}
