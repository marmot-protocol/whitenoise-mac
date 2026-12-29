// coverage:ignore-file
#if DEBUG
    import AppKit
    import Darwin
    import SwiftUI

    enum DebugDesignFiles {
        // Debug Screens itself counts as a test for the app's storage, but owns its separate notes.
        static var root: URL? {
            let environment = ProcessInfo.processInfo.environment
            guard AppLaunchConfiguration.isDebugScreens, !AppLaunchConfiguration.current.isUnitTestHost,
                NSClassFromString("XCTestCase") == nil, environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1",
                DebugScreensLauncher.isAvailable
            else { return nil }
            return location
        }

        static var location: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Application Support/White Noise Debug Notes", directoryHint: .isDirectory)
        }
    }

    nonisolated struct DebugBuild: Codable, Equatable, Sendable {
        let id: String
        let branch: String
        let inputs: [String: String]
        let builtAt: Double
        let app: String
        let areas: [String]
        let screens: [String]
        let shared: Bool

        static func read(_ bundle: Bundle) -> Self? {
            guard let stamp = bundle.object(forInfoDictionaryKey: "WNDebugVersion") as? String else { return nil }
            return try? JSONDecoder().decode(Self.self, from: Data(stamp.utf8))
        }

        static func title(_ branch: String) -> String {
            switch branch {
            case "develop": "Current app"
            case "@all": "All current work"
            default: branch
            }
        }

        func matches(_ directory: URL) -> Bool {
            guard id.count == 32, id.allSatisfy(\.isHexDigit) else { return false }
            let url = directory.appending(path: "Versions/\(id)/Debug Screens.app")
            return url.path == app && url.resolvingSymlinksInPath().path == url.standardizedFileURL.path
        }
    }

    nonisolated struct DebugVersionList: Decodable, Sendable {
        nonisolated struct Item: Decodable, Identifiable, Sendable {
            let branch: String
            let inputs: [String: String]
            let dirty: Bool
            let error: String?
            let build: DebugBuild?
            var id: String { branch }
        }
        let schema: Int
        let versions: [Item]
        let merged: [String]
        let included: [String]?
    }

    nonisolated struct DebugBuildError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @Observable
    final class DebugVersions {
        let current: DebugBuild?
        private(set) var list: DebugVersionList?
        private(set) var building: String?
        private(set) var switching = false
        var notice: String?
        var unavailable: String?
        @ObservationIgnored private var loading = false
        private let catalogRoot: URL?

        init(current: DebugBuild? = DebugBuild.read(.main), catalogRoot: URL? = DebugDesignFiles.root) {
            self.current = current
            self.catalogRoot = catalogRoot
        }

        var entry: DebugVersionList.Item? { list?.versions.first { $0.branch == current?.branch } }
        var newer: DebugBuild? {
            // Dev can be built later than a cached mix that also includes promoted states.
            guard let entry, let latest = entry.build, let current, latest.id != current.id,
                latest.builtAt > current.builtAt || (latest.inputs == entry.inputs && latest.inputs != current.inputs)
            else { return nil }
            return latest
        }

        var changed: Set<String>? {
            guard let current, current.branch != "develop" else { return nil }
            let areas = DebugParts.all.filter { current.areas.contains($0.title) }
            return Set(areas.flatMap(\.sections).flatMap(\.screens).map(\.name) + current.screens)
        }

        /// A review belongs to one cached version, even when a branch is rebuilt under the same name.
        func verifiedChanges(in names: Set<String>) -> Set<String>? {
            struct Review: Decodable {
                let inputs: [String: String]
                let screens: Set<String>
            }
            guard let current, current.branch != "develop", let catalogRoot, current.matches(catalogRoot),
                let data = try? Data(contentsOf: catalogRoot.appending(path: "Versions/\(current.id)/changed.json")),
                let review = try? JSONDecoder().decode(Review.self, from: data),
                review.inputs == current.inputs, !review.screens.isEmpty, review.screens.isSubset(of: names)
            else { return nil }
            return review.screens
        }

        @ObservationIgnored private var fixes = Set<String>()

        func refresh(fixes: Set<String>? = nil, initial: Bool = false) async {
            if let fixes { self.fixes = fixes }
            guard !loading, building == nil, let root = catalogRoot else { return }
            loading = true
            defer { loading = false }
            do {
                var arguments = ["list"]
                if let current, !self.fixes.isEmpty {
                    let inputs = current.inputs.filter {
                        !["@fixtures", "debug-view-comments", "ui-debug-views"].contains($0.key)
                    }
                    arguments += [
                        "--inside", inputs.values.sorted().joined(separator: ","),
                        "--fixes", self.fixes.sorted().joined(separator: ","),
                    ]
                }
                // A slow Git query must not hold the first state offscreen indefinitely.
                let data = try await Self.run(root, arguments, deadline: .now() + .seconds(initial ? 4 : 60))
                let result = try JSONDecoder().decode(DebugVersionList.self, from: data)
                guard result.schema == 1 else { throw DebugBuildError(message: "Update the version tools.") }
                if !switching { list = result }
                unavailable = nil
            } catch { unavailable = error.localizedDescription }
        }

        func build(_ branch: String) {
            guard building == nil, !switching, let root = DebugDesignFiles.root else { return }
            building = branch
            notice = nil
            Task {
                do {
                    _ = try await Self.run(root, ["build", branch])
                    if branch != current?.branch {
                        notice = "\(DebugBuild.title(branch)) is ready. Choose it in the menu."
                    }
                } catch { notice = error.localizedDescription }
                building = nil
                await refresh()
            }
        }

        func open(
            _ build: DebugBuild, state: String?, appearance: AppearancePreference, language: AppLanguage,
            board: DebugReviewBoard?
        ) {
            guard !switching, building == nil, let root = DebugDesignFiles.root else { return }
            guard board?.confirmLeavingReplies() != false else { return }
            switching = true
            notice = nil
            Task {
                do {
                    try await DebugHandoff.open(
                        build, in: root, state: state, appearance: appearance, language: language, board: board)
                    // The new version has opened. Failed handoffs leave the drafts intact.
                    board?.replyDrafts.removeAll()
                    DebugHandoff.quitPicker()
                } catch {
                    notice = error.localizedDescription
                    switching = false
                }
            }
        }

        nonisolated private static func run(
            _ root: URL, _ arguments: [String], deadline: DispatchTime = .distantFuture
        ) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try invoke(root, arguments, deadline: deadline) })
                }
            }
        }

        nonisolated private static func invoke(_ root: URL, _ arguments: [String], deadline: DispatchTime) throws
            -> Data
        {
            let script = root.appending(path: "bin/versions.py")
            guard FileManager.default.fileExists(atPath: script.path) else {
                throw DebugBuildError(message: "Install the Debug Screens version tools.")
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [script.path] + arguments
            // A stalled descendant can hold a pipe open even after the launcher exits.
            let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try Data().write(to: output, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: output) }
            let catalog = try FileHandle(forWritingTo: output)
            defer { try? catalog.close() }
            process.standardOutput = catalog
            let errors = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try Data().write(to: errors, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: errors) }
            let log = try FileHandle(forWritingTo: errors)
            defer { try? log.close() }
            process.standardError = log
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            try process.run()
            guard finished.wait(timeout: deadline) == .success else {
                // Stop the read-only lookup and its Git subprocess together. Never target
                // our own process group if the launcher didn't create a private one.
                let pid = process.processIdentifier
                if pid > 1, process.isRunning {
                    kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
                }
                throw DebugBuildError(message: "Checking versions took too long. Trying again soon.")
            }
            guard process.terminationStatus == 0 else {
                let detail = try String(contentsOf: errors, encoding: .utf8)
                throw DebugBuildError(
                    message: detail.isEmpty ? "Couldn’t load this version." : String(detail.suffix(1200)))
            }
            return try Data(contentsOf: output)
        }
    }

    struct DebugVersionHeader: View {
        let versions: DebugVersions
        let state: String?
        let appearance: AppearancePreference
        let locked: Bool
        var board: DebugReviewBoard?
        var language: AppLanguage = .system

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Menu {
                        ForEach(versions.list?.versions ?? []) { item in
                            let title = DebugBuild.title(item.branch)
                            let selected = item.branch == versions.current?.branch
                            if selected || item.build != nil {
                                Toggle(
                                    isOn: Binding(
                                        get: { selected },
                                        set: { chosen in
                                            guard chosen, let build = item.build else { return }
                                            versions.open(
                                                build, state: state, appearance: appearance, language: language,
                                                board: board)
                                        })
                                ) {
                                    let stale = !selected && item.build?.inputs != item.inputs
                                    Text(verbatim: stale ? "\(title) (older build)" : title)
                                }
                                .disabled(versions.building != nil)
                            }
                            if let error = item.error {
                                Button {
                                    versions.notice = error
                                } label: {
                                    Text(verbatim: "Can’t build \(title)…")
                                }
                            } else if item.build == nil || item.build?.inputs != item.inputs {
                                Button {
                                    versions.build(item.branch)
                                } label: {
                                    Text(verbatim: "Build \(title)")
                                }
                                .disabled(versions.building != nil)
                            }
                        }
                        Divider()
                        Button {
                            versions.build("develop")
                        } label: {
                            Text(verbatim: "Update Current App")
                        }
                        .disabled(versions.building != nil)
                    } label: {
                        Text(verbatim: versions.current.map { DebugBuild.title($0.branch) } ?? "Local build")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .disabled(locked || versions.switching || versions.list == nil)
                    .help(versions.current?.branch ?? "Local build")
                    if let current = versions.current {
                        Text(
                            Date(timeIntervalSince1970: current.builtAt),
                            format: .dateTime.month().day().hour().minute()
                        )
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    }
                }
                if let branch = versions.building {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(verbatim: "Building \(DebugBuild.title(branch))…")
                    }
                } else if versions.switching {
                    Text(verbatim: "Opening…")
                } else if let newer = versions.newer {
                    HStack {
                        Text(verbatim: "New version ready")
                        Spacer()
                        Button {
                            versions.open(newer, state: state, appearance: appearance, language: language, board: board)
                        } label: {
                            Text(verbatim: "Reload")
                        }
                        .disabled(locked)
                    }
                }
                if let item = versions.entry, let current = versions.current, item.error == nil,
                    versions.newer?.inputs != item.inputs, item.inputs != current.inputs
                {
                    if item.branch == "@all" || item.inputs[item.branch] != current.inputs[item.branch] {
                        Text(verbatim: "This branch has newer changes")
                    } else {
                        Text(verbatim: "The app or Debug Screens has changed")
                    }
                }
                if versions.entry?.dirty == true {
                    Text(verbatim: "Uncommitted changes aren’t in this build.").foregroundStyle(.secondary)
                }
                if let message = versions.notice ?? versions.unavailable {
                    HStack(alignment: .top) {
                        Text(verbatim: message).lineLimit(3).help(message).textSelection(.enabled)
                        if versions.notice != nil {
                            Button {
                                versions.notice = nil
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.plain).help("Dismiss")
                        }
                    }
                }
            }
            .font(.callout)
            .controlSize(.small)
        }
    }

    #Preview {
        DebugVersionHeader(versions: DebugVersions(current: nil), state: nil, appearance: .system, locked: false)
            .padding().frame(width: 340)
    }
#endif
