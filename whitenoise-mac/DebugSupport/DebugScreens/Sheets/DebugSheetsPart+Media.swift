// coverage:ignore-file
//
//  DebugSheetsPart+Media.swift
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSheetsPart {

        private enum Library {
            case grid, files, more, empty, noFiles, loading, paging, failed, banner, saving, alert, filtered, newer,
                noChats, viewer, switched, switching, olderFiles, olderPictures, pagingFiles
        }
        private nonisolated final class NewPictures: AccountAttachmentVersion, @unchecked Sendable {
            override func changeSince(previous: AccountAttachmentVersion) -> AttachmentHistoryChangeFfi { .additions }
        }
        static func install(
            _ media: [DebugMedia], in app: DebugApp, account: Bool = false, more: Bool = false, files: Bool = false,
            unknown: Bool = false, undated: Bool = false, acrossChats: Bool = false
        ) {
            let runtime = app.runtime
            var entries: [AttachmentEntryFfi] = []
            var assets: [AttachmentLocalAssetFfi] = []
            var transfers: [AttachmentTransferStatusFfi] = []
            for (i, file) in media.enumerated() {
                let time: UInt64 = undated && i == 0 ? 0 : DebugFixtures.daysAgo(Double(i < 4 ? i : i + 32))
                let id = DebugChat.id(101 + i)
                let category: AttachmentCategoryFfi = file.kind == .jpeg ? .image : file.kind == .mp4 ? .video : .file
                let rejected = files && i == 4
                entries.append(
                    .init(
                        messageIdHex: id, sourceMessageIdHex: id,
                        sender: unknown ? Person.nameless.id : [Person.carol, .dan, .erin][i % 3].id, timelineAt: time,
                        receivedAt: time, sourceEpoch: 1, category: rejected ? .rejected : category, role: .shared,
                        attachment: rejected
                            ? .rejected(
                                attachmentIndex: 0,
                                rejection: .init(kind: .invalidStructure, detail: "Missing file details"))
                            : .accepted(attachmentIndex: 0, reference: file.reference)))
                if rejected { continue }
                let status: AttachmentTransferStateFfi =
                    files
                    ? [.ready, .notRequested, .failed, .downloading][i]
                    : undated && !account && i == 1
                        ? .downloading
                        : undated && !account && i == 2 ? .failed : .ready
                let ref = "library-\(file.fileName)"
                let count = UInt64(file.data.count)
                if status == .ready { runtime.attachmentBytesByReference[ref] = file.data }
                assets.append(
                    .init(
                        reference: status == .ready ? ref : nil, byteCount: status == .ready ? count : 0,
                        verification: status == .ready ? file.download.verification : nil))
                transfers.append(
                    .init(
                        reference: "transfer-\(i)", state: status, policyBlockReason: nil, attempt: 1,
                        received: status == .ready ? count : 0, total: count, retryAt: nil))
            }
            runtime.attachmentLocalAssetResults = assets
            runtime.attachmentTransferSnapshots = [.init(items: transfers)]
            if account {
                let split = acrossChats ? entries.count / 2 : entries.count
                if acrossChats {
                    for (chat, range) in [(0, 0..<split), (3, split..<assets.count)] {
                        let id = DebugChat.id(chat)
                        runtime.attachmentLocalAssetsByGroupIdHex[id] = Array(assets[range])
                        runtime.attachmentTransferSnapshotsByGroupIdHex[id] = [.init(items: Array(transfers[range]))]
                    }
                }
                let items = entries.enumerated().map { index, entry in
                    let chat = DebugChat.id(index < split ? 0 : 3)
                    var entry = entry
                    // Show in Chat goes to a message that is there.
                    let messages = runtime.timelinePagesByGroupId[chat]?.messages ?? []
                    if messages.indices.contains(index) {
                        entry.messageIdHex = messages[index].messageIdHex
                        entry.sourceMessageIdHex = messages[index].messageIdHex
                    }
                    return AccountAttachmentEntryFfi(metadataLimited: false, groupIdHex: chat, entry: entry)
                }
                runtime.accountAttachmentHistoryPageResult = .page(
                    page: .init(
                        entries: items, version: UnchangedAccountAttachmentVersion(),
                        nextCursor: more ? AccountAttachmentCursor(noPointer: .init()) : nil, nextExpiry: nil))
            } else {
                runtime.attachmentHistoryPageResult = .page(
                    page: .init(
                        entries: entries, version: AttachmentHistoryVersion(noPointer: .init()),
                        nextCursor: more ? AttachmentHistoryCursor(noPointer: .init()) : nil, hasMore: more))
            }
        }

        private static func library(_ title: String, _ note: String, _ state: Library, account: Bool) -> DebugScreen {
            let files = [Library.files, .saving, .alert].contains(state)
            let more = [Library.more, .paging, .banner, .olderFiles, .olderPictures, .pagingFiles].contains(state)
            var scenario = DebugScenario(
                start: state == .noChats ? .noChats : .chats,
                profiles: [.switched, .switching].contains(state)
                    ? [DebugFixtures.account, DebugFixtures.otherAccount] : nil,
                prepare: { app in
                    let media: [DebugMedia]
                    switch state {
                    case .files, .saving, .alert:
                        media = [
                            .pdf("Reading list.pdf"), .text("Meeting notes.txt"), .zip("Book covers.zip"),
                            .pdf("Chapter three.pdf"), .text(),
                        ]
                    case .olderPictures: media = [.pdf("Reading list.pdf"), .text("Meeting notes.txt")]
                    case .noChats, .empty, .noFiles, .loading, .failed: media = []
                    default: media = DebugPictures.Scene.allCases.prefix(more ? 3 : 8).map { .photo($0) }
                    }
                    install(
                        media, in: app, account: account, more: more, files: files, undated: state == .grid,
                        acrossChats: state == .files || state == .grid)
                    if account {
                        if state == .failed {
                            app.runtime.accountAttachmentHistoryPageError = MarmotKitError.StorageBusy(
                                details: "Locked")
                        }
                        if state == .loading {
                            let gate = app.holdAction()
                            app.runtime.accountAttachmentHistoryPageHook = { await gate.passIfArmed() }
                        }
                        if state == .newer {
                            app.runtime.accountAttachmentHistoryVersionResult = NewPictures(noPointer: .init())
                        }
                    }
                    if state == .saving { _ = app.holdAction() }
                })
            if !account, state == .saving || state == .alert {
                injectSave(&scenario, failed: state == .alert)
            }
            scenario.act = { app in
                if account {
                    app.mediaLibrary.open()
                    guard let model = app.session.accountScope?.attachmentLibrary else { return }
                    await app.wait { !model.isLoading && !app.runtime.accountAttachmentHistoryPageCalls.isEmpty }
                    switch state {
                    case .filtered:
                        await model.updateQuery(
                            .init(groups: [DebugChat.id(0)], senders: [], minTimelineAt: nil, maxTimelineAt: nil))
                    case .newer: await model.refreshIfVersionChanged()
                    case .paging, .banner, .pagingFiles:
                        if state != .banner {
                            let gate = app.holdAction()
                            app.runtime.accountAttachmentHistoryPageHook = { await gate.passIfArmed() }
                        } else {
                            app.runtime.accountAttachmentHistoryPageError = MarmotKitError.StorageBusy(
                                details: "Locked")
                        }
                        if state != .pagingFiles { await model.loadMore() }
                    case .switching:
                        app.holdsNextProfile = true
                        switchProfile(in: app)
                    case .viewer, .switched:
                        if let name = model.items.first?.reference?.fileName { await app.press(name) }
                        if state == .switched {
                            await app.wait { app.shows("Show in Chat") && app.shows("Close") }
                            install([.photo(.dawn), .photo(.snow)], in: app, account: true)
                            switchProfile(in: app)
                        }
                    default: break
                    }
                } else {
                    await app.openChatInfo(scrollingToEnd: true)
                    guard let model = app.session.accountScope?.attachmentModel(groupIdHex: DebugChat.id(0)) else {
                        return
                    }
                    await app.wait { app.showsText("View Shared Media") && !model.isLoading }
                    if state == .loading || state == .paging || state == .pagingFiles {
                        let gate = app.holdAction()
                        app.runtime.attachmentHistoryPageHook = { await gate.passIfArmed() }
                    }
                    if state == .failed || state == .banner {
                        app.runtime.attachmentHistoryPageError = .StorageBusy(details: "Locked")
                    }
                    await app.pressDetailsButton(containing: "View Shared Media")
                    await app.wait { app.shows("Files") }
                    if state == .paging || state == .banner { await model.loadMore() }
                }
                if files || [.noFiles, .olderFiles, .pagingFiles].contains(state) {
                    await app.press("Files")
                    if state == .pagingFiles { await app.press("Load More") }
                    if state == .saving || state == .alert { await app.press("Save As…") }
                }
            }
            return DebugScreen(title, note, scenario).shows(in: state == .alert ? .sheet : .window) { app in
                guard let scope = app.session.accountScope, !account || app.mediaLibraryWindow != nil else {
                    return false
                }
                let library = scope.attachmentLibrary
                let chat = scope.attachmentModel(groupIdHex: DebugChat.id(0))
                let items = account ? library.items : chat.items
                let error = account ? library.error : chat.error
                let loading = account ? library.isLoading : chat.isLoading
                switch state {
                case .grid: return items.count == 8 && app.shows("Files")
                case .more: return chat.hasMore && app.showsText("Load More")
                case .files: return app.showsText("Reading list.pdf") && app.showsText("Unsupported attachment")
                case .empty: return app.showsText("No photos or videos")
                case .noFiles: return app.showsText("No files")
                case .olderFiles: return app.showsText("No files") && app.canPress("Load More")
                case .olderPictures: return app.showsText("No photos or videos") && app.canPress("Load More")
                case .pagingFiles:
                    return loading && app.heldChatActions.last?.didReach == true && app.showsText("No files")
                case .loading, .paging:
                    return loading && app.heldChatActions.last?.didReach == true && app.shows("Files")
                case .banner, .failed: return error != nil && items.isEmpty == (state == .failed) && app.shows("Retry")
                case .saving: return app.heldChatActions.last?.didReach == true
                case .alert: return app.showsText("Something went wrong")
                case .filtered: return !library.query.groups.isEmpty && !items.isEmpty
                case .newer: return library.hasNewerAdditions
                case .noChats:
                    return app.showsText("No photos or videos") && !app.shows("account.mediaLibrary.chatFilter")
                case .viewer: return app.shows("Show in Chat") && app.shows("Close")
                case .switching:
                    return app.workspace.activeAccountId != scope.account.id && app.showsText("Media & Files")
                        && !app.shows("account.mediaLibrary.chatFilter")
                case .switched:
                    return scope.account.accountIdHex == DebugFixtures.otherAccountIdHex && !app.shows("Close")
                        && items.count == 2
                }
            }
        }
        private static func switchProfile(in app: DebugApp) {
            guard
                let other = app.workspace.accounts.first(where: {
                    $0.accountIdHex == DebugFixtures.otherAccountIdHex
                })
            else { return }
            app.workspace.selectAccount(other)
        }
        static func injectSave(_ scenario: inout DebugScenario, failed: Bool) {
            scenario.surround = { app, content in
                AnyView(
                    content.environment(
                        \.attachmentSave,
                        AttachmentSaveAction { [weak app] _, _ in
                            if failed { throw MarmotKitError.StorageBusy(details: "Locked") }
                            await app?.heldChatActions.last?.passIfArmed()
                            throw CancellationError()
                        }))
            }
        }
        private static func shared(_ title: String, _ note: String, _ state: Library) -> DebugScreen {
            library(title, note, state, account: false)
        }
        private static func account(_ title: String, _ note: String, _ state: Library) -> DebugScreen {
            library(title, note, state, account: true)
        }

        private static func loadMoreAgain(_ app: DebugApp) async {
            let gate = app.holdAction()
            app.runtime.attachmentHistoryPageError = nil
            app.runtime.accountAttachmentHistoryPageError = nil
            app.runtime.attachmentHistoryPageHook = { await gate.passIfArmed() }
            app.runtime.accountAttachmentHistoryPageHook = { await gate.passIfArmed() }
            await app.press("Load More")
        }

        static let sharedMedia = DebugSection(
            "Shared Media Library",
            [
                shared("by month", "The newest pictures include one without a date.", .grid),
                shared("files and downloads", "Some files are saved and others need downloading.", .files),
                shared("older pictures", "Another page of pictures is available.", .more),
                shared("no pictures", "There are no photos or videos in the chat.", .empty),
                shared("no files", "There are no files in the chat.", .noFiles),
                shared(
                    "no recent files", "The newest page holds only pictures, and older ones can be loaded.", .olderFiles
                ),
                shared(
                    "no recent pictures", "The newest page holds only files, and older ones can be loaded.",
                    .olderPictures),
                shared(
                    "looking for older files", "Another page is loading while there are no files to show.", .pagingFiles
                ),
                shared("loading", "The first pictures are still loading.", .loading),
                shared("loading older pictures", "More pictures are loading below the first row.", .paging),
                shared("saving a file", "A copy of the reading list is being saved.", .saving),
                shared("couldn’t load", "The first page couldn’t be read.", .failed),
                shared("couldn’t load more", "The earlier page remains visible after an error.", .banner),
                shared(
                    "couldn’t load more", "The earlier page remains visible after an error.", .banner
                ).askingAgain(
                    "loading more again", "Load More was pressed again and the earlier error is still there.",
                    asking: loadMoreAgain, isAsking: { $0.heldChatActions.last?.didReach == true }),
                shared("couldn’t save", "The reading list couldn’t be saved.", .alert),
            ])

        static let accountMedia = DebugSection(
            "Media and Files",
            [
                account("all chats", "The library groups pictures by month.", .grid),
                account("files by chat", "The file list names the chat each file came from.", .files),
                account("one chat", "Only pictures from Book Club are shown.", .filtered),
                account("new pictures available", "New pictures have arrived since the library opened.", .newer),
                account("open a picture", "A picture can be traced back to its chat.", .viewer),
                account("profile changed", "Switching profile closes the open picture.", .switched),
                account("switching profiles", "The next profile is still opening.", .switching),
                account("no pictures", "The library has no photos or videos.", .empty),
                account("no files", "There are no files in any chat.", .noFiles),
                account(
                    "no recent files", "The newest page holds only pictures, and older ones can be loaded.", .olderFiles
                ),
                account(
                    "no recent pictures", "The newest page holds only files, and older ones can be loaded.",
                    .olderPictures),
                account(
                    "looking for older files", "Another page is loading while there are no files to show.", .pagingFiles
                ),
                account("no chats", "A new profile has no chats to filter.", .noChats),
                account("loading", "The first page is loading.", .loading),
                account("loading more", "Older pictures are loading below the first row.", .paging),
                account("couldn’t load", "The library couldn’t be read.", .failed),
                account("couldn’t load more", "The latest pictures stay visible after an error.", .banner),
                account(
                    "couldn’t load more", "The latest pictures stay visible after an error.", .banner
                ).askingAgain(
                    "loading more again", "Load More was pressed again and the earlier error is still there.",
                    asking: loadMoreAgain, isAsking: { $0.heldChatActions.last?.didReach == true }),
            ])

    }
#endif
