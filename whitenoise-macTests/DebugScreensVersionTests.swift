import Darwin
import Foundation
import Testing

@testable import whitenoise_mac

@MainActor
struct DebugScreensVersionTests {
    @Test func stalledVersionLookupKeepsLastAnswerAndAllowsAnotherRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bin = root.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = bin.appending(path: "versions.py")
        let reply = #"print('{"schema":1,"versions":[],"merged":[],"included":["first"]}')"#
        try reply.write(to: script, atomically: true, encoding: .utf8)
        let versions = DebugVersions(current: nil, catalogRoot: root)
        await versions.refresh()
        try #require(versions.list?.included == ["first"])

        // Simulate a Git child that holds stdout open while the version tool waits for it.
        let stalled = """
            from pathlib import Path
            import subprocess
            child = subprocess.Popen(["/bin/sleep", "15"])
            Path(__file__).with_name("child").write_text(str(child.pid))
            child.wait()
            """
        try stalled.write(to: script, atomically: true, encoding: .utf8)
        let start = ContinuousClock.now
        await versions.refresh(initial: true)
        #expect(start.duration(to: ContinuousClock.now) < .seconds(10))
        #expect(versions.list?.included == ["first"])
        #expect(versions.unavailable != nil)
        let child = try String(contentsOf: bin.appending(path: "child"), encoding: .utf8)
        let pid = try #require(pid_t(child))
        for _ in 0..<50 where kill(pid, 0) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(kill(pid, 0) != 0)

        try reply.replacingOccurrences(of: "first", with: "next").write(to: script, atomically: true, encoding: .utf8)
        await versions.refresh()
        #expect(versions.unavailable == nil)
        #expect(versions.list?.included == ["next"])
    }

    @Test func aCachedBuildMustStayInsideItsOwnFolder() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let folder = root.appending(path: "Versions/\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = folder.appending(path: "Debug Screens.app")
        func version(_ path: String) -> DebugBuild {
            DebugBuild(
                id: id, branch: "layout", inputs: ["layout": "abc"], builtAt: 0, app: path,
                areas: ["Onboarding"], screens: ["Privacy Settings: loading"], shared: false)
        }
        #expect(version(expected.path).matches(root))
        #expect(!version("/Applications/White Noise Dev.app").matches(root))
        try FileManager.default.createSymbolicLink(at: expected, withDestinationURL: root)
        #expect(!version(expected.path).matches(root))
    }

    @Test func branchFilterUsesOnlyVerifiedStatesForTheMatchingBuild() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let folder = root.appending(path: "Versions/\(id)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = folder.appending(path: "Debug Screens.app")
        let build = DebugBuild(
            id: id, branch: "layout", inputs: ["layout": "abc", "develop": "base"], builtAt: 0, app: app.path,
            areas: ["Onboarding"], screens: [], shared: true)
        let versions = DebugVersions(current: build, catalogRoot: root)
        let browser = DebugBrowser()
        let url = folder.appending(path: "changed.json")
        func configure(_ contents: String) throws {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            browser.configureChanges(from: versions)
        }
        try configure(#"{"inputs":{"layout":"abc","develop":"base"},"screens":["Sign In: wrong key"]}"#)
        browser.changedOnly = true
        #expect(browser.ordered == ["Sign In: wrong key"])
        #expect(browser.verifiedChanges == ["Sign In: wrong key"])
        for invalid in [
            #"{"inputs":{"layout":"abc","develop":"old"},"screens":["Sign In: wrong key"]}"#,
            #"{"inputs":{"layout":"abc","develop":"base"},"screens":["Sign In: wrong key","Unknown"]}"#,
            #"{"inputs":{"layout":"abc","develop":"base"},"screens":[]}"#,
            "{",
        ] {
            try configure(invalid)
            #expect(browser.verifiedChanges == nil)
            #expect(browser.ordered.contains("Sign In: empty"))
        }
    }

    @Test func branchFilterIncludesNamedStatesAndAffectedAreas() throws {
        let build = DebugBuild(
            id: "sample", branch: "layout", inputs: ["layout": "abc"], builtAt: 0, app: "",
            areas: ["Onboarding"], screens: ["Outside the area"], shared: true)
        let changed = try #require(DebugVersions(current: build).changed)
        #expect(changed.contains("Sign In: wrong key"))
        #expect(changed.contains("Outside the area"))
        #expect(!changed.contains("Media and Files: all chats"))
        #expect(DebugDesignFiles.root == nil)
    }
}
