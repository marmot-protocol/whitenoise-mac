// coverage:ignore-file
//
//  DebugFixtures+Linking.swift
//
//  Made-up devices, sign-ins and link requests.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension DebugFixtures {
        static let thisSlot = String(repeating: "a", count: 64)
        static let phoneSlot = String(repeating: "b", count: 64)
        static let otherMacSlot = String(repeating: "c", count: 64)
        static let unknownSlot = String(repeating: "d", count: 64)

        static let code: [DeviceLinkEmojiFfi] = [
            ("🐶", "dog"), ("🔑", "key"), ("🌵", "cactus"), ("🚲", "bicycle"), ("🎸", "guitar"), ("🍋", "lemon"),
            ("⚓️", "anchor"),
        ].map { DeviceLinkEmojiFfi(emoji: $0.0, description: $0.1) }

        static func thisMac(
            label: String = "Studio Mac", linkedIn: Bool = false, addToAllChats: Bool = true
        ) -> LinkedDeviceFfi {
            LinkedDeviceFfi(
                slotIdHex: thisSlot, isThisDevice: true, label: label, client: "whitenoise", platform: "macos",
                linkedAt: daysAgo(linkedIn ? 0.01 : 90), linkedBySlotIdHex: linkedIn ? phoneSlot : nil,
                status: .active, addToAllChats: addToAllChats, bringHistory: true, keepWhileInactive: false,
                lastActiveAt: minutesAgo(1), inactive: false, removalPending: false)
        }

        static func phone(
            label: String = "Alice’s iPhone", linkedDaysAgo: Double = 40, isFounding: Bool = false,
            status: LinkedDeviceStatusFfi = .active, removalPending: Bool = false
        ) -> LinkedDeviceFfi {
            LinkedDeviceFfi(
                slotIdHex: phoneSlot, isThisDevice: false, label: label, client: "whitenoise", platform: "ios",
                linkedAt: daysAgo(linkedDaysAgo), linkedBySlotIdHex: isFounding ? nil : thisSlot, status: status,
                addToAllChats: true, bringHistory: true, keepWhileInactive: false,
                lastActiveAt: status == .inactive ? daysAgo(38) : minutesAgo(12), inactive: status == .inactive,
                removalPending: removalPending)
        }

        static func otherMac(status: LinkedDeviceStatusFfi = .active) -> LinkedDeviceFfi {
            LinkedDeviceFfi(
                slotIdHex: otherMacSlot, isThisDevice: false, label: "MacBook Air", client: "whitenoise",
                platform: "macos", linkedAt: daysAgo(12), linkedBySlotIdHex: thisSlot, status: status,
                addToAllChats: false, bringHistory: false, keepWhileInactive: true, lastActiveAt: daysAgo(2),
                inactive: status == .inactive, removalPending: false)
        }

        static func signIn(
            slot: String = unknownSlot, before: Bool = false, state: UnrecognizedSignInStateFfi = .prompt
        ) -> UnrecognizedSignInFfi {
            UnrecognizedSignInFfi(
                slotIdHex: slot, client: "whitenoise", appearedAt: daysAgo(before ? 60 : 0.1),
                lastSeenAt: minutesAgo(before ? 600 : 20), beforeThisDevice: before, signedIn: true, state: state,
                linkedBySlotIdHex: nil, previouslyLinkedHere: false, otherPqKey: false)
        }

        static let promptId = "debug-prompt"

        static func prompt(_ state: DeviceLinkPromptStateFfi, id: String = promptId) -> DeviceLinkPromptFfi {
            DeviceLinkPromptFfi(promptId: id, slotIdHex: phoneSlot, requestedAt: minutesAgo(1), state: state)
        }

        static func compromise(_ reason: CompromiseWarningReasonFfi) -> CompromiseWarningItemFfi {
            CompromiseWarningItemFfi(
                reason: reason, slotIdHex: unknownSlot, keyPackageRefHex: nil, occurredAt: minutesAgo(45))
        }
    }

    /// Answers the Touch ID question without asking it.
    nonisolated final class DebugOwnerAuthenticator: DeviceOwnerAuthenticating {
        enum Answer: Sendable { case approve, cancel, fail, wait }
        private let answer: Answer

        init(_ answer: Answer) { self.answer = answer }

        func authenticate(localizedReason: String) async -> DeviceOwnerAuthenticationResult {
            switch answer {
            case .approve:
                try? await Task.sleep(for: .milliseconds(500))
                return .authenticated
            case .cancel:
                try? await Task.sleep(for: .milliseconds(500))
                return .cancelled
            case .fail:
                return .failed(message: L10n.string("Authentication isn’t available on this Mac."))
            case .wait:
                try? await Task.sleep(for: .seconds(3_600))
                return .cancelled
            }
        }
    }
#endif
