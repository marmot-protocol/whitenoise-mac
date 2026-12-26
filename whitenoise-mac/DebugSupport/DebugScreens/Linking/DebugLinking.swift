// coverage:ignore-file
//
//  DebugLinking.swift
//
//  The device-linking part of Debug Screens: the sheets, Settings → Devices, and what linking says
//  elsewhere in the app.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    enum DebugLinking {
        static let part = DebugPart(
            title: "Device Linking",
            sections: [
                DebugSection("Linking Flow", flows),
                DebugSection("Link This Mac", linkThisMac + endedForThisMac),
                DebugSection("Linking This Mac", thisMacSteps),
                DebugSection("Approve a Device", approve + endedForOtherDevice),
                DebugSection("Device Requests", approvalSteps),
                DebugSection("Link Warnings", warnings),
                DebugSection("Devices Settings", devices),
                DebugSection("Device Details", details),
                DebugSection("Device Sign-Ins", signInChecks),
                DebugSection("Chats on Linked Devices", closedChats),
                DebugSection("Device Repair", repairs),
                DebugSection("Sidebar Notices", sidebarNotices),
                DebugSection("Chats After Linking", chats),
                DebugSection("Linked Devices in Chat Info", chatInfoDevices),
                DebugSection("Unlink and Sign Out", alerts),
            ]
        )

        // MARK: - Whole flows

        private static let flows: [DebugScreen] = [
            DebugScreen(
                "link this Mac",
                "This Mac is the new device. The other device answers a moment after each of your steps.",
                scenario(
                    report: { $0.signIns = [DebugFixtures.signIn(slot: DebugFixtures.phoneSlot, before: true)] },
                    act: { $0.linking.presentedSheet = .linkSuggestion },
                    plays: .approvesThisMac
                )),
            DebugScreen(
                "approve another device",
                "This Mac is already set up. A new iPhone asks to be linked after a moment.",
                scenario(
                    report: { $0.devices = [DebugFixtures.thisMac()] },
                    act: { $0.linking.showAddNewDevice() },
                    plays: .asksThisMac
                )),
        ]

        // MARK: - Shared by the sheets and the notices

        /// One for every way a link can end. Both sides use the same words.
        static let ends: [(String, DeviceLinkEndReasonFfi)] = [
            ("cancelled here", .cancelled),
            ("cancelled on the other device", .cancelledElsewhere),
            ("emoji didn’t match", .codesDiffer),
            ("check failed", .verificationFailed),
            ("took too long", .timedOut),
            ("answered on another device", .answeredElsewhere),
            ("can’t be linked", .cannotLink),
            ("other device needs an update", .updateOtherDevice),
            ("turned down", .rejected),
            ("linking failed", .linkFailed),
        ]

        /// The words MarmotKit refuses a linking action with.
        static func refusal(_ reason: String) -> MarmotKitError {
            .Runtime(details: DeviceLinkPresentation.refusalPrefix + reason)
        }

        static func progress(
            _ slot: String, onNewDevice: Bool, total: UInt32 = 12, remaining: UInt32 = 4, closed: UInt32 = 0
        ) -> LinkChatProgressFfi {
            LinkChatProgressFfi(
                slotIdHex: slot, onNewDevice: onNewDevice, total: total, remaining: remaining, closed: closed)
        }
    }
#endif
