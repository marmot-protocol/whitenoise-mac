// coverage:ignore-file
//
//  DebugLinking+Closed.swift
//
//  Chats that aren’t ready for linked devices.
//

#if DEBUG
    import MarmotKit

    extension DebugLinking {
        static var closedChats: [DebugScreen] {
            [
                closed("turning on automatically", "Only an admin can turn on linked devices early.", .expanded),
                closed("waiting on updates", "Some chats need new devices or updated apps.", .waiting),
                closed("confirm early start", "Turn On Now asks before making the change.", .confirm),
                closed(
                    "chat catching up", "The chat may be out of date, so the change needs another confirmation.",
                    .advisory),
                closed("turning on", "Linked devices are being turned on for one chat.", .enabling),
                closed("checking chats", "The device list is ready but the chat names are still loading.", .loading),
                closed("count only", "The number of chats was known before the list failed to load.", .fallback),
                closed("couldn’t turn on", "The change failed and the chat is still listed.", .failure),
            ]
        }

        private enum ClosedState { case expanded, waiting, confirm, advisory, enabling, loading, fallback, failure }

        private static func closed(_ title: String, _ note: String, _ state: ClosedState) -> DebugScreen {
            let id = closedChatRecords[0].groupIdHex
            return deviceScreen(
                title, note, in: state == .confirm || state == .advisory ? .settingsSheet : .settings,
                report: {
                    if state != .loading && state != .fallback {
                        $0.chatsClosedToLinkedDevices =
                            state == .failure ? Array(closedChatRecords.prefix(2)) : closedChatRecords
                    }
                },
                act: { stage in
                    let app = stage.app
                    await app.waitForDeviceRow()
                    let closed = stage.linking.closedChats
                    if state == .loading || state == .fallback {
                        stage.state.chatsClosedToLinkedDevices = closedChatRecords
                        await stage.linking.refreshDevices()
                        if state == .loading { app.hold(stage.state.closedReadGate) }
                        if state == .fallback { stage.state.closedReadError = MarmotKitError.TransportClosed }
                        await closed.load()
                        return
                    }
                    await app.wait { closed.hasClosedChats && !closed.isLoading }
                    if state == .waiting {
                        // The model can finish loading before the disclosure is in the window.
                        let headings = ["Waiting on Members", "Waiting on members to update"]
                        await app.wait { headings.contains(where: app.shows) }
                        if let heading = headings.first(where: app.shows) {
                            await app.expandDeviceGroup(heading)
                        }
                        return
                    }
                    let headings = ["Turning On Automatically", "Turning on automatically"]
                    await app.wait { headings.contains(where: app.shows) }
                    if let heading = headings.first(where: app.shows) {
                        await app.expandDeviceGroup(heading)
                    }
                    await app.wait { app.shows("Turn On Now…") }
                    app.runtime.accountDevicesReadiness[id] = AccountDevicesReadinessFfi(
                        activation: .eligible, ownAccount: nil, blockingAccounts: [])
                    switch state {
                    case .confirm, .advisory:
                        app.runtime.groupChangeAdvisoryRefusals[id] =
                            state == .advisory ? .GroupCatchingUp(groupIdHex: id) : nil
                        await app.press("Turn On Now…")
                        if state == .advisory { await app.press("Turn On Now") }
                    case .enabling, .failure:
                        if state == .enabling {
                            app.hold(app.runtime.chatInfoActionGate)
                        } else {
                            app.runtime.enableDevicesError = MarmotKitError.TransportClosed
                        }
                        _ = await closed.enable(groupIdHex: id, advisory: nil)
                    default: break
                    }
                },
                check: { stage in
                    let closed = stage.linking.closedChats
                    switch state {
                    case .expanded: return stage.app.shows("Turn On Now…")
                    case .waiting:
                        return stage.app.showsText("Waiting for a device to rejoin")
                            || stage.app.showsText(
                                "At least one device in this chat needs to rejoin before linked devices can turn on.")
                    case .confirm: return stage.app.shows("Turn On Now")
                    case .advisory: return stage.app.shows("Continue anyway")
                    case .loading: return closed.isLoading && stage.app.shows("Checking chats…")
                    case .fallback:
                        return stage.state.closedReadError != nil && !closed.isLoading && !closed.hasClosedChats
                            && stage.linking.chatsClosedToLinkedDevices > 0
                    case .enabling: return closed.isEnabling(id)
                    case .failure: return closed.error.map { stage.app.showsText($0) } ?? false
                    }
                })
        }
    }
#endif
