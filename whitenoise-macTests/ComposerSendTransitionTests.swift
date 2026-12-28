import AppKit
import OSLog
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
@Observable
private final class ComposerSendTransitionHarnessState {
    var isSending = false
    var showsVoiceMessage = false
    var showsSend = true
    var isEditing = false
    var canSend = true
    var isDictating = false
    var sendCount = 0
    var cancelEditCount = 0
    var voiceCount = 0
}

private struct ComposerSendTransitionHarnessControls: View {
    let state: ComposerSendTransitionHarnessState

    var body: some View {
        HStack {
            Spacer()
            ComposerTrailingControls(
                isSending: state.isSending,
                isEmojiPickerOpen: false,
                showsVoiceMessage: state.showsVoiceMessage,
                isVoiceMessageEnabled: true,
                showsDictation: true,
                isDictationEnabled: true,
                isDictating: state.isDictating,
                showsSend: state.showsSend,
                isEditing: state.isEditing,
                canSend: state.canSend,
                reducesMotion: false,
                onEmoji: {},
                onVoiceMessage: { state.voiceCount += 1 },
                onDictate: {},
                onSend: { state.sendCount += 1 },
                onCancelEdit: { state.cancelEditCount += 1 }
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

@MainActor
@Suite(.serialized)
struct ComposerSendTransitionTests {
    private typealias HarnessState = ComposerSendTransitionHarnessState
    private typealias HarnessControls = ComposerSendTransitionHarnessControls

    private static let sentinelLogger = Logger(
        subsystem: "com.whitenoise.tests",
        category: "ComposerSendTransition"
    )

    /// Hosts `ComposerTrailingControls` inside an offscreen `NSSplitViewItemAccessoryViewController`
    /// bottom accessory, matching `TranscriptTableView`'s macOS 26+ footer setup without flashing
    /// a window on screen or leaking AppKit order animations.
    @available(macOS 26, *)
    private static func withBottomAccessoryHost(
        state: HarnessState,
        body: @MainActor (OffscreenTestWindow, NSView) async throws -> Void
    ) async throws {
        let splitController = NSSplitViewController()
        let contentController = NSViewController()
        contentController.view = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        let item = NSSplitViewItem(viewController: contentController)
        let hostingView = NSHostingView(rootView: HarnessControls(state: state))

        let accessory = NSSplitViewItemAccessoryViewController()
        accessory.automaticallyAppliesContentInsets = false
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width]
        accessory.view = hostingView
        item.addBottomAlignedAccessoryViewController(accessory)
        splitController.addSplitViewItem(item)

        let window = OffscreenTestWindow(
            size: CGSize(width: 520, height: 320),
            styleMask: [.titled, .closable, .resizable]
        )
        window.contentViewController = splitController
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        defer { window.close() }

        try await body(window, hostingView)
    }

    private static func progressIndicators(in root: NSView) -> [NSProgressIndicator] {
        var found: [NSProgressIndicator] = []
        if let indicator = root as? NSProgressIndicator {
            found.append(indicator)
        }
        for subview in root.subviews {
            found.append(contentsOf: progressIndicators(in: subview))
        }
        return found
    }

    private static func waitUntil(
        in window: NSWindow,
        timeout: Duration = .seconds(2),
        condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        window.layoutIfNeeded()
        return condition()
    }

    /// Captures SwiftUI `AppKitProgressView` `[Invalid Configuration]` faults strictly between two
    /// unique per-run sentinels and verifies that `OSLogStore` actually observed both sentinels
    /// (preventing a silent pass when log capture is unavailable).
    private static func captureProgressIndicatorFaults(
        in store: OSLogStore,
        during operation: () async throws -> Void
    ) async throws -> Int {
        let runID = UUID().uuidString
        let beginToken = "composer-send-transition-begin-\(runID)"
        let endToken = "composer-send-transition-end-\(runID)"
        let startDate = Date().addingTimeInterval(-0.05)

        sentinelLogger.notice("\(beginToken, privacy: .public)")
        try await operation()
        sentinelLogger.notice("\(endToken, privacy: .public)")
        // Allow the unified log buffer a brief moment to flush `endToken` before querying once.
        try? await Task.sleep(for: .milliseconds(50))

        let deadline = ContinuousClock.now + .seconds(2)
        while true {
            let result = try scanFaults(
                in: store, since: startDate, beginToken: beginToken, endToken: endToken
            )
            if result.sawBegin && result.sawEnd {
                return result.faultCount
            }
            if ContinuousClock.now >= deadline {
                try #require(
                    result.sawBegin && result.sawEnd,
                    "OSLogStore did not observe test log sentinels (sawBegin=\(result.sawBegin), sawEnd=\(result.sawEnd))"
                )
                return result.faultCount
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static let faultScanPredicate = NSPredicate(
        format:
            "(subsystem == %@ AND category == %@) OR (subsystem == %@ AND category == %@)",
        "com.whitenoise.tests",
        "ComposerSendTransition",
        "com.apple.SwiftUI",
        "Invalid Configuration"
    )

    private static func scanFaults(
        in store: OSLogStore,
        since startDate: Date,
        beginToken: String,
        endToken: String
    ) throws -> (sawBegin: Bool, sawEnd: Bool, faultCount: Int) {
        let position = store.position(date: startDate)
        var sawBegin = false
        var sawEnd = false
        var faultCount = 0

        for entry in try store.getEntries(at: position, matching: faultScanPredicate) {
            guard let log = entry as? OSLogEntryLog, log.date >= startDate else { continue }
            if log.subsystem == "com.whitenoise.tests", log.category == "ComposerSendTransition" {
                if log.composedMessage == beginToken {
                    sawBegin = true
                    continue
                }
                if log.composedMessage == endToken {
                    sawEnd = true
                    break
                }
            }
            if sawBegin,
                log.subsystem == "com.apple.SwiftUI",
                log.category == "Invalid Configuration",
                log.composedMessage.contains("AppKitProgressView")
            {
                faultCount += 1
            }
        }
        return (sawBegin, sawEnd, faultCount)
    }

    @available(macOS 26, *)
    @Test func sendToMicrophoneTransitionsLogNoProgressIndicatorFaults() async throws {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let state = HarnessState()

        try await Self.withBottomAccessoryHost(state: state) { window, hostingView in
            let faults = try await Self.captureProgressIndicatorFaults(in: store) {
                for _ in 0..<2 {
                    state.showsSend = true
                    state.showsVoiceMessage = false
                    state.canSend = true
                    state.isSending = false
                    #expect(await Self.waitUntil(in: window) { Self.progressIndicators(in: hostingView).isEmpty })

                    state.isSending = true
                    state.canSend = false
                    #expect(await Self.waitUntil(in: window) { !Self.progressIndicators(in: hostingView).isEmpty })

                    // Send completes: spinner clears and Send gives way to the microphone.
                    state.isSending = false
                    state.showsSend = false
                    state.showsVoiceMessage = true
                    #expect(await Self.waitUntil(in: window) { Self.progressIndicators(in: hostingView).isEmpty })
                }
            }

            #expect(faults == 0, "expected 0 SwiftUI progress indicator layout faults, saw \(faults)")
        }
    }

    @available(macOS 26, *)
    @Test func editingSaveTransitionsLogNoProgressIndicatorFaults() async throws {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let state = HarnessState()
        state.isEditing = true
        state.showsSend = true
        state.showsVoiceMessage = false
        state.canSend = true

        try await Self.withBottomAccessoryHost(state: state) { window, hostingView in
            let faults = try await Self.captureProgressIndicatorFaults(in: store) {
                for _ in 0..<2 {
                    state.isEditing = true
                    state.showsSend = true
                    state.showsVoiceMessage = false
                    state.canSend = true
                    state.isSending = false
                    #expect(await Self.waitUntil(in: window) { Self.progressIndicators(in: hostingView).isEmpty })

                    // Save edit begins sending (spinner inside Save disc).
                    state.isSending = true
                    state.canSend = false
                    #expect(await Self.waitUntil(in: window) { !Self.progressIndicators(in: hostingView).isEmpty })

                    // Save edit completes and returns to idle microphone state.
                    state.isSending = false
                    state.isEditing = false
                    state.showsSend = false
                    state.showsVoiceMessage = true
                    #expect(await Self.waitUntil(in: window) { Self.progressIndicators(in: hostingView).isEmpty })
                }
            }

            #expect(faults == 0, "expected 0 SwiftUI progress indicator layout faults during edit save, saw \(faults)")
        }
    }

    @Test func trailingControlsPreserveSendSendingEditAndVoiceActionsAcrossTransitions() async throws {
        let state = HarnessState()
        state.showsSend = true
        state.showsVoiceMessage = false
        state.canSend = true

        let size = CGSize(width: 260, height: 56)
        let host = HostedViewWindow(
            HarnessControls(state: state)
                .frame(width: size.width, height: size.height),
            size: size
        )
        defer { host.close() }
        _ = try #require(await host.steadyDrawing())

        let controlSize = MessagesLayout.composerInlineControlSize
        let spacing = ComposerFieldLayout.columnSpacing
        let trailingButtonCenter = CGPoint(x: size.width - 12 - controlSize / 2, y: size.height / 2)

        // Active Send button responds to pointer click.
        host.click(at: trailingButtonCenter)
        #expect(await host.settle { state.sendCount == 1 })

        // While sending, Send shows the spinner and stays disabled.
        state.isSending = true
        state.canSend = false
        let mountedSpinner = await host.settle {
            guard let contentView = host.window.contentView else { return false }
            return !Self.progressIndicators(in: contentView).isEmpty
        }
        #expect(mountedSpinner)
        host.click(at: trailingButtonCenter)
        _ = await host.settle(timeout: .milliseconds(50)) { state.sendCount > 1 }
        #expect(state.sendCount == 1)

        // Switching to edit mode keeps Save at the trailing end and puts Cancel edit immediately to its left.
        state.isSending = false
        state.isEditing = true
        state.canSend = true
        _ = try #require(await host.steadyDrawing())

        host.click(at: trailingButtonCenter)
        #expect(await host.settle { state.sendCount == 2 })

        let cancelEditCenter = CGPoint(
            x: trailingButtonCenter.x - controlSize - spacing,
            y: size.height / 2
        )
        host.click(at: cancelEditCenter)
        #expect(await host.settle { state.cancelEditCount == 1 })

        // Transitioning back to idle replaces Send with Voice Message (to the left of Dictate).
        state.isEditing = false
        state.showsSend = false
        state.showsVoiceMessage = true
        _ = try #require(await host.steadyDrawing())

        let voiceButtonCenter = CGPoint(
            x: trailingButtonCenter.x - controlSize - spacing,
            y: size.height / 2
        )
        host.click(at: voiceButtonCenter)
        #expect(await host.settle { state.voiceCount == 1 })
        #expect(state.sendCount == 2)
    }
}

#Preview("Composer send transition harness") {
    ComposerSendTransitionHarnessControls(state: ComposerSendTransitionHarnessState())
}
