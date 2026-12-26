// coverage:ignore-file
//
//  DebugChatPart.swift
//
//  The open chat and its messages.
//

#if DEBUG
    import SwiftUI

    enum DebugChatPart {
        static let part = DebugPart(title: "Chat", sections: [wholeChats])
    }
#endif
