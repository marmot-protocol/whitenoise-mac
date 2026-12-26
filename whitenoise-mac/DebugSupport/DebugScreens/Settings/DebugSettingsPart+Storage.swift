// coverage:ignore-file
//
//  DebugSettingsPart+Storage.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        enum DownloadScene {
            case normal, folder, empty, reclaimed, confirm, loading, counting, clearing, saving, picking, failed,
                readError
        }
        static func downloads(_ title: String, _ note: String, _ scene: DownloadScene) -> DebugScreen {
            page(
                .storage, title, note, place: scene == .confirm ? .settingsSheet : .settings,
                arrange: { app in
                    switch scene {
                    case .loading: break
                    case .readError:
                        app.runtime.attachmentDownloadPolicyError = MarmotKitError.StorageBusy(details: "busy")
                    case .picking, .saving:
                        let gate = app.holdAction()
                        app.runtime.beforeStorageSave = { await gate.passIfArmed() }
                    case .failed: app.runtime.beforeStorageSave = { throw MarmotKitError.StorageBusy(details: "busy") }
                    default: break
                    }
                },
                act: { app in
                    app.workspace.mediaDownloadDestinationPath = "/Users/alice/Downloads"
                    guard let limits = model(app)?.storage, scene != .readError else { return }
                    if scene == .loading {
                        app.hold(app.runtime.settingsReadGate)
                        return
                    }
                    await app.wait { limits.policy != nil }
                    let workspace = app.workspace
                    if scene != .empty && scene != .reclaimed {
                        workspace.mediaCacheFootprint = .init(entryCount: 23, byteCount: 84 << 20)
                    }
                    switch scene {
                    case .folder: workspace.mediaDownloadDestinationPath = nil
                    case .picking: app.settings.requestedStorageLimitMiB = 1024
                    case .saving, .failed:
                        await limits.saveLimits(
                            retainedBytes: 1024 << 20, diskReserve: 256 << 20, transferLimit: 64 << 20)
                    case .counting: workspace.isLoadingMediaCacheFootprint = true
                    case .clearing: workspace.isClearingMediaCache = true
                    case .reclaimed: workspace.mediaCacheReclaimedByteCount = 84 << 20
                    default: break
                    }
                    if [.empty, .counting, .clearing, .confirm, .reclaimed].contains(scene) { await bottom(app) }
                    if scene == .confirm { await app.press("Clear Cache…") }
                },
                check: { app in
                    guard let limits = model(app)?.storage else { return false }
                    switch scene {
                    case .loading: return limits.isLoading
                    case .failed, .readError: return limits.error != nil
                    case .picking, .saving: return limits.isSaving
                    case .folder: return limits.policy != nil && app.workspace.mediaDownloadDestinationPath == nil
                    case .counting: return app.workspace.isLoadingMediaCacheFootprint && limits.policy != nil
                    case .clearing: return app.workspace.isClearingMediaCache
                    case .reclaimed: return app.workspace.mediaCacheReclaimedByteCount != nil
                    default: return limits.policy != nil
                    }
                })
        }

        enum StorageScene {
            case overview, bottom, empty, noChats, moving, paused, compacting, loading, chatError, usageError, stale,
                paging, moreError
            case largest, chat, missing, noUsage, pending, selected, emptyTable, many, tableLoading, moreFiles,
                tableError, filesFailed, removing, rowError
            case confirmAll, confirmOlder, confirmChatOlder, clear, older, chatAll, chatOlder, clearFailed, olderFailed,
                chatFailed

            var inChat: Bool {
                [
                    .chat, .missing, .noUsage, .pending, .confirmAll, .confirmChatOlder, .chatAll, .chatOlder,
                    .chatFailed,
                ].contains(self)
            }
            var inTable: Bool {
                [
                    .largest, .selected, .emptyTable, .many, .tableLoading, .moreFiles, .tableError, .filesFailed,
                    .removing, .rowError,
                ].contains(self)
            }
            var group: String {
                switch self {
                case .missing: return String(repeating: "1d", count: 32)
                case .noUsage: return DebugChats.all.last!.id
                case .pending: return invitation.id
                default: return DebugFixtures.groupIdHex
                }
            }
            var invitation: DebugChat {
                var chat = DebugChat(608, "Weekend walks", [.erin, .dan], [])
                chat.isInvitation = true
                return chat
            }
        }

        static func fillStorage(_ app: DebugApp, _ scene: StorageScene) {
            let runtime = app.runtime
            if scene == .pending { app.add(scene.invitation) }
            let count = [.many, .moreFiles, .filesFailed].contains(scene) ? 56 : scene == .empty ? 0 : 8
            let group = scene == .noUsage ? DebugFixtures.groupIdHex : scene.group
            let files: [RetainedAttachmentSummaryFfi] = (0..<count).map { index in
                let id = String(format: "%064x", index + 701)
                let names = [
                    "Coast walk.mov", "Route.pdf", "Sunrise.jpg", "Tide times.pdf", "Harbour.jpg", "Lookout.jpg",
                    "Cliffs.jpg", "Dunes.jpg",
                ]
                let name = index < names.count ? names[index] : "Walk \(index + 1).jpg"
                let type =
                    name.hasSuffix(".mov") ? "video/mp4" : name.hasSuffix(".pdf") ? "application/pdf" : "image/jpeg"
                return RetainedAttachmentSummaryFfi(
                    groupIdHex: index % 2 == 0 ? group : DebugChats.all[1].id,
                    target: .init(messageIdHex: id, sourceMessageIdHex: id, attachmentIndex: 0),
                    byteCount: UInt64(180_000_000 / (index + 1)), mediaType: type, fileName: name,
                    receivedAt: DebugFixtures.daysAgo(Double(index * 17 + 1)))
            }
            runtime.retainedAttachmentSummaries = scene == .emptyTable ? [] : files
            runtime.chatStorageUsage = Dictionary(grouping: files, by: \.groupIdHex).map { id, items in
                ChatAttachmentUsageFfi(
                    groupIdHex: id, bytes: items.reduce(0) { $0 + $1.byteCount }, attachmentCount: UInt64(items.count))
            }.sorted { $0.bytes > $1.bytes }
            if scene == .noChats { runtime.chatStorageUsage = [] }
            let migration: AttachmentMigrationStateFfi =
                scene == .moving
                ? .running : scene == .paused ? .paused : scene == .compacting ? .compacting : .complete
            runtime.attachmentStorageUsageResult = .init(
                mediaBytes: files.reduce(0) { $0 + $1.byteCount }, legacyBytes: 0, attachmentCount: UInt64(count),
                databaseBytes: 24 << 20, databaseFreeBytes: 0, migration: migration, migrationBytes: 82 << 20,
                cacheBytes: count == 0 ? 0 : 18 << 20)
            switch scene {
            case .loading:
                let gate = app.holdAction()
                runtime.beforeUsageRead = { await gate.passIfArmed() }
            case .usageError: runtime.attachmentStorageUsageError = MarmotKitError.StorageBusy(details: "busy")
            case .chatError: runtime.beforeChatSizes = { _ in throw MarmotKitError.StorageBusy(details: "busy") }
            case .paging, .moreError:
                runtime.chatSizePageLength = 1
                let gate = app.holdAction()
                runtime.beforeChatSizes = { more in
                    if more {
                        if scene == .moreError { throw MarmotKitError.StorageBusy(details: "busy") }
                        await gate.passIfArmed()
                    }
                }
            case .clear:
                app.hold(runtime.clearAvatarCacheGate)
            case .clearFailed: runtime.clearAvatarCacheError = MarmotKitError.StorageBusy(details: "busy")
            case .older, .chatAll, .chatOlder:
                let gate = app.holdAction()
                runtime.beforeBulkRemoval = { await gate.passIfArmed() }
            case .olderFailed, .chatFailed:
                runtime.bulkAttachmentRemovalError = MarmotKitError.StorageBusy(details: "busy")
            case .tableLoading, .moreFiles:
                let gate = app.holdAction()
                runtime.beforeLargestFiles = { more in if more == (scene == .moreFiles) { await gate.passIfArmed() } }
            case .tableError, .filesFailed:
                runtime.beforeLargestFiles = { more in
                    if more == (scene == .filesFailed) { throw MarmotKitError.StorageBusy(details: "busy") }
                }
            case .removing:
                let gate = app.holdAction()
                runtime.attachmentLocalAssetsHook = { await gate.passIfArmed() }
            default: break
            }
        }

        static func storagePage(_ title: String, _ note: String, _ scene: StorageScene) -> DebugScreen {
            let sheet = [StorageScene.confirmAll, .confirmOlder, .confirmChatOlder].contains(scene)
            return page(
                .manageStorage, title, note, place: sheet ? .settingsSheet : .settings,
                prepare: { fillStorage($0, scene) },
                act: { app in
                    guard let storage = model(app)?.manageStorage, scene != .loading, scene != .usageError else {
                        return
                    }
                    await app.wait { storage.usage != nil && (storage.chats.pageCount > 0 || storage.chatsFailed) }
                    if scene == .confirmChatOlder {
                        app.settings.initialChatRemoval = .init(age: .threeMonths, now: .now, calendar: .current)
                    }
                    if scene.inChat { app.settings.show(.storageChat(groupIdHex: scene.group)) }
                    if scene.inTable { app.settings.show(.largestAttachments) }
                    switch scene {
                    case .bottom, .chatError, .paging, .moreError, .noChats: await bottom(app)
                    case .stale:
                        app.runtime.attachmentStorageUsageError = MarmotKitError.StorageBusy(details: "busy")
                        await storage.refreshUsage()
                    case .clear, .clearFailed: await storage.clearCache()
                    case .older, .chatOlder, .olderFailed:
                        await storage.removeOlder(
                            than: .init(age: .threeMonths, now: .now, calendar: .current),
                            in: scene.inChat ? .chat(scene.group) : .account)
                    case .chatAll, .chatFailed: await storage.removeAllAttachments(inChat: scene.group)
                    case .confirmAll: await app.press("Remove All Attachments…")
                    case .confirmOlder: await app.press("Remove…")
                    case .selected:
                        await app.wait { storage.attachmentPages(.account).pageCount > 0 }
                        try? await Task.sleep(for: .milliseconds(400))
                        let tables = descendants(app.settingsWindow?.contentView).compactMap { $0 as? NSTableView }
                        tables.first(where: { $0.tableColumns.count > 1 })?.selectRowIndexes(
                            IndexSet(integer: 0), byExtendingSelection: false)
                    case .moreFiles, .filesFailed:
                        await app.wait { storage.attachmentPages(.account).pageCount == 1 }
                        await storage.loadMoreAttachments(.account)
                    case .removing, .rowError:
                        await app.wait { !storage.attachmentPages(.account).items.isEmpty }
                        if let first = storage.attachmentPages(.account).items.first { await storage.remove(first) }
                    default: break
                    }
                },
                check: { app in
                    guard let storage = model(app)?.manageStorage,
                        !(scene.inChat || scene.inTable) || app.settings.step != nil
                    else { return false }
                    switch scene {
                    case .loading: return storage.epoch > 0 && storage.usage == nil
                    case .usageError, .stale: return storage.usageRefresh.failed
                    case .chatError, .moreError: return storage.chatsFailed
                    case .paging: return storage.isLoadingChats && !storage.chats.items.isEmpty
                    case .tableLoading, .moreFiles:
                        return storage.loadingAttachments.contains(.account)
                            && (scene == .tableLoading || storage.attachmentPages(.account).pageCount == 1)
                    case .filesFailed, .tableError: return storage.attachmentsFailed.contains(.account)
                    case .clear, .older, .chatAll, .chatOlder, .removing: return storage.operation != nil
                    case .clearFailed, .olderFailed, .chatFailed, .rowError: return storage.failedOperation != nil
                    case .selected: return app.shows("Remove")
                    case .empty: return app.showsText(L10n.plural("%lld attachments", Int64(0)))
                    case .noChats, .emptyTable, .noUsage: return app.showsText("No downloaded attachments")
                    case .missing: return app.showsText("Conversation unavailable")
                    case .chat: return app.showsText("Book Club, " + L10n.plural("%lld attachments", Int64(4)))
                    case .pending: return app.showsText("Weekend walks, " + L10n.plural("%lld attachments", Int64(4)))
                    case .moving: return app.showsText("Updating Attachment Storage")
                    case .paused: return app.showsText("Attachment Storage Update Paused")
                    case .compacting: return app.showsText("Reclaiming Space")
                    default:
                        return scene.inTable
                            ? storage.attachmentPages(.account).pageCount > 0 : storage.chats.pageCount > 0
                    }
                })
        }
        static let data = DebugSection(
            "Download Settings",
            [
                downloads("downloads and limits", "Attachments can download automatically.", .normal),
                downloads("folder unavailable", "The chosen folder can no longer be opened.", .folder),
                downloads("empty cache", "No attachments are cached.", .empty),
                downloads("space reclaimed", "The cache was cleared.", .reclaimed),
                downloads("clear cache", "Someone chose to clear cached attachments.", .confirm),
                downloads("reading limits", "The download limits are still loading.", .loading),
                downloads("measuring cache", "The cache size is being calculated.", .counting),
                downloads("clearing", "Cached attachments are being removed.", .clearing),
                downloads("changing a limit", "The new storage limit is being saved.", .picking),
                downloads("saving limits", "The page reopened during a change.", .saving),
                downloads("couldn’t save", "New limits could not be saved.", .failed),
                downloads("couldn’t save", "New limits could not be saved.", .failed).askingAgain(
                    "changing a limit again", "Another limit was chosen and the earlier error is still there.",
                    asking: { app in
                        let gate = app.holdAction()
                        app.runtime.beforeStorageSave = { await gate.passIfArmed() }
                        app.settings.requestedStorageLimitMiB = 1024
                    }, isAsking: { model($0)?.storage.isSaving == true }),
                downloads("couldn’t load", "The limits could not be read.", .readError),
                downloads("couldn’t load", "The limits could not be read.", .readError).askingAgain(
                    "loading again", "Try Again was pressed and the earlier error is still there.",
                    asking: { app in
                        app.runtime.attachmentDownloadPolicyError = nil
                        app.hold(app.runtime.settingsReadGate)
                        await app.press("Try Again")
                    }, isAsking: { model($0)?.storage.isLoading == true }),
            ])

        static let usage = DebugSection(
            "Storage by Chat",
            [
                storagePage("storage used", "Several chats have kept files.", .overview),
                storagePage("chats by size", "The largest conversations appear first.", .bottom),
                storagePage("empty", "This profile has no stored attachments.", .empty),
                storagePage("no chats listed", "The totals arrived without any chat rows.", .noChats),
                storagePage("moving files", "Older files are being moved.", .moving),
                storagePage("waiting for space", "Moving files needs more disk space.", .paused),
                storagePage("compacting", "The database is reclaiming space.", .compacting),
                storagePage("loading", "The storage totals are still loading.", .loading),
                storagePage("couldn’t list chats", "The chat breakdown could not be read.", .chatError),
                storagePage("couldn’t load", "The storage totals could not be read.", .usageError),
                storagePage("couldn’t refresh", "The last figures remain after a refresh failed.", .stale),
                storagePage("more chats loading", "The next chat sizes are being read.", .paging),
                storagePage("couldn’t load more chats", "The next group of chats could not be read.", .moreError),
            ])

        static let files = DebugSection(
            "Stored Attachments",
            [
                storagePage("largest files", "All saved files appear in size order.", .largest),
                storagePage("one chat", "Only this chat’s files are shown.", .chat),
                storagePage("conversation unavailable", "The chat is no longer listed.", .missing),
                storagePage("no chat totals", "This chat has no storage breakdown.", .noUsage),
                storagePage("invitation", "A pending invitation keeps its picture hidden.", .pending),
                storagePage("selected file", "Someone selected the largest file.", .selected),
                storagePage("no files", "The file list is empty.", .emptyTable),
                storagePage("more files", "Another page is available.", .many),
                storagePage("loading", "The first files are being read.", .tableLoading),
                storagePage("loading more", "The next files are being read.", .moreFiles),
                storagePage("couldn’t load", "The file list could not be read.", .tableError),
                storagePage("couldn’t load more", "Only the first page could be read.", .filesFailed),
                storagePage("removing a file", "One file is being removed.", .removing),
                storagePage("couldn’t remove", "The largest file couldn’t be removed.", .rowError),
            ])

        static let removeFiles = DebugSection(
            "Removing Stored Files",
            [
                storagePage("all in one chat", "Someone chose to remove every file in this chat.", .confirmAll),
                storagePage(
                    "older files in one chat", "Someone chose to remove older files in this chat.", .confirmChatOlder),
                storagePage("older files", "Someone chose to remove older files across chats.", .confirmOlder),
                storagePage("clearing pictures", "The picture cache is being cleared.", .clear),
                storagePage("removing older files", "Older files are being removed across chats.", .older),
                storagePage("emptying one chat", "All files in this chat are being removed.", .chatAll),
                storagePage("removing from one chat", "Older files in this chat are being removed.", .chatOlder),
                storagePage("couldn’t clear pictures", "Clearing the picture cache failed.", .clearFailed),
                storagePage("couldn’t remove older files", "Removing older files failed.", .olderFailed),
                storagePage("couldn’t empty chat", "Removing files in this chat failed.", .chatFailed),
            ])
    }
#endif
