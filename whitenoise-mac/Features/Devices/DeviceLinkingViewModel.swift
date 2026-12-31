import Foundation
import MarmotKit
import Observation

/// Which device-linking sheet is up. The new device's own link has no id: there is at most one.
enum DeviceLinkSheet: Hashable, Identifiable {
    /// This device asked to be linked and is comparing the code.
    case newDevice
    /// This profile is signed in on a device from before this one: offer to link to it.
    case linkSuggestion
    /// This device is the one already set up: how to start a link from the new one, waiting for its
    /// request. The request's own sheet replaces it when it arrives.
    case addNewDevice
    /// Another device asked this one to link it.
    case prompt(id: String)
    /// Compromise warning shown after "I didn't start this", "Someone asked me to do this",
    /// or repeated unanswered/declined link requests within an hour.
    case compromiseWarning

    var id: Self { self }
}

/// Stage of the device-link approval sheet for one open prompt presentation.
nonisolated enum DeviceLinkPromptApprovalStage: Equatable, Sendable {
    /// Pre-emoji anti-scam confirmation before revealing verification emoji.
    case confirmInitiator
    /// Waiting for Touch ID or the macOS account password.
    case authenticating
    /// Owner verified: verification emoji may be shown; Link Device enables after a 1-second delay.
    case verified
}

/// Device linking for the signed-in account: this device's own link, the prompts for sign-ins it
/// can link, the account's devices, unrecognized sign-ins and the compromise warning.
///
/// MDK owns every piece of it. This mirrors each read, re-reads it on the event MDK names for it
/// (none of which carries ids, so each is a whole re-read), and installs the snapshot each linking
/// call returns. The device group's own events never reach the host.
///
/// Linking works only when the runtime reports `deviceGroupsEnabled` (every MarmotKit open since
/// 0.18.0); `isAvailable` is false otherwise and the model reads nothing. Owned by `AccountScope`, so it
/// lives exactly as long as the account and an account switch discards it.
@MainActor
@Observable
final class DeviceLinkingViewModel {
    enum LinkedEmptyState: Equatable {
        /// This Mac was linked from another device with automatic chat additions enabled.
        case syncingOrWaiting
        /// This Mac was linked from another device with "Add to all my chats" turned off.
        case addToAllChatsDisabled
    }

    enum Action: Hashable {
        case startLink, confirmMatch, reportMismatch, cancelLink, reset, checkSignIns, startFresh, dismissCompromise
        case handleRepeatedLinkRequests
        case authenticatePrompt(promptId: String)
        case reportUnrecognizedLink(promptId: String)
        case link(promptId: String)
        case reportPromptMismatch(promptId: String)
        case decline(promptId: String)
        case device(slotIdHex: String)
        case signIn(slotIdHex: String)
        case moveSibling(slotIdHex: String)
    }

    /// Outcome of the user's explicit "Reset Device Group" repair action.
    enum ResetOutcome: Equatable {
        case succeeded
        case busy
        case unclear(String)
    }

    static let recentlyLinkedNoticeWindowSeconds: TimeInterval = 72 * 60 * 60

    let isAvailable: Bool
    private(set) var snapshot = DeviceLinkSnapshotFfi(newDevice: nil, prompts: [], moves: [], deviceGroupStalled: false)
    private(set) var devices: [LinkedDeviceFfi] = []
    private(set) var signIns: [UnrecognizedSignInFfi] = []
    private(set) var compromiseItems: [CompromiseWarningItemFfi] = []
    private(set) var keyPackageRefreshOverdue = false
    private(set) var closedLinkedDeviceChats: [ChatClosedToLinkedDevicesFfi] = []
    private(set) var removedDeviceLeftoverChats: UInt32 = 0
    private(set) var startedFresh = false
    /// Why the last read of a part failed, until one succeeds. Its list stays as last read, so an
    /// empty one with a reason here is unknown rather than empty.
    private var readErrors: [Part: String] = [:]
    var devicesReadError: String? { readErrors[.devices] }
    var signInsReadError: String? { readErrors[.signIns] }

    var chatsClosedToLinkedDevices: UInt32 { UInt32(closedLinkedDeviceChats.count) }
    /// Each held chat's history from another of the account's devices, by group id.
    private(set) var historyImports: [String: ChatHistoryImportStateFfi] = [:]
    private(set) var inFlight: Set<Action> = []
    /// The last failed action's message, shown by the surface that made it. Cleared by the next action.
    private(set) var actionError: String?
    /// Result of the most recent explicit "Reset Device Group" attempt (busy, unclear, or success).
    private(set) var resetOutcome: ResetOutcome?
    /// Which sheet the shell presents. Set by the user's actions and by a prompt that needs them.
    var presentedSheet: DeviceLinkSheet?
    /// Per-chat breakdown of chats on this device that cannot yet take linked devices.
    @ObservationIgnored lazy var closedChats: ClosedChatsViewModel = ClosedChatsViewModel(
        accountRef: accountRef,
        accountIdHex: accountIdHex,
        runtime: runtime,
        isAvailable: isAvailable,
        onDidEnable: { [weak self] groupIdHex in
            await self?.refresh(.devices)
            await self?.onDidEnableGroupAccountDevices?(groupIdHex)
        }
    )
    /// Observed: dismissing the post-link sidebar callout hides it immediately and persists per slot.
    private var dismissedPostLinkSlotIds: Set<String> = []
    /// Observed: sign-ins marked "Mine, don't link" stay out of sidebar notices, badges, and alerts.
    private var ignoredSignInSlotIds: Set<String> = []

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let accountIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let noticeStore: LinkedDevicesNoticeFileStore?
    @ObservationIgnored private let requestLedger: DeviceLinkRequestLedger
    @ObservationIgnored private let ownerAuthenticator: any DeviceOwnerAuthenticating
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let linkApprovalDelay: @Sendable () async throws -> Void
    /// Invoked after Settings → Devices enables linked devices for a group so any cached per-group
    /// model updates immediately. Set by `AccountScope` after `init`.
    @ObservationIgnored var onDidEnableGroupAccountDevices: (@MainActor (String) async -> Void)?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var refreshers: [Part: CoalescingRead] = [:]
    /// Prompts the user closed or finished with. A prompt id is local to this runtime and MDK keeps
    /// a finished prompt listed, so this keeps one from re-appearing on the Devices page or sidebar
    /// notice; it is never persisted, and a new request is a new prompt id.
    private var settledPromptIds: Set<String> = []
    /// Per-link (`slotIdHex:linkedAt`) keys of recently linked sibling devices whose sidebar notice
    /// the user dismissed. Keying by `linkedAt` ensures a later re-link of the same slot still alerts.
    private var dismissedRecentlyLinkedKeys: Set<String> = []
    /// Observed revision bumped whenever `requestLedger` changes so sidebar notices re-evaluate.
    private var requestLedgerRevision = 0
    /// Outcome of declining/rejecting an unrecognized or repeated link request, used by the
    /// compromise warning sheet so it never claims a decline succeeded when an FFI call failed and
    /// offers a direct Retry button when needed.
    struct CompromiseSheetState: Equatable {
        var didConfirmDecline: Bool
        var pendingRetryPromptIds: [String]
        var pendingRetrySlotIds: [String]
        /// Captured cohort of prompt IDs that initiated the consolidated repeated-requests action,
        /// preserved across retries so only those prompts are marked handled and newly arriving
        /// prompts during awaits are never silently acknowledged.
        var cohortPromptIds: [String]

        var canRetry: Bool {
            !pendingRetryPromptIds.isEmpty || !pendingRetrySlotIds.isEmpty
        }
    }

