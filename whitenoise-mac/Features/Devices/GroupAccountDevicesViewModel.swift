import Foundation
import MarmotKit
import Observation

/// Key for `.task(id:)` hooks that refresh linked-device readiness whenever the open chat changes
/// or its MLS epoch / member count advances (including when MDK's automatic activation commit lands).
struct AccountDevicesLoadKey: Equatable {
    let chatId: String
    let epoch: UInt64?
    let memberCount: UInt64?
}

/// One account holding back linked-devices activation in a group, with its display name resolved
/// against the group roster (populated by MDK only for an active admin).
nonisolated struct ResolvedAccountDevicesBlocker: Identifiable, Equatable, Sendable {
    let accountIdHex: String
    let displayName: String
    let isSelf: Bool
    let block: AccountDevicesBlockFfi

    var id: String { accountIdHex }
}

/// Copy for each `AccountDevicesActivationFfi` and `AccountDevicesBlockFfi` status so Group Info
/// and Devices Settings describe the chat's linked-devices state consistently.
nonisolated enum GroupAccountDevicesPresentation {
    static func statusLabel(for activation: AccountDevicesActivationFfi) -> String {
        switch activation {
        case .alreadyEnabled: L10n.string("On")
        case .eligible, .notAdmin: L10n.string("Turning on automatically")
        case .membersNeedUpdate: L10n.string("Waiting for updates")
        case .devicesNeedReplacement: L10n.string("Waiting for a device to rejoin")
        case .deviceLimitExceeded: L10n.string("Device limit reached")
        case .legacyGroup: L10n.string("Not supported")
        }
    }

    static func detailMessage(for activation: AccountDevicesActivationFfi) -> String {
        switch activation {
        case .alreadyEnabled:
            L10n.string("Members’ own linked devices can join this chat automatically.")
        case .eligible, .notAdmin:
            L10n.string(
                "Everyone here has updated. Linked devices will turn on automatically once an admin’s device is online."
            )
        case .membersNeedUpdate:
            L10n.string(
                "At least one person in this chat is on an older version of White Noise. Linked devices will turn on automatically once everyone updates."
            )
        case .devicesNeedReplacement:
            L10n.string(
                "At least one device in this chat needs to rejoin before linked devices can turn on."
            )
        case .deviceLimitExceeded:
            L10n.string(
                "Someone in this chat has reached the 20-device limit. Remove a device before linked devices can turn on."
            )
        case .legacyGroup:
            L10n.string("Older chats created on the legacy protocol can’t add linked devices.")
        }
    }

    static func ownAccountMessage(for block: AccountDevicesBlockFfi) -> String {
        switch block {
        case .needsUpdate:
            L10n.string(
                "One of your own devices needs to update White Noise before linked devices can turn on here."
            )
        case .needsReplacement:
            L10n.string(
                "One of your own devices needs to rejoin this chat before linked devices can turn on."
            )
        case .deviceLimitExceeded:
            L10n.string(
                "Your account has reached the 20-device limit in this chat. Remove a device in Devices settings to make room."
            )
        }
    }

    static func blockerStatusLabel(for block: AccountDevicesBlockFfi) -> String {
        switch block {
        case .needsUpdate: L10n.string("Needs update")
        case .needsReplacement: L10n.string("Needs to rejoin")
        case .deviceLimitExceeded: L10n.string("Device limit reached")
        }
    }

    /// Resolves MDK's admin-only `blockingAccounts` list against the chat's member snapshot,
    /// placing the local account first ("You") and sorting everyone else by display name.
    static func resolvedBlockers(
        _ blockers: [AccountDevicesBlockerFfi],
        members: [GroupMemberItem]
    ) -> [ResolvedAccountDevicesBlocker] {
        let membersById = Dictionary(
            members.map { ($0.id.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return blockers.map { blocker in
            let normalized = blocker.accountIdHex.lowercased()
            if let member = membersById[normalized] {
                return ResolvedAccountDevicesBlocker(
                    accountIdHex: normalized,
                    displayName: member.isSelf ? L10n.string("You") : member.displayName,
                    isSelf: member.isSelf,
                    block: blocker.block
                )
            }
            let fallback =
                normalized.count > 8
                ? "\(normalized.prefix(8))…"
                : normalized
            return ResolvedAccountDevicesBlocker(
                accountIdHex: normalized,
                displayName: fallback,
                isSelf: false,
                block: blocker.block
            )
        }
        .sorted { lhs, rhs in
            if lhs.isSelf != rhs.isSelf { return lhs.isSelf }
            let order = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.accountIdHex < rhs.accountIdHex
        }
    }
}

/// Runs `enableAccountDevices` through `GroupChangeAdvisoryRetry` and classifies every outcome in
/// one place so both the conversation/inspector model and Settings → Devices behave identically.
@MainActor
enum AccountDevicesEnable {
    enum Outcome {
        case enabled
        case declined
        case cancelled
        case refused(AccountDevicesActivationFfi)
        case failed(String)
    }

    static func perform(
        runtime: any MarmotRuntime,
        accountRef: String,
        groupIdHex: String,
        advisory: GroupChangeAdvisoryPrompter?
    ) async -> Outcome {
        do {
            _ = try await GroupChangeAdvisoryRetry.perform(
                prompter: advisory,
                runtime: runtime,
                accountRef: accountRef,
                groupIdHex: groupIdHex
            ) {
                try await runtime.enableAccountDevices(accountRef: accountRef, groupIdHex: groupIdHex)
            }
            return .enabled
        } catch is GroupChangeAdvisoryDeclined {
            return .declined
        } catch is CancellationError {
            return .cancelled
        } catch MarmotKitError.AccountDevicesActivationRefused(_, let reason) {
            return .refused(reason)
        } catch {
            return .failed(UserFacingError.message(for: error))
        }
    }
}

/// Whether one chat lets each member's own linked devices join it, and the optional admin shortcut
/// that turns it on immediately (MDK's `marmot.group.account-devices.v1`).
///
/// While device groups are on (the default), MDK turns `account-devices` on automatically from an
/// admin's device once every member's devices support it (after a random delay of up to 15 minutes,
/// plus MDK's 10-minute readiness recheck). This model is display-only: no client timers or
/// auto-calling of `enableAccountDevices`. It refreshes when the chat's epoch changes and exposes
/// MDK's `enableAccountDevices` only as an optional admin "Turn On Now" shortcut when `eligible`.
///
/// MDK tells every member the group reason and whether their own account holds activation back, and
/// names the blocking accounts to active admins only (never which device or how many). The manual
/// shortcut is a group commit, so it runs through `GroupChangeAdvisoryRetry` with the account's
/// shared prompter, which `ContentView` hosts.
///
/// Inert unless the runtime reports `deviceGroupsEnabled`. Owned per group by `AccountScope`.
@MainActor
@Observable
final class GroupAccountDevicesViewModel {
    let isAvailable: Bool
    /// Nil until read, and after a failed read: the section then shows nothing rather than a guess.
    private(set) var readiness: AccountDevicesReadinessFfi?
    private(set) var isEnabling = false
    private(set) var error: String?

    var activation: AccountDevicesActivationFfi? { readiness?.activation }
    var ownAccountBlock: AccountDevicesBlockFfi? { readiness?.ownAccount }
    var blockingAccounts: [AccountDevicesBlockerFfi] { readiness?.blockingAccounts ?? [] }

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored let groupIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let advisory: GroupChangeAdvisoryPrompter?
    /// Task cancellation cannot replace `loadGeneration`: `load()` runs on caller-owned `.task`s
    /// and must be invalidated by `enable()` / `markEnabledAndRefresh()` without cancelling those
    /// external tasks.
    @ObservationIgnored private var loadGeneration = 0

    init(
        accountRef: String,
        groupIdHex: String,
        runtime: (any MarmotRuntime)?,
        advisory: GroupChangeAdvisoryPrompter?,
        isAvailable: Bool? = nil
    ) {
        self.accountRef = accountRef
        self.groupIdHex = groupIdHex
        self.runtime = runtime
        self.advisory = advisory
        self.isAvailable = isAvailable ?? (runtime?.deviceGroupsEnabled == true)
    }

    func load() async {
        guard isAvailable, let runtime else { return }
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let next = try await runtime.accountDevicesActivation(accountRef: accountRef, groupIdHex: groupIdHex)
            try Task.checkCancellation()
            guard generation == loadGeneration else { return }
            readiness = next
        } catch {
            // Keep the last answer; an unreadable refresh is not evidence the chat changed.
        }
    }

    /// Called when another surface (Settings → Devices) turned on linked devices for this chat.
    /// Records `.alreadyEnabled` immediately so a failed follow-up read cannot leave the shortcut
    /// offering Turn On Now again.
    func markEnabledAndRefresh() async {
        loadGeneration += 1
        readiness = AccountDevicesReadinessFfi(activation: .alreadyEnabled, ownAccount: nil, blockingAccounts: [])
        error = nil
        await load()
    }

    /// Optional admin shortcut to turn account-devices on immediately rather than waiting for MDK's
    /// automatic activation commit. Call only after the user confirmed: it can't be undone.
    @discardableResult
    func enable() async -> Bool {
        guard isAvailable, let runtime, !isEnabling else { return false }
        isEnabling = true
        error = nil
        defer { isEnabling = false }
        switch await AccountDevicesEnable.perform(
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            advisory: advisory
        ) {
        case .enabled:
            // Recorded now: a re-read that fails would otherwise leave Turn On Now offered again.
            await markEnabledAndRefresh()
            return true
        case .declined, .cancelled:
            // Choosing Wait is a note, not an error.
            return false
        case .refused(let reason):
            // MDK checked again and said why; record the refused state immediately, then refresh
            // so `ownAccount` and admin `blockingAccounts` reflect the current tree.
            loadGeneration += 1
            readiness = AccountDevicesReadinessFfi(activation: reason, ownAccount: nil, blockingAccounts: [])
            await load()
            return false
        case .failed(let message):
            self.error = message
            return false
        }
    }

    static func preview(
        _ activation: AccountDevicesActivationFfi?,
        ownAccount: AccountDevicesBlockFfi? = nil,
        blockingAccounts: [AccountDevicesBlockerFfi] = []
    ) -> GroupAccountDevicesViewModel {
        let model = GroupAccountDevicesViewModel(
            accountRef: "preview",
            groupIdHex: "preview",
            runtime: nil,
            advisory: nil,
            isAvailable: true
        )
        if let activation {
            model.readiness = AccountDevicesReadinessFfi(
                activation: activation,
                ownAccount: ownAccount,
                blockingAccounts: blockingAccounts
            )
        }
        return model
    }
}
