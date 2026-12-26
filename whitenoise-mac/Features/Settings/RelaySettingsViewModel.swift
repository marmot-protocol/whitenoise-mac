import Foundation
import MarmotKit
import Observation

enum RelaySettingsError: Equatable {
    case invalidURL
    case lastRelay(RelayRole)
    case unavailable(String)

    var message: String {
        switch self {
        case .invalidURL:
            L10n.string("Relay URLs must use wss:// (cleartext ws:// is allowed only for localhost).")
        case .lastRelay(let role):
            String(
                format: L10n.string("%@ needs at least one relay. Add another relay before turning this one off."),
                role.label
            )
        case .unavailable(let message):
            message
        }
    }
}

/// Account-scoped ownership for the Relays destination. The view renders only this snapshot;
/// changing accounts destroys the owning `AccountScope`, so an old account cannot publish into
/// its replacement's UI after an await resumes.
@MainActor
@Observable
final class RelaySettingsViewModel {
    /// The account's relay lists, nil until they are read. A change publishes a whole list, so none is
    /// made without them.
    private(set) var settings: RelaySettingsSnapshot?
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var error: RelaySettingsError?

    var endpoints: [RelayEndpointItem] { settings?.endpoints ?? [] }

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let relayListsDidChange: @MainActor () -> Void
    @ObservationIgnored private var isActive = true

    init(
        accountRef: String,
        runtime: (any MarmotRuntime)?,
        relayListsDidChange: @escaping @MainActor () -> Void = {}
    ) {
        self.accountRef = accountRef
        self.runtime = runtime
        self.relayListsDidChange = relayListsDidChange
    }

