// coverage:ignore-file
#if DEBUG
    import AppKit
    import Darwin

    /// Version switches always leave the original White Noise Dev and its windows alone.
    struct DebugHandoff: Codable {
        let token: UUID
        let version: String
        let state: String?
        let appearance: String
        let language: String?
        let opener: pid_t?
        let sender: pid_t
        let search: String?
        let filter: String?
        let areas: Set<String>?
        let reviews: Set<DebugBrowser.Review>?
        let comments: DebugBrowser.Comments?
        let changedOnly: Bool?
        let thisBranchOnly: Bool?

        private struct Receipt: Codable {
            let pid: pid_t
            let token: UUID
            let version: String
        }

        private static let prefix = "--design-switch="
        private static let mixID = "dev.ipf.whitenoise.mac.debugscreens"

        private func file(in root: URL, suffix: String) -> URL {
            root.appending(path: "\(token.uuidString).\(suffix)")
        }

        private static func active(in root: URL, opener: pid_t) -> URL {
            root.appending(path: "active-\(opener).json")
        }

        static func runningMix(for opener: pid_t) -> NSRunningApplication? {
            let root = DebugDesignFiles.location
            guard let data = try? Data(contentsOf: active(in: root, opener: opener)),
                let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                let app = NSRunningApplication(processIdentifier: receipt.pid), !app.isTerminated,
                app.bundleIdentifier == mixID, let url = app.bundleURL,
                url.lastPathComponent == "Debug Screens.app",
                url.deletingLastPathComponent().lastPathComponent == receipt.version
            else { return nil }
            return app
        }

        static func incoming() -> Self? {
            guard let root = DebugDesignFiles.root,
                let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }),
                let token = UUID(uuidString: String(argument.dropFirst(prefix.count))),
                let data = try? Data(contentsOf: root.appending(path: "\(token.uuidString).request")),
                let request = try? JSONDecoder().decode(Self.self, from: data),
                request.token == token, request.version == DebugBuild.read(.main)?.id,
                request.opener == DebugScreensLauncher.opener,
                NSRunningApplication(processIdentifier: request.sender)?.isTerminated == false
            else { return nil }
            return request
        }

        static func quitPicker() {
            guard DebugDesignFiles.root != nil else { return }
            Task {
                // AppKit may veto termination during the sheet dismissal animation.
                var dismissing = Set<ObjectIdentifier>()
                for _ in 0..<40 {
                    let parents = NSApp.windows.filter { $0.attachedSheet != nil }
                    if parents.isEmpty { break }
                    for window in parents {
                        guard let sheet = window.attachedSheet, sheet.attachedSheet == nil,
                            dismissing.insert(ObjectIdentifier(sheet)).inserted
                        else { continue }
                        window.endSheet(sheet)
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                NSApp.terminate(nil)
                // Only the outgoing or failed fixture process reaches here. It has no documents
                // or unsaved edits. A cancelled termination must not leave a second picker.
                try? await Task.sleep(for: .seconds(1))
                exit(EXIT_SUCCESS)
            }
        }

        func fail(_ message: String) {
            if let root = DebugDesignFiles.root {
                try? Data(message.utf8).write(to: file(in: root, suffix: "failure"), options: .atomic)
            }
            Self.quitPicker()
        }

        /// Called only once a fixture is on screen. A timed-out launch must not leave a second picker.
        func acknowledge() {
            guard let root = DebugDesignFiles.root else { return }
            do {
                guard Self.incoming()?.token == token else { throw CancellationError() }
                let receipt = Receipt(pid: getpid(), token: token, version: version)
                let data = try JSONEncoder().encode(receipt)
                let validated = root.appending(path: "Versions/\(version)/validated")
                try Data(version.utf8).write(to: validated, options: .atomic)
                if let opener { try data.write(to: Self.active(in: root, opener: opener), options: .atomic) }
                try data.write(to: file(in: root, suffix: "ready"), options: .atomic)
            } catch { fail("Couldn’t finish opening this version.") }
        }

        static func open(
            _ build: DebugBuild, in root: URL, state: String?, appearance: AppearancePreference, language: AppLanguage,
            board: DebugReviewBoard?
        )
            async throws
        {
            let url = URL(fileURLWithPath: build.app, isDirectory: true)
            guard build.matches(root) else { throw DebugBuildError(message: "Rebuild this version before opening it.") }
            // Keep versions.py from pruning the bundle between validation and launch.
            let lock = Darwin.open(
                url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard lock >= 0 else { throw DebugBuildError(message: "Rebuild this version before opening it.") }
            defer { Darwin.close(lock) }
            guard flock(lock, LOCK_SH | LOCK_NB) == 0 else {
                throw DebugBuildError(message: "This version is being cleaned up. Reload the list and try again.")
            }
            guard FileManager.default.fileExists(atPath: url.path),
                let bundle = Bundle(url: url), bundle.bundleIdentifier == mixID,
                DebugBuild.read(bundle) == build
            else { throw DebugBuildError(message: "Rebuild this version before opening it.") }
            let opener = DebugScreensLauncher.opener
            let request = Self(
                token: UUID(), version: build.id, state: state, appearance: appearance.rawValue,
                language: language.rawValue,
                opener: opener, sender: getpid(), search: board?.browser.search,
                filter: board?.browser.reviews == [.ready] ? "Ready to Check" : "All States",
                areas: board?.browser.selectedAreas, reviews: board?.browser.reviews, comments: board?.browser.comments,
                changedOnly: board?.browser.changedOnly, thisBranchOnly: board?.thisBranchOnly)
            let input = request.file(in: root, suffix: "request")
            let output = request.file(in: root, suffix: "ready")
            let failure = request.file(in: root, suffix: "failure")
            try JSONEncoder().encode(request).write(to: input, options: .withoutOverwriting)
            defer {
                try? FileManager.default.removeItem(at: input)
                try? FileManager.default.removeItem(at: output)
                try? FileManager.default.removeItem(at: failure)
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.addsToRecentItems = false
            configuration.arguments = [
                "-ApplePersistenceIgnoreState", "YES",
                DebugScreensLauncher.argument + (opener.map { "=\($0)" } ?? ""),
                prefix + request.token.uuidString,
            ]
            let existing = Set(
                NSRunningApplication.runningApplications(withBundleIdentifier: mixID).map(\.processIdentifier))
            let child = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            guard child.bundleIdentifier == mixID,
                child.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path,
                child.processIdentifier != getpid(), !existing.contains(child.processIdentifier)
            else { throw DebugBuildError(message: "Couldn’t open the selected version.") }
            for _ in 0..<300 {
                if child.isTerminated || FileManager.default.fileExists(atPath: failure.path) { break }
                if let data = try? Data(contentsOf: output),
                    let ack = try? JSONDecoder().decode(Receipt.self, from: data),
                    ack.token == request.token, ack.pid == child.processIdentifier, ack.version == build.id
                {
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            // Only the new, validated mix process. Never terminate Dev or a different build.
            if !child.isTerminated {
                child.terminate()
                for _ in 0..<25 {
                    if child.isTerminated { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if !child.isTerminated { child.forceTerminate() }
            }
            if let message = try? String(contentsOf: failure, encoding: .utf8) {
                throw DebugBuildError(message: message)
            }
            throw DebugBuildError(message: "The new version didn’t open. You’re still on the previous version.")
        }
    }
#endif
