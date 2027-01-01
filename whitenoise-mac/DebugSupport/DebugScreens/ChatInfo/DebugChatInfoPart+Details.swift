// coverage:ignore-file
//
//  DebugChatInfoPart+Details.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    extension DebugChatInfoPart {
        static func security(_ upgraded: Bool) -> @MainActor (DebugApp) -> Void {
            { app in
                guard var details = app.runtime.groupDetailsById[id] else { return }
                details.mlsState = AppGroupMlsStateFfi(
                    groupIdHex: id, protocolProfile: .current, lifecycleState: .stable, epoch: 12, memberCount: 4,
                    unrecoverable: false,
                    requiredAppComponents: upgraded ? [0x8001, 0x8010, 0x8011] : [0x8001, 0x8011],
                    disbandingEnabled: false, disbanding: false, disbandingBlockers: [], disbandRequest: nil,
                    encryptionStatus: .postQuantum)
                app.runtime.installGroupDetailsRecord(details)
            }
        }
        static func developer(_ app: DebugApp) { app.workspace.developerMode = true }
        static func diagnostics(_ action: @escaping @MainActor (DebugApp) async -> Void = { _ in })
            -> @MainActor (DebugApp) async -> Void
        {
            { app in
                await press("Developer")(app)
                await app.wait { app.shows("Copy Member List") }
                await app.scrollChatInfo(by: 380)
                await action(app)
            }
        }
        static func copyMembers(_ app: DebugApp) async { _ = await app.press("Copy Member List") }
        static func invite(_ app: DebugApp) {
            let invitation = GroupRejoinInvitationFfi(
                welcomeIdHex: String(repeating: "8a", count: 32), welcomerAccountIdHex: Person.carol.id, epoch: 12,
                localStateToken: "debug")
            app.runtime.groupRecoveryStatuses[id] = GroupRecoveryStatusFfi(
                groupIdHex: id, automaticRecoveryFailed: false, pendingReinvites: 0, failedReinvites: 0,
                rejoinInvitations: [invitation])
        }
        static func devices(_ activation: AccountDevicesActivationFfi, many: Bool = false)
            -> @MainActor (DebugApp) -> Void
        {
            { app in
                let accounts: [AccountDevicesBlockerFfi] =
                    many ? Person.named.map { .init(accountIdHex: $0.id, block: .needsUpdate) } : []
                app.runtime.accountDevicesReadiness[id] = AccountDevicesReadinessFfi(
                    activation: activation, ownAccount: nil, blockingAccounts: accounts)
            }
        }
        static func enable(_ fail: Bool) -> @MainActor (DebugApp) async -> Void {
            { app in
                if fail { app.runtime.enableDevicesError = MarmotKitError.TransportClosed } else { holdAction(app) }
                _ = await app.session.accountScope?.accountDevicesModel(groupIdHex: id).enable()
            }
        }
        private static func showMoreMembers(_ app: DebugApp) -> String {
            let locale = app.workspace.preferredLocale
            return String(format: L10n.string("Show %@ More", locale: locale), 5.formatted(.number.locale(locale)))
        }

        static let devices = DebugSection(
            "Chat Info Invitations and Devices",
            [
                info(
                    "rejoin invitation", "You opened a new invitation from Chat Recovery.", prepare: { invite($0) },
                    act: press("Invitation"), place: .sheet, check: showing("Accept")),
                info(
                    "accepting invitation", "Joining again is in progress.", prepare: { invite($0) },
                    act: { app in
                        holdAction(app)
                        await press("Invitation")(app)
                        await app.wait { app.window?.attachedSheet != nil }
                        await app.wait { app.canPress("Accept") }
                        await app.press("Accept")
                    }, place: .sheet, check: { waiting($0) }),
                info(
                    "turn on linked devices", "You chose to allow linked devices in this group.", bottom: true,
                    prepare: devices(.eligible), act: press("Turn On Now…"), place: .sheet,
                    check: showing("Turn On Now")),
                info(
                    "waiting on eight members", "The names are tucked under the linked devices status.",
                    group(Person.named), bottom: true, prepare: devices(.membersNeedUpdate, many: true),
                    check: { app in
                        app.shows(L10n.plural("Waiting on %lld members", Int64(8))) || app.shows(showMoreMembers(app))
                    }),
                info(
                    "show names", "You expanded the list of members needing updates.", group(Person.named),
                    bottom: true, expandDeviceList: true,
                    prepare: devices(.membersNeedUpdate, many: true),
                    act: { app in
                        let summary = L10n.plural("Waiting on %lld members", Int64(8))
                        let more = showMoreMembers(app)
                        await app.wait { app.shows(summary) || app.shows(more) }
                        if app.shows(more) {
                            await app.press(more)
                            await app.scrollChatInfo(by: 160)
                        }
                    },
                    check: { app in
                        let summary = L10n.plural("Waiting on %lld members", Int64(8))
                        return app.shows("Show Less") || (app.shows(summary) && app.showsText("Needs update"))
                    }),
                info(
                    "waiting as a member", "Only admins see who needs to update.", club.with { $0.isMine = false },
                    bottom: true, prepare: devices(.membersNeedUpdate), see: ["Waiting for updates"]),
                info(
                    "turning on now", "The group is enabling linked devices.", bottom: true,
                    prepare: devices(.eligible), act: enable(false), check: { waiting($0) }),
                info(
                    "couldn’t turn on", "Linked devices couldn’t be enabled.", bottom: true,
                    prepare: devices(.eligible), act: enable(true),
                    check: { $0.session.accountScope?.accountDevicesModel(groupIdHex: id).error != nil }),
            ])
        static let encryption = DebugSection(
            "Chat Info Encryption",
            [
                info(
                    "standard", "This group still uses standard encryption.",
                    see: ["Not yet upgraded to quantum-safe. Upgrades automatically once everyone updates."]),
                info(
                    "quantum safe", "The group started with quantum-safe encryption.", prepare: security(false),
                    see: ["Protected with quantum-safe encryption."]),
                info(
                    "upgraded", "This group switched to quantum-safe encryption.", prepare: security(true),
                    see: ["Upgraded to quantum-safe encryption."]),
                info(
                    "upgrading", "The replacement group hasn’t arrived yet.",
                    club.with {
                        $0.changeGroup = {
                            $0.reinitialized = true
                            $0.successorStatus = .awaiting
                        }
                    }, see: ["Upgrading to quantum-safe…"]),
            ])
        static let diagnostics = DebugSection(
            "Chat Info Diagnostics",
            [
                info(
                    "no relays", "The group has no relay addresses.", club.with { $0.changeGroup = { $0.relays = [] } },
                    bottom: true, see: [L10n.string("Relays") + ", 0"]),
                info(
                    "relay addresses", "You expanded the list of relays.",
                    club.with { $0.changeGroup = { $0.relays = ["wss://hills.example", "wss://lake.example"] } },
                    bottom: true, act: press("Relays"), check: showing("wss://hills.example")),
                info(
                    "developer tools", "Developer mode adds a disclosure below the relays.", bottom: true,
                    prepare: { developer($0) }, see: ["Developer"]),
                info(
                    "group details", "You expanded the group identifiers and permissions.", bottom: true,
                    prepare: { developer($0) }, act: diagnostics(), check: showing("Copy Member List")),
                info(
                    "required components", "The group uses several encryption features.", bottom: true,
                    prepare: {
                        developer($0)
                        security(true)($0)
                    }, act: diagnostics { await $0.scrollChatInfo(by: 250) }, check: showing("Required components")),
                info(
                    "copied group id", "You copied the group identifier.", bottom: true, prepare: { developer($0) },
                    act: diagnostics { app in
                        await press(String(format: L10n.string("Copy %@"), L10n.string("Group ID")))(app)
                    }, check: { $0.runtime.copiedInDebugWindow }),
                info(
                    "transcript saved", "The export finished and shows where the file went.", bottom: true,
                    prepare: { developer($0) },
                    act: diagnostics {
                        $0.workspace.groupTranscriptExportStatus = String(
                            format: L10n.string("Exported %d transcript events to %@."), 9, "~/Documents/Book Club.json"
                        )
                    }, check: { $0.workspace.groupTranscriptExportStatus != nil }),
                info(
                    "member list copied", "The member list is on the clipboard.", bottom: true,
                    prepare: { developer($0) }, act: diagnostics(copyMembers), check: showing("Copied")),
                info(
                    "exporting", "You can cancel while the transcript is being saved.", bottom: true,
                    prepare: { developer($0) }, act: diagnostics { $0.workspace.isExportingGroupTranscript = true },
                    check: { $0.workspace.isExportingGroupTranscript }),
                info(
                    "copying members", "Stored profiles are still being read.", bottom: true,
                    prepare: { developer($0) },
                    act: diagnostics { app in
                        app.runtime.userProfileGateEnabled = true
                        app.hold(app.runtime.userProfileGate)
                        await copyMembers(app)
                    }, check: { $0.runtime.didReachUserProfileGate }),
                info(
                    "couldn’t copy", "One of the stored profiles couldn’t be read.", bottom: true,
                    prepare: { developer($0) },
                    act: diagnostics { app in
                        app.runtime.userProfileError = MarmotKitError.TransportClosed
                        await copyMembers(app)
                    }, check: { $0.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed)) }),
            ])
    }
#endif
