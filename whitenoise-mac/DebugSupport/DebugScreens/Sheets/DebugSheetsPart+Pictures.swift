// coverage:ignore-file
//
//  DebugSheetsPart+Pictures.swift
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSheetsPart {

        private enum Crop { case ready, loading, saving, error, invalid }
        private nonisolated struct Source: GroupImageSourceLoading {
            let gate = AsyncFfiGate()
            func data(for url: URL) async -> Data? {
                await gate.passIfArmed()
                return DebugPictures.jpeg(.meadow, width: 960, height: 640)
            }
        }
        private static func crop(_ title: String, _ note: String, _ state: Crop) -> DebugScreen {
            var scenario = DebugScenario.chat(DebugChats.all[0].messages).preparing { app in
                if state == .loading, let source = app.workspace.groupImageSourceLoader as? Source {
                    app.hold(source.gate)
                }
                if state == .saving { app.runtime.groupAvatarUpdateGateEnabled = true }
                if state == .error { app.runtime.groupImageChangeError = MarmotKitError.TransportClosed }
                app.imageSearchModel = WebImageSearchViewModel(
                    client: Search(state: state == .invalid ? .unsafe : .results, gate: nil))
            }.then { app in
                guard let chat = app.workspace.selectedChat, let model = app.imageSearchModel else { return }
                app.workspace.showGroupImagePicker(for: chat)
                await app.wait { app.shows("Choose from Files") }
                model.query = "landscape"
                await model.search()?.value
                guard let result = model.results.first else { return }
                model.select(result)
                await app.wait { app.canPress("Next") }
                await app.press("Next")
                if state == .saving || state == .error {
                    await app.wait { app.canPress("avatar-crop.done") }
                    await app.press("avatar-crop.done")
                }
            }
            scenario.imageLoader = { Source() }
            scenario.surround = { app, content in
                AnyView(content.environment(\.groupImageSearchModel, app.imageSearchModel))
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                switch state {
                case .ready: return app.canPress("avatar-crop.done")
                case .loading: return app.heldChatActions.first?.didReach == true
                case .saving: return app.runtime.didReachGroupAvatarUpdateGate
                case .error: return app.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed))
                case .invalid: return app.showsText("The selected web image URL is not safe to download.")
                }
            }
        }

        private nonisolated enum Pictures: Sendable {
            case unsafe, plain, current, searching, results, selected, empty, failed, paging, moreError, committing,
                hostError, busy, missing, hover
        }
        private nonisolated struct Search: GroupImageSearchClient {
            let state: Pictures
            let gate: AsyncFfiGate?
            func searchImages(query: String, page: Int) async throws -> GroupImageSearchPage {
                if state == .searching || page > 1 && state == .paging { await gate?.passIfArmed() }
                if state == .failed || page > 1 && state == .moreError { throw GroupImageSearchError.invalidResponse }
                let more = state == .paging || state == .moreError
                let scenes = DebugPictures.Scene.allCases.prefix(state == .empty ? 0 : more ? 4 : 8)
                let results = scenes.map { scene in
                    let url = "https://pictures.invalid/debug-screens/\(scene.rawValue).jpg"
                    return GroupImageSearchResult(
                        id: scene.rawValue, title: scene.rawValue.capitalized,
                        imageURL: state == .unsafe ? "file:///invalid" : url,
                        thumbnailURL: state == .missing && scene != scenes.first ? nil : url,
                        creator: Person.priya.name, license: "by", attribution: nil, sourceURL: url, width: 480,
                        height: 360, licenseVersion: "4.0", licenseURL: "https://pictures.invalid/debug-screens/licence"
                    )
                }
                return GroupImageSearchPage(results: results, page: page, hasMorePages: more && page == 1)
            }
        }
        private static func pictures(_ title: String, _ note: String, _ state: Pictures) -> DebugScreen {
            var scenario = DebugScenario.chat(DebugChats.all[0].messages) { chat in
                if state == .plain {
                    chat.picture = nil
                } else {
                    chat.changeGroup = { $0.imageHashHex = String(repeating: "ab", count: 32) }
                }
            }.preparing { app in
                let gate = state == .searching || state == .paging ? app.holdAction() : nil
                app.imageSearchModel = WebImageSearchViewModel(client: Search(state: state, gate: gate))
                if state == .hostError { app.runtime.groupImageChangeError = MarmotKitError.TransportClosed }
            }.then { app in
                let w = app.workspace
                guard let chat = w.selectedChat, let model = app.imageSearchModel else { return }
                w.showGroupImagePicker(for: chat)
                await app.wait { app.shows("Choose from Files") }
                switch state {
                case .plain, .current: return
                case .hostError: await app.press("Remove photo")
                default:
                    model.query = state == .empty ? "orchard in fog" : "landscape"
                    await model.search()?.value
                    if [.selected, .committing, .busy].contains(state), let first = model.results.first {
                        model.select(first)
                    }
                    if state == .committing { w.isSavingGroupImage = true }
                    if state == .busy { w.isSavingGroupProfile = true }
                    if state == .paging || state == .moreError { await model.loadNextPage() }
                }
            }
            scenario.surround = { app, content in
                AnyView(
                    content.environment(\.groupImageSearchModel, app.imageSearchModel)
                        .environment(
                            \.initialControlHover,
                            state == .hover ? DebugPictures.Scene.allCases.first?.rawValue : nil))
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                guard let model = app.imageSearchModel else { return false }
                switch state {
                case .plain: return app.shows("Choose from Files") && !app.shows("Remove photo")
                case .current: return app.shows("Remove photo")
                case .unsafe, .results, .hover: return model.results.count == 8
                case .missing: return model.results.contains { $0.previewURL == nil }
                case .selected: return model.selection != nil
                case .empty: return model.phase == .loaded && model.results.isEmpty
                case .searching: return model.isSearching
                case .failed:
                    guard case .failed = model.phase else { return false }
                    return app.canPress("Try Again")
                case .paging: return model.isLoadingMorePages
                case .moreError: return model.pagingError != nil
                case .hostError: return app.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed))
                case .busy: return app.workspace.isSavingGroupProfile && !app.canPress("Next")
                case .committing: return app.workspace.isSavingGroupImage && !app.canPress("Next")
                }
            }
        }

        static let web = DebugSection(
            "Group Image Search",
            [
                pictures("first picture", "The group has no picture yet.", .plain),
                pictures("replace a picture", "The current picture can also be removed.", .current),
                pictures("landscapes", "Several pictures match the search.", .results),
                pictures("pointing at a picture", "The pointer is over the first picture.", .hover),
                pictures("pictures missing", "Only the first picture has a preview.", .missing),
                pictures("picture chosen", "The selected picture has a credit and licence.", .selected),
                pictures("nothing found", "No pictures match the search.", .empty),
                pictures("searching", "The first pictures are still loading.", .searching),
                pictures("more pictures", "The next pictures are loading below the first row.", .paging),
                pictures("saving", "The group picture is being saved.", .committing),
                pictures("another change", "Another group change has paused picture editing.", .busy),
                pictures("search failed", "The search couldn’t be completed.", .failed),
                pictures("couldn’t load more", "The first pictures remain available.", .moreError),
                pictures("couldn’t remove", "The group picture couldn’t be removed.", .hostError),
            ])

        static let crop = DebugSection(
            "Crop Image",
            [
                crop("adjust the picture", "The picture can be moved and enlarged.", .ready),
                crop("loading", "The chosen picture is opening.", .loading),
                crop("saving", "The cropped picture is being saved.", .saving),
                crop("couldn’t save", "The crop can be adjusted and tried again.", .error),
                crop("unsafe address", "The chosen picture can’t be downloaded safely.", .invalid),
            ])

    }
#endif
