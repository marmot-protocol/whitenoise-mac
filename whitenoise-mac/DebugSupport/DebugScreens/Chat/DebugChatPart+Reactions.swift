// coverage:ignore-file
//
//  DebugChatPart+Reactions.swift
//
//  Stickers, custom emoji and the list behind a reaction chip.
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        private enum Artwork { case loaded, held, loading, failed }

        static let artwork = DebugSection(
            "Chat Stickers and Emoji",
            [
                sticker("two stickers", "One sticker stands alone and one comes with a reply.", .loaded),
                emoji("custom emoji", "The same face appears alone and in a sentence.", .loaded),
                sticker("click to load", "The reader hasn’t installed this pack.", .held),
                sticker("loading a sticker", "The first sticker is still downloading.", .loading),
                emoji("loading an emoji", "The picture for the face is still downloading.", .loading),
                sticker("missing sticker", "The sticker is no longer available.", .failed),
                emoji("missing emoji", "The name stays in the message when the picture can’t load.", .failed),
            ])

        private static func sticker(_ title: String, _ note: String, _ state: Artwork) -> DebugScreen {
            let bytes = DebugPictures.sticker(1)
            let hash = MessageMediaDiskCacheKey.plaintextDigest(for: bytes)
            let author = DebugChats.Person.carol.id
            let coordinate = "30031:\(author):faces"
            let face = StickerRefFfi(packCoordinate: coordinate, shortcode: "smile", plaintextSha256: hash)
            var messages = [
                DebugMessage(.me, "I’ve finished the book!", 15).called("book"),
                DebugMessage(.carol, "", 10).sticker(face),
            ]
            if state == .loaded {
                messages.append(DebugMessage(.dan, "Already?", 5).answering("book").sticker(face))
            }
            return DebugScreen(
                title, note,
                .chat(messages).preparing { app in
                    let sticker = StickerFfi(
                        packCoordinate: coordinate, shortcode: face.shortcode,
                        url: "https://pictures.invalid/smile.png", plaintextSha256: hash, mime: "image/png",
                        width: 256, height: 256, alt: "Smiling face", emoji: "🙂")
                    app.runtime.stickerPackStore = [
                        StickerPackFfi(
                            coordinate: coordinate, authorPubkeyHex: author,
                            identifier: "faces", eventIdHex: String(repeating: "b3", count: 32),
                            createdAt: DebugFixtures.daysAgo(10), title: "Faces", description: nil, cover: nil,
                            stickers: [sticker], license: nil, installed: state == .loaded)
                    ]
                    app.workspace.preferences.stickerLoading.setAutomaticallyLoads(state != .held)
                    app.runtime.stickerAssets[hash] = bytes
                    if state == .loading { app.runtime.fetchStickerAssetGate = app.holdAction() }
                    if state == .failed { app.runtime.fetchStickerAssetError = MarmotKitError.StickerNotFound }
                }
            ).shows { app in
                guard app.hasLoadedChat else { return false }
                switch state {
                case .held: return app.runtime.fetchStickerAssetRequests.isEmpty
                case .loading: return app.heldChatActions.first?.didReach == true
                default: return !app.runtime.fetchStickerAssetRequests.isEmpty
                }
            }
        }

        private static func emoji(_ title: String, _ note: String, _ state: Artwork) -> DebugScreen {
            let face = DebugMedia.file(
                "cheer.png", "image/png", kind: .png, openClass: .media,
                data: DebugPictures.sticker(2, side: 112))
            let media = state == .failed ? face.unavailable : face
            let tags = [["emoji", "cheer", media.reference.locators[0].value]]
            var messages = [
                DebugMessage(.dan, "We got the tickets!", 19),
                DebugMessage(.carol, ":cheer:", 14).ofKind(9, tags: tags).carrying(media),
            ]
            if state == .loaded {
                messages.append(DebugMessage(.me, "See you there :cheer:", 8).ofKind(9, tags: tags).carrying(media))
            }
            return DebugScreen(
                title, note,
                .chat(messages).preparing { app in
                    if state == .loading { app.holdDownload() }
                }
            ).shows { $0.hasLoadedChat && (state != .loading || $0.runtime.didReachMediaDownloadGate) }
        }

        private enum Tally { case everyone, filtered, remove, empty, loading, failed, refresh }

        static let reacting = DebugSection(
            "Message Reactions",
            [
                DebugScreen(
                    "over a hundred", "Most of the group applauded the news.",
                    .chat(
                        "Harbour Swimmers", with: DebugChats.Person.crowd(112),
                        [
                            DebugMessage(.dan, "The changing rooms are ready.", 75)
                                .reacted("👍", by: DebugChats.Person.crowd(99)),
                            DebugMessage(.carol, "The pool is reopening on Monday!", 35)
                                .reacted("👏", by: DebugChats.Person.crowd(104)),
                        ])
                ).shows { $0.hasLoadedChat },
                tally("six reactions", "The full list shows all six reactions.", .everyone),
                tally("one emoji", "Only people who applauded are listed.", .filtered),
                tally("remove all", "Removing one reaction would also remove another.", .remove),
                tally("none left", "Everyone took their reactions back.", .empty),
                tally("loading reactions", "The list is still loading.", .loading),
                tally("couldn’t load", "The list can’t be read.", .failed),
                tally("couldn’t refresh", "The previous list stays visible after an update fails.", .refresh),
            ])

        private static func tally(_ title: String, _ note: String, _ state: Tally) -> DebugScreen {
            let people = DebugChats.Person.crowd(6)
            var participants = people
            if state == .everyone || state == .remove { participants[0] = .me }
            if state == .remove { participants[1] = .me }
            let reactors = participants
            let symbols = ["👏", "❤️", "👍", "🎉", "🥳", "🔥"]
            var item = DebugMessage(.carol, "The pool is open!", 55)
            for (index, symbol) in symbols.prefix(5).enumerated() {
                item = item.reacted(symbol, by: [reactors[index]])
            }
            let scenario = DebugScenario.chat("Harbour Swimmers", with: people, [item]) { chat in
                chat.changeWindow = { window in
                    window.messages[0].references.reactions.omittedKinds = 1
                    window.messages[0].references.reactions.totalKinds = 6
                    window.messages[0].references.reactions.totalCount = 6
                }
            }.preparing { app in
                guard
                    let id = app.runtime.timelinePagesByGroupId[DebugFixtures.groupIdHex]?.messages.first?.messageIdHex
                else { return }
                if state == .loading { app.runtime.messageReactionsGates = [app.holdRead()] }
                if state == .failed {
                    app.runtime.messageReactionsError = MarmotKitError.StorageBusy(details: "Reading reactions")
                }
                if state == .empty { return }
                app.runtime.messageReactionsFallback = symbols.enumerated().map { index, symbol in
                    TimelineUserReactionFfi(
                        reactionMessageIdHex: DebugChat.id(60 + index), targetMessageIdHex: id,
                        sender: reactors[index] == .me ? app.owner.accountIdHex : reactors[index].id, emoji: symbol,
                        reactedAt: DebugFixtures.minutesAgo(Double(44 - index))
                    )
                }
            }.then { app in
                guard let message = await app.lastMessage() else { return }
                // Let the transcript finish its initial layout before it anchors the panel.
                try? await Task.sleep(for: .milliseconds(500))
                if state == .remove {
                    guard message.unreactMayRemoveSeveralReactions,
                        let reaction = message.reactions.first(where: \.isOwn), let cell = app.lastChatCell
                    else { return }
                    cell.host.rootView = AnyView(cell.host.rootView.environment(\.initialReactionRemoval, reaction))
                    return
                }
                guard let model = app.chatModel else { return }
                model.showReactionDetails(messageIdHex: message.id)
                guard let details = model.reactionDetails else { return }
                if state == .loading {
                    await app.wait { details.showsLoadingIndicator }
                } else {
                    await details.lastRead?.value
                }
                if state == .refresh {
                    guard details.hasLoaded else { return }
                    app.runtime.messageReactionsError = MarmotKitError.StorageBusy(details: "Reading reactions")
                    await details.refresh()?.value
                }
                await app.pressInMessage(state == .filtered ? "👏" : "More")
            }
            if state == .remove {
                return DebugScreen(title, note, scenario).shows(in: .sheet) { $0.shows("Remove All Your Reactions?") }
            }
            return DebugScreen(title, note, scenario).shows { app in
                guard app.hasLoadedChat, !app.runtime.messageReactionsRequests.isEmpty else { return false }
                guard let details = app.chatModel?.reactionDetails,
                    app.window?.childWindows?.contains(where: { $0 is NSPanel && $0.isVisible }) == true
                else { return false }
                switch state {
                case .refresh: return details.hasLoaded && details.phase == .failed
                case .loading: return details.showsLoadingIndicator
                case .failed: return details.phase == .failed
                case .empty: return details.hasLoaded && details.reactions.isEmpty
                default: return details.hasLoaded && details.reactions.count == 6
                }
            }
        }
    }
#endif
