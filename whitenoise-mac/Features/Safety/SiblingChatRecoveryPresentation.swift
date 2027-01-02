import Foundation
import MarmotKit

/// Maps MDK's sibling chat recovery states and refusal codes to plain-language UI copy in one
/// place, so future MDK states or consent flows extend a single boundary.
nonisolated struct SiblingChatRecoveryPresentation: Equatable, Sendable {
    nonisolated enum Tone: Equatable, Sendable {
        case neutral
        case success
        case warning
        case error
    }

    let message: String
    let tone: Tone
    let isInFlight: Bool
    let showsProgress: Bool
    let awaitsGrantConfirmation: Bool
    let missingOwnMessagesNote: String?
    let adminResyncNote: String?

    init(_ status: SiblingChatRecoveryStatusFfi) {
        var needsGrantConfirmation = false
        switch status.state {
        case .probing:
            message = L10n.string("Checking your other linked devices for a working copy of this chat…")
            tone = .neutral
            isInFlight = true
            showsProgress = true
        case .granted:
            message = L10n.string("Receiving a working copy of this chat from another device…")
            tone = .neutral
            isInFlight = true
            showsProgress = true
        case .awaitingConfirmation:
            message = L10n.string(
                "Another device sent a working copy of this chat. Accept the invitation below to finish repairing it."
            )
            tone = .neutral
            isInFlight = true
            showsProgress = false
        case .healed:
            message = L10n.string("This chat was repaired from another device.")
            tone = .success
            isInFlight = false
            showsProgress = false
        case .alreadyConverged:
            message = L10n.string("This device already matches your other devices.")
            tone = .neutral
            isInFlight = false
            showsProgress = false
        case .requiresAdminResync:
            message = L10n.string(
                "None of your other devices can repair this chat. Ask a group admin to add this device again."
            )
            tone = .warning
            isInFlight = false
            showsProgress = false
        case .noHealthySibling:
            message = L10n.string(
                "No working copy was found on your other devices. Open this chat on another device where it works and try again."
            )
            tone = .warning
            isInFlight = false
            showsProgress = false
        case .fallbackNip59:
            message = L10n.string("Trying backup recovery from your other devices…")
            tone = .neutral
            isInFlight = true
            showsProgress = true
        case .awaitingGrantConfirmation:
            message = L10n.string(
                "Another device offered a working copy of this chat. Confirm below to continue repairing it, or cancel."
            )
            tone = .neutral
            isInFlight = true
            showsProgress = false
            needsGrantConfirmation = true
        case .cancelled:
            message = L10n.string("Repair from another device was cancelled.")
            tone = .neutral
            isInFlight = false
            showsProgress = false
        case .failed:
            message = L10n.string("Couldn't repair this chat from another device. Try again later.")
            tone = .error
            isInFlight = false
            showsProgress = false
        }
        awaitsGrantConfirmation = needsGrantConfirmation

        missingOwnMessagesNote =
            (!status.confirmedMissingOwnMessageIds.isEmpty || status.deliveryUnverified)
            ? L10n.string("Some of your recent messages may not have reached others.")
            : nil
        adminResyncNote =
            (status.requiresAdminResync && status.state != .requiresAdminResync)
            ? L10n.string("Ask a group admin to add this device again.")
            : nil
    }

    /// Maps sibling chat resync failures to plain-language copy chosen strictly from MDK's
    /// refusal code, never from raw error text.
    static func errorMessage(
        for error: Error,
        fallback: String = L10n.string("Couldn't start repair from another device. Try again.")
    ) -> String {
        if case .Refused(let code) = error as? MarmotKitError {
            return refusalMessage(forCode: code, fallback: fallback)
        }
        return fallback
    }

    static func refusalMessage(
        forCode code: String,
        fallback: String = L10n.string("Couldn't start repair from another device. Try again.")
    ) -> String {
        switch code {
        case "roster_unsupported":
            L10n.string("Repairing from another device isn't available for this account.")
        case "not_trusted_device_group":
            L10n.string("Link another device first before repairing a chat from another device.")
        case "device_group_forbidden":
            L10n.string("This chat can't be repaired from another device.")
        case "sender_not_tagged":
            L10n.string("This device is still finishing device sync. Try again in a moment.")
        default:
            fallback
        }
    }
}
