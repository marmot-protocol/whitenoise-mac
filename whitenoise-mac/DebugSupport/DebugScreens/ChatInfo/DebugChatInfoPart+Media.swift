// coverage:ignore-file
//
//  DebugChatInfoPart+Media.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    extension DebugChatInfoPart {
        enum Strip { case few, many, manual, working, rejected }
        static func media(_ strip: Strip) -> @MainActor (DebugApp) -> Void {
            { app in
                let runtime = app.runtime
                let count = strip == .many ? 11 : 2
                var entries: [AttachmentEntryFfi] = []
                runtime.attachmentPolicy.automatic = strip != .manual
                for index in 0..<count {
                    let video = index == 1
                    let scene = DebugPictures.Scene.allCases[index % DebugPictures.Scene.allCases.count]
                    let media: DebugMedia = video ? .video(.sea) : .photo(scene, 420, 320)
                    let key = DebugChat.id(40 + index)
                    let time = DebugFixtures.minutesAgo(Double(18 + index * 4))
                    let rejected = strip == .rejected && index == 0
                    entries.append(
                        AttachmentEntryFfi(
                            messageIdHex: key, sourceMessageIdHex: key, sender: Person.carol.id, timelineAt: time,
                            receivedAt: time, sourceEpoch: 1, category: video ? .video : .image, role: .shared,
                            attachment: rejected
                                ? .rejected(attachmentIndex: 0, rejection: .init(kind: .unsupportedFormat, detail: ""))
                                : .accepted(attachmentIndex: 0, reference: media.reference)))
                    if !rejected && strip != .manual && strip != .working {
                        runtime.attachmentBytesByReference[key] = media.data
                        runtime.attachmentLocalAssetResults.append(
                            .init(reference: key, byteCount: UInt64(media.data.count), verification: nil))
                    }
                }
                if strip == .working {
                    runtime.attachmentTransferSnapshots = [
                        .init(
                            items: entries.map {
                                .init(
                                    reference: $0.messageIdHex, state: .downloading, policyBlockReason: nil, attempt: 1,
                                    received: 62000, total: 490000, retryAt: nil)
                            })
                    ]
                }
                runtime.attachmentHistoryPageResult = .page(
                    page: .init(
                        entries: entries, version: AttachmentHistoryVersion(noPointer: .init()), nextCursor: nil,
                        hasMore: false))
            }
        }
        static func mediaLoaded(_ app: DebugApp) -> Bool {
            app.session.accountScope?.attachmentModel(groupIdHex: id).items.isEmpty == false
        }
        static func missingGroups(_ all: Bool) -> @MainActor (DebugApp) -> Void {
            { app in
                app.runtime.groupDetailsFailureGroupIds = Set(
                    app.runtime.groups.map(\.groupIdHex).filter { $0 != id && (all || $0 == DebugChat.id(2)) })
            }
        }
        static func unresolved(_ app: DebugApp) async {
            guard let account = app.workspace.activeAccountId, let chat = app.workspace.selectedChat else { return }
            let row = ChatItem(
                id: id, title: chat.title, subtitle: chat.subtitle, preview: chat.preview, updatedAt: chat.updatedAt,
                avatarSeed: id, pictureURL: nil, unreadCount: 0, isDirect: true)
            app.workspace.setChats(app.workspace.activeChats.map { $0.id == id ? row : $0 }, forAccountId: account)
            await followRead(failed: false)(app)
        }
        static let mediaStrip = DebugSection(
            "Chat Info Shared Media",
            [
                info(
                    "two items", "A photo and a short film fit side by side.", prepare: media(.few),
                    check: { mediaLoaded($0) }),
                info(
                    "many photos", "More than nine items are available.", prepare: media(.many),
                    check: { mediaLoaded($0) }),
                info(
                    "manual downloads", "Neither the photo nor the film has been downloaded.", prepare: media(.manual),
                    check: { mediaLoaded($0) }),
                info(
                    "downloading", "The files are still arriving.", prepare: media(.working), check: { mediaLoaded($0) }
                ),
                info(
                    "unsupported photo", "One photo uses an unsupported format.", prepare: media(.rejected),
                    check: { mediaLoaded($0) }),
                info(
                    "loading", "The first page of shared media hasn’t arrived.",
                    prepare: { app in
                        let gate = app.runtime.chatInfoActionGate
                        holdAction(app)
                        app.runtime.attachmentHistoryPageHook = { await gate.passIfArmed() }
                    }, check: { waiting($0) }),
                info(
                    "couldn’t load", "The media list couldn’t be read.",
                    prepare: { $0.runtime.attachmentHistoryPageResult = .restartRequired },
                    check: { $0.session.accountScope?.attachmentModel(groupIdHex: id).error != nil }),
            ])
        static let common = DebugSection(
            "Contact Details in Chat Info",
            [
                info(
                    "over the public key", "Pointing to the public key highlights the copy button.", direct(),
                    act: { await $0.pointAt("Copy npub") }, check: showing("Copy npub")),
                info(
                    "public key copied", "You copied Carol’s public key.", direct(), act: press("Copy npub"),
                    check: { $0.runtime.copiedInDebugWindow }),
                info(
                    "left the chat", "The person’s name remains after they leave.", direct(),
                    prepare: { $0.runtime.groupDetailsById[id]?.members.removeLast() },
                    check: { $0.workspace.selectedChat?.rememberedDirectPeerTitle != nil }),
                info(
                    "resolving contact", "The roster identifies Carol before the chat list does.", direct(),
                    act: unresolved, check: { $0.workspace.selectedChat?.directPeerAccountIdHex == nil }),
                info(
                    "checking shared groups", "The first group’s member list is still loading.", direct(),
                    prepare: { app in
                        holdAction(app)
                        app.runtime.heldRosterGroupId = DebugChat.id(2)
                    }, check: showing("Checking shared groups…")),
                info(
                    "one group unavailable", "Some groups could be checked and others couldn’t.", direct(),
                    prepare: missingGroups(false), check: showing("Some groups could not be checked.")),
                info(
                    "all groups unavailable", "None of the group lists could be read.", direct(),
                    prepare: missingGroups(true), check: showing("Some groups could not be checked.")),
            ])
    }
#endif
