//
//  VideoPlaybackControls.swift
//  whitenoise-mac
//
//  What the app draws over a video it plays itself, in a message bubble and in the shared-media
//  viewer: the round play disc, the play/pause disc that appears while the pointer is over a video
//  that has started, and the player those videos run on.
//

import AVFoundation
import Combine
import SwiftUI

extension AVPlayer {
    /// A player for an attachment the app shows itself. It is never offered to AirPlay, so AVKit's
    /// controls draw no route button over it.
    static func attachmentPlayer(url: URL) -> AVPlayer {
        let player = AVPlayer(url: url)
        player.allowsExternalPlayback = false
        return player
    }
}

/// The round disc drawn over a video frame: iOS's transcript tile
/// (`VideoPreviewPlayOverlay(diameter: 34, style: .transcriptTile)`), a 17 pt semibold glyph on
/// black at 0.4. White in both appearances, since a video frame is not light or dark in a way the
/// palette can know.
struct VideoPlaybackDisc: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(WNColor.fillContentQuaternary)
            .frame(width: 34, height: 34)
            .background(Color.black.opacity(0.4), in: Circle())
    }
}

/// Over a video that has started playing: a centred play/pause disc, shown while the pointer is
/// over the video, that toggles playback. Hidden otherwise, so AVKit's own controls are the only
/// chrome left on a video the person is watching.
struct VideoHoverPlayPauseButton: View {
    let player: AVPlayer
    let isHovering: Bool
    @State private var isPlaying = false

    var body: some View {
        let label = isPlaying ? L10n.string("Pause") : L10n.string("Play")
        Button(action: toggle) {
            VideoPlaybackDisc(systemName: isPlaying ? "pause.fill" : "play.fill")
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isHovering ? 1 : 0)
        .allowsHitTesting(isHovering)
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help(label)
        .accessibilityLabel(label)
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)) { status in
            // Waiting to play is still playing as far as the person is concerned: their next
            // click should pause it.
            isPlaying = status != .paused
        }
    }

    private func toggle() {
        if isPlaying {
            player.pause()
        } else {
            player.play()
        }
    }
}

#Preview("Video playback discs") {
    HStack(spacing: 16) {
        VideoPlaybackDisc(systemName: "play.fill")
        VideoHoverPlayPauseButton(player: AVPlayer(), isHovering: true)
    }
    .padding(24)
    .background(Color.gray)
}
