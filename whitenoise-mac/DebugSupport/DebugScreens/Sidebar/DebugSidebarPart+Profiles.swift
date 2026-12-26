// coverage:ignore-file
//
//  DebugSidebarPart+Profiles.swift
//
//  Selecting chats and switching between profiles.
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSidebarPart {
        static let selection = DebugSection(
            "Selecting Chats",
            [
                DebugScreen("several chats", "Two chats are selected for a shared action.", batch())
                    .shows { $0.batchSelection?.selectedIds.count == 2 },
                reachedDuringSelection,
                DebugScreen(
                    "add a profile", "Adding a profile ends the selection and opens sign-in above the chats.",
                    batch { app, _ in
                        await app.press("sidebar.profileSwitcher")
                        await app.press("Add Profile…")
                    }
                ).shows(in: .sheet) {
                    $0.addProfile.isPresented(in: $0.workspace) && $0.batchSelection?.isActive == false
                },
                DebugScreen(
                    "leave together", "Leaving two conversations needs confirmation.",
                    batch { app, model in
                        await model.requestLeave(app.pickedChats)?.value
                    }
                ).shows(in: .sheet) { $0.batchSelection?.pendingLeave?.count == 2 },
                DebugScreen(
                    "delete together", "Two past chats are about to be deleted from this Mac.",
                    batch(left: true) { app, model in
                        _ = model.requestDelete(app.pickedChats)
                    }
                ).shows(in: .sheet) { $0.batchSelection?.pendingDelete?.count == 2 },
                DebugScreen(
                    "couldn’t archive", "Both selected conversations failed to move to the archive.",
                    batch { app, model in
                        app.runtime.setGroupArchivedError = MarmotKitError.StorageFull(details: "archive")
                        await model.setArchived(true, groupIds: model.orderedSelection)?.value
                    }
                ).shows(in: .sheet) { $0.batchSelection?.alert != nil },
            ])

        private static func batch(
            left: Bool = false,
            action: @escaping @MainActor (DebugApp, ChatListSelectionViewModel) async -> Void = { _, _ in }
        ) -> DebugScenario {
            let chats =
                left
                ? departed
                : DebugChats.all.map { chat in
                    chat.isDirect ? chat : chat.with { $0.admins = Array($0.people.prefix(1)) }
                }
            return rows(chats, filter: left ? .left : .active).then { app in
                guard let model = app.batchSelection else { return }
                await app.wait { model.visibleOrder.count >= 2 }
                let ids = Array(model.visibleOrder.prefix(2))
                guard ids.count == 2 else { return }
                model.begin(with: ids[0])
                model.toggle(ids[1])
                await app.wait { model.isScopeReady }
                await action(app, model)
            }
        }

        static let profiles = DebugSection(
            "Sidebar Profiles",
            [
                switcher("one profile", "Only the current profile is signed in.", 1),
                switcher("two profiles", "Another profile has unread messages.", 2),
                switcher("unread counts", "One profile has over a hundred unread messages and another has none.", 5),
                switcher("scrolling", "The profiles no longer fit above Add Profile and Settings.", 26),
                switcher("highlighted row", "The pointer rests over Add Profile.", 3, hover: true),
                switcher("busy", "The profiles can’t be switched while one is signing out.", 2, busy: true),
                DebugScreen(
                    "choosing a profile", "The remaining profiles are unavailable while sign-out finishes.",
                    DebugScenario(
                        profiles: [DebugFixtures.account, DebugFixtures.otherAccount],
                        arrange: { app in
                            app.workspace.activeAccountId = nil
                            app.workspace.isSigningOutAccount = true
                        })
                ).shows {
                    $0.workspace.activeAccount == nil && $0.workspace.isAccountMutationInProgress
                        && $0.workspace.signedInAccounts.count == 2
                },
            ])

        private static func switcher(
            _ title: String, _ note: String, _ count: Int, hover: Bool = false, busy: Bool = false
        ) -> DebugScreen {
            let people = Array(
                ([DebugChats.Person.longName] + DebugChats.Person.crowd(count + 1).filter { $0 != .longName }).prefix(
                    max(0, count - 2)))
            let profiles =
                Array([DebugFixtures.account, DebugFixtures.otherAccount].prefix(count))
                + people.map {
                    DebugFixtures.makeAccount(label: "debug-\($0.id.prefix(8))", id: $0.id)
                }
            return DebugScreen(
                title, note,
                DebugScenario(
                    profiles: profiles,
                    prepare: { app in
                        for person in people {
                            app.runtime.installProfile(accountIdHex: person.id, profile: person.profile)
                        }
                        let entries = profiles.enumerated().map { index, profile in
                            let unread: UInt64 = index == 1 ? 7 : index == 2 ? 124 : 0
                            return AccountAttentionEntryFfi(
                                accountIdHex: profile.accountIdHex,
                                state: .ready(
                                    total: .init(
                                        unreadCount: unread, unreadMentionCount: 0,
                                        unreadConversations: unread > 0 ? 1 : 0, attentionOnlyConversations: 0)))
                        }
                        app.runtime.accountAttentionInitialSnapshot = .init(
                            subscriptionGeneration: "profiles", sequence: 1, accounts: entries)
                    },
                    act: { app in
                        await app.press("sidebar.profileSwitcher")
                        await app.wait { app.shows("sidebar.profileSwitcher.panel") }
                        if busy { app.workspace.isSigningOutAccount = true }
                        if hover {
                            try? await Task.sleep(for: .milliseconds(400))
                            await app.hover("Add Profile…")
                        }
                    })
            ).shows { app in
                app.workspace.signedInAccounts.count == count && app.shows("sidebar.profileSwitcher.panel")
                    && app.workspace.isAccountMutationInProgress == busy && (!busy || !app.canPress("Add Profile…"))
                    && (count < 3
                        || app.session.accountScope?.attentionModel.unreadCount(accountIdHex: profiles[2].accountIdHex)
                            == 124)
            }
        }
    }

    private extension DebugApp {
        var pickedChats: [ChatItem] {
            guard let scope = session.accountScope else { return [] }
            return scope.chatListModel.chatItems(for: sidebarRows, nicknames: workspace.activeContactNicknames)
                .filter { scope.chatListSelection.isSelected($0.id) }
        }

        var batchSelection: ChatListSelectionViewModel? { session.accountScope?.chatListSelection }
    }
#endif
