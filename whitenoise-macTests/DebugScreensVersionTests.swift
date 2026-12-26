import Foundation
import Testing

@testable import whitenoise_mac

@MainActor
struct DebugScreensVersionTests {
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
