import Foundation
import MarmotKit
import Observation

/// Copy for each `AccountDevicesActivationFfi` status so Group Info and Devices Settings describe
/// the chat's linked-devices state consistently.
nonisolated enum GroupAccountDevicesPresentation {
    static func statusLabel(for activation: AccountDevicesActivationFfi) -> String {
        switch activation {
        case .eligible: L10n.string("Ready to turn on")
        case .alreadyEnabled: L10n.string("On")
        case .membersNeedUpdate: L10n.string("Waiting for updates")
        case .devicesNeedReplacement: L10n.string("Waiting for a device to rejoin")
        case .deviceLimitExceeded: L10n.string("Device limit reached")
        case .notAdmin: L10n.string("Admin required")
        case .legacyGroup: L10n.string("Not supported")
        }
    }

    static func detailMessage(for activation: AccountDevicesActivationFfi) -> String {
        switch activation {
        case .eligible:
            L10n.string("Lets each member’s own linked devices join this chat without an admin.")
        case .alreadyEnabled:
            L10n.string("Members’ own linked devices can join this chat automatically.")
        case .membersNeedUpdate:
            L10n.string(
                "At least one person in this chat is on an older version of White Noise. Once everyone updates, a chat admin can turn on linked devices."
            )
        case .devicesNeedReplacement:
            L10n.string(
                "At least one device in this chat needs to rejoin before linked devices can be turned on."
            )
        case .deviceLimitExceeded:
            L10n.string(
                "Someone in this chat has reached the 20-device limit. Remove a device before turning on linked devices."
            )
        case .notAdmin:
            L10n.string(
                "Only a chat admin can turn on linked devices once everyone in this chat has updated."
            )
        case .legacyGroup:
            L10n.string("Older chats created on the legacy protocol can’t add linked devices.")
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

/// Whether one chat lets each member's own linked devices join it, and the admin action that turns
/// that on (MDK's `marmot.group.account-devices.v1`).
///
/// A linked device is added only to chats that carry the component: older chats need an admin to
/// turn it on once, and it can never be turned off. MDK's answer is about the whole chat and never
/// names who holds it back. The change is a group commit, so it runs through
/// `GroupChangeAdvisoryRetry` with the account's shared prompter, which `ContentView` hosts: group
/// details is a pane, not a sheet.
///
/// Inert unless the runtime reports `deviceGroupsEnabled`. Owned per group by `AccountScope`.
@MainActor
@Observable
final class GroupAccountDevicesViewModel {
    let isAvailable: Bool
    /// Nil until read, and after a failed read: the section then shows nothing rather than a guess.
    private(set) var activation: AccountDevicesActivationFfi?
    private(set) var isEnabling = false
    private(set) var error: String?
    private(set) var isBannerDismissed: Bool

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let accountIdHex: String
    @ObservationIgnored let groupIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let advisory: GroupChangeAdvisoryPrompter?
    @ObservationIgnored private let noticeStore: LinkedDevicesNoticeFileStore?
    @ObservationIgnored private var loadGeneration = 0

    init(
        accountRef: String,
        accountIdHex: String,
        groupIdHex: String,
        runtime: (any MarmotRuntime)?,
        advisory: GroupChangeAdvisoryPrompter?,
        noticeStore: LinkedDevicesNoticeFileStore? = nil,
        isAvailable: Bool? = nil
    ) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.groupIdHex = groupIdHex
        self.runtime = runtime
        self.advisory = advisory
        self.noticeStore = noticeStore
        self.isAvailable = isAvailable ?? (runtime?.deviceGroupsEnabled == true)
        self.isBannerDismissed =
            noticeStore?.isReadyBannerDismissed(
                accountIdHex: self.accountIdHex, groupIdHex: groupIdHex) ?? false
    }

    /// Whether the persistent inline conversation banner should show for this chat.
    var showsReadyBanner: Bool {
        isAvailable && activation == .eligible && !isBannerDismissed
    }

    func dismissBanner() {
        guard !isBannerDismissed else { return }
        isBannerDismissed = true
        noticeStore?.dismissReadyBanner(accountIdHex: accountIdHex, groupIdHex: groupIdHex)
    }

    func load() async {
        guard isAvailable, let runtime else { return }
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let next = try await runtime.accountDevicesActivation(accountRef: accountRef, groupIdHex: groupIdHex)
            try Task.checkCancellation()
            guard generation == loadGeneration else { return }
            activation = next
        } catch {
            // Keep the last answer; an unreadable refresh is not evidence the chat changed.
        }
    }

    /// Called when another surface (Settings → Devices) turned on linked devices for this chat.
    /// Records `.alreadyEnabled` immediately so a failed follow-up read cannot leave the banner
    /// offering Turn On again.
    func markEnabledAndRefresh() async {
        loadGeneration += 1
        activation = .alreadyEnabled
        error = nil
        await load()
    }

    /// Turns account-devices on. Call only after the user confirmed: it can't be undone.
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
            // Recorded now: a re-read that fails would otherwise leave Turn On offered again.
            await markEnabledAndRefresh()
            return true
        case .declined, .cancelled:
            // Choosing Wait is a note, not an error.
            return false
        case .refused(let reason):
            // MDK checked again and said why; show that state instead of a generic failure.
            loadGeneration += 1
            activation = reason
            return false
        case .failed(let message):
            self.error = message
            return false
        }
    }

    static func preview(
        _ activation: AccountDevicesActivationFfi?,
        isBannerDismissed: Bool = false
    ) -> GroupAccountDevicesViewModel {
        let model = GroupAccountDevicesViewModel(
            accountRef: "preview",
            accountIdHex: "preview",
            groupIdHex: "preview",
            runtime: nil,
            advisory: nil,
            isAvailable: true
        )
        model.activation = activation
        model.isBannerDismissed = isBannerDismissed
        return model
    }
}
