// coverage:ignore-file
//
//  DebugChatPart.swift
//
//  The open chat and its messages.
//

#if DEBUG
    import SwiftUI

    enum DebugChatPart {
        static let part = DebugPart(
            title: "Chat",
            sections: [
                wholeChats, opening, sizes, noticesInChat, finding, previews, translating, reading, transcripts,
                animations, sending, receiving, viewer,
                downloads, artwork, reacting, actions, history, selecting, forwarding, newPoll, hovering, playback,
                voting, votes,
            ])
    }
#endif
