// coverage:ignore-file
//
//  DebugSheetsPart.swift
//
//  The sheets for new chats and groups, and shared media.
//

#if DEBUG
    import SwiftUI

    enum DebugSheetsPart {
        static let part = DebugPart(
            title: "New Chats, Groups and Media",
            sections: [
                newChat, findPeople, newGroup, setup, members, groups, editGroup, report, reviewReports, web, crop,
                sharedMedia, accountMedia, viewer,
            ])
    }
#endif
