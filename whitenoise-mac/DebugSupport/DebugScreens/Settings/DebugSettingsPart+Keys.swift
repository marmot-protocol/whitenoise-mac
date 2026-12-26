// coverage:ignore-file
//
//  DebugSettingsPart+Keys.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        /// Leaves an approval or a connection check unanswered while status is still reported.
        nonisolated final class WaitingSigner: Nip46SessionHandle {
            let session: FakeNip46SessionHandle
            let gate: AsyncFfiGate

            init(session: FakeNip46SessionHandle, gate: AsyncFfiGate) {
                self.session = session
                self.gate = gate
            }

            func approvePermissions(version: UInt32, grants: [String]) async throws {
                await gate.passIfArmed()
                try await session.approvePermissions(version: version, grants: grants)
            }

            func permissions() -> Nip46PermissionsFfi { session.permissions() }
            func reviewPermissions() -> Nip46PermissionsFfi { session.reviewPermissions() }
            func connect() async throws -> String { try await session.connect() }
            func pairingOffer() async throws -> String { try await session.pairingOffer() }
            func uri() throws -> String { try session.uri() }
            func status() -> Nip46StatusFfi { session.status() }
            func ping() async throws {
                await gate.passIfArmed()
                try await session.ping()
            }
            func disconnect() { session.disconnect() }
            func cancel() { session.cancel() }
            func cancelRequest(requestId: String) throws { try session.cancelRequest(requestId: requestId) }
            func completeAuth(requestId: String) throws { try session.completeAuth(requestId: requestId) }
            func logout() async throws { try await session.logout() }
        }

        static let passphrase = "coast-7-walks-on-sand"
        static func password(
            _ title: String, _ note: String, _ value: String, confirm: String? = nil, busy: Bool = false,
            failed: Bool = false
        ) -> DebugScreen {
            page(
                .identityKeys, title, note, place: .settingsSheet,
                act: { app in
                    await app.press("Back Up Private Key…")
                    await app.press("Export With a Password…")
                    try? await Task.sleep(for: .milliseconds(650))
                    await app.wait { fields(app.settingsWindow?.attachedSheet).count == 2 }
                    if !value.isEmpty { await enter(value, in: "Password", on: app) }
                    if let confirm { await enter(confirm, in: "Confirm Password", on: app) }
                    app.workspace.isExportingPrivateKey = busy
                    if failed { app.workspace.setSettingsError(failure) }
                },
                check: { app in
                    guard fields(app.settingsWindow?.attachedSheet).count == 2 else { return false }
                    if failed { return app.settings.lastError == failure }
                    if busy { return app.workspace.isExportingPrivateKey }
                    if let confirm {
                        return confirm == value ? app.canPress("Export") : app.showsText("Passwords don't match.")
                    }
                    return fields(app.settingsWindow?.attachedSheet).first?.stringValue == value
                })
        }

        private static func showsPermissions(_ app: DebugApp, _ signer: RemoteSignerSettingsViewModel) -> Bool {
            guard let permissions = signer.pendingPermissions else { return false }
            let locale = app.workspace.preferredLocale
            return app.showsText(
                String(
                    format: L10n.string("Permission set %lld", locale: locale), locale: locale,
                    Int64(permissions.version)))
        }

        static func signerPage(
            _ title: String, _ note: String, _ state: Nip46StateFfi, place: DebugPlace = .settings,
            loading: Bool = false, failed: Bool = false, waiting: Bool = false, expanded: Bool = false,
            act: @escaping @MainActor (DebugApp, RemoteSignerSettingsViewModel) async -> Void = { _, _ in },
            check: @escaping @MainActor (RemoteSignerSettingsViewModel) -> Bool
        ) -> DebugScreen {
            page(
                .identityKeys, title, note, place: place, profiles: [DebugFixtures.makeAccount(external: true)],
                arrange: { app in
                    guard let signer = model(app)?.remoteSigner else { return }
                    app.settings.expandsSignerPermissions = expanded
                    let handle = FakeNip46SessionHandle(
                        status: .init(
                            state: state, lastError: nil,
                            authUrl: state == .approval ? "https://signer.invalid/approve" : nil,
                            requestId: state == .approval ? "request-1" : nil, generation: 1),
                        connectedPublicKeyHex: app.owner.accountIdHex)
                    if failed { handle.pingError = MarmotKitError.TransportClosed }
                    if waiting {
                        app.runtime.nip46SessionsByAccountRef[signer.accountRef] = WaitingSigner(
                            session: handle, gate: app.holdAction())
                    } else {
                        app.runtime.nip46SessionsByAccountRef[signer.accountRef] = handle
                    }
                    if loading {
                        let gate = app.holdAction()
                        app.runtime.beforeSignerResume = { await gate.passIfArmed() }
                    }
                },
                act: { app in
                    guard let signer = model(app)?.remoteSigner, !loading else { return }
                    await app.wait { signer.status != .unknown && !signer.isLoading }
                    await act(app, signer)
                },
                check: { app in
                    guard let signer = model(app)?.remoteSigner else { return false }
                    return check(signer) && (!expanded || showsPermissions(app, signer))
                })
        }
        static let keys = DebugSection(
            "Keys on This Mac",
            [
                page(
                    .identityKeys, "public key copied", "Someone copied the public key.",
                    act: { await copy("Copy npub", on: $0) }
                ) { $0.runtime.copiedInDebugWindow },
                page(.identityKeys, "concealed", "The private key stays hidden until requested.") {
                    $0.shows("Show private key")
                },
                page(
                    .identityKeys, "confirm reveal", "Someone asked to see the private key.", place: .settingsSheet,
                    act: { model($0)?.profileKeys.request(.reveal) }
                ) { model($0)?.profileKeys.pendingConfirmation == .reveal },
                page(
                    .identityKeys, "confirm copy", "Someone asked to copy the private key.", place: .settingsSheet,
                    act: { model($0)?.profileKeys.request(.copy) }
                ) { model($0)?.profileKeys.pendingConfirmation == .copy },
                page(
                    .identityKeys, "revealed", "Someone confirmed the request to see the key.",
                    act: { model($0)?.profileKeys.confirm(.reveal) }
                ) { model($0)?.profileKeys.isRevealed == true },
                page(
                    .identityKeys, "copy confirmed", "The checkmark confirms a private key copy.",
                    act: { model($0)?.profileKeys.copyConfirmation.confirm(for: DebugApp.copyConfirmationDuration) }
                ) { model($0)?.profileKeys.copyConfirmation.isConfirming == true },
                page(
                    .identityKeys, "revealing", "The private key is still being read.",
                    arrange: { app in
                        let gate = app.holdRead()
                        app.runtime.beforeKeyRead = {
                            gate.passIfArmed()
                            throw CancellationError()
                        }
                    }, act: { model($0)?.profileKeys.confirm(.reveal) }
                ) { model($0)?.profileKeys.actionInFlight == .reveal },
                page(
                    .identityKeys, "copying", "The private key is still being read.",
                    arrange: { app in
                        let gate = app.holdRead()
                        app.runtime.beforeKeyRead = {
                            gate.passIfArmed()
                            throw CancellationError()
                        }
                    }, act: { model($0)?.profileKeys.confirm(.copy) }
                ) { model($0)?.profileKeys.actionInFlight == .copy },
                page(
                    .identityKeys, "couldn’t read", "The key could not be retrieved.",
                    prepare: { $0.runtime.revealNsecError = MarmotKitError.KeystoreUnavailable(details: "") },
                    act: { model($0)?.profileKeys.confirm(.reveal) }
                ) { model($0)?.profileKeys.error != nil },
            ])

        static let backup = DebugSection(
            "Private Key Backup",
            [
                page(
                    .identityKeys, "choose protection", "Someone chose to back up the key.", place: .settingsSheet,
                    act: { await $0.press("Back Up Private Key…") }
                ) { $0.shows("Export With a Password…") },
                password("with a password", "Both password fields are empty.", ""),
                password("short password", "The first password is short.", "sun"),
                password("fair password", "A longer password has been entered.", "coastwalktoday"),
                password("ready to export", "Both passwords match.", passphrase, confirm: passphrase),
                password(
                    "different passwords", "The second password differs from the first.", passphrase, confirm: "quiet"),
                password(
                    "exporting", "The encrypted backup is being prepared.", passphrase, confirm: passphrase, busy: true),
                page(
                    .identityKeys, "without a password", "The unencrypted backup is being prepared.",
                    act: { $0.workspace.isExportingPrivateKey = true }
                ) { $0.workspace.isExportingPrivateKey },
                password(
                    "couldn’t export", "A failed export leaves both passwords in place.", passphrase,
                    confirm: passphrase, failed: true),
            ])

        static let signer = DebugSection(
            "Remote Signer Settings",
            [
                signerPage("connected", "The signer holds the private key.", .ready) { $0.status == .connected },
                signerPage("connecting", "A connection is being established.", .connecting) {
                    $0.status == .connecting
                },
                signerPage("approval needed", "A request needs approval in the signer.", .approval) {
                    $0.status == .approvalRequired
                },
                signerPage("permissions to review", "The signer needs new permissions.", .permissionApproval) {
                    $0.status == .permissionApprovalRequired
                },
                signerPage("disconnected", "The connection has closed.", .disconnected) { $0.status == .disconnected },
                signerPage("signed out", "The signer ended the session.", .loggedOut) { $0.status == .loggedOut },
                signerPage("unavailable", "The signer cannot be reached.", .unavailable) { $0.status == .unavailable },
                signerPage(
                    "connection checked", "A connection check succeeded.", .ready,
                    act: { _, signer in await signer.checkConnection() }
                ) { $0.statusMessage != nil },
                signerPage(
                    "all permissions", "Someone expanded the list of permissions.", .permissionApproval, expanded: true,
                    act: { app, signer in
                        await bottom(app)
                        await app.wait { showsPermissions(app, signer) }
                        await bottom(app)
                    }
                ) { $0.pendingPermissions != nil },
                signerPage(
                    "confirm disconnect", "Someone chose to disconnect the signer.", .ready, place: .settingsSheet,
                    act: { app, _ in await app.press("settings.remote-signer.disconnect") }
                ) { $0.canDisconnect },
                signerPage(
                    "reconnect", "A new signer connection is needed.", .disconnected, place: .settingsSheet,
                    act: { _, signer in signer.presentReconnectSheet() }
                ) { $0.isReconnectSheetPresented },
                signerPage(
                    "waiting for approval", "The approval was acknowledged and the signer has yet to respond.",
                    .approval,
                    act: { app, signer in
                        guard
                            let handle = app.runtime.nip46SessionsByAccountRef[signer.accountRef]
                                as? FakeNip46SessionHandle
                        else { return }
                        let waiting = handle.currentStatus
                        signer.acknowledgeAuthChallenge()
                        handle.currentStatus = waiting
                    }
                ) { $0.hasAcknowledgedAuth },
                signerPage(
                    "approving permissions", "The signer is accepting the new permissions.", .permissionApproval,
                    waiting: true,
                    act: { app, signer in
                        await bottom(app)
                        await signer.approvePendingPermissions()
                    }
                ) { $0.isApprovingPermissions },
                signerPage("checking", "The saved signer session is still opening.", .ready, loading: true) {
                    $0.isLoading
                },
                signerPage(
                    "checking the connection", "The signer has yet to answer the check.", .ready, waiting: true,
                    act: { _, signer in await signer.checkConnection() }
                ) { $0.isCheckingConnection },
                signerPage(
                    "disconnected here", "Someone just disconnected the signer from this Mac.", .ready,
                    act: { _, signer in await signer.disconnectRemoteSigner() }
                ) { $0.status == .disconnected && !$0.canDisconnect && $0.statusMessage != nil },
                signerPage(
                    "no saved connection", "This Mac no longer has a connection to the signer.", .ready,
                    act: { app, signer in
                        app.runtime.nip46SessionsByAccountRef[signer.accountRef] = nil
                        await signer.load()
                    }
                ) { $0.status == .disconnected && !$0.canDisconnect && $0.statusMessage == nil },
                signerPage(
                    "disconnecting", "The local signer session is being removed.", .ready,
                    act: { app, signer in
                        let gate = app.holdAction()
                        app.runtime.beforeSignerRemoval = { await gate.passIfArmed() }
                        await signer.disconnectRemoteSigner()
                    }
                ) { $0.isDisconnecting },
                signerPage(
                    "connection failed", "The connection check failed.", .ready, failed: true,
                    act: { _, signer in await signer.checkConnection() }
                ) { $0.error != nil },
            ])
    }
#endif
