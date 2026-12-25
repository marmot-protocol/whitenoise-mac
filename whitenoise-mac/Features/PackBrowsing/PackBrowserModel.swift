import Foundation
import Observation

/// Searching the packs people have published and opening one by its link: what browsing sticker
/// packs and browsing emoji sets have in common.
@MainActor
@Observable
final class PackBrowserModel<Pack> {
    /// Where one kind of pack comes from.
    struct Source {
        /// Asks the relays for new packs. The library decides whether that is still needed.
        let sync: @MainActor (_ search: String) async throws -> Void
        let discover: @MainActor (_ search: String) async throws -> [Pack]
        let lookUp: @MainActor (_ link: String) async throws -> Pack
    }

    /// One run of `discover()`: another search, or the same one again.
    struct Discovery: Equatable {
        let search: String
        let retries: Int
    }

    struct Lookup: Equatable {
        let id = UUID()
        let link: String
    }

    var search = ""
    var link = ""
    private(set) var discovered: [Pack] = []
    private(set) var isLoading = false
    /// Why the relays couldn't be asked. Packs already stored stay listed.
    private(set) var syncError: String?
    private(set) var errorMessage: String?
    private(set) var lookup: Lookup?

    private var retries = 0
    @ObservationIgnored private let source: Source

    init(source: Source) {
        self.source = source
    }

    var discovery: Discovery { Discovery(search: search, retries: retries) }

    var canOpenLink: Bool { lookupInput != nil && lookup == nil }

    func retry() {
        retries += 1
    }

    /// Lists what the relays have for `search`, once typing pauses.
    func discover() async {
        let search = search
        if !search.isEmpty {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        isLoading = true
        // A run another search replaced leaves the spinner to its successor.
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            try await source.sync(search)
            guard !Task.isCancelled else { return }
            syncError = nil
        } catch {
            guard !Self.isCancellation(error) else { return }
            syncError = UserFacingError.message(for: error)
        }
        do {
            let packs = try await source.discover(search)
            guard !Task.isCancelled else { return }
            discovered = packs
        } catch {
            guard !Self.isCancellation(error) else { return }
            errorMessage = UserFacingError.message(for: error)
        }
    }

    func openLink() {
        guard let lookupInput, lookup == nil else { return }
        errorMessage = nil
        lookup = Lookup(link: lookupInput)
    }

    /// Drops a lookup nobody waits for any more: the page was left, or another pack was opened.
    func cancelLookup() {
        lookup = nil
    }

    /// Fetches the pack `openLink()` asked for and hands it to `open`.
    func finishLookup(open: (Pack) -> Void) async {
        guard let request = lookup else { return }
        defer { if lookup == request { lookup = nil } }
        do {
            let pack = try await source.lookUp(request.link)
            guard !Task.isCancelled, lookup == request else { return }
            link = ""
            open(pack)
        } catch {
            guard !Self.isCancellation(error), lookup == request else { return }
            errorMessage = UserFacingError.message(for: error)
        }
    }

    /// The pasted link, coordinate or `naddr`, or nil when there is nothing to look up. MDK parses
    /// and validates it; this only trims and bounds it.
    private var lookupInput: String? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2_048 else { return nil }
        return trimmed
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        Task.isCancelled || error is CancellationError
    }
}