    /// Approval state for the prompt currently being reviewed.
    private struct PromptApprovalState: Equatable {
        let promptId: String
        var stage: DeviceLinkPromptApprovalStage
        var isLinkEnabled: Bool
    }
    private(set) var compromiseSheetState: CompromiseSheetState?
    private var promptApproval: PromptApprovalState?
    @ObservationIgnored private var linkEnableTask: Task<Void, Never>?
    /// Tracks whether at least one link snapshot has been installed so startup actions know
    /// whether to run immediately or wait for the initial snapshot load.
    @ObservationIgnored private var hasLoadedLinkSnapshot = false
    private enum PendingStartupAction {
        case openFirstAttentionPrompt
        case handleRepeatedLinkRequests
    }
    /// Set when the user explicitly clicked an inactive profile's sidebar notice before this
    /// scope's first link snapshot loaded. Consumed once on the next snapshot install.
    @ObservationIgnored private var pendingStartupAction: PendingStartupAction?
    @ObservationIgnored private var pendingStartupTask: Task<Void, Never>?
    @ObservationIgnored private var linkSuggestionShown = false
    /// A name for this device the user gave while it had none, to write once the roster lists it:
    /// after the first link this device founds the device group, and only then has a slot to rename.
    /// A name for this device waiting for the roster to list it. `replacesName` when the user typed
    /// it, so it replaces whatever name the entry arrives with; the name picked during linking
    /// yields to one given first. One value, so a newer save replaces both together.
    private struct ThisDeviceName: Equatable {
        let label: String
        let replacesName: Bool
    }
    @ObservationIgnored private let nameRetries: Int
    @ObservationIgnored private let nameRetryDelay: Duration
    /// Observed: while a typed name waits, this device's other settings stay disabled (`isBusy`).
    private var pendingThisDeviceName: ThisDeviceName?
    @ObservationIgnored private var thisDeviceLabelTask: Task<Void, Never>?

    private enum Part: CaseIterable {
        case link, devices, signIns, compromise, keyPackage, historyImports
    }

