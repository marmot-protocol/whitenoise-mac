//
//  SharedMediaViewerHost.swift
//  whitenoise-mac
//
//  Where the shared-media viewer is drawn: over the whole window — chat list, conversation and
//  Chat Info — rather than inside the pane that opened it. Chat Info asks for it; the window's
//  root shell draws it.
//

import SwiftUI

/// Who sent a photo or video, as the viewer's top bar names them.
struct SharedMediaViewerSender: Hashable {
    let accountIdHex: String
    let displayName: String
    let pictureURL: URL?
}

/// The viewer that is open in one messenger window, if any. Owned by the window's root shell, which
/// draws it above the split view; the conversation opens and closes it.
@MainActor
@Observable
final class SharedMediaViewerHost {
    struct Content: Identifiable {
        let presentation: SharedMediaViewerPresentation
        let model: AttachmentViewModel
        /// Senders known when the viewer opened, keyed by account id hex.
        let senders: [String: SharedMediaViewerSender]

        var id: String { presentation.id }
    }

    private(set) var content: Content?

    func present(
        _ presentation: SharedMediaViewerPresentation,
        model: AttachmentViewModel,
        senders: [String: SharedMediaViewerSender]
    ) {
        content = Content(presentation: presentation, model: model, senders: senders)
    }

    func dismiss() {
        content = nil
    }
}

/// The window-level layer the root shell puts over everything: empty until a viewer opens.
struct SharedMediaViewerLayer: View {
    let host: SharedMediaViewerHost

    var body: some View {
        ZStack {
            if let content = host.content {
                SharedMediaViewerOverlay(
                    presentation: content.presentation,
                    model: content.model,
                    senders: content.senders,
                    onClose: host.dismiss
                )
                .id(content.id)
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.18), value: host.content?.id)
    }
}

#Preview("Closed") {
    SharedMediaViewerLayer(host: SharedMediaViewerHost())
        .frame(width: 720, height: 480)
}
