import CoreGraphics
import Foundation

/// The GIFs this session has already downloaded and validated, and where each one's animation was
/// last seen.
///
/// Transcript cells are recycled, and every change to the row list reloads the table, so a GIF
/// bubble is rebuilt with fresh view state far more often than it scrolls. Each rebuild used to
/// show "Load GIF" or a spinner for a moment, fetch the bytes again, and restart the animation at
/// its first frame — the GIF visibly re-rendered. A rebuilt bubble reads its playback from here
/// synchronously instead, and its player resumes from the frame that was on screen.
@MainActor
final class GiphyPlaybackCache {
    /// Task-local rather than a constant only so that a test can give one task tree a cache of its
    /// own, which no account exit in a test running alongside empties. Nothing in the app sets it.
    @TaskLocal nonisolated static var shared = GiphyPlaybackCache()
    nonisolated static let defaultUnsupportedURLLimit = 256

    /// Where an animation was: the frame ImageIO last delivered, and its image, so a rebuilt
    /// player can draw that frame before its first tick instead of an empty box.
    struct Position {
        let frameIndex: Int
        let image: CGImage
    }

    private final class Entry {
        let playback: GiphyRemoteMediaLoader.PreparedPlayback
        var position: Position?

        init(playback: GiphyRemoteMediaLoader.PreparedPlayback) {
            self.playback = playback
        }
    }

    private let totalCostLimit: Int
    private lazy var entries: NSCache<NSURL, Entry> = {
        let cache = NSCache<NSURL, Entry>()
        cache.totalCostLimit = totalCostLimit
        return cache
    }()
    private let unsupportedURLLimit: Int
    private var unsupportedURLs: [URL] = []
    private var unsupportedURLSet: Set<URL> = []
    /// Incremented by `removeAll()`. GIF bubbles and the picker own their own `.task` lifecycles
    /// outside this cache, so no task is cancelled by a wipe; every writer captures this token
    /// before its `prepare` and checks it before writing, so an in-flight download cannot
    /// repopulate a wiped cache.
    private(set) var invalidationToken: UInt64 = 0

    /// - Parameters:
    ///   - totalCostLimit: the encoded bytes past which `NSCache` starts evicting. It is
    ///     a threshold, not a hard cap: the cache may sit above it for a while. GIFs are capped at
    ///     `GiphySearchClient.maximumMediaBytes` each. The cost counts encoded bytes only: each
    ///     entry also keeps the one decoded frame its `Position` was recorded at.
    ///   - unsupportedURLLimit: maximum number of permanently refused GIF URLs remembered for the
    ///     session before evicting the least recently recorded URL.
    nonisolated init(
        totalCostLimit: Int = 48 * 1_024 * 1_024,
        unsupportedURLLimit: Int = GiphyPlaybackCache.defaultUnsupportedURLLimit
    ) {
        self.totalCostLimit = totalCostLimit
        self.unsupportedURLLimit = max(0, unsupportedURLLimit)
    }

    func playback(for url: URL) -> GiphyRemoteMediaLoader.PreparedPlayback? {
        entries.object(forKey: url as NSURL)?.playback
    }

    /// Stores `playback` for `url`. Storing the same playback again keeps its position.
    func insert(_ playback: GiphyRemoteMediaLoader.PreparedPlayback, for url: URL) {
        if unsupportedURLSet.remove(url) != nil {
            unsupportedURLs.removeAll { $0 == url }
        }
        guard entries.object(forKey: url as NSURL)?.playback != playback else { return }
        entries.setObject(Entry(playback: playback), forKey: url as NSURL, cost: playback.data.count)
    }

    func isUnsupported(_ url: URL) -> Bool {
        unsupportedURLSet.contains(url)
    }

    /// Remembers a permanent refusal for `url` so rebuilt transcript bubbles do not re-download
    /// bytes that will fail validation again.
    func markUnsupported(_ url: URL) {
        entries.removeObject(forKey: url as NSURL)
        guard unsupportedURLLimit > 0 else { return }
        if unsupportedURLSet.insert(url).inserted {
            unsupportedURLs.append(url)
            if unsupportedURLs.count > unsupportedURLLimit {
                let evicted = unsupportedURLs.removeFirst()
                unsupportedURLSet.remove(evicted)
            }
        } else {
            unsupportedURLs.removeAll { $0 == url }
            unsupportedURLs.append(url)
        }
    }

    func removeAll() {
        invalidationToken &+= 1
        entries.removeAllObjects()
        unsupportedURLs.removeAll()
        unsupportedURLSet.removeAll()
    }

    func position(for url: URL) -> Position? {
        entries.object(forKey: url as NSURL)?.position
    }

    /// Records where `url`'s animation is. Ignored when the playback itself is not cached: a
    /// position is only meaningful for the bytes it was read from.
    func record(_ position: Position, for url: URL) {
        entries.object(forKey: url as NSURL)?.position = position
    }
}