    /// `isAvailable` overrides the runtime's answer, for previews only.
    /// `nameRetries` bounds how often a held name is retried while the device group is busy, at
    /// `nameRetryDelay` apart.
    init(
        accountRef: String, accountIdHex: String, runtime: (any MarmotRuntime)?,
        noticeStore: LinkedDevicesNoticeFileStore? = nil,
        requestLedger: DeviceLinkRequestLedger? = nil,
        ownerAuthenticator: any DeviceOwnerAuthenticating = LocalAuthenticationDeviceOwnerAuthenticator(),
        now: @escaping @Sendable () -> Date = { Date() },
        linkApprovalDelay: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) },
        isAvailable: Bool? = nil,
        nameRetries: Int = 20, nameRetryDelay: Duration = .seconds(3)
    ) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
        self.noticeStore = noticeStore
        self.requestLedger =
            requestLedger
            ?? DeviceLinkRequestLedger(defaults: AppPreferencesStore.makeDefaultForCurrentProcess().defaults)
        self.ownerAuthenticator = ownerAuthenticator
        self.now = now
        self.linkApprovalDelay = linkApprovalDelay
        self.ignoredSignInSlotIds = noticeStore?.ignoredSignInSlotIds(accountIdHex: self.accountIdHex) ?? []
        self.dismissedRecentlyLinkedKeys =
            noticeStore?.dismissedRecentlyLinkedKeys(accountIdHex: self.accountIdHex) ?? []
        self.isAvailable = isAvailable ?? (runtime?.deviceGroupsEnabled == true)
        self.nameRetries = nameRetries
        self.nameRetryDelay = nameRetryDelay
    }

    // MARK: Derived

    func currentTime() -> Date {
        now()
    }

    /// New unknown sign-ins that still need review (not from before this Mac, not resolved elsewhere,
    /// and not marked "Mine, don't link").
    var reviewableSignIns: [UnrecognizedSignInFfi] {
        DeviceSecurityAlertNotifications.reviewableSignIns(from: signIns, ignoredSlots: ignoredSignInSlotIds)
    }

    var devicesBadgeCount: Int {
        compromiseItems.count + reviewableSignIns.count + attentionPrompts.count
    }

    /// Open link prompts that still need the user's attention.
    var attentionPrompts: [DeviceLinkPromptFfi] {
        openPrompts.filter { DeviceLinkPresentation.needsAttention($0.state) }
    }

    var firstAttentionPrompt: DeviceLinkPromptFfi? {
        attentionPrompts.first
    }

    /// True once at least two unanswered or declined link requests have been recorded for this
    /// account within the past hour. Consolidates repeated prompts into one compromise notice.
    var hasRepeatedLinkRequestsWithinHour: Bool {
        guard isAvailable else { return false }
        _ = requestLedgerRevision
        return requestLedger.recentPromptIds(accountIdHex: accountIdHex, now: now()).count >= 2
    }

    /// Active sibling devices (excluding this Mac and the founding device) linked within the last
    /// 72 hours that have not been dismissed, sorted newest first.
    var recentlyLinkedDevices: [LinkedDeviceFfi] {
        guard isAvailable else { return [] }
        let currentTimestamp = now().timeIntervalSince1970
        return
            devices
            .filter { device in
                !device.isThisDevice
                    && device.linkedBySlotIdHex != nil
                    && device.status == .active
                    && !device.removalPending
                    && !dismissedRecentlyLinkedKeys.contains(
                        LinkedDevicesNoticeFileStore.recentlyLinkedKey(
                            slotIdHex: device.slotIdHex,
                            linkedAt: device.linkedAt
                        )
                    )
                    && device.linkedAt > 0
                    && currentTimestamp - TimeInterval(device.linkedAt) <= Self.recentlyLinkedNoticeWindowSeconds
            }
            .sorted { $0.linkedAt > $1.linkedAt }
    }

    func dismissRecentlyLinkedDevices() {
        let keys = recentlyLinkedDevices.map {
            LinkedDevicesNoticeFileStore.recentlyLinkedKey(slotIdHex: $0.slotIdHex, linkedAt: $0.linkedAt)
        }
        guard !keys.isEmpty else { return }
        dismissedRecentlyLinkedKeys.formUnion(keys)
        noticeStore?.dismissRecentlyLinkedNotices(accountIdHex: accountIdHex, keys: keys)
    }

    func approvalStage(for promptId: String) -> DeviceLinkPromptApprovalStage {
        guard let promptApproval, promptApproval.promptId == promptId else { return .confirmInitiator }
        return promptApproval.stage
    }

    /// True only after the user confirmed "The new device is with me", passed Touch ID / password
    /// authentication, and the 1-second anti-tapjacking delay elapsed after the emoji appeared.
    func isLinkEnabled(for promptId: String) -> Bool {
        guard let promptApproval, promptApproval.promptId == promptId else { return false }
        return promptApproval.stage == .verified && promptApproval.isLinkEnabled
    }

    func isSignInIgnored(_ slotIdHex: String) -> Bool {
        ignoredSignInSlotIds.contains(slotIdHex.lowercased())
    }

    func setSignInIgnored(_ ignored: Bool, slotIdHex: String) {
        let normalized = slotIdHex.lowercased()
        if ignored {
            ignoredSignInSlotIds.insert(normalized)
        } else {
            ignoredSignInSlotIds.remove(normalized)
        }
        noticeStore?.setSignInIgnored(ignored, accountIdHex: accountIdHex, slotIdHex: normalized)
    }

    /// The account's devices other than this one.
    var otherDevices: [LinkedDeviceFfi] { devices.filter { !$0.isThisDevice } }

    /// This Mac's roster entry when it was linked in from another device (never the founding
    /// device, whose `linkedBySlotIdHex` is nil).
    private var linkedThisDevice: LinkedDeviceFfi? {
        guard isAvailable, !startedFresh, !otherDevices.isEmpty,
            let me = thisDevice, me.linkedBySlotIdHex != nil, !me.slotIdHex.isEmpty
        else { return nil }
        return me
    }

    /// Empty-state framing for a Mac that was linked in from another device and currently has no
    /// local chats. Nil on an unlinked or founding device so it keeps the standard "No chats yet"
    /// screen.
    var linkedEmptyState: LinkedEmptyState? {
        guard let me = linkedThisDevice else { return nil }
        return me.addToAllChats ? .syncingOrWaiting : .addToAllChatsDisabled
    }

    /// Post-link chat sync progress reported by the approving device for this Mac, when available.
    var newDeviceChatProgress: LinkChatProgressFfi? {
        if let slot = thisDevice?.slotIdHex.lowercased(), !slot.isEmpty,
            let matching = snapshot.chatProgress.first(where: {
                $0.onNewDevice && $0.slotIdHex.lowercased() == slot
            })
        {
            return matching
        }
        return snapshot.chatProgress.first(where: \.onNewDevice)
    }

    /// Post-link chat add progress on the approving Mac for a newly linked sibling device.
    func chatProgress(forSlotIdHex slotIdHex: String) -> LinkChatProgressFfi? {
        let normalized = slotIdHex.lowercased()
        return snapshot.chatProgress.first {
            !$0.onNewDevice && $0.slotIdHex.lowercased() == normalized
        }
    }

    /// True on a device linked in from another device with "Add to all my chats" enabled until the
    /// user explicitly dismisses the post-link sidebar callout — or MDK reports that every eligible
    /// chat has arrived with zero closed chats left behind.
    var showsPostLinkChatsNotice: Bool {
        guard let me = linkedThisDevice, me.addToAllChats else { return false }
        if let progress = newDeviceChatProgress, progress.remaining == 0 && progress.closed == 0 {
            return false
        }
        let slotKey = me.slotIdHex.lowercased()
        if dismissedPostLinkSlotIds.contains(slotKey) { return false }
        return !(noticeStore?.isPostLinkNoticeDismissed(accountIdHex: accountIdHex, slotIdHex: slotKey) ?? false)
    }

    func dismissPostLinkChatsNotice() {
        guard let me = linkedThisDevice else { return }
        let slotKey = me.slotIdHex.lowercased()
        dismissedPostLinkSlotIds.insert(slotKey)
        noticeStore?.dismissPostLinkNotice(accountIdHex: accountIdHex, slotIdHex: slotKey)
    }

    /// Prompts still worth listing: everything MDK lists that the user has not closed.
    var openPrompts: [DeviceLinkPromptFfi] {
        snapshot.prompts.filter { !settledPromptIds.contains($0.promptId) }
    }

    func prompt(id: String) -> DeviceLinkPromptFfi? {
        snapshot.prompts.first { $0.promptId == id }
    }

    var thisDevice: LinkedDeviceFfi? { devices.first(where: \.isThisDevice) }

    /// A device this one approved hasn't joined yet (`Linking`) while this device is in a device list.
    /// MDK warns that moving this device now can fail that link and skip its chat additions. Every
    /// prompt counts, closed ones included: closing the sheet doesn't finish the link.
    var approvedLinkStillJoining: Bool {
        thisDevice != nil
            && snapshot.prompts.contains { prompt in
                if case .linking = prompt.state { return true }
                return false
            }
    }

    /// This device has no name in the roster yet, or no roster at all (it has never been linked):
    /// the moment to ask for one, so the account's other devices never list it as unnamed.
    var thisDeviceNeedsName: Bool {
        isAvailable && (thisDevice?.label.isEmpty ?? true)
    }

    /// The name to show for imported history's source: the roster's current name for its slot,
    /// then the name MDK reported with the rows. Nil for a backup or a device with no name; the
    /// caller says "another device".
    func deviceName(for source: MessageImportSource) -> String? {
        guard case .device(let slotIdHex, let label) = source else { return nil }
        if let listed = device(slotIdHex: slotIdHex), !listed.label.isEmpty { return listed.label }
        return label.isEmpty ? nil : label
    }

    func historyImportState(groupIdHex: String) -> ChatHistoryImportStateFfi? {
        historyImports[groupIdHex.lowercased()]
    }

    func device(slotIdHex: String?) -> LinkedDeviceFfi? {
        guard let slotIdHex else { return nil }
        return devices.first { $0.slotIdHex == slotIdHex }
    }

    /// A typed name for this device still being written holds its other settings too, as a rename
    /// of any other device does: a change made meanwhile would meet `device_group_busy`.
    func isBusy(_ action: Action) -> Bool {
        if inFlight.contains(action) { return true }
        if case .device(let slotIdHex) = action, pendingThisDeviceName?.replacesName == true,
            slotIdHex == thisDevice?.slotIdHex
        {
            return true
        }
        return false
    }

    // MARK: Lifetime

    /// Subscribes before the first reads, so a change between the two still arrives.
    func start() {
        guard isAvailable, eventsTask == nil, let runtime else { return }
        let events = runtime.events()
        eventsTask = Task { [weak self] in
            await self?.refreshAll()
            await self?.observe(events)
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
        thisDeviceLabelTask?.cancel()
        thisDeviceLabelTask = nil
        pendingStartupTask?.cancel()
        pendingStartupTask = nil
        resetPromptApproval()
        pendingStartupAction = nil
        compromiseSheetState = nil
        for refresher in refreshers.values { refresher.cancel() }
        refreshers.removeAll()
        presentedSheet = nil
    }

    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for part in Part.allCases {
                group.addTask { await self.refresh(part) }
            }
        }
    }

    /// Re-reads the device list and its un-evented `chatsClosedToLinkedDevices` count (e.g. when
    /// opening a link prompt after joining an older chat).
    func refreshDevices() async {
        await refresh(.devices)
    }

    // MARK: This device asks to be linked

    func startLink() async {
        guard isAvailable else { return }
        actionError = nil
        presentedSheet = .newDevice
        await perform(.startLink) { runtime, accountRef in
            do {
                return try await runtime.startDeviceLink(accountRef: accountRef)
            } catch MarmotKitError.Refused(let code) where code == "key_package_not_published" {
                // The request names a published KeyPackage this device has not joined a group by:
                // publish one and ask again, rather than sending the user to Developer mode.
                _ = try await runtime.rotateKeyPackage(accountRef: accountRef)
                return try await runtime.startDeviceLink(accountRef: accountRef)
            }
        }
    }

    func confirmMatch() async {
        await perform(.confirmMatch) { runtime, accountRef in
            try await runtime.confirmDeviceLinkMatch(accountRef: accountRef)
        }
    }

    /// On the new device: reports that the verification emoji differ so both devices end with
    /// `.codesDiffer`.
    func reportMismatch() async {
        await perform(.reportMismatch) { runtime, accountRef in
            try await runtime.reportDeviceLinkMismatch(accountRef: accountRef)
        }
    }

    /// Cancels an in-progress link request from this new device.
    func cancelLink() async {
        await perform(.cancelLink) { runtime, accountRef in
            try await runtime.cancelDeviceLink(accountRef: accountRef)
        }
    }

    /// Only a new device can start a link, so the device already set up explains how and waits.
    func showAddNewDevice() {
        guard isAvailable else { return }
        presentedSheet = .addNewDevice
    }

    func showNewDeviceLink() {
        guard snapshot.newDevice != nil else { return }
        presentedSheet = .newDevice
    }

    // MARK: Another device asks this one

    /// `thisDeviceLabel` names this device too, when it had no name: written once the link has
    /// made this device's roster entry (see `nameThisDevice`).
    ///
    /// Refuses to run unless the user confirmed "The new device is with me", passed Touch ID or
    /// macOS password verification, and waited through the anti-tapjacking delay.
    func link(
        promptId: String, label: String, addToAllChats: Bool, bringHistory: Bool, thisDeviceLabel: String? = nil
    ) async {
        guard isLinkEnabled(for: promptId) else { return }
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // Trade-off: an authenticated successful link clears prior recent entries captured before
        // the link starts (preventing a user's own earlier timeouts from stranding the alarm after
        // they succeed), while never swallowing a brand-new prompt arriving during the call.
        let preLinkCohort = requestLedger.recentPromptIds(accountIdHex: accountIdHex, now: now())
        let linked = await perform(.link(promptId: promptId)) { runtime, accountRef in
            try await runtime.linkDevice(
                accountRef: accountRef, promptId: promptId, label: label, addToAllChats: addToAllChats,
                bringHistory: bringHistory)
        }
        if linked {
            if requestLedger.markHandled(preLinkCohort.union([promptId]), accountIdHex: accountIdHex) {
                requestLedgerRevision += 1
            }
            if let thisDeviceLabel, DeviceLinkPresentation.isValidLabel(thisDeviceLabel) {
                nameThisDevice(thisDeviceLabel)
            }
        }
    }

    /// Confirms the user has the new device in front of them and requires Touch ID or the macOS
    /// account password before revealing the verification emoji.
    @discardableResult
    func confirmNewDeviceIsWithMe(promptId: String) async -> Bool {
        guard isAvailable, prompt(id: promptId) != nil else { return false }
        let action = Action.authenticatePrompt(promptId: promptId)
        guard !isBusy(action), approvalStage(for: promptId) == .confirmInitiator else { return false }

        inFlight.insert(action)
        actionError = nil
        linkEnableTask?.cancel()
        linkEnableTask = nil
        let pendingState = PromptApprovalState(promptId: promptId, stage: .authenticating, isLinkEnabled: false)
        promptApproval = pendingState
        defer { inFlight.remove(action) }

        let result = await ownerAuthenticator.authenticate(
            localizedReason: L10n.string("verify your identity to link a new device")
        )
        guard !Task.isCancelled, promptApproval == pendingState, let current = prompt(id: promptId) else {
            return false
        }

        switch result {
        case .authenticated:
            // Do not mark the prompt handled here: if the user sees mismatched emoji and declines
            // (or the prompt ends with `.codesDiffer`), it must still count in the repeat ledger.
            promptApproval = PromptApprovalState(promptId: promptId, stage: .verified, isLinkEnabled: false)
            if case .comparing = current.state {
                armLinkEnableDelayIfNeeded(for: promptId)
            }
            return true
        case .cancelled:
            promptApproval = PromptApprovalState(promptId: promptId, stage: .confirmInitiator, isLinkEnabled: false)
            return false
        case .failed(let message):
            promptApproval = PromptApprovalState(promptId: promptId, stage: .confirmInitiator, isLinkEnabled: false)
            actionError = message
            return false
        }
    }

    /// Handles "I didn't start this" and "Someone asked me to do this" on a link prompt: declines the
    /// request immediately, rejects the sign-in whenever a slot is known or unambiguously
    /// discoverable from the pre-action sign-in cohort (handling `.preparing` where `slotIdHex` is
    /// nil), and always shows the compromise warning with honest error/retry feedback if any FFI
    /// call failed.
    func reportUnrecognizedLinkRequest(promptId: String) async {
        guard isAvailable, let runtime else { return }
        let action = Action.reportUnrecognizedLink(promptId: promptId)
        guard !isBusy(action) else { return }

        inFlight.insert(action)
        actionError = nil
        defer { inFlight.remove(action) }

        let targetPrompt = prompt(id: promptId)
        let promptSlotId = targetPrompt?.slotIdHex
        let occurredAt =
            targetPrompt.map { DeviceLinkPresentation.promptOccurredAt(for: $0, fallback: now()) } ?? now()
        // Resolve any fallback sign-in slot BEFORE awaiting decline so a legitimate sign-in
        // arriving during the decline await can never be targeted by fallback.
        let slotToReject = await resolveSlotIdToReject(preferredSlotIdHex: promptSlotId, runtime: runtime)

        var failedPromptIds: [String] = []
        var failedSlotIds: [String] = []
        var firstError: Error?
        var declined = false

        do {
            _ = try await runtime.declineDeviceLink(accountRef: accountRef, promptId: promptId)
            declined = true
        } catch let error where isUnknownPromptRefusal(error) {
            declined = true
        } catch is CancellationError {
            return
        } catch {
            firstError = error
            failedPromptIds.append(promptId)
        }

        if failedPromptIds.isEmpty {
            settledPromptIds.insert(promptId)
            if requestLedger.record(
                promptId: promptId,
                slotIdHex: promptSlotId,
                accountIdHex: accountIdHex,
                occurredAt: occurredAt,
                now: now()
            ) {
                requestLedgerRevision += 1
            }
        }

        if let slotToReject {
            do {
                try await runtime.answerSignIn(accountRef: accountRef, slotIdHex: slotToReject, response: .reject)
            } catch is CancellationError {
                return
            } catch {
                if firstError == nil { firstError = error }
                failedSlotIds.append(slotToReject)
            }
        }

        actionError = firstError.map(DeviceLinkPresentation.errorMessage(for:))
        compromiseSheetState = CompromiseSheetState(
            didConfirmDecline: firstError == nil && declined,
            pendingRetryPromptIds: failedPromptIds,
            pendingRetrySlotIds: failedSlotIds,
            cohortPromptIds: []
        )
        resetPromptApproval()
        presentedSheet = .compromiseWarning

        await refresh(.link)
        await refresh(.signIns)
        await refresh(.compromise)
    }

    /// Dismisses the consolidated repeated-requests warning when the user confirms those earlier
    /// attempts were their own ("It was me"): marks only the currently recorded cohort as handled,
    /// without rejecting any sign-in or declining any live incoming prompt.
    func dismissRepeatedLinkRequests() {
        let cohort = requestLedger.recentPromptIds(accountIdHex: accountIdHex, now: now())
        if requestLedger.markHandled(cohort, accountIdHex: accountIdHex) {
            requestLedgerRevision += 1
        }
    }

    /// Handles the consolidated "Repeated link requests: someone may have your key" sidebar notice:
    /// captures the current cohort of unresolved attention prompts, recent recorded prompts, and
    /// candidate sign-in slots before awaiting declines, declines all unresolved attention prompts
    /// (including locally closed ones), rejects all known slots associated with the cohort
    /// (including ended prompts), marks only that captured cohort handled once confirmed, and opens
    /// the compromise warning.
    func handleRepeatedLinkRequests() async {
        guard isAvailable, let runtime, !isBusy(.handleRepeatedLinkRequests) else { return }
        inFlight.insert(.handleRepeatedLinkRequests)
        actionError = nil
        defer { inFlight.remove(.handleRepeatedLinkRequests) }

        let currentTime = now()
        let activePrompts = snapshot.prompts.filter { DeviceLinkPresentation.needsAttention($0.state) }
        let recentEntries = requestLedger.recentEntries(accountIdHex: accountIdHex, now: currentTime)
        var cohortPromptIds: [String] = []
        for id in activePrompts.map(\.promptId) + recentEntries.map(\.promptId) where !cohortPromptIds.contains(id) {
            cohortPromptIds.append(id)
        }
        let cohortSet = Set(cohortPromptIds)

        var slotsToReject: [String] = []
        for prompt in snapshot.prompts where cohortSet.contains(prompt.promptId) {
            if let slot = prompt.slotIdHex, !slot.isEmpty, !slotsToReject.contains(slot) {
                slotsToReject.append(slot)
            }
        }
        for entry in recentEntries {
            if let slot = entry.slotIdHex, !slot.isEmpty, !slotsToReject.contains(slot) {
                slotsToReject.append(slot)
            }
        }
        // Resolve any fallback sign-in slot BEFORE awaiting declines so a sign-in arriving while
        // declines are in flight is never rejected as part of this earlier cohort.
        if slotsToReject.isEmpty,
            let fallbackSlot = await resolveSlotIdToReject(preferredSlotIdHex: nil, runtime: runtime)
        {
            slotsToReject.append(fallbackSlot)
        }

        var failedPromptIds: [String] = []
        var failedSlotIds: [String] = []
        var firstError: Error?
        var declinedAny = false

        for prompt in activePrompts {
            do {
                _ = try await runtime.declineDeviceLink(accountRef: accountRef, promptId: prompt.promptId)
                settledPromptIds.insert(prompt.promptId)
                declinedAny = true
            } catch let error where isUnknownPromptRefusal(error) {
                settledPromptIds.insert(prompt.promptId)
                declinedAny = true
            } catch is CancellationError {
                return
            } catch {
                if firstError == nil { firstError = error }
                failedPromptIds.append(prompt.promptId)
            }
        }
        for slot in slotsToReject {
            do {
                try await runtime.answerSignIn(accountRef: accountRef, slotIdHex: slot, response: .reject)
            } catch is CancellationError {
                return
            } catch {
                if firstError == nil { firstError = error }
                failedSlotIds.append(slot)
            }
        }

        if failedPromptIds.isEmpty && failedSlotIds.isEmpty {
            if requestLedger.markHandled(cohortPromptIds, accountIdHex: accountIdHex) {
                requestLedgerRevision += 1
            }
        }

        actionError = firstError.map(DeviceLinkPresentation.errorMessage(for:))
        compromiseSheetState = CompromiseSheetState(
            didConfirmDecline: firstError == nil && declinedAny,
            pendingRetryPromptIds: failedPromptIds,
            pendingRetrySlotIds: failedSlotIds,
            cohortPromptIds: cohortPromptIds
        )
        resetPromptApproval()
        presentedSheet = .compromiseWarning

        await refresh(.link)
        await refresh(.signIns)
        await refresh(.compromise)
    }

    /// Retries any prompt declines or sign-in rejections that failed when entering the compromise
    /// warning sheet, preserving the original cohort so newly arriving prompts are never swallowed
    /// while picking up any slot that became known for an original retry prompt.
    func retryCompromiseAction() async {
        guard isAvailable, let runtime, let state = compromiseSheetState, state.canRetry,
            !isBusy(.handleRepeatedLinkRequests)
        else { return }
        inFlight.insert(.handleRepeatedLinkRequests)
        actionError = nil
        defer { inFlight.remove(.handleRepeatedLinkRequests) }

        var slotsToReject = state.pendingRetrySlotIds
        for promptId in state.pendingRetryPromptIds {
            if let slot = prompt(id: promptId)?.slotIdHex, !slot.isEmpty, !slotsToReject.contains(slot) {
                slotsToReject.append(slot)
            }
        }

        var remainingPromptIds: [String] = []
        var remainingSlotIds: [String] = []
        var firstError: Error?
        var declinedAny = state.didConfirmDecline

        for promptId in state.pendingRetryPromptIds {
            let targetPrompt = prompt(id: promptId)
            let occurredAt =
                targetPrompt.map { DeviceLinkPresentation.promptOccurredAt(for: $0, fallback: now()) }
                ?? now()
            do {
                _ = try await runtime.declineDeviceLink(accountRef: accountRef, promptId: promptId)
                settledPromptIds.insert(promptId)
                declinedAny = true
                if state.cohortPromptIds.isEmpty,
                    requestLedger.record(
                        promptId: promptId,
                        slotIdHex: targetPrompt?.slotIdHex,
                        accountIdHex: accountIdHex,
                        occurredAt: occurredAt,
                        now: now()
                    )
                {
                    requestLedgerRevision += 1
                }
            } catch let error where isUnknownPromptRefusal(error) {
                settledPromptIds.insert(promptId)
                declinedAny = true
                if state.cohortPromptIds.isEmpty,
                    requestLedger.record(
                        promptId: promptId,
                        slotIdHex: targetPrompt?.slotIdHex,
                        accountIdHex: accountIdHex,
                        occurredAt: occurredAt,
                        now: now()
                    )
                {
                    requestLedgerRevision += 1
                }
            } catch is CancellationError {
                return
            } catch {
                if firstError == nil { firstError = error }
                remainingPromptIds.append(promptId)
            }
        }
        for slotId in slotsToReject {
            do {
                try await runtime.answerSignIn(accountRef: accountRef, slotIdHex: slotId, response: .reject)
            } catch is CancellationError {
                return
            } catch {
                if firstError == nil { firstError = error }
                remainingSlotIds.append(slotId)
            }
        }

        if remainingPromptIds.isEmpty && remainingSlotIds.isEmpty && !state.cohortPromptIds.isEmpty {
            if requestLedger.markHandled(state.cohortPromptIds, accountIdHex: accountIdHex) {
                requestLedgerRevision += 1
            }
        }

        actionError = firstError.map(DeviceLinkPresentation.errorMessage(for:))
        compromiseSheetState = CompromiseSheetState(
            didConfirmDecline: firstError == nil && declinedAny,
            pendingRetryPromptIds: remainingPromptIds,
            pendingRetrySlotIds: remainingSlotIds,
            cohortPromptIds: state.cohortPromptIds
        )

        await refresh(.link)
        await refresh(.signIns)
        await refresh(.compromise)
    }

    /// Names this device in the roster. It may have no entry yet (the link that founds the device
    /// group is still settling) or the group may be busy with an earlier change, so the name is
    /// held and written once the roster lists this device, retrying `device_group_busy` a while.
    /// A name someone else gives this device first stands.
    func nameThisDevice(_ label: String) {
        nameThisDevice(label, replacingName: false)
    }

    /// Name This Mac's Save: writes the name over whatever this device's roster entry has (iOS's
    /// "New Device"), once the roster lists it. Every save goes through the one writer that holds
    /// names, so a second save while the first is still being written is written after it rather
    /// than racing it for the device group.
    /// An empty name clears it, as MDK allows. False when the name can't be saved (too long).
    @discardableResult
    func saveThisDeviceName(_ label: String) -> Bool {
        nameThisDevice(label, replacingName: true)
    }

    @discardableResult
    private func nameThisDevice(_ label: String, replacingName: Bool) -> Bool {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a typed name may be empty, to clear it; linking's automatic name never is.
        let acceptable = label.isEmpty ? replacingName : DeviceLinkPresentation.isValidLabel(label)
        guard isAvailable, acceptable else { return false }
        pendingThisDeviceName = ThisDeviceName(label: label, replacesName: replacingName)
        writePendingThisDeviceLabel()
        return true
    }

    /// Writes held names until none is left. Each pass handles the name it started with and clears
    /// only that one, so a name saved while a pass awaits is handled next rather than dropped.
    private func writePendingThisDeviceLabel() {
        guard thisDeviceLabelTask == nil, pendingThisDeviceName != nil, let runtime else { return }
        thisDeviceLabelTask = Task { [weak self] in
            var waitFirst = false
            var lastBusy: Error?
            for _ in 0..<(self?.nameRetries ?? 0) {
                guard let self, !Task.isCancelled, let request = self.pendingThisDeviceName else { break }
                if waitFirst { try? await Task.sleep(for: self.nameRetryDelay) }
                waitFirst = false
                await self.refresh(.devices)
                // Replaced during the read: handle the newer one.
                guard request == self.pendingThisDeviceName else { continue }
                guard let me = self.thisDevice else {
                    waitFirst = true
                    lastBusy = nil
                    continue
                }
                // Already this name, or named meanwhile (here or on another device) and that name
                // stands because the user didn't type this one.
                if me.label == request.label || !(me.label.isEmpty || request.replacesName) {
                    self.settleThisDeviceName(request)
                    continue
                }
                do {
                    try await runtime.renameLinkedDevice(
                        accountRef: self.accountRef, slotIdHex: me.slotIdHex, label: request.label)
                    // A typed name that saved answers any earlier one that didn't.
                    if request.replacesName { self.actionError = nil }
                    lastBusy = nil
                    self.settleThisDeviceName(request)
                    await self.refresh(.devices)
                } catch MarmotKitError.Refused(let code) where code == "device_group_busy" {
                    waitFirst = true
                    lastBusy = MarmotKitError.Refused(code: code)
                } catch {
                    // A name the user typed says why it wasn't saved, unless a newer one has
                    // replaced it; the automatic one stays quiet.
                    if request.replacesName, self.pendingThisDeviceName == request {
                        self.actionError = DeviceLinkPresentation.errorMessage(for: error)
                    }
                    self.settleThisDeviceName(request)
                }
            }
            guard let self else { return }
            self.thisDeviceLabelTask = nil
            // Out of retries with the group still busy: let the name go, and a typed one says why,
            // so Save and this device's settings come back for another try.
            if !Task.isCancelled, let request = self.pendingThisDeviceName, let lastBusy {
                if request.replacesName { self.actionError = DeviceLinkPresentation.errorMessage(for: lastBusy) }
                self.settleThisDeviceName(request)
            }
        }
    }

    private func settleThisDeviceName(_ request: ThisDeviceName) {
        if pendingThisDeviceName == request { pendingThisDeviceName = nil }
    }

    /// On the signed-in device: reports that the verification emoji differ so both devices show
    /// `.codesDiffer`. Leaves the prompt open on its ended `.codesDiffer` state and records the
    /// refusal once in the repeat ledger.
    func reportPromptMismatch(promptId: String) async {
        let targetPrompt = prompt(id: promptId)
        let occurredAt =
            targetPrompt.map { DeviceLinkPresentation.promptOccurredAt(for: $0, fallback: now()) }
            ?? now()
        let reported = await perform(.reportPromptMismatch(promptId: promptId)) { runtime, accountRef in
            try await runtime.reportDeviceLinkPromptMismatch(accountRef: accountRef, promptId: promptId)
        }
        if reported {
            if requestLedger.record(
                promptId: promptId,
                slotIdHex: targetPrompt?.slotIdHex,
                accountIdHex: accountIdHex,
                occurredAt: occurredAt,
                now: now()
            ) {
                requestLedgerRevision += 1
            }
        }
    }

    func decline(promptId: String) async {
        let targetPrompt = prompt(id: promptId)
        let occurredAt =
            targetPrompt.map { DeviceLinkPresentation.promptOccurredAt(for: $0, fallback: now()) }
            ?? now()
        let declined = await perform(.decline(promptId: promptId)) { runtime, accountRef in
            try await runtime.declineDeviceLink(accountRef: accountRef, promptId: promptId)
        }
        if declined {
            if requestLedger.record(
                promptId: promptId,
                slotIdHex: targetPrompt?.slotIdHex,
                accountIdHex: accountIdHex,
                occurredAt: occurredAt,
                now: now()
            ) {
                requestLedgerRevision += 1
            }
            closePrompt(promptId)
        }
    }

    func showPrompt(_ promptId: String) {
        actionError = nil
        compromiseSheetState = nil
        resetPromptApproval()
        promptApproval = PromptApprovalState(promptId: promptId, stage: .confirmInitiator, isLinkEnabled: false)
        presentedSheet = .prompt(id: promptId)
    }

    /// Opens the first attention prompt once loaded, used only after an explicit user click on
    /// another profile's link-request notice.
    func requestOpenFirstAttentionPrompt() {
        guard isAvailable else { return }
        if let first = firstAttentionPrompt {
            showPrompt(first.promptId)
        } else {
            pendingStartupAction = .openFirstAttentionPrompt
        }
    }

    /// Runs the repeated-link-requests compromise flow immediately if loaded, or once the initial
    /// link snapshot loads, used only after an explicit user click on another profile's
    /// repeated-requests notice.
    func requestHandleRepeatedLinkRequests() {
        guard isAvailable else { return }
        if hasLoadedLinkSnapshot {
            pendingStartupAction = nil
            pendingStartupTask?.cancel()
            pendingStartupTask = Task { [weak self] in
                await self?.handleRepeatedLinkRequests()
            }
        } else {
            pendingStartupAction = .handleRepeatedLinkRequests
        }
    }

    /// Closes a prompt's sheet without answering it. A prompt still linking carries on; closing a
    /// prompt never auto-opens another prompt sheet.
    func closePrompt(_ promptId: String) {
        if let prompt = prompt(id: promptId), DeviceLinkPresentation.needsAttention(prompt.state) {
            let occurredAt = DeviceLinkPresentation.promptOccurredAt(for: prompt, fallback: now())
            if requestLedger.record(
                promptId: promptId,
                slotIdHex: prompt.slotIdHex,
                accountIdHex: accountIdHex,
                occurredAt: occurredAt,
                now: now()
            ) {
                requestLedgerRevision += 1
            }
        }
        settledPromptIds.insert(promptId)
        if presentedSheet == .prompt(id: promptId) {
            presentedSheet = nil
            resetPromptApproval()
        }
    }

    func closeSheet() {
        switch presentedSheet {
        case .prompt(let id):
            closePrompt(id)
        case .compromiseWarning:
            presentedSheet = nil
            compromiseSheetState = nil
            actionError = nil
            resetPromptApproval()
        case .newDevice, .linkSuggestion, .addNewDevice, nil:
            presentedSheet = nil
        }
    }

    // MARK: Suggesting a link after sign-in

    /// Sign-ins of this profile from before this device that the user has not answered yet.
    var earlierSignIns: [UnrecognizedSignInFfi] {
        signIns.filter { $0.beforeThisDevice && $0.state == .prompt }
    }

    /// The profile is already signed in elsewhere and this device is in no device list yet, the way
    /// a freshly signed-in device is. Like Signal or Element after a new login, offer to link.
    var suggestsLinking: Bool {
        isAvailable && otherDevices.isEmpty && !startedFresh && snapshot.newDevice == nil
            && !earlierSignIns.isEmpty
    }

    /// Opens the suggestion once per signed-in session, and only when nothing else is on screen. The
    /// shell calls this once setup has finished: before that this device has no published KeyPackage
    /// for a link request to name.
    func presentLinkSuggestionIfNeeded() {
        guard !linkSuggestionShown, presentedSheet == nil, suggestsLinking else { return }
        linkSuggestionShown = true
        presentedSheet = .linkSuggestion
    }

    // MARK: Devices

    @discardableResult
    func rename(slotIdHex: String, label: String) async -> Bool {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // This Mac's name has one writer, shared with Name This Mac, so a rename from Settings can't
        // be overwritten by an older name still waiting there.
        if slotIdHex == thisDevice?.slotIdHex {
            return saveThisDeviceName(label)
        }
        return await performDevice(slotIdHex) { runtime, accountRef in
            try await runtime.renameLinkedDevice(accountRef: accountRef, slotIdHex: slotIdHex, label: label)
        }
    }

    /// The roster refresh after the shared name writer finishes supplies this Mac’s saved label.
    func waitForThisDeviceNameWrite() async {
        await thisDeviceLabelTask?.value
    }

    func update(
        slotIdHex: String, addToAllChats: Bool? = nil, bringHistory: Bool? = nil, keepWhileInactive: Bool? = nil
    ) async {
        await performDevice(slotIdHex) { runtime, accountRef in
            try await runtime.updateLinkedDeviceSettings(
                accountRef: accountRef, slotIdHex: slotIdHex, addToAllChats: addToAllChats,
                bringHistory: bringHistory, keepWhileInactive: keepWhileInactive)
        }
    }

    @discardableResult
    func remove(slotIdHex: String) async -> Bool {
        let action = Action.device(slotIdHex: slotIdHex)
        guard isAvailable, let runtime, !isBusy(action) else { return false }
        inFlight.insert(action)
        actionError = nil
        defer { inFlight.remove(action) }

        let auth = await ownerAuthenticator.authenticate(
            localizedReason: L10n.string("remove a linked device")
        )
        guard !Task.isCancelled else { return false }
        switch auth {
        case .authenticated:
            break
        case .cancelled:
            return false
        case .failed(let message):
            actionError = message
            return false
        }

        let succeeded: Bool
        do {
            try await runtime.removeLinkedDevice(accountRef: accountRef, slotIdHex: slotIdHex)
            succeeded = true
        } catch is CancellationError {
            succeeded = false
        } catch {
            actionError = DeviceLinkPresentation.errorMessage(for: error)
            succeeded = false
        }
        await refresh(.devices)
        return succeeded
    }

    /// Discards this device's local copy of the hidden device group and publishes a fresh
    /// KeyPackage, the two steps MDK requires before a fresh link. The link itself is the user's
    /// next step. Reports busy, unclear, and success outcomes explicitly.
    func resetForRepair() async {
        guard let runtime else { return }
        guard !inFlight.contains(.reset) else { return }
        inFlight.insert(.reset)
        actionError = nil
        resetOutcome = nil
        defer { inFlight.remove(.reset) }
        var resetCompleted = false
        do {
            let newSnapshot = try await runtime.resetDeviceGroupForRepair(accountRef: accountRef)
            resetCompleted = true
            install(newSnapshot)
            _ = try await runtime.rotateKeyPackage(accountRef: accountRef)
            resetOutcome = .succeeded
        } catch is CancellationError {
            if resetCompleted {
                resetOutcome = .unclear(
                    L10n.string(
                        "The device group was reset, but publishing a fresh key package didn’t finish. Check your connection and try linking again."
                    )
                )
            }
        } catch let error as MarmotKitError {
            if case .Refused(let code) = error, code == "device_group_busy" {
                resetOutcome = .busy
            } else if resetCompleted {
                resetOutcome = .unclear(
                    L10n.string(
                        "The device group was reset, but publishing a fresh key package didn’t finish. Check your connection and try linking again."
                    )
                )
            } else {
                let message = DeviceLinkPresentation.errorMessage(for: error)
                resetOutcome = .unclear(message)
                actionError = message
            }
        } catch {
            let message = DeviceLinkPresentation.errorMessage(for: error)
            resetOutcome = .unclear(message)
            actionError = message
        }
        // The reset may have gone through even if the KeyPackage didn't: read what it left.
        await refresh(.link)
        await refresh(.devices)
    }

    func dismissMoveSibling(moveId: String, slotIdHex: String) async {
        await perform(.moveSibling(slotIdHex: slotIdHex)) { runtime, accountRef in
            try await runtime.dismissDeviceGroupMoveSibling(
                accountRef: accountRef, moveId: moveId, slotIdHex: slotIdHex)
        }
    }

    // MARK: Sign-ins and the compromise warning

    func answer(slotIdHex: String, response: SignInResponseFfi) async {
        await run(.signIn(slotIdHex: slotIdHex)) { runtime, accountRef in
            try await runtime.answerSignIn(accountRef: accountRef, slotIdHex: slotIdHex, response: response)
        }
        await refresh(.signIns)
    }

    /// A check that fails is reported with the list rather than as `actionError`: an empty list would
    /// otherwise still read as an all-clear.
    func checkSignIns() async {
        await run(.checkSignIns) { runtime, accountRef in
            do {
                signIns = try await runtime.checkSignIns(accountRef: accountRef)
                readErrors[.signIns] = nil
            } catch is CancellationError {
            } catch {
                readErrors[.signIns] = DeviceLinkPresentation.errorMessage(for: error)
            }
        }
    }

    func startFresh() async {
        await run(.startFresh) { runtime, accountRef in
            try await runtime.startFresh(accountRef: accountRef)
        }
        await refresh(.signIns)
        await refresh(.devices)
    }

    func dismissCompromiseWarning() async {
        await run(.dismissCompromise) { runtime, accountRef in
            try await runtime.dismissCompromiseWarning(accountRef: accountRef)
        }
        await refresh(.compromise)
    }

    // MARK: Plumbing

    /// Runs a linking call that answers with a snapshot, then shows the snapshot as read afterwards.
    /// True when it succeeded.
    ///
    /// The reply itself is never installed: the call's own `DeviceLinkChanged` can be read before
    /// the reply lands, so the reply may be older than what is showing. The coalesced read is the
    /// one writer, and a read that fails keeps the last good snapshot.
    @discardableResult
    private func perform(
        _ action: Action,
        _ body: @MainActor (any MarmotRuntime, String) async throws -> DeviceLinkSnapshotFfi
    ) async -> Bool {
        guard await run(action, body) != nil else { return false }
        await refresh(.link)
        return true
    }

    @discardableResult
    private func performDevice(
        _ slotIdHex: String,
        _ body: @MainActor (any MarmotRuntime, String) async throws -> Void
    ) async -> Bool {
        let succeeded = await run(.device(slotIdHex: slotIdHex), body) != nil
        // The roster change lands through the device group; `LinkedDevicesChanged` follows, but a
        // re-read now shows `removal_pending` and the new label without waiting for it.
        await refresh(.devices)
        return succeeded
    }

    /// Runs one user action, at most one of each kind at a time. Nil when it did not succeed; its
    /// failure is `actionError`.
    @discardableResult
    private func run<Value>(
        _ action: Action,
        _ body: @MainActor (any MarmotRuntime, String) async throws -> Value
    ) async -> Value? {
        guard isAvailable, let runtime, !isBusy(action) else { return nil }
        inFlight.insert(action)
        actionError = nil
        defer { inFlight.remove(action) }
        do {
            return try await body(runtime, accountRef)
        } catch is CancellationError {
            return nil
        } catch {
            actionError = DeviceLinkPresentation.errorMessage(for: error)
            return nil
        }
    }

    private func install(_ next: DeviceLinkSnapshotFfi) {
        hasLoadedLinkSnapshot = true
        snapshot = next
        syncRequestLedger(with: next.prompts)
        if case .prompt(let id) = presentedSheet, prompt(id: id) == nil {
            presentedSheet = nil
            resetPromptApproval()
        }
        if var approval = promptApproval, approval.stage == .verified {
            if case .comparing = prompt(id: approval.promptId)?.state {
                if !approval.isLinkEnabled {
                    armLinkEnableDelayIfNeeded(for: approval.promptId)
                }
            } else {
                linkEnableTask?.cancel()
                linkEnableTask = nil
                if approval.isLinkEnabled {
                    approval.isLinkEnabled = false
                    promptApproval = approval
                }
            }
        }
        if let startupAction = pendingStartupAction {
            pendingStartupAction = nil
            switch startupAction {
            case .openFirstAttentionPrompt:
                if let first = firstAttentionPrompt {
                    showPrompt(first.promptId)
                }
            case .handleRepeatedLinkRequests:
                pendingStartupTask?.cancel()
                pendingStartupTask = Task { [weak self] in
                    await self?.handleRepeatedLinkRequests()
                }
            }
            return
        }
        // Only the user-initiated Add a New Device sheet ("Waiting for a request…") transitions
        // automatically when a request arrives. Requests never open a sheet on their own.
        if presentedSheet == .addNewDevice, let first = firstAttentionPrompt {
            showPrompt(first.promptId)
        }
    }

    private func syncRequestLedger(with prompts: [DeviceLinkPromptFfi]) {
        let currentTime = now()
        var changed = false
        for prompt in prompts {
            if DeviceLinkPresentation.isApprovedPromptState(prompt.state) {
                if requestLedger.markHandled([prompt.promptId], accountIdHex: accountIdHex) {
                    changed = true
                }
            } else if DeviceLinkPresentation.isEndedUnansweredOrDeclinedPromptState(prompt.state) {
                let occurredAt = DeviceLinkPresentation.promptOccurredAt(for: prompt, fallback: currentTime)
                if requestLedger.record(
                    promptId: prompt.promptId,
                    slotIdHex: prompt.slotIdHex,
                    accountIdHex: accountIdHex,
                    occurredAt: occurredAt,
                    now: currentTime
                ) {
                    changed = true
                }
            }
        }
        if changed {
            requestLedgerRevision += 1
        }
    }

    private func armLinkEnableDelayIfNeeded(for promptId: String) {
        guard let approval = promptApproval,
            approval.promptId == promptId,
            approval.stage == .verified,
            !approval.isLinkEnabled,
            linkEnableTask == nil
        else { return }
        let delay = linkApprovalDelay
        linkEnableTask = Task { [weak self] in
            do {
                try await delay()
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            if var current = self.promptApproval,
                current.promptId == promptId,
                current.stage == .verified
            {
                current.isLinkEnabled = true
                self.promptApproval = current
            }
            self.linkEnableTask = nil
        }
    }

    private func resetPromptApproval() {
        linkEnableTask?.cancel()
        linkEnableTask = nil
        promptApproval = nil
    }

    private func isUnknownPromptRefusal(_ error: Error) -> Bool {
        if case MarmotKitError.Refused(let code) = error {
            return code == "unknown_prompt"
        }
        return false
    }

    private func resolveSlotIdToReject(
        preferredSlotIdHex: String?,
        runtime: any MarmotRuntime
    ) async -> String? {
        if let preferredSlotIdHex, !preferredSlotIdHex.isEmpty {
            return preferredSlotIdHex
        }
        let freshSignIns = (try? await runtime.unrecognizedSignIns(accountRef: accountRef)) ?? signIns
        let candidates = DeviceSecurityAlertNotifications.reviewableSignIns(
            from: freshSignIns,
            ignoredSlots: ignoredSignInSlotIds
        )
        return candidates.count == 1 ? candidates[0].slotIdHex : nil
    }

    private func refresh(_ part: Part) async {
        guard isAvailable else { return }
        let refresher: CoalescingRead
        if let existing = refreshers[part] {
            refresher = existing
        } else {
            refresher = CoalescingRead { [weak self] in await self?.readOnce(part) }
            refreshers[part] = refresher
        }
        await refresher.run()
    }

    private func readOnce(_ part: Part) async {
        guard let runtime else { return }
        do {
            switch part {
            case .link:
                let next = try await runtime.deviceLinkSnapshot(accountRef: accountRef)
                try Task.checkCancellation()
                install(next)
            case .devices:
                let next = try await runtime.linkedDevices(accountRef: accountRef)
                // Not evented: MDK asks hosts to read these when showing the device list.
                let closed = try await runtime.chatsClosedToLinkedDevices(accountRef: accountRef)
                let leftover = try await runtime.removedDeviceLeftoverChats(accountRef: accountRef)
                let fresh = try await runtime.startedFresh(accountRef: accountRef)
                try Task.checkCancellation()
                devices = next
                closedLinkedDeviceChats = closed
                removedDeviceLeftoverChats = leftover
                startedFresh = fresh
                // A name held for this device gets written once the roster lists it.
                if pendingThisDeviceName != nil { writePendingThisDeviceLabel() }
            case .signIns:
                let next = try await runtime.unrecognizedSignIns(accountRef: accountRef)
                try Task.checkCancellation()
                signIns = next
            case .compromise:
                let next = try await runtime.compromiseWarning(accountRef: accountRef)
                try Task.checkCancellation()
                compromiseItems = next
            case .keyPackage:
                let next = try await runtime.keyPackageRefreshOverdue(accountRef: accountRef)
                try Task.checkCancellation()
                keyPackageRefreshOverdue = next
            case .historyImports:
                let next = try await runtime.chatHistoryImports(accountRef: accountRef)
                try Task.checkCancellation()
                historyImports = Dictionary(
                    next.map { ($0.groupIdHex.lowercased(), $0.state) }, uniquingKeysWith: { _, latest in latest })
            }
            readErrors[part] = nil
        } catch is CancellationError {
        } catch {
            // Keep the last answer: an unreadable refresh is not evidence the state went away.
            readErrors[part] = DeviceLinkPresentation.errorMessage(for: error)
        }
    }

    private func observe(_ events: RuntimeEvents) async {
        for await event in events {
            guard let part = part(for: event) else { continue }
            await refresh(part)
        }
    }

    private func part(for event: MarmotEventFfi) -> Part? {
        let part: Part
        let eventAccount: String
        switch event {
        case .deviceLinkChanged(let id, _): (part, eventAccount) = (.link, id)
        case .linkedDevicesChanged(let id, _): (part, eventAccount) = (.devices, id)
        case .chatHistoryImportsChanged(let id, _): (part, eventAccount) = (.historyImports, id)
        case .unrecognizedSignInsChanged(let id, _): (part, eventAccount) = (.signIns, id)
        case .compromiseWarningChanged(let id, _): (part, eventAccount) = (.compromise, id)
        case .keyPackageRefreshOverdueChanged(let id, _): (part, eventAccount) = (.keyPackage, id)
        default: return nil
        }
        return eventAccount.lowercased() == accountIdHex ? part : nil
    }

    static func preview(
        snapshot: DeviceLinkSnapshotFfi? = nil,
        devices: [LinkedDeviceFfi] = [],
        signIns: [UnrecognizedSignInFfi] = [],
        compromiseItems: [CompromiseWarningItemFfi] = []
    ) -> DeviceLinkingViewModel {
        let model = DeviceLinkingViewModel(
            accountRef: "preview", accountIdHex: "preview", runtime: nil, isAvailable: true)
        if let snapshot { model.snapshot = snapshot }
        model.devices = devices
        model.signIns = signIns
        model.compromiseItems = compromiseItems
        return model
    }
}

