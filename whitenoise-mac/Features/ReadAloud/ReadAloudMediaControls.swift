import Foundation
import MediaPlayer

/// What the desktop's media controls (the media keys, Control Center's Now Playing) are told.
/// Deliberately nothing about what is read: no chat, no sender, no words. They show outside the app
/// and on the lock screen.
nonisolated struct ReadAloudMediaState: Equatable, Sendable {
    var isPlaying: Bool
    var canGoToPrevious: Bool
    var canGoToNext: Bool
}

/// A press on one of the desktop's media controls.
nonisolated enum ReadAloudMediaCommand: Sendable {
    case play, pause, togglePause, next, previous, stop
}

@MainActor
protocol ReadAloudMediaControlling: AnyObject {
    var onCommand: ((ReadAloudMediaCommand) -> Void)? { get set }
    /// Offers the controls that apply to `state`; nil takes them all away.
    func update(_ state: ReadAloudMediaState?)
}

/// The system's Now Playing controls. Registered only while something is being read, and each
/// command is on only while it would do something, so the media keys stay with whatever else plays
/// the rest of the time.
@MainActor
final class SystemReadAloudMediaControls: ReadAloudMediaControlling {
    var onCommand: ((ReadAloudMediaCommand) -> Void)?

    private var targets: [(command: MPRemoteCommand, target: Any)] = []

    func update(_ state: ReadAloudMediaState?) {
        let info = MPNowPlayingInfoCenter.default()
        guard let state else {
            guard !targets.isEmpty else { return }
            for (command, target) in targets {
                command.removeTarget(target)
                command.isEnabled = false
            }
            targets = []
            info.nowPlayingInfo = nil
            info.playbackState = .stopped
            return
        }
        let center = MPRemoteCommandCenter.shared()
        if targets.isEmpty {
            register(center.playCommand, as: .play)
            register(center.pauseCommand, as: .pause)
            register(center.togglePlayPauseCommand, as: .togglePause)
            register(center.nextTrackCommand, as: .next)
            register(center.previousTrackCommand, as: .previous)
            register(center.stopCommand, as: .stop)
        }
        center.playCommand.isEnabled = !state.isPlaying
        center.pauseCommand.isEnabled = state.isPlaying
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = state.canGoToNext
        center.previousTrackCommand.isEnabled = state.canGoToPrevious
        center.stopCommand.isEnabled = true
        info.nowPlayingInfo = [
            MPMediaItemPropertyTitle: L10n.string("Reading Aloud"),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        info.playbackState = state.isPlaying ? .playing : .paused
    }

    private func register(_ command: MPRemoteCommand, as action: ReadAloudMediaCommand) {
        // MediaPlayer may call this off the main thread.
        let handler: @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus = { [weak self] _ in
            Task { @MainActor [weak self] in self?.onCommand?(action) }
            return .success
        }
        targets.append((command, command.addTarget(handler: handler)))
    }
}
