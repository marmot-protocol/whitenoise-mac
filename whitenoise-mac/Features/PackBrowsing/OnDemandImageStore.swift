import Foundation
import Observation

/// Decoded images loaded one at a time, when somebody asks for one: stickers, and the images of
/// emoji sets.
///
/// Keeps a bounded number in memory. Requests for one image share one load, and a failed load stays
/// failed until an explicit retry, so scrolling never re-dials a broken host.
@MainActor
@Observable
final class OnDemandImageStore<Key: Hashable, Image> {
    private(set) var images: [Key: Image] = [:]
    private(set) var failures: Set<Key> = []
    private(set) var loading: Set<Key> = []

    @ObservationIgnored private let limit: Int
    /// Loads and decodes one image; nil or an error marks it failed. Without it nothing loads,
    /// for previews.
    @ObservationIgnored private let fetch: (@MainActor (Key) async throws -> Image?)?
    @ObservationIgnored private var order: [Key] = []
    /// Monotonic ownership tokens for `tasks`. Cancelling a task in `cancelAll()` or `forget(where:)`
    /// is asynchronous: its entry goes at once, so a fresh `load(_:)` can register a replacement
    /// before the cancelled task unwinds or resumes past an `await`. Cancellation alone cannot
    /// prevent that task from removing the replacement's entry or writing stale pixels; each load
    /// checks its token before it changes anything.
    @ObservationIgnored private var nextTaskToken: UInt64 = 0
    @ObservationIgnored private var tasks: [Key: (token: UInt64, task: Task<Void, Never>)] = [:]

    init(limit: Int, fetch: (@MainActor (Key) async throws -> Image?)?) {
        self.limit = limit
        self.fetch = fetch
    }

    func image(for key: Key) -> Image? {
        images[key]
    }

    func hasFailed(_ key: Key) -> Bool {
        failures.contains(key)
    }

    func isLoading(_ key: Key) -> Bool {
        loading.contains(key)
    }

    /// Loads the image unless it is loaded, loading, or already failed.
    func load(_ key: Key) {
        guard let fetch, images[key] == nil, !failures.contains(key), tasks[key] == nil else { return }
        loading.insert(key)
        nextTaskToken &+= 1
        let token = nextTaskToken
        tasks[key] = (
            token: token,
            task: Task { [weak self] in
                let image = try? await fetch(key)
                self?.finish(key, token: token, image: image)
            }
        )
    }

    /// Clears an earlier failure and loads again, for an explicit click.
    func retry(_ key: Key) {
        failures.remove(key)
        load(key)
    }

    /// Drops the matching images and cancels their loads, so the next request reads fresh bytes.
    func forget(where matches: (Key) -> Bool) {
        for (key, entry) in tasks where matches(key) {
            entry.task.cancel()
            tasks[key] = nil
            loading.remove(key)
        }
        images = images.filter { !matches($0.key) }
        order.removeAll(where: matches)
        failures = failures.filter { !matches($0) }
    }

    func cancelAll() {
        for entry in tasks.values { entry.task.cancel() }
        tasks.removeAll()
        loading.removeAll()
    }

    private func finish(_ key: Key, token: UInt64, image: Image?) {
        guard tasks[key]?.token == token else { return }
        tasks[key] = nil
        loading.remove(key)
        guard let image else {
            failures.insert(key)
            return
        }
        images[key] = image
        order.append(key)
        while order.count > limit {
            images[order.removeFirst()] = nil
        }
    }
}
