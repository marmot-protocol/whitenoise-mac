import AppKit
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

    private static let hostSize = CGSize(width: 260, height: 56)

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

    /// Accumulated scale and opacity applied to `view` by its own layer and ancestor layers up to
    /// `ancestor`. SwiftUI drives `.scale` and `.opacity` removal transitions directly on these
    /// layers frame-by-frame while the departing `NSProgressIndicator` stays mounted.
    private static func layerVisualState(
        of view: NSView,
        upTo ancestor: NSView
    ) -> (scaleX: CGFloat, scaleY: CGFloat, opacity: Float) {
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var opacity: Float = 1
        var current = view.layer
        while let layer = current {
            let modelTransform = layer.transform
            var layerScaleX = hypot(modelTransform.m11, modelTransform.m12)
            var layerScaleY = hypot(modelTransform.m21, modelTransform.m22)
            var layerOpacity = layer.opacity
            if let presentation = layer.presentation() {
                let presTransform = presentation.transform
                layerScaleX = min(layerScaleX, hypot(presTransform.m11, presTransform.m12))
                layerScaleY = min(layerScaleY, hypot(presTransform.m21, presTransform.m22))
                layerOpacity = min(layerOpacity, presentation.opacity)
            }
            scaleX *= layerScaleX
            scaleY *= layerScaleY
            opacity *= layerOpacity
            if layer === ancestor.layer { break }
            current = layer.superlayer
        }
        return (scaleX, scaleY, opacity)
    }

    /// Samples a live `NSProgressIndicator` from the moment Send removal begins until it unmounts,
    /// asserting that removal actually animates (fades out) without shrinking the indicator's
    /// rendered bounds or layer scale below its steady mounted size (issue #1438).
    private static func assertProgressIndicatorFadesOutWithoutScaling(
        in host: HostedViewWindow,
        triggerRemoval: () -> Void
    ) async throws {
        let contentView = try #require(host.window.contentView)
        // Wait until the spinner is mounted and any Send insertion animation has finished settling
        // at full scale and opacity before sampling removal.
        let mountedSteady = await host.settle(timeout: .seconds(2)) {
            guard let indicator = Self.progressIndicators(in: contentView).first else { return false }
            let size = indicator.convert(indicator.bounds, to: contentView).size
            let visual = Self.layerVisualState(of: indicator, upTo: contentView)
            return size.width > 0 && size.height > 0
                && visual.scaleX >= 0.99 && visual.scaleY >= 0.99
                && visual.opacity >= 0.99
        }
        try #require(mountedSteady, "expected Send progress indicator to mount at full scale before removal")

        let initialIndicator = try #require(Self.progressIndicators(in: contentView).first)
        let initialSize = initialIndicator.convert(initialIndicator.bounds, to: contentView).size

        triggerRemoval()

        var minWidth = initialSize.width
        var minHeight = initialSize.height
        var minScaleX: CGFloat = 1
        var minScaleY: CGFloat = 1
        var minOpacity: Float = 1
        var sawFadingFrame = false
        var unmounted = false

        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            contentView.layoutSubtreeIfNeeded()
            let indicators = Self.progressIndicators(in: contentView)
            if indicators.isEmpty {
                unmounted = true
                break
            }
            for indicator in indicators {
                let rendered = indicator.convert(indicator.bounds, to: contentView).size
                let visual = Self.layerVisualState(of: indicator, upTo: contentView)
                minWidth = min(minWidth, rendered.width)
                minHeight = min(minHeight, rendered.height)
                minScaleX = min(minScaleX, visual.scaleX)
                minScaleY = min(minScaleY, visual.scaleY)
                minOpacity = min(minOpacity, visual.opacity)
                if visual.opacity < 0.99 {
                    sawFadingFrame = true
                }
            }
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(unmounted, "expected Send progress indicator to finish unmounting")
        #expect(
            sawFadingFrame,
            "expected Send removal to animate opacity out (minOpacity=\(minOpacity))"
        )
        #expect(
            minWidth >= initialSize.width - 0.1 && minHeight >= initialSize.height - 0.1,
            "expected progress indicator size to stay >= \(initialSize), shrank to (\(minWidth), \(minHeight))"
        )
        #expect(
            minScaleX >= 0.99 && minScaleY >= 0.99,
            "expected progress indicator layer scale to stay 1.0 during removal, shrank to (\(minScaleX), \(minScaleY))"
        )
    }

    @Test func sendToMicrophoneTransitionDoesNotScaleProgressIndicatorOnRemoval() async throws {
        let state = HarnessState()
        let host = HostedViewWindow(
            HarnessControls(state: state)
                .frame(width: Self.hostSize.width, height: Self.hostSize.height),
            size: Self.hostSize
        )
        defer { host.close() }

        for _ in 0..<2 {
            state.showsSend = true
            state.showsVoiceMessage = false
            state.canSend = true
            state.isSending = false
            let cleared = await host.settle(timeout: .seconds(2)) {
                guard let contentView = host.window.contentView else { return false }
                return Self.progressIndicators(in: contentView).isEmpty
            }
            try #require(cleared)

            state.isSending = true
            state.canSend = false

            try await Self.assertProgressIndicatorFadesOutWithoutScaling(in: host) {
                state.isSending = false
                state.showsSend = false
                state.showsVoiceMessage = true
            }
        }
    }

    @Test func editingSaveTransitionDoesNotScaleProgressIndicatorOnRemoval() async throws {
        let state = HarnessState()
        state.isEditing = true
        let host = HostedViewWindow(
            HarnessControls(state: state)
                .frame(width: Self.hostSize.width, height: Self.hostSize.height),
            size: Self.hostSize
        )
        defer { host.close() }

        for _ in 0..<2 {
            state.isEditing = true
            state.showsSend = true
            state.showsVoiceMessage = false
            state.canSend = true
            state.isSending = false
            let cleared = await host.settle(timeout: .seconds(2)) {
                guard let contentView = host.window.contentView else { return false }
                return Self.progressIndicators(in: contentView).isEmpty
            }
            try #require(cleared)

            // Save edit begins sending (spinner inside Save disc).
            state.isSending = true
            state.canSend = false

            try await Self.assertProgressIndicatorFadesOutWithoutScaling(in: host) {
                state.isSending = false
                state.isEditing = false
                state.showsSend = false
                state.showsVoiceMessage = true
            }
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
        // The button animates in, and a click that arrives before it has finished is lost.
        for _ in 0..<10 where state.voiceCount == 0 {
            host.click(at: voiceButtonCenter)
            _ = await host.settle(timeout: .milliseconds(500)) { state.voiceCount > 0 }
        }
        #expect(state.voiceCount == 1)
        #expect(state.sendCount == 2)
    }
}

#Preview("Composer send transition harness") {
    ComposerSendTransitionHarnessControls(state: ComposerSendTransitionHarnessState())
}
