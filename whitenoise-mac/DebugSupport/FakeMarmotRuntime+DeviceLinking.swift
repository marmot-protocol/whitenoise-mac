// coverage:ignore-file
//
//  FakeMarmotRuntime+DeviceLinking.swift
//
//  Device linking on the fake runtime. State lives in `FakeDeviceLinkingState` so tests can seed
//  a snapshot, a device list or sign-ins, and read back the calls made. The transitions are the
//  ones MDK's README documents for each call, without any of the cryptography behind them.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated final class FakeDeviceLinkingState: @unchecked Sendable {
        var snapshot = DeviceLinkSnapshotFfi(newDevice: nil, prompts: [], moves: [], deviceGroupStalled: false)
        /// What one profile reports instead of `snapshot`, by account ref.
        var snapshotsByAccountRef: [String: DeviceLinkSnapshotFfi] = [:]
        var activity: [DeviceLinkAttemptFfi]? = []
        var devices: [LinkedDeviceFfi] = []
        /// What one profile reports instead of `devices`, by account ref.
        var devicesByAccountRef: [String: [LinkedDeviceFfi]] = [:]
        /// Every change to a snapshot sends `DeviceLinkChanged`, as MDK does. Off for tests that count reads.
        var announcesLinkChanges = false
        var signIns: [UnrecognizedSignInFfi] = []
        var compromiseItems: [CompromiseWarningItemFfi] = []
        var keyPackageRefreshOverdue = false
        var chatsClosedToLinkedDevices: [ChatClosedToLinkedDevicesFfi] = []
        var removedDeviceLeftoverChats: UInt32 = 0
        var startedFresh = false
        var historyImports: [ChatHistoryImportFfi] = []
        /// Thrown by every call when set, the way MDK refuses each one without device groups.
        var error: Error?
        /// Thrown by the next mutating call only, then cleared.
        var nextActionError: Error?
        /// Thrown by `rotateKeyPackage` alone, after the reset before it went through.
        var keyPackageRotationError: Error?
        /// Parks a snapshot read after it has taken its snapshot, so its answer lands late.
        let snapshotReadGate = AsyncFfiGate()
        /// Parks a roster read after it has taken the roster, so its answer lands late.
        let devicesReadGate = AsyncFfiGate()
        /// Parks `unrecognizedSignIns` reads so tests can switch active accounts mid-read.
        let signInsReadGate = AsyncFfiGate()
        /// Thrown by every `renameLinkedDevice` while set.
        var renameError: Error?
        /// Parks whatever is done with a device: linking, unlinking, checking, resetting.
        let deviceActionGate = AsyncFfiGate()
        /// Parks reading the chats closed to linked devices, and what that throws.
        let closedReadGate = AsyncFfiGate()
        var closedReadError: Error?
        /// Parks `renameLinkedDevice` before it takes effect.
        let renameGate = AsyncFfiGate()
        /// Parks `linkDevice`'s reply after the link went through, so the reply lands late.
        let linkReplyGate = AsyncFfiGate()
        /// Parks `declineDeviceLink` mid-flight so tests can inject a new request while an action awaits.
        let declineGate = AsyncFfiGate()

        private(set) var snapshotReadCount = 0
        private(set) var activityReadCount = 0
        private(set) var deviceReadCount = 0
        private(set) var linkCalls: [(promptId: String, label: String, addToAllChats: Bool, bringHistory: Bool)] = []
        private(set) var declinedPromptIds: [String] = []
        private(set) var mismatchCallCount = 0
        private(set) var mismatchedPromptIds: [String] = []
        private(set) var cancelLinkCallCount = 0
        private(set) var renames: [(slotIdHex: String, label: String)] = []
        private(set) var settingsUpdates:
            [(slotIdHex: String, addToAllChats: Bool?, bringHistory: Bool?, keepWhileInactive: Bool?)] = []
        private(set) var removedSlots: [String] = []
        private(set) var answers: [(slotIdHex: String, response: SignInResponseFfi)] = []
        private(set) var checkSignInsCount = 0
        private(set) var resetCount = 0
        private(set) var dismissedMoveSiblings: [(moveId: String, slotIdHex: String)] = []
        private(set) var compromiseDismissCount = 0
        private(set) var keyPackageRotationCount = 0

        fileprivate func read() throws {
            if let error { throw error }
        }

        fileprivate func act() throws {
            if let error { throw error }
            if let nextActionError {
                self.nextActionError = nil
                throw nextActionError
            }
        }

        fileprivate func countSnapshotRead() { snapshotReadCount += 1 }
        fileprivate func countActivityRead() { activityReadCount += 1 }
        fileprivate func countDeviceRead() { deviceReadCount += 1 }
        fileprivate func recordLink(_ call: (String, String, Bool, Bool)) { linkCalls.append(call) }
        fileprivate func recordDecline(_ promptId: String) { declinedPromptIds.append(promptId) }
        fileprivate func recordMismatch() { mismatchCallCount += 1 }
        fileprivate func recordPromptMismatch(_ promptId: String) { mismatchedPromptIds.append(promptId) }
        fileprivate func recordCancelLink() { cancelLinkCallCount += 1 }
        fileprivate func recordRename(_ call: (String, String)) { renames.append(call) }
        fileprivate func recordSettings(_ call: (String, Bool?, Bool?, Bool?)) { settingsUpdates.append(call) }
        fileprivate func recordRemoval(_ slot: String) { removedSlots.append(slot) }
        fileprivate func recordAnswer(_ call: (String, SignInResponseFfi)) { answers.append(call) }
        fileprivate func recordCheck() { checkSignInsCount += 1 }
        fileprivate func recordReset() { resetCount += 1 }
        fileprivate func recordMoveDismissal(_ call: (String, String)) { dismissedMoveSiblings.append(call) }
        fileprivate func recordCompromiseDismissal() { compromiseDismissCount += 1 }
        fileprivate func recordKeyPackageRotation() { keyPackageRotationCount += 1 }

        /// Changes what `accountRef` reports: its own snapshot when it has one, as reading does.
        fileprivate func updateSnapshot(
            for accountRef: String, _ change: (inout DeviceLinkSnapshotFfi) -> Void
        ) -> DeviceLinkSnapshotFfi {
            guard var own = snapshotsByAccountRef[accountRef] else {
                change(&snapshot)
                return snapshot
            }
            change(&own)
            snapshotsByAccountRef[accountRef] = own
            return own
        }

        /// Changes the devices `accountRef` reports: its own when it has them, as reading does.
        fileprivate func updateDevices(for accountRef: String, _ change: (inout [LinkedDeviceFfi]) -> Void) {
            guard var own = devicesByAccountRef[accountRef] else { return change(&devices) }
            change(&own)
            devicesByAccountRef[accountRef] = own
        }

        fileprivate func updateDevice(
            _ slotIdHex: String, for accountRef: String, _ change: (inout LinkedDeviceFfi) -> Void
        ) {
            updateDevices(for: accountRef) { devices in
                guard let index = devices.firstIndex(where: { $0.slotIdHex == slotIdHex }) else { return }
                change(&devices[index])
            }
        }
    }

    nonisolated extension FakeMarmotRuntime {
        private func updateDeviceLink(
            for accountRef: String, _ change: (inout DeviceLinkSnapshotFfi) -> Void
        ) -> DeviceLinkSnapshotFfi {
            let snapshot = deviceLinking.updateSnapshot(for: accountRef, change)
            if deviceLinking.announcesLinkChanges,
                let account = storedAccounts.first(where: { $0.label == accountRef })
            {
                eventHub.emit(.deviceLinkChanged(accountIdHex: account.accountIdHex, accountLabel: account.label))
            }
            return snapshot
        }

        func deviceLinkSnapshot(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
            deviceLinking.countSnapshotRead()
            try deviceLinking.read()
            let snapshot = deviceLinking.snapshotsByAccountRef[accountRef] ?? deviceLinking.snapshot
            await deviceLinking.snapshotReadGate.passIfArmed()
            return snapshot
        }

        func deviceLinkActivity(accountRef: String) async throws -> [DeviceLinkAttemptFfi]? {
            deviceLinking.countActivityRead()
            try deviceLinking.read()
            return deviceLinking.activity
        }

        func startDeviceLink(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            return updateDeviceLink(for: accountRef) { $0.newDevice = .waitingForAnswer }
        }

        func confirmDeviceLinkMatch(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            return updateDeviceLink(for: accountRef) { $0.newDevice = .waitingForOtherDevice }
        }

        func reportDeviceLinkMismatch(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordMismatch()
            return updateDeviceLink(for: accountRef) { $0.newDevice = .ended(reason: .codesDiffer) }
        }

        func cancelDeviceLink(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordCancelLink()
            return updateDeviceLink(for: accountRef) { $0.newDevice = .ended(reason: .cancelled) }
        }

        func linkDevice(
            accountRef: String, promptId: String, label: String, addToAllChats: Bool, bringHistory: Bool
        ) async throws -> DeviceLinkSnapshotFfi {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordLink((promptId, label, addToAllChats, bringHistory))
            let reply = updateDeviceLink(for: accountRef) { snapshot in
                guard let index = snapshot.prompts.firstIndex(where: { $0.promptId == promptId }) else { return }
                snapshot.prompts[index].state = .linking
            }
            await deviceLinking.linkReplyGate.passIfArmed()
            return reply
        }

        func reportDeviceLinkPromptMismatch(accountRef: String, promptId: String) async throws
            -> DeviceLinkSnapshotFfi
        {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordPromptMismatch(promptId)
            return updateDeviceLink(for: accountRef) { snapshot in
                guard let index = snapshot.prompts.firstIndex(where: { $0.promptId == promptId }) else { return }
                snapshot.prompts[index].state = .ended(reason: .codesDiffer)
            }
        }

        func declineDeviceLink(accountRef: String, promptId: String) async throws -> DeviceLinkSnapshotFfi {
            await deviceLinking.declineGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordDecline(promptId)
            return updateDeviceLink(for: accountRef) { $0.prompts.removeAll { $0.promptId == promptId } }
        }

        func dismissDeviceGroupMoveSibling(accountRef: String, moveId: String, slotIdHex: String) async throws
            -> DeviceLinkSnapshotFfi
        {
            try deviceLinking.act()
            deviceLinking.recordMoveDismissal((moveId, slotIdHex))
            return updateDeviceLink(for: accountRef) { snapshot in
                guard let index = snapshot.moves.firstIndex(where: { $0.moveId == moveId }) else { return }
                snapshot.moves[index].oldSiblings.removeAll { $0.slotIdHex == slotIdHex }
            }
        }

        func resetDeviceGroupForRepair(accountRef: String) async throws -> DeviceLinkSnapshotFfi {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordReset()
            deviceLinking.updateDevices(for: accountRef) { $0 = [] }
            return updateDeviceLink(for: accountRef) { $0.deviceGroupStalled = false }
        }

        func linkedDevices(accountRef: String) async throws -> [LinkedDeviceFfi] {
            deviceLinking.countDeviceRead()
            try deviceLinking.read()
            let devices = deviceLinking.devicesByAccountRef[accountRef] ?? deviceLinking.devices
            await deviceLinking.devicesReadGate.passIfArmed()
            return devices
        }

        func renameLinkedDevice(accountRef: String, slotIdHex: String, label: String) async throws {
            await deviceLinking.renameGate.passIfArmed()
            if let error = deviceLinking.renameError { throw error }
            try deviceLinking.act()
            deviceLinking.recordRename((slotIdHex, label))
            deviceLinking.updateDevice(slotIdHex, for: accountRef) { $0.label = label }
        }

        func updateLinkedDeviceSettings(
            accountRef: String, slotIdHex: String, addToAllChats: Bool?, bringHistory: Bool?,
            keepWhileInactive: Bool?
        ) async throws {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordSettings((slotIdHex, addToAllChats, bringHistory, keepWhileInactive))
            deviceLinking.updateDevice(slotIdHex, for: accountRef) { device in
                if let addToAllChats { device.addToAllChats = addToAllChats }
                if let bringHistory { device.bringHistory = bringHistory }
                if let keepWhileInactive { device.keepWhileInactive = keepWhileInactive }
            }
        }

        func removeLinkedDevice(accountRef: String, slotIdHex: String) async throws {
            try deviceLinking.act()
            deviceLinking.recordRemoval(slotIdHex)
            deviceLinking.updateDevice(slotIdHex, for: accountRef) { $0.removalPending = true }
        }

        func chatsClosedToLinkedDevices(accountRef: String) async throws -> [ChatClosedToLinkedDevicesFfi] {
            await deviceLinking.closedReadGate.passIfArmed()
            if let error = deviceLinking.closedReadError { throw error }
            try deviceLinking.read()
            return deviceLinking.chatsClosedToLinkedDevices
        }

        func removedDeviceLeftoverChats(accountRef: String) async throws -> UInt32 {
            try deviceLinking.read()
            return deviceLinking.removedDeviceLeftoverChats
        }

        func keyPackageRefreshOverdue(accountRef: String) async throws -> Bool {
            try deviceLinking.read()
            return deviceLinking.keyPackageRefreshOverdue
        }

        func unrecognizedSignIns(accountRef: String) async throws -> [UnrecognizedSignInFfi] {
            try deviceLinking.read()
            await deviceLinking.signInsReadGate.passIfArmed()
            return deviceLinking.signIns
        }

        func checkSignIns(accountRef: String) async throws -> [UnrecognizedSignInFfi] {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordCheck()
            return deviceLinking.signIns
        }

        func answerSignIn(accountRef: String, slotIdHex: String, response: SignInResponseFfi) async throws {
            await deviceLinking.deviceActionGate.passIfArmed()
            try deviceLinking.act()
            deviceLinking.recordAnswer((slotIdHex, response))
            switch response {
            case .reject, .dismiss:
                deviceLinking.signIns.removeAll { $0.slotIdHex == slotIdHex }
            case .notNow:
                if let index = deviceLinking.signIns.firstIndex(where: { $0.slotIdHex == slotIdHex }) {
                    deviceLinking.signIns[index].state = .notNow
                }
            }
        }

        func startFresh(accountRef: String) async throws {
            try deviceLinking.act()
            deviceLinking.startedFresh = true
            for index in deviceLinking.signIns.indices where deviceLinking.signIns[index].beforeThisDevice {
                deviceLinking.signIns[index].state = .notNow
            }
        }

        func startedFresh(accountRef: String) async throws -> Bool {
            try deviceLinking.read()
            return deviceLinking.startedFresh
        }

        func compromiseWarning(accountRef: String) async throws -> [CompromiseWarningItemFfi] {
            try deviceLinking.read()
            return deviceLinking.compromiseItems
        }

        func dismissCompromiseWarning(accountRef: String) async throws {
            try deviceLinking.act()
            deviceLinking.recordCompromiseDismissal()
            deviceLinking.compromiseItems = []
        }

        func peerPqKeyAlerts(accountRef: String) async throws -> [PeerPqKeyAlertFfi] {
            peerPqKeyAlertsList
        }

        func confirmPeerPqKey(
            accountRef: String, peerAccountIdHex: String, observedPqKeyHashHex: String?
        ) async throws {
            await chatInfoActionGate.passIfArmed()
            if let peerPqKeyActionError { throw peerPqKeyActionError }
            confirmedPeerPqKeys.append((peerAccountIdHex, observedPqKeyHashHex))
            peerPqKeyAlertsList.removeAll {
                $0.accountIdHex == peerAccountIdHex && $0.observedPqKeyHashHex == observedPqKeyHashHex
            }
        }

        func dismissPeerPqKeyAlert(
            accountRef: String, peerAccountIdHex: String, observedPqKeyHashHex: String?
        ) async throws {
            if let peerPqKeyActionError { throw peerPqKeyActionError }
            dismissedPeerPqKeyAlerts.append((peerAccountIdHex, observedPqKeyHashHex))
            peerPqKeyAlertsList.removeAll {
                $0.accountIdHex == peerAccountIdHex && $0.observedPqKeyHashHex == observedPqKeyHashHex
            }
        }

        func chatHistoryImports(accountRef: String) async throws -> [ChatHistoryImportFfi] {
            try deviceLinking.read()
            return deviceLinking.historyImports
        }

        func rotateKeyPackage(accountRef: String) async throws -> UInt64 {
            try deviceLinking.act()
            if let error = deviceLinking.keyPackageRotationError { throw error }
            deviceLinking.recordKeyPackageRotation()
            return 1
        }
    }
#endif
