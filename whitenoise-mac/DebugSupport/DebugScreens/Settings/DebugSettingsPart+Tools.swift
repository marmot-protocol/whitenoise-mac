// coverage:ignore-file
//
//  DebugSettingsPart+Tools.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        enum PackageScene {
            case normal, history, relay, pending, unpublished, copy, empty, none, loading, refresh, failed, refreshError
        }
        static func installPackages(_ app: DebugApp, _ scene: PackageScene) {
            let runtime = app.runtime
            let published = scene != .unpublished
            let slot = String(repeating: "37ab", count: 16)
            let event = String(repeating: "65ec", count: 16)
            let hash = String(repeating: "b03a", count: 16)
            let current = KeyPackageSlotStatusFfi(
                ciphersuite: 0x0020, primary: true, slotIdHex: slot, published: published,
                eventIdHex: published ? event : nil, publishedAt: published ? DebugFixtures.daysAgo(1) : nil,
                replacementPending: scene == .pending, accountPqKeyHashHex: hash)
            let empty = scene == .empty || scene == .none
            if !empty && scene != .relay {
                runtime.deviceSecurityStatusByAccountRef[app.owner.label] = .init(
                    deviceGroup: nil, accountPqKeyHashHex: hash, keyPackageSlots: [current])
            }
            runtime.keyPackages =
                empty
                ? []
                : (0..<3).map { index in
                    let local = index == 0 && scene != .relay
                    return AccountKeyPackageFfi(
                        accountRef: local ? app.owner.label : nil, accountIdHex: app.owner.accountIdHex,
                        keyPackageId: local ? slot : String(format: "%064x", index + 1024),
                        keyPackageRefHex: String(format: "%064x", index + 1002),
                        eventIdHex: local ? event : String(format: "%064x", index + 6201),
                        publishedAt: DebugFixtures.daysAgo(Double(index + 1)), keyPackageBytes: local ? 4200 : 520,
                        sourceRelays: ["wss://coast.invalid"], local: local, relay: true)
                }
        }
        static func packagePage(_ title: String, _ note: String, _ scene: PackageScene) -> DebugScreen {
            page(
                .keyPackages, title, note,
                prepare: { app in
                    app.workspace.developerMode = true
                    installPackages(app, scene)
                },
                arrange: { app in
                    if scene == .loading {
                        let gate = app.holdRead()
                        app.runtime.beforeInventoryRead = { gate.passIfArmed() }
                    }
                    if scene == .failed { app.runtime.beforeInventoryRead = { throw MarmotKitError.TransportClosed } }
                },
                act: { app in
                    guard let keys = model(app)?.keyPackageSettings, scene != .loading, scene != .failed else { return }
                    await app.wait { keys.hasLoadedInventory }
                    if scene == .refresh {
                        await bottom(app)
                        let gate = app.holdRead()
                        app.runtime.beforeRelayRead = { gate.passIfArmed() }
                    }
                    if scene == .refreshError { app.runtime.relayListsError = MarmotKitError.TransportClosed }
                    if [.none, .history, .refresh, .refreshError].contains(scene) {
                        await keys.refresh()
                        await bottom(app)
                    }
                    if scene == .copy { await copy("Copy Event", on: app) }
                },
                check: { app in
                    guard let keys = model(app)?.keyPackageSettings else { return false }
                    switch scene {
                    case .loading: return keys.isLoading
                    case .refresh: return keys.isRefreshing
                    case .failed, .refreshError: return keys.error != nil
                    case .none, .history: return keys.hasReadRelays
                    case .empty: return keys.hasLoadedInventory && keys.inventory.isEmpty
                    case .copy: return app.runtime.copiedInDebugWindow
                    case .relay: return keys.activeSlots.isEmpty && !keys.inventory.isEmpty
                    default: return !keys.activeSlots.isEmpty && keys.hasLoadedInventory
                    }
                })
        }

        private static func refreshingAgain(_ title: String, _ note: String, after scene: PackageScene) -> DebugScreen {
            packagePage(title, note, scene).askingAgain(
                title, note,
                asking: { app in
                    let gate = app.holdRead()
                    app.runtime.relayListsError = nil
                    app.runtime.beforeInventoryRead = nil
                    app.runtime.beforeRelayRead = { gate.passIfArmed() }
                    await model(app)?.keyPackageSettings.refresh()
                }, isAsking: { model($0)?.keyPackageSettings.isRefreshing == true })
        }

        enum RecoveryScene { case limited, loading, retry, error }
        static func quarantine(_ title: String, _ note: String, _ scene: RecoveryScene) -> DebugScreen {
            page(
                .quarantinedGroups, title, note,
                prepare: { app in
                    app.workspace.developerMode = true
                    let reasons: [AppGroupHydrationQuarantineReasonFfi] =
                        scene == .limited
                        ? [.rewindRestoreFailed, .unsupportedCiphersuite]
                        : [.openMlsLoadFailed, .groupRecordLoadFailed]
                    app.runtime.quarantinedGroupRecords = reasons.enumerated().map { index, reason in
                        .init(groupIdHex: DebugChats.all[index].id, reason: reason)
                    }
                },
                arrange: { app in
                    if scene == .loading {
                        app.hold(app.runtime.recoveryListGate)
                    }
                    if scene == .retry {
                        let gate = app.holdAction()
                        app.runtime.beforeRecoveryRetry = { await gate.passIfArmed() }
                    }
                },
                act: { app in
                    guard let groups = model(app)?.quarantinedGroups, scene != .loading else { return }
                    await app.wait { groups.hasReadGroups }
                    if scene == .retry, let first = groups.groups.first { await groups.retry(first.groupIdHex) }
                    if scene == .error {
                        app.runtime.recoveryReadError = .StorageBusy(details: "busy")
                        await groups.load()
                    }
                },
                check: { app in
                    guard let groups = model(app)?.quarantinedGroups else { return false }
                    switch scene {
                    case .limited: return groups.groups.count == 2
                    case .loading: return groups.isLoading
                    case .retry: return !groups.retryingGroupIDs.isEmpty
                    case .error: return groups.error != nil && !groups.groups.isEmpty
                    }
                })
        }

        enum BlockScene { case list, many, empty, loading, changing, error, failed }
        static func blockedPage(_ title: String, _ note: String, _ scene: BlockScene) -> DebugScreen {
            page(
                .blockedUsers, title, note,
                prepare: { app in
                    switch scene {
                    case .loading:
                        let gate = app.holdRead()
                        app.runtime.subscribeBlockedUsersHandler = { _ in
                            gate.passIfArmed()
                            throw CancellationError()
                        }
                    case .error:
                        app.runtime.subscribeBlockedUsersHandler = { _ in
                            throw MarmotKitError.StorageBusy(details: "busy")
                        }
                    case .empty: break
                    default: blockPeople(app, count: scene == .many ? 22 : 3)
                    }
                    if scene == .changing {
                        app.hold(app.runtime.chatInfoActionGate)
                    }
                    if scene == .failed { app.runtime.unblockUserError = MarmotKitError.TransportClosed }
                },
                act: { app in
                    guard scene == .changing || scene == .failed, let list = model(app)?.blockedUsersModel else {
                        return
                    }
                    await app.wait { list.isLoaded }
                    if let first = list.users.first { await list.setBlocked(false, accountID: first.publicKey) }
                },
                check: { app in
                    guard let list = model(app)?.blockedUsersModel else { return false }
                    switch scene {
                    case .loading: return !list.isLoaded && list.error == nil
                    case .changing: return !list.mutatingUserIDs.isEmpty
                    case .error, .failed: return list.error != nil
                    default: return list.isLoaded && list.users.count == app.runtime.blockedUsers.count
                    }
                })
        }
        static let packages = DebugSection(
            "Settings Key Packages",
            [
                packagePage("active keys", "This device has a published quantum-safe key.", .normal),
                packagePage("relay history", "Someone checked what the relays hold.", .history),
                packagePage("relay keys only", "Only records from relays are available.", .relay),
                packagePage("updating", "A replacement key is being prepared.", .pending),
                packagePage("not published", "The current key has yet to be published.", .unpublished),
                packagePage("copied", "Someone copied an event identifier.", .copy),
                packagePage("before checking", "No local keys are available.", .empty),
                packagePage("none found", "The relays returned no keys.", .none),
                packagePage("loading", "The keys on this Mac are being read.", .loading),
                packagePage("refreshing", "The relays are being checked.", .refresh),
                packagePage("couldn’t load", "The keys on this Mac could not be read.", .failed),
                packagePage("couldn’t refresh", "The last relay check failed.", .refreshError),
                refreshingAgain(
                    "refreshing again", "Refresh was pressed again and the earlier error is still there.",
                    after: .refreshError),
                refreshingAgain(
                    "trying to load again", "Refresh was pressed after the keys on this Mac could not be read.",
                    after: .failed),
            ])

        static let recovery = DebugSection(
            "Group Recovery Settings",
            [
                quarantine("no retry available", "These groups need a different recovery step.", .limited),
                quarantine("loading", "The groups are still loading.", .loading),
                quarantine("retrying", "One group is being recovered.", .retry),
                quarantine("couldn’t refresh", "The earlier list remains after a failed refresh.", .error),
                quarantine("couldn’t refresh", "The earlier list remains after a failed refresh.", .error).askingAgain(
                    "loading again", "Retry Loading was pressed and the earlier error is still there.",
                    asking: { app in
                        app.hold(app.runtime.recoveryListGate)
                        await app.press("Retry Loading")
                    }, isAsking: { model($0)?.quarantinedGroups.isLoading == true }),
            ])

        static let blocked = DebugSection(
            "Blocked People in Settings",
            [
                blockedPage("blocked people", "Three people are blocked.", .list),
                blockedPage("many people", "The list fills the window.", .many),
                blockedPage("none", "Nobody is blocked.", .empty),
                blockedPage("loading", "The first list is still loading.", .loading),
                blockedPage("unblocking", "One person is being unblocked.", .changing),
                blockedPage("couldn’t load", "The block list could not be read.", .error),
                blockedPage("couldn’t unblock", "A person could not be unblocked.", .failed),
                blockedPage("couldn’t unblock", "A person could not be unblocked.", .failed).askingAgain(
                    "unblocking again", "Unblock was pressed again and the earlier error is still there.",
                    asking: { app in
                        app.hold(app.runtime.chatInfoActionGate)
                        await app.press("Unblock")
                    }, isAsking: { model($0)?.blockedUsersModel?.mutatingUserIDs.isEmpty == false }),
            ])
    }
#endif