    func load() async {
        guard isActive, let runtime, !isLoading, !isSaving else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        // The answer is kept even if the page that asked has closed: one opened since then waits for
        // this read instead of starting its own.
        do {
            let lists = try await FFIExecutor.run { [accountRef] in
                try runtime.accountRelayLists(accountRef: accountRef)
            }
            guard isActive else { return }
            settings = RelaySettingsSnapshot(lists: lists)
        } catch {
            guard isActive else { return }
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    /// The sheet closes only after the relay lists naming the new relay have been published.
    @discardableResult
    func addRelay(
        _ url: String, roles: Set<RelayRole>, onFailure: ((RelaySettingsError) -> Void)? = nil
    ) async -> Bool {
        guard isActive, let settings else { return false }
        let relay = RelayURLValidator.normalized(url)
        guard !relay.isEmpty, !roles.isEmpty else { return false }
        let reportFailure = onFailure ?? { self.error = $0 }
        guard RelayURLValidator.isAcceptable(relay) else {
            reportFailure(.invalidURL)
            return false
        }

        let key = RelayURLValidator.identity(relay)
        var lists: [RelayRole: [String]] = [:]
        for role in roles {
            var relays = settings.relays(for: role)
            guard !relays.contains(where: { RelayURLValidator.identity($0) == key }) else { continue }
            relays.append(relay)
            lists[role] = relays
        }
        return await publish(
            lists, fallback: onFailure == nil ? nil : L10n.string("Relay update failed"), onFailure: reportFailure)
    }

    func removeRelay(_ url: String) async {
        guard isActive, let settings else { return }
        if let role = settings.rolesDependingOnly(on: url).first {
            error = .lastRelay(role)
            return
        }

        let key = RelayURLValidator.identity(url)
        var lists: [RelayRole: [String]] = [:]
        for role in RelayRole.allCases {
            let relays = settings.relays(for: role)
            let remaining = relays.filter { RelayURLValidator.identity($0) != key }
            guard remaining.count != relays.count, !remaining.isEmpty else { continue }
            lists[role] = remaining
        }
        await publish(lists)
    }

    func setRole(_ role: RelayRole, isEnabled: Bool, forRelay url: String) async {
        guard isActive, let settings else { return }
        let relay = RelayURLValidator.normalized(url)
        let key = RelayURLValidator.identity(relay)
        var relays = settings.relays(for: role)
        let isAssigned = relays.contains { RelayURLValidator.identity($0) == key }
        guard isAssigned != isEnabled else { return }

        if isEnabled {
            guard RelayURLValidator.isAcceptable(relay) else {
                error = .invalidURL
                return
            }
            relays.append(relay)
        } else {
            guard !settings.isOnlyRelay(relay, for: role) else {
                error = .lastRelay(role)
                return
            }
            relays.removeAll { RelayURLValidator.identity($0) == key }
        }
        await publish([role: relays])
    }

    func restoreDefaults() async {
        guard isActive, let settings else { return }
        let lists = Dictionary(
            uniqueKeysWithValues: RelayRole.allCases.compactMap { role in
                settings.relays(for: role).map(RelayURLValidator.identity)
                    == role.defaultRelays.map(RelayURLValidator.identity) ? nil : (role, role.defaultRelays)
            }
        )
        await publish(lists)
    }

    /// Publishes a fix the reader confirmed, and returns why that failed or nil. MDK refuses one that no
    /// longer matches the lists or the relays' health.
    func applyRepair(_ repair: RelayRepairProposalFfi) async -> RelaySettingsError? {
        let incomplete = RelaySettingsError.unavailable(L10n.string("Relay update failed"))
        // Not while the lists are being read: that answer could land last and bring the old ones back.
        guard isActive, settings != nil, let runtime, !isLoading, !isSaving else { return incomplete }
        error = nil
        isSaving = true
        defer { isSaving = false }

        var failure: RelaySettingsError?
        var isPublished = false
        do {
            let outcome = try await runtime.applyRelayRepair(accountRef: accountRef, proposal: repair)
            isPublished = outcome.inboxPublished || outcome.nip65Published
            // MDK throws only when it could publish neither list.
            if outcome.inboxError != nil || outcome.nip65Error != nil { failure = incomplete }
        } catch {
            failure = .unavailable(UserFacingError.message(for: error))
        }
        guard isActive else { return failure }
        // Read again after a refusal too, since that can mean another device changed the lists. An edit
        // publishes a whole list, so lists that may be out of date are not left to edit.
        do {
            let lists = try await FFIExecutor.run { [accountRef] in
                try runtime.accountRelayLists(accountRef: accountRef)
            }
            guard isActive else { return failure }
            settings = RelaySettingsSnapshot(lists: lists)
        } catch {
            guard isActive else { return failure }
            settings = nil
            self.error = .unavailable(UserFacingError.message(for: error))
        }
        if isPublished || settings != nil { relayListsDidChange() }
        return failure
    }

    /// True when every list was published.
    @discardableResult
    private func publish(
        _ lists: [RelayRole: [String]], fallback: String? = nil, onFailure: ((RelaySettingsError) -> Void)? = nil
    ) async -> Bool {
        guard isActive, let runtime, let previous = settings, !lists.isEmpty, !isSaving else { return false }
        guard lists.values.allSatisfy({ !$0.isEmpty }) else { return false }
        let reportFailure = onFailure ?? { self.error = $0 }
        guard lists.values.joined().allSatisfy(RelayURLValidator.isAcceptable) else {
            reportFailure(.invalidURL)
            return false
        }

        var optimistic = previous
        for role in RelayRole.allCases {
            if let relays = lists[role] { optimistic.setRelays(relays, for: role) }
        }
        settings = optimistic
        error = nil
        isSaving = true
        defer { isSaving = false }

        var published: AccountRelayListsFfi?
        do {
            for role in RelayRole.allCases {
                guard let relays = lists[role] else { continue }
                switch role {
                case .profile:
                    published = try await runtime.setAccountNip65Relays(
                        accountRef: accountRef,
                        relays: relays,
                        bootstrapRelays: previous.networkBootstrapRelays
                    )
                case .inbox:
                    published = try await runtime.setAccountInboxRelays(
                        accountRef: accountRef,
                        relays: relays,
                        bootstrapRelays: previous.networkBootstrapRelays
                    )
                }
                try Task.checkCancellation()
                guard isActive else { return false }
            }
            guard let published else { return false }
            settings = RelaySettingsSnapshot(lists: published)
            relayListsDidChange()
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard isActive, !Task.isCancelled else { return false }
            settings = published.map(RelaySettingsSnapshot.init(lists:)) ?? previous
            reportFailure(.unavailable(UserFacingError.message(for: error, fallback: fallback)))
            return false
        }
    }

    func deactivate() {
        isActive = false
    }

    static func preview() -> RelaySettingsViewModel {
        let model = RelaySettingsViewModel(accountRef: "preview", runtime: nil)
        model.settings = .defaults
        return model
    }
}
