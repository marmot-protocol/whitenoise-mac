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
                DebugSection("Approve a Device", approve + endedForOtherDevice),
                DebugSection("Link Warnings", warnings),
                DebugSection("Devices Settings", devices),
                DebugSection("Sidebar Notices", sidebarNotices),
                DebugSection("Chats After Linking", chats),
                DebugSection("Linked Devices in Chat Info", chatInfoDevices),
                DebugSection("Unlink and Sign Out", alerts),
            ],
            hasSheets: true
        )

        static func screen(_ title: String, _ note: String, _ scenario: DebugLinkingScenario) -> DebugScreen {
            DebugScreen(title, note) { DebugLinkingStage(scenario: scenario) }
        }

        // MARK: - Whole flows

        private static let flows: [DebugScreen] = [
            screen(
                "link this Mac",
                "This Mac is the new device. The other device answers a moment after each of your steps.",
                DebugLinkingScenario(
                    surface: .sheet,
                    report: { $0.signIns = [DebugFixtures.signIn(slot: DebugFixtures.phoneSlot, before: true)] },
                    act: { $0.linking.presentedSheet = .linkSuggestion },
                    plays: .approvesThisMac
                )),
            screen(
                "approve another device",
                "This Mac is already set up. A new iPhone asks to be linked after a moment.",
                DebugLinkingScenario(
                    surface: .sheet,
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
            _ slot: String, onNewDevice: Bool, remaining: UInt32 = 4, closed: UInt32 = 0
        ) -> LinkChatProgressFfi {
            LinkChatProgressFfi(
                slotIdHex: slot, onNewDevice: onNewDevice, total: 12, remaining: remaining, closed: closed)
        }
    }
#endif
