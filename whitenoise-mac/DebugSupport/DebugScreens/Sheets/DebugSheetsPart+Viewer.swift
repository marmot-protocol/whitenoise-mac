// coverage:ignore-file
//
//  DebugSheetsPart+Viewer.swift
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSheetsPart {

        private enum Page {
            case first, middle, last, only, unknown, zoom, video, hover, loading, failed, corrupt, saving, saveFailed
        }
        private static func viewer(_ title: String, _ note: String, _ state: Page) -> DebugScreen {
            let index = state == .middle || state == .zoom ? 1 : state == .last ? 2 : 0
            let video = state == .video || state == .hover
            var scenario = DebugScenario(
                prepare: { app in
                    let media: [DebugMedia] =
                        video
                        ? [.video(.sea, seconds: 12)]
                        : state == .corrupt
                            ? [.photo(.meadow, 853, 640)]
                            : state == .only ? [.photo(.sunset)] : [.photo(.meadow), .photo(.forest), .photo(.night)]
                    install(media, in: app, unknown: state == .unknown)
                    switch state {
                    case .zoom:
                        var zoom = ImageZoomState()
                        zoom.zoom(
                            to: ImageZoomState.doubleClickScale, focus: .zero,
                            viewport: CGSize(width: 800, height: 600), fitted: CGSize(width: 800, height: 600))
                        app.initialImageZoom = zoom
                    case .loading:
                        let gate = app.holdAction()
                        app.runtime.attachmentAssetReadHook = { _ in await gate.passIfArmed() }
                    case .failed: app.runtime.attachmentBytesByReference = [:]
                    case .corrupt:
                        let name = "library-\(media[0].fileName)"
                        app.runtime.attachmentBytesByReference[name] = Data(repeating: 0, count: media[0].data.count)
                    case .saving: _ = app.holdAction()
                    default: break
                    }
                },
                act: { app in
                    await app.openChatInfo(scrollingToEnd: true)
                    guard let model = app.session.accountScope?.attachmentModel(groupIdHex: DebugChat.id(0)) else {
                        return
                    }
                    await app.wait { model.items.indices.contains(index) }
                    guard !Task.isCancelled, let name = model.items[index].reference?.fileName else { return }
                    await app.press(name)
                    if state == .saving || state == .saveFailed { await app.press("Save As…") }
                })
            if state == .hover {
                scenario.surround = { AnyView($1.environment(\.initialControlHover, "viewer")) }
            }
            if state == .saving || state == .saveFailed { injectSave(&scenario, failed: state == .saveFailed) }
            return DebugScreen(title, note, scenario).shows(in: state == .saveFailed ? .sheet : .window) { app in
                guard app.shows("Save As…"), app.shows("Close") else { return false }
                switch state {
                case .loading, .saving: return app.heldChatActions.first?.didReach == true
                case .failed: return app.shows("Retry")
                case .saveFailed: return app.showsText("Something went wrong")
                case .corrupt: return app.showsText("Attachment unavailable") && !app.shows("Retry")
                case .hover: return app.shows("Pause") || app.shows("Play")
                case .video:
                    return app.session.accountScope?.attachmentModel(groupIdHex: DebugChat.id(0)).items.first?.category
                        == .video
                case .unknown: return app.showsText("meadow-")
                case .only, .zoom: return !app.canPress("Previous image") && !app.canPress("Next image")
                case .middle: return app.canPress("Previous image") && app.canPress("Next image")
                case .first: return !app.canPress("Previous image") && app.canPress("Next image")
                case .last: return app.canPress("Previous image") && !app.canPress("Next image")
                }
            }
        }

        static let viewer = DebugSection(
            "Shared Media Viewer",
            [
                viewer("first picture", "Only the next picture is available.", .first),
                viewer("middle picture", "There are pictures on both sides.", .middle),
                viewer("last picture", "Only the previous picture is available.", .last),
                viewer("one picture", "The chat has a single picture.", .only),
                viewer("zoomed in", "A closer look hides both arrows.", .zoom),
                viewer("unknown sender", "The file name takes the place of the sender.", .unknown),
                viewer("video", "A short clip plays in the viewer.", .video),
                viewer("over the video", "The pointer reveals the playback button.", .hover),
                viewer("opening", "The viewer is waiting for the picture.", .loading),
                viewer("saving", "A copy of the picture is being saved.", .saving),
                viewer("couldn’t save", "An alert explains why there is no copy.", .saveFailed),
                viewer("unavailable", "The picture can be requested again.", .failed),
                viewer("damaged picture", "The downloaded file couldn’t be displayed.", .corrupt),
            ])

    }
#endif