/// Shared notification formatting and reviewable-sign-in filtering for `ProfileLinkRequestsMonitor`
/// (which owns security notifications for every signed-in account) and `DeviceLinkingViewModel`,
/// keeping lock-screen copy neutral.
nonisolated enum DeviceSecurityAlertNotifications {
    static func reviewableSignIns(
        from signIns: [UnrecognizedSignInFfi],
        ignoredSlots: Set<String>
    ) -> [UnrecognizedSignInFfi] {
        signIns.filter {
            !$0.beforeThisDevice
                && ($0.state == .prompt || $0.state == .notNow)
                && !ignoredSlots.contains($0.slotIdHex.lowercased())
        }
    }

    static func compromiseKey(_ item: CompromiseWarningItemFfi) -> String {
        "\(item.reason)|\(item.slotIdHex.lowercased())|\(item.occurredAt)"
    }

    static func signInRequest(
        accountIdHex: String,
        signIns: [UnrecognizedSignInFfi]
    ) -> LocalNotificationRequest {
        let normalizedAccount = accountIdHex.lowercased()
        let title =
            signIns.count == 1
            ? L10n.string("New sign-in to review")
            : L10n.plural("%lld new sign-ins to review", Int64(signIns.count))
        let slotSuffix = signIns.map { $0.slotIdHex.lowercased() }.sorted().joined(separator: ",")
        return LocalNotificationRequest(
            identifier: "security.signin.\(normalizedAccount).\(slotSuffix)",
            title: title,
            body: L10n.string("Open Devices to check whether this was you."),
            threadIdentifier: "security.\(normalizedAccount)",
            userInfo: [
                "accountIdHex": normalizedAccount,
                "settingsPage": "devices",
            ],
            alwaysSounds: true
        )
    }

    static func compromiseRequest(
        accountIdHex: String,
        items: [CompromiseWarningItemFfi]
    ) -> LocalNotificationRequest {
        let normalizedAccount = accountIdHex.lowercased()
        let keySuffix = items.map(compromiseKey).sorted().joined(separator: ",")
        return LocalNotificationRequest(
            identifier: "security.compromise.\(normalizedAccount).\(keySuffix)",
            title: L10n.string("Security check needed"),
            body: L10n.string("Someone else may have your private key. Open Devices to review."),
            threadIdentifier: "security.\(normalizedAccount)",
            userInfo: [
                "accountIdHex": normalizedAccount,
                "settingsPage": "devices",
            ],
            alwaysSounds: true
        )
    }
}

/// Serializes one read: a request made while a read is in flight runs once more after it, so the
/// last value installed is always from the newest read.
///
/// One task owns the loop and clears itself in the same main-actor step that finds nothing left to
/// read. Callers only wait on it: a caller that waited on a finished read and looped would never
/// suspend, and the main actor would spin before the read's own caller could clear it.
@MainActor
private final class CoalescingRead {
    private let read: @MainActor () async -> Void
    private var drain: Task<Void, Never>?
    private var requested = false

    init(read: @escaping @MainActor () async -> Void) {
        self.read = read
    }

    func run() async {
        requested = true
        if let drain {
            await drain.value
            return
        }
        let next = Task { [weak self] in
            while let self, self.requested {
                self.requested = false
                await self.read()
            }
            self?.drain = nil
        }
        drain = next
        await next.value
    }

    /// Stops the loop. The model drops a cancelled reader, so none is started on it again.
    func cancel() {
        requested = false
        drain?.cancel()
    }
}
