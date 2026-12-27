import SwiftUI

nonisolated struct ComposerAudioWaveformBar: Equatable {
    let amplitude: CGFloat
}

nonisolated enum ComposerAudioWaveformPresentation {
    static let amplitudeCurveExponent: Double = 0.45
    static let fallbackPlaybackBars = bars(for: MediaWaveformAnalyzer.fallbackSamples)

    static func visiblePlaybackBars(
        loadedBars: [ComposerAudioWaveformBar],
        metadataPayloadID: String?,
        currentPayloadID: String
    ) -> [ComposerAudioWaveformBar] {
        metadataPayloadID == currentPayloadID ? loadedBars : fallbackPlaybackBars
    }

    /// Bars for a recording that is already on disk, which is every waveform this draws. A live one
    /// needs bars that keep their identity from one metered sample to the next, so it is built by
    /// `VoiceRecordingWaveform` instead.
    static func bars(
        for samples: [CGFloat],
        count: Int = MediaWaveformAnalyzer.sampleCount
    ) -> [ComposerAudioWaveformBar] {
        let targetCount = max(0, count)
        guard targetCount > 0 else { return [] }
        return MediaWaveformAnalyzer.normalized(samples, count: targetCount)
            .map(displayAmplitude)
            .map { ComposerAudioWaveformBar(amplitude: $0) }
    }

    private static func displayAmplitude(_ sample: CGFloat) -> CGFloat {
        let bounded = min(1, max(0.05, sample))
        return min(1, max(0.05, CGFloat(pow(Double(bounded), amplitudeCurveExponent))))
    }
}

struct ComposerAudioWaveformView: View {
    let bars: [ComposerAudioWaveformBar]
    let progress: CGFloat
    let barColor: Color
    let playedColor: Color

    // Convenience path for one-shot previews. Playback rows pass precomputed bars so
    // progress ticks only recolor already-prepared amplitudes.
    init(
        samples: [CGFloat],
        progress: CGFloat,
        barColor: Color,
        playedColor: Color
    ) {
        self.init(
            bars: ComposerAudioWaveformPresentation.bars(for: samples),
            progress: progress,
            barColor: barColor,
            playedColor: playedColor
        )
    }

    init(
        bars: [ComposerAudioWaveformBar],
        progress: CGFloat,
        barColor: Color,
        playedColor: Color
    ) {
        self.bars = bars
        self.progress = progress
        self.barColor = barColor
        self.playedColor = playedColor
    }

    var body: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 2
            let barCount = max(1, bars.count)
            let availableWidth = geometry.size.width - spacing * CGFloat(max(0, barCount - 1))
            let barWidth = max(2, availableWidth / CGFloat(barCount))

            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    Capsule()
                        .fill(fillColor(for: bar, index: index, count: bars.count))
                        .frame(
                            width: barWidth,
                            height: barHeight(for: bar, in: geometry.size.height)
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .accessibilityHidden(true)
    }

    private func fillColor(for bar: ComposerAudioWaveformBar, index: Int, count: Int) -> Color {
        // Nothing has played yet, so not even the first bar counts as passed.
        guard progress > 0 else { return barColor }
        let played = CGFloat(index) / CGFloat(max(1, count - 1)) <= progress
        return played ? playedColor : barColor
    }

    private func barHeight(for bar: ComposerAudioWaveformBar, in availableHeight: CGFloat) -> CGFloat {
        max(4, availableHeight * min(1, max(0.08, bar.amplitude)))
    }
}
