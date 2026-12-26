// coverage:ignore-file
//
//  DebugSidebarPart+Window.swift
//
//  The window around the chat list and the notices floating above it.
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSidebarPart {
        static let window = DebugSection(
            "Chat List Window",
            [
                DebugScreen("smallest window", "The chat and its sidebar share the minimum width.", smallWindow)
                    .shows {
                        $0.hasLoadedChat && $0.window?.contentView?.bounds.width == ChatInfoWindowMinimum.fullWidth
                    },
                DebugScreen(
                    "longer labels", "German labels share the smallest window with a long conversation name.",
                    smallWindow.speaking(.german).preparing { app in
                        app.add(
                            DebugChat(
                                0, "North Harbour Community Garden and Allotment Association", [.dan, .carol, .erin],
                                DebugChats.all[0].messages))
                    }
                ).shows {
                    $0.hasLoadedChat && $0.workspace.languagePreference == .german
                        && $0.window?.contentView?.bounds.width == ChatInfoWindowMinimum.fullWidth
                },
                DebugScreen(
                    "lockdown mode", "Pictures wait for a click while Lockdown Mode is on.",
                    DebugScenario(prepare: {
                        $0.sidebarMediaPolicy = MediaAutoDownloadPolicy(isLockdownModeEnabled: true)
                    })
                )
                .shows { $0.hasLoadedChat && $0.sidebarMediaPolicy?.isLockdownModeEnabled == true },
                DebugScreen(
                    "another profile", "Opening a message notification switches to the profile that received it.",
                    DebugScenario(
                        profiles: [DebugFixtures.account, DebugFixtures.otherAccount],
                        act: { app in
                            guard
                                let other = app.workspace.signedInAccounts.first(where: {
                                    $0.accountIdHex == DebugFixtures.otherAccountIdHex
                                })
                            else { return }
                            app.workspace.selectAccount(other)
                            await app.wait { app.session.accountScope?.account.id == other.id }
                            app.workspace.handleNotificationResponse([
                                "accountIdHex": app.owner.accountIdHex, "groupIdHex": DebugChat.id(2),
                            ])
                        })
                ).shows {
                    $0.workspace.activeAccount?.accountIdHex == DebugFixtures.accountIdHex
                        && $0.workspace.selectedChat?.id == DebugChat.id(2)
                        && $0.session.accountScope?.selectedConversationModel?.snapshot != nil
                },
                DebugScreen(
                    "some people left out", "A group opened without two people who couldn’t be added.",
                    DebugScenario(act: { app in
                        let people = [DebugChats.Person.priya, .farid]
                        let report = MemberResolutionReport(
                            outcomes: people.map {
                                .init(accountIdHex: $0.id, status: .missingKeyPackage, selectedDeviceCount: 0)
                            },
                            recipients: people.map {
                                .init(
                                    sourceQuery: $0.name, memberRef: $0.id, accountIdHex: $0.id,
                                    npub: MarkdownInlineFfi.npub($0.id), displayName: $0.name, pictureURL: nil)
                            })
                        app.workspace.backgroundStatus = report.notAddedNotice
                    })
                ).shows { $0.hasLoadedChat && $0.workspace.backgroundStatus?.contains("Farid") == true },
                DebugScreen(
                    "offline", "The open conversation is waiting for an internet connection.",
                    DebugScenario(isOffline: true)
                ).shows { $0.hasLoadedChat && $0.workspace.isOffline },
                DebugScreen(
                    "unsupported link", "The app couldn’t recognise an incoming link.", unsupported(offline: false)
                )
                .shows { $0.hasLoadedChat && $0.workspace.backgroundStatus != nil },
                DebugScreen(
                    "warning while offline", "A link warning appears while the connection is down.",
                    unsupported(offline: true)
                )
                .shows { $0.hasLoadedChat && $0.workspace.isOffline && $0.workspace.backgroundStatus != nil },
                DebugScreen(
                    "old notification", "The profile named in a notification has been removed.",
                    DebugScenario(act: { app in
                        app.workspace.handleNotificationResponse([
                            "accountIdHex": DebugFixtures.otherAccountIdHex, "groupIdHex": DebugChat.id(67),
                        ])
                    })
                ).shows { $0.hasLoadedChat && $0.workspace.backgroundStatus != nil },
                DebugScreen(
                    "unsent messages", "Quitting would lose a message that hasn’t been sent.",
                    DebugScenario(act: { app in
                        await app.wait { app.hasLoadedChat }
                        guard let window = app.window, let chat = app.workspace.selectedComposerDraftKey,
                            !Task.isCancelled
                        else { return }
                        app.workspace.pendingOutgoingTextMessagesByConversation[chat] = [
                            PendingOutgoingTextMessage(text: "I’ll bring the books.", state: .failed)
                        ]
                        guard !QuitConfirmation(workspace: app.workspace, ask: { false }).mayQuit() else { return }
                        // The app's own question, as a sheet: a modal alert would stop the list of states too.
                        // Quit only closes it.
                        QuitConfirmation.question {}.runModal { alert in
                            alert.beginSheetModal(for: window)
                            return .cancel
                        }
                    })
                ).shows(in: .sheet) { $0.hasLoadedChat && $0.window?.attachedSheet != nil },
                DebugScreen(
                    "check a link", "A link points somewhere different from its label.",
                    .chat([
                        DebugMessage(.dan, "See the map", 6).formatted(
                            .lines(
                                .web(
                                    "https://maps.invalid:8443/trail", label: "See the map",
                                    asking: [.labelNotUrl, .nonDefaultPort])))
                    ])
                    .then { app in
                        await app.wait { app.hasLoadedChat }
                        guard let url = URL(string: "https://maps.invalid:8443/trail") else { return }
                        app.linkConfirmation.pending = .init(
                            url: url, displayHost: nil, confirmationReasons: [.labelNotUrl, .nonDefaultPort])
                    }
                ).shows(in: .sheet) { $0.linkConfirmation.pending != nil },
            ])

        private static var smallWindow: DebugScenario {
            DebugScenario(act: { app in
                app.resizeWindow(width: ChatInfoWindowMinimum.fullWidth, height: 620)
            })
        }

        private static func unsupported(offline: Bool) -> DebugScenario {
            DebugScenario(
                isOffline: offline,
                act: { app in
                    if let url = URL(string: "marmot://event/unknown") { app.workspace.handleDeepLinkURL(url) }
                })
        }
    }
#endif
