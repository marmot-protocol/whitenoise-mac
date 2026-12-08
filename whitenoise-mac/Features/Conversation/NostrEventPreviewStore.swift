import Foundation
import MarmotKit
import Observation

/// The public Nostr events one conversation's messages link, and their authors, for the cards
/// drawn under those messages.
///
/// MDK owns the fetch, the signature check, the cache and its refresh policy
/// (`resolvePublicEventPreview`); this reads its cached copy first so a card already seen draws
/// at once, then asks it to refresh every time the card comes on screen. The relay fetch queries
/// relays the message's sender chose, so it only runs while "Show Link Previews" is on, checked
/// again right before the fetch starts. Authors come from MDK's local profile copy only: looking
/// one up on relays would tell them whose post the viewer just opened.
@MainActor
@Observable
final class NostrEventPreviewStore {
    nonisolated struct Author: Equatable, Sendable {
        let name: String?
        let pictureURL: URL?
    }

    /// The events with a card, keyed by reference. Anything absent draws no card.
    private(set) var previews: [String: NostrEventPreview] = [:]
    private(set) var authors: [String: Author] = [:]

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: any MarmotRuntime
    @ObservationIgnored private let mayFetch: @MainActor () -> Bool
    @ObservationIgnored private let isBlocked: @MainActor (_ accountIdHex: String) -> Bool
    /// Monotonic ownership tokens for `loads`. Cancelling a task in `cancelAll()` is asynchronous:
    /// `cancelAll()` clears `loads` immediately so a fresh `load(_:)` can register a replacement
    /// before the cancelled task unwinds its `defer` block or resumes past an `await`. Checking
    /// `Task.isCancelled` alone cannot keep the unwinding task from clearing the replacement entry
    /// or writing stale preview/author state; each load checks its token before mutating or
    /// cleaning up.
    @ObservationIgnored private var nextTaskToken: UInt64 = 0
    @ObservationIgnored private var loads: [String: (token: UInt64, task: Task<Void, Never>)] = [:]

    init(
        accountRef: String,
        runtime: any MarmotRuntime,
        mayFetch: @escaping @MainActor () -> Bool = { LinkPreviewPreference.shared.showsPreviews },
        isBlocked: @escaping @MainActor (_ accountIdHex: String) -> Bool = { _ in false }
    ) {
        self.accountRef = accountRef
        self.runtime = runtime
        self.mayFetch = mayFetch
        self.isBlocked = isBlocked
    }

    /// The event to draw for `reference`, or nil. A blocked author's post never draws, the same way
    /// the transcript strips a blocked author's quoted text: a visible sender linking it must not
    /// bring it back. Read live, so blocking or unblocking redraws the card.
    func preview(for reference: String) -> NostrEventPreview? {
        guard let preview = previews[reference], !isBlocked(preview.authorIdHex) else { return nil }
        return preview
    }

    func author(_ accountIdHex: String) -> Author? {
        authors[accountIdHex]
    }

    /// Reads, then refreshes, `reference` unless a load of it is already running. Called every
    /// time its card comes on screen; MDK's cooldown and refresh policy keep that cheap.
    func load(_ reference: String) {
        guard loads[reference] == nil else { return }
        nextTaskToken &+= 1
        let token = nextTaskToken
        loads[reference] = (
            token: token,
            task: Task { [weak self] in
                await self?.fetch(reference, token: token)
            }
        )
    }

    /// The conversation is going away: stop every fetch.
    func cancelAll() {
        for entry in loads.values { entry.task.cancel() }
        loads.removeAll()
    }

    private func fetch(_ reference: String, token: UInt64) async {
        defer {
            if loads[reference]?.token == token { loads[reference] = nil }
        }
        let accountRef = accountRef
        let runtime = runtime

        let cached = try? await FFIExecutor.run {
            try runtime.cachedPublicEventPreviews(accountRef: accountRef, references: [reference]).first
        }
        guard !Task.isCancelled, loads[reference]?.token == token else { return }
        if let cached { await apply(cached, for: reference, token: token) }

        // A thrown fetch keeps the card: MDK's cache is unchanged by it.
        guard mayFetch(), !Task.isCancelled, loads[reference]?.token == token,
            let resolved = try? await runtime.resolvePublicEventPreview(accountRef: accountRef, reference: reference),
            !Task.isCancelled, loads[reference]?.token == token
        else { return }
        await apply(resolved, for: reference, token: token)
    }

    /// Either result is MDK's local state for the reference, so it decides the card outright: a
    /// present event draws, and anything else (deleted, no longer held, not an event) draws none.
    /// MDK keeps prior content when a fetch comes back empty, so a miss here is not a relay hiccup.
    private func apply(_ result: PublicEventPreviewFfi, for reference: String, token: UInt64) async {
        guard !Task.isCancelled, loads[reference]?.token == token else { return }
        guard result.state == .present, let json = result.eventJson,
            let preview = NostrEventPreview.parse(eventJson: json)
        else {
            previews[reference] = nil
            return
        }
        if previews[reference] != preview { previews[reference] = preview }
        guard !isBlocked(preview.authorIdHex) else { return }
        await loadAuthor(preview.authorIdHex, for: reference, token: token)
    }

    private func loadAuthor(_ accountIdHex: String, for reference: String, token: UInt64) async {
        guard authors[accountIdHex] == nil else { return }
        let runtime = runtime
        // Not remembered while MDK has no profile, so one its directory learns later still shows.
        guard let profile = try? await FFIExecutor.run({ try runtime.userProfile(accountIdHex: accountIdHex) }),
            !Task.isCancelled, loads[reference]?.token == token, authors[accountIdHex] == nil
        else { return }
        authors[accountIdHex] = Self.author(from: profile)
    }

    nonisolated static func author(from profile: UserProfileMetadataFfi) -> Author {
        let name = PeerDisplayText.sanitize(profile.displayName) ?? PeerDisplayText.sanitize(profile.name)
        return Author(
            name: name.map { String($0.prefix(64)) },
            pictureURL: RemoteImageURLPolicy.sanitizedURL(from: profile.picture)
        )
    }
}
