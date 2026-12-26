// coverage:ignore-file
//
//  DebugComposerPart+Stickers.swift
//
//  The sticker picker, its library and a single pack.
//

#if DEBUG
    import AppKit
    import CryptoKit
    import Foundation
    import MarmotKit

    extension DebugComposerPart {
        private static var sunnySticker: String {
            StickerLoadPolicy.accessibilityLabel(alt: "Sunny Faces 1", emoji: nil)
        }
        private static var sunnyPack: String { "Sunny Faces, " + L10n.plural("%lld stickers", Int64(6)) }

        private static func stickers(_ count: Int = 2, installed: Int = 0) -> DebugScenario {
            walk.preparing { app in
                for index in 0..<count {
                    let title = ["Sunny Faces", "Sleepy Faces", "Daydreams"][index]
                    let author = DebugChats.Person.named[index].id
                    let slug = title.lowercased().replacingOccurrences(of: " ", with: "-")
                    let coordinate = "30031:\(author):\(slug)"
                    let stickers = (0..<6).map { number in
                        let data = DebugPictures.sticker(number + index * 5)
                        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                        app.runtime.stickerAssets[hash] = data
                        return StickerFfi(
                            packCoordinate: coordinate, shortcode: "face_\(number)",
                            url: "https://pictures.invalid/\(slug)/\(number).png", plaintextSha256: hash,
                            mime: "image/png", width: 256, height: 256, alt: "\(title) \(number + 1)", emoji: nil)
                    }
                    app.runtime.stickerPackStore.append(
                        StickerPackFfi(
                            coordinate: coordinate, authorPubkeyHex: author, identifier: slug,
                            eventIdHex: String(repeating: "c\(index)", count: 32),
                            createdAt: UInt64(Date.now.timeIntervalSince1970 - 7200),
                            title: title, description: "A face for every mood.", cover: nil,
                            stickers: stickers, license: nil, installed: index < installed))
                }
            }
        }

        private static func picker(_ scenario: DebugScenario, send: Bool = false) -> DebugScenario {
            scenario.then { app in
                await panel("stickers", in: app)
                if send { await app.press(sunnySticker) }
            }
        }

        static let stickerPicker = DebugSection(
            "Composer Stickers",
            [
                DebugScreen("one pack", "You have one sticker pack to choose from.", picker(stickers(1, installed: 1)))
                    .shows { $0.shows(sunnySticker) && $0.shows("stickers.browse") },
                DebugScreen(
                    "several packs", "You can switch between your sticker packs.", picker(stickers(2, installed: 2))
                )
                .shows { $0.shows("Sleepy Faces") && $0.shows(sunnySticker) },
                DebugScreen("no stickers", "You haven’t added any stickers yet.", picker(stickers(0)))
                    .shows { $0.shows("Browse Sticker Packs") },
                DebugScreen(
                    "loading packs", "The app is checking for your sticker packs.",
                    picker(
                        stickers(0).preparing {
                            $0.runtime.stickerSyncGate.isEnabled = true
                        })
                ).shows { $0.runtime.stickerSyncGate.didReach && $0.shows("stickers.browse") },
                DebugScreen(
                    "loading pictures", "The pack is open and its stickers are downloading.",
                    picker(
                        stickers(1, installed: 1).preparing {
                            $0.runtime.fetchStickerAssetGate.isEnabled = true
                        })
                ).shows { $0.runtime.fetchStickerAssetGate.didReach && $0.shows("stickers.browse") },
                DebugScreen(
                    "sending", "You’ve picked a sticker to send.",
                    picker(
                        stickers(1, installed: 1).preparing {
                            $0.runtime.composerActionGate.isEnabled = true
                        }, send: true)
                ).shows {
                    $0.shows(sunnySticker) && $0.runtime.composerActionGate.didReach
                        && $0.runtime.fetchStickerAssetRequests.count > 0
                },
                DebugScreen(
                    "missing pictures", "The stickers couldn’t be downloaded.",
                    picker(
                        stickers(1, installed: 1).preparing {
                            $0.runtime.fetchStickerAssetError = MarmotKitError.StickerNotFound
                        })
                ).shows {
                    $0.shows("stickers.browse")
                        && $0.session.accountScope?.selectedConversationModel?.stickers?.assets.failures.isEmpty
                            == false
                },
                DebugScreen(
                    "couldn’t send", "The sticker didn’t go through.",
                    picker(
                        stickers(1, installed: 1).preparing {
                            $0.runtime.sendStickerError = MarmotKitError.TransportClosed
                        }, send: true)
                ).shows { $0.shows(UserFacingError.message(for: MarmotKitError.TransportClosed)) },
            ])

        private static func browseStickers(
            _ scenario: DebugScenario, action: @escaping (DebugApp) async -> Void = { _ in }
        ) -> DebugScenario {
            scenario.then { app in
                await panel("stickers", in: app)
                await app.wait { app.shows("stickers.browse") || app.shows("Browse Sticker Packs") }
                await app.press(app.shows("Browse Sticker Packs") ? "Browse Sticker Packs" : "stickers.browse")
                await app.wait { app.shows("stickers.link") }
                await action(app)
            }
        }

        // A popover can be outside the offscreen host's frame. Focus its own field before typing.
        static func typeInBrowser(_ text: String, prompt: String, in app: DebugApp) async {
            func field(in view: NSView) -> NSTextField? {
                if let input = view as? NSTextField, input.isEditable, input.placeholderString == prompt {
                    return input
                }
                for child in view.subviews where !child.isHidden {
                    if let match = field(in: child) { return match }
                }
                return nil
            }
            for _ in 0..<40 {
                for window in app.window?.childWindows ?? [] {
                    if let root = window.contentView, let input = field(in: root), window.makeFirstResponder(input) {
                        app.type(text)
                        return
                    }
                }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(30))
            }
        }

        static func enterLink(_ field: String, _ text: String, in app: DebugApp) async {
            if field == "stickers.link" {
                await typeInBrowser(text, prompt: "Sticker pack link", in: app)
            } else {
                await app.click(field)
                app.type(text)
            }
            await Task.yield()
            await app.press("Open Link")
        }

        static let packs = DebugSection(
            "Browse Sticker Packs",
            [
                DebugScreen("discover", "You’re looking for your first sticker pack.", browseStickers(stickers()))
                    .shows { $0.shows(sunnyPack) },
                DebugScreen(
                    "installed and available", "Your packs appear above the ones you can add.",
                    browseStickers(stickers(installed: 1))
                )
                .shows { $0.shows("Installed") && $0.shows("Sleepy Faces, 6 stickers") },
                DebugScreen("nothing published", "Your relays have no sticker packs.", browseStickers(stickers(0)))
                    .shows {
                        $0.shows("Your relays don’t have any sticker packs yet. Paste a pack link above to add one.")
                    },
                DebugScreen(
                    "no matches", "No sticker pack matches your search.",
                    browseStickers(stickers()) { app in
                        await typeInBrowser("otters", prompt: "Search sticker packs", in: app)
                    }
                ).shows { $0.shows("No sticker packs match your search.") },
                DebugScreen(
                    "checking for packs", "The list of available packs is loading.",
                    browseStickers(
                        stickers().preparing {
                            $0.runtime.stickerSyncGate.isEnabled = true
                        })
                ).shows { $0.shows("stickers.link") && $0.runtime.stickerSyncGate.didReach },
                DebugScreen(
                    "opening a link", "The app is looking for the pack you pasted.",
                    browseStickers(
                        stickers().preparing { app in
                            let gate = app.runtime.composerActionGate
                            gate.isEnabled = true
                            app.runtime.onFetchStickerPack = { _ in await gate.passIfArmed() }
                        }
                    ) { app in
                        await enterLink("stickers.link", "https://sonar.example/pack/sunny-faces", in: app)
                    }
                ).shows {
                    $0.shows("stickers.link") && $0.runtime.composerActionGate.didReach
                        && $0.shows("https://sonar.example/pack/sunny-faces")
                },
                DebugScreen(
                    "couldn’t check", "The relays didn’t answer and there are no saved packs.",
                    browseStickers(
                        stickers(0).preparing {
                            $0.runtime.syncStickerPacksError = MarmotKitError.TransportClosed
                        })
                ).shows { $0.shows("Couldn’t check your relays for sticker packs.") },
                DebugScreen(
                    "unknown link", "The link you pasted doesn’t lead to a pack.",
                    browseStickers(stickers()) { app in
                        await enterLink("stickers.link", "https://sonar.example/pack/lost", in: app)
                    }
                ).shows { $0.shows(UserFacingError.message(for: MarmotKitError.StickerNotFound)) },
            ])

        private static func openPack(installed: Bool = false, adding: Bool = false, fail: Bool = false) -> DebugScenario
        {
            browseStickers(stickers(1, installed: installed ? 1 : 0)) { app in
                await app.press(sunnyPack)
                guard adding, let pack = app.runtime.stickerPackStore.first else { return }
                await app.wait { app.shows("stickers.pack.toggleInstall") }
                if fail {
                    app.runtime.failingStickerInstalls.insert(pack.coordinate)
                } else {
                    app.runtime.installStickerPackGate.isEnabled = true
                }
                await app.press("stickers.pack.toggleInstall")
            }
        }

        static let pack = DebugSection(
            "Sticker Pack Details",
            [
                DebugScreen("available", "You’re previewing a pack before adding it.", openPack())
                    .shows { $0.shows("stickers.pack.copyLink") && $0.shows("Add") },
                DebugScreen("installed", "You’re looking at a pack you already have.", openPack(installed: true))
                    .shows { $0.shows("stickers.pack.copyLink") && $0.shows("Remove") },
                DebugScreen("adding", "The new pack is being added to your stickers.", openPack(adding: true))
                    .shows { $0.runtime.installStickerPackGate.didReach && $0.shows("stickers.pack.copyLink") },
                DebugScreen(
                    "couldn’t add", "The pack is no longer available to add.", openPack(adding: true, fail: true)
                )
                .shows {
                    $0.shows("stickers.pack.copyLink")
                        && $0.shows(UserFacingError.message(for: MarmotKitError.StickerNotFound))
                },
            ])
    }
#endif
