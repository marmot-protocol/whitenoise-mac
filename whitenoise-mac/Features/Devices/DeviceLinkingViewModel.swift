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

    var id: Self { self }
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
        case startLink, confirmMatch, cancelLink, reset, checkSignIns, startFresh, dismissCompromise
        case link(promptId: String)
        case decline(promptId: String)
        case device(slotIdHex: String)
        case signIn(slotIdHex: String)
        case moveSibling(slotIdHex: String)
    }

    let isAvailable: Bool
    private(set) var snapshot = DeviceLinkSnapshotFfi(newDevice: nil, prompts: [], moves: [], deviceGroupStalled: false)
    private(set) var devices: [LinkedDeviceFfi] = []
    private(set) var signIns: [UnrecognizedSignInFfi] = []
    private(set) var compromiseItems: [CompromiseWarningItemFfi] = []
    private(set) var keyPackageRefreshOverdue = false
    private(set) var closedLinkedDeviceChats: [ChatClosedToLinkedDevicesFfi] = []
    private(set) var removedDeviceLeftoverChats: UInt32 = 0
    private(set) var startedFresh = false

    var chatsClosedToLinkedDevices: UInt32 { UInt32(closedLinkedDeviceChats.count) }
    /// Each held chat's history from another of the account's devices, by group id.
    private(set) var historyImports: [String: ChatHistoryImportStateFfi] = [:]
    private(set) var inFlight: Set<Action> = []
    /// The last failed action's message, shown by the surface that made it. Cleared by the next action.
    private(set) var actionError: String?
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
    /// Invoked after Settings → Devices enables linked devices for a group so any cached per-group
    /// model updates immediately. Set by `AccountScope` after `init`.
    @ObservationIgnored var onDidEnableGroupAccountDevices: (@MainActor (String) async -> Void)?
    @ObservationIgnored var onSecurityNotification: (@MainActor (LocalNotificationRequest) async -> Bool)?
    @ObservationIgnored private var notifiedSignInSlots: Set<String> = []
    @ObservationIgnored private var notifiedCompromiseKeys: Set<String> = []
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var refreshers: [Part: CoalescingRead] = [:]
    /// Prompts the user closed or finished with. A prompt id is local to this runtime and MDK keeps
    /// a finished prompt listed, so this keeps one from opening its sheet again; it is never
    /// persisted, and a new request is a new prompt id. Observed: `openPrompts` reads it, so closing
    /// a finished prompt has to take its "Review" row off the Devices page there and then.
    private var settledPromptIds: Set<String> = []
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
        isAvailable: Bool? = nil,
        nameRetries: Int = 20, nameRetryDelay: Duration = .seconds(3),
        onSecurityNotification: (@MainActor (LocalNotificationRequest) async -> Bool)? = nil
    ) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
        self.noticeStore = noticeStore
        self.ignoredSignInSlotIds = noticeStore?.ignoredSignInSlotIds(accountIdHex: self.accountIdHex) ?? []
        self.notifiedSignInSlots = noticeStore?.notifiedSignInSlotIds(accountIdHex: self.accountIdHex) ?? []
        self.notifiedCompromiseKeys = noticeStore?.notifiedCompromiseKeys(accountIdHex: self.accountIdHex) ?? []
        self.isAvailable = isAvailable ?? (runtime?.deviceGroupsEnabled == true)
        self.nameRetries = nameRetries
        self.nameRetryDelay = nameRetryDelay
        self.onSecurityNotification = onSecurityNotification
    }

    // MARK: Derived

    /// New unknown sign-ins that still need review (not from before this Mac, not resolved elsewhere,
    /// and not marked "Mine, don't link").
    var reviewableSignIns: [UnrecognizedSignInFfi] {
        DeviceSecurityAlertNotifications.reviewableSignIns(from: signIns, ignoredSlots: ignoredSignInSlotIds)
    }

    var devicesBadgeCount: Int {
        compromiseItems.count + reviewableSignIns.count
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
        let subscription = runtime.subscribeEvents()
        eventsTask = Task { [weak self] in
            await self?.refreshAll()
            await self?.observe(subscription, runtime: runtime)
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
        thisDeviceLabelTask?.cancel()
        thisDeviceLabelTask = nil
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
            } catch MarmotKitError.Runtime(let details)
                where details == DeviceLinkPresentation.refusalPrefix + "key_package_not_published"
            {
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

    /// Cancel, and "They don't match": MDK leaves a mismatch for the user to report by cancelling.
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
    func link(
        promptId: String, label: String, addToAllChats: Bool, bringHistory: Bool, thisDeviceLabel: String? = nil
    ) async {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let linked = await perform(.link(promptId: promptId)) { runtime, accountRef in
            try await runtime.linkDevice(
                accountRef: accountRef, promptId: promptId, label: label, addToAllChats: addToAllChats,
                bringHistory: bringHistory)
        }
        if linked, let thisDeviceLabel, DeviceLinkPresentation.isValidLabel(thisDeviceLabel) {
            nameThisDevice(thisDeviceLabel)
        }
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
                } catch MarmotKitError.Runtime(let details)
                    where details == DeviceLinkPresentation.refusalPrefix + "device_group_busy"
                {
                    waitFirst = true
                    lastBusy = MarmotKitError.Runtime(details: details)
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

    func decline(promptId: String) async {
        let declined = await perform(.decline(promptId: promptId)) { runtime, accountRef in
            try await runtime.declineDeviceLink(accountRef: accountRef, promptId: promptId)
        }
        if declined { closePrompt(promptId) }
    }

    func showPrompt(_ promptId: String) {
        presentedSheet = .prompt(id: promptId)
    }

    /// Closes a prompt's sheet without answering it. A prompt still linking carries on; one the user
    /// closes is not opened again on its own.
    func closePrompt(_ promptId: String) {
        settledPromptIds.insert(promptId)
        if presentedSheet == .prompt(id: promptId) { presentedSheet = nil }
        presentNextPromptIfNeeded()
    }

    func closeSheet() {
        switch presentedSheet {
        case .prompt(let id): closePrompt(id)
        case .newDevice, .linkSuggestion, .addNewDevice, nil: presentedSheet = nil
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
        await performDevice(slotIdHex) { runtime, accountRef in
            try await runtime.removeLinkedDevice(accountRef: accountRef, slotIdHex: slotIdHex)
        }
    }

    /// Discards this device's stalled copy of the device group and publishes a fresh KeyPackage, the
    /// two steps MDK requires before a fresh link. The link itself is the user's next step.
    func resetForRepair() async {
        await perform(.reset) { runtime, accountRef in
            let snapshot = try await runtime.resetDeviceGroupForRepair(accountRef: accountRef)
            _ = try await runtime.rotateKeyPackage(accountRef: accountRef)
            return snapshot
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

    func checkSignIns() async {
        if let next = await run(
            .checkSignIns,
            { runtime, accountRef in
                try await runtime.checkSignIns(accountRef: accountRef)
            })
        {
            signIns = next
            await notifyNewSignInsIfNeeded()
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
        snapshot = next
        if case .prompt(let id) = presentedSheet, prompt(id: id) == nil {
            presentedSheet = nil
        }
        presentNextPromptIfNeeded()
    }

    /// Opens the first prompt that needs the user, unless a sheet is already up. Like a
    /// verification request on Signal or Element: the answer is wanted now, wherever the user is.
    private func presentNextPromptIfNeeded() {
        // A request arriving while this device waits for one, or while it asks which device is new,
        // answers that question: it replaces those sheets.
        switch presentedSheet {
        case nil, .addNewDevice, .linkSuggestion: break
        case .newDevice, .prompt: return
        }
        if let next = snapshot.prompts.first(where: {
            !settledPromptIds.contains($0.promptId) && DeviceLinkPresentation.needsAttention($0.state)
        }) {
            presentedSheet = .prompt(id: next.promptId)
        }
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
                await notifyNewSignInsIfNeeded()
            case .compromise:
                let next = try await runtime.compromiseWarning(accountRef: accountRef)
                try Task.checkCancellation()
                compromiseItems = next
                await notifyNewCompromiseItemsIfNeeded()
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
        } catch {
            // Keep the last answer: an unreadable refresh is not evidence the state went away.
        }
    }

    private func observe(_ subscription: EventsSubscription, runtime: any MarmotRuntime) async {
        while !Task.isCancelled {
            let event: MarmotEventFfi?
            do {
                event = try await runtime.nextEvent(subscription: subscription)
            } catch {
                return
            }
            guard let event else { return }
            guard let part = part(for: event) else { continue }
            await refresh(part)
        }
    }

    private func notifyNewSignInsIfNeeded() async {
        guard let onSecurityNotification else { return }
        if let noticeStore {
            notifiedSignInSlots.formUnion(noticeStore.notifiedSignInSlotIds(accountIdHex: accountIdHex))
        }
        let fresh = reviewableSignIns.filter {
            !notifiedSignInSlots.contains($0.slotIdHex.lowercased())
        }
        guard !fresh.isEmpty else { return }
        let request = DeviceSecurityAlertNotifications.signInRequest(
            accountIdHex: accountIdHex,
            signIns: fresh
        )
        guard await onSecurityNotification(request) else { return }
        let slots = fresh.map { $0.slotIdHex.lowercased() }
        notifiedSignInSlots.formUnion(slots)
        noticeStore?.markSignInSlotsNotified(slots, accountIdHex: accountIdHex)
    }

    private func notifyNewCompromiseItemsIfNeeded() async {
        guard let onSecurityNotification else { return }
        if let noticeStore {
            notifiedCompromiseKeys.formUnion(noticeStore.notifiedCompromiseKeys(accountIdHex: accountIdHex))
        }
        let fresh = compromiseItems.filter {
            !notifiedCompromiseKeys.contains(DeviceSecurityAlertNotifications.compromiseKey($0))
        }
        guard !fresh.isEmpty else { return }
        let request = DeviceSecurityAlertNotifications.compromiseRequest(
            accountIdHex: accountIdHex,
            items: fresh
        )
        guard await onSecurityNotification(request) else { return }
        let keys = fresh.map(DeviceSecurityAlertNotifications.compromiseKey)
        notifiedCompromiseKeys.formUnion(keys)
        noticeStore?.markCompromiseKeysNotified(keys, accountIdHex: accountIdHex)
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

/// Shared notification formatting and filtering for `DeviceLinkingViewModel` (active account) and
/// `ProfileLinkRequestsMonitor` (inactive signed-in accounts), keeping lock-screen copy neutral.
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
            ]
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
            ]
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
