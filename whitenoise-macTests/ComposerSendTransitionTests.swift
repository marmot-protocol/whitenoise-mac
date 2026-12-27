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
    var reduceMotion = false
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
                reducesMotion: state.reduceMotion,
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

    /// Hosts `ComposerTrailingControls` inside an `NSSplitViewItemAccessoryViewController` bottom
    /// accessory, matching `TranscriptTableView`'s macOS 26+ footer setup.
    private static func withBottomAccessoryHost(
        state: HarnessState,
        body: @MainActor (NSWindow, NSView) async throws -> Void
    ) async throws {
        let splitController = NSSplitViewController()
        let contentController = NSViewController()
        contentController.view = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        let item = NSSplitViewItem(viewController: contentController)
        let hostingView = NSHostingView(rootView: HarnessControls(state: state))

        if #available(macOS 26, *) {
            let accessory = NSSplitViewItemAccessoryViewController()
            accessory.automaticallyAppliesContentInsets = false
            hostingView.translatesAutoresizingMaskIntoConstraints = true
            hostingView.autoresizingMask = [.width]
            accessory.view = hostingView
            item.addBottomAlignedAccessoryViewController(accessory)
        } else {
            hostingView.frame = contentController.view.bounds
            hostingView.autoresizingMask = [.width, .height]
            contentController.view.addSubview(hostingView)
        }
        splitController.addSplitViewItem(item)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 320),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = splitController
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        defer { window.orderOut(nil) }

        try await body(window, hostingView)
    }

    private static func progressIndicatorFaultCount(since startDate: Date, in store: OSLogStore) throws -> Int {
        let position = store.position(date: startDate)
        return try store.getEntries(at: position).reduce(into: 0) { count, entry in
            guard let log = entry as? OSLogEntryLog,
                log.date >= startDate,
                log.subsystem == "com.apple.SwiftUI",
                log.category == "Invalid Configuration",
                log.composedMessage.contains("AppKitProgressView")
            else { return }
            count += 1
        }
    }

    @Test func repeatedSendToMicrophoneTransitionsLogNoProgressIndicatorFaults() async throws {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let state = HarnessState()

        try await Self.withBottomAccessoryHost(state: state) { window, _ in
            try await Task.sleep(for: .milliseconds(100))
            let start = Date()

            for _ in 0..<4 {
                state.showsSend = true
                state.showsVoiceMessage = false
                state.canSend = true
                state.isSending = false
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(80))

                state.isSending = true
                state.canSend = false
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(150))

                // Send completes: spinner clears and Send gives way to the microphone.
                state.isSending = false
                state.showsSend = false
                state.showsVoiceMessage = true
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(450))
            }

            let faults = try Self.progressIndicatorFaultCount(since: start, in: store)
            #expect(faults == 0, "expected 0 SwiftUI progress indicator layout faults, saw \(faults)")
        }
    }

    @Test func editingSaveTransitionsLogNoProgressIndicatorFaults() async throws {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let state = HarnessState()
        state.isEditing = true
        state.showsSend = true
        state.showsVoiceMessage = false
        state.canSend = true

        try await Self.withBottomAccessoryHost(state: state) { window, _ in
            try await Task.sleep(for: .milliseconds(100))
            let start = Date()

            for _ in 0..<2 {
                state.isEditing = true
                state.showsSend = true
                state.showsVoiceMessage = false
                state.canSend = true
                state.isSending = false
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(80))

                // Save edit begins sending (spinner inside Save disc).
                state.isSending = true
                state.canSend = false
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(150))

                // Save edit completes and returns to idle microphone state.
                state.isSending = false
                state.isEditing = false
                state.showsSend = false
                state.showsVoiceMessage = true
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(450))
            }

            let faults = try Self.progressIndicatorFaultCount(since: start, in: store)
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
        _ = await host.settle(timeout: .milliseconds(150)) { false }
        host.click(at: trailingButtonCenter)
        _ = await host.settle(timeout: .milliseconds(150)) { false }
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
        _ = await host.settle(timeout: .milliseconds(450)) { false }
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
