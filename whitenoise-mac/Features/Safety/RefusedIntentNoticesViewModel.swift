import Foundation
import MarmotKit
import Observation

/// Wording for a send MDK dropped after waiting for its group to settle (MarmotKit 0.15
/// `QueuedIntentRefused`), shared with iOS. Nothing retries it, so the user has to be told.
///
/// Since 0.16.0 a reason of `event_too_large` carries which artifact no relay would take:
/// `.commit` (the change itself is too large for every group relay) or `.welcome` (every inbox
/// relay of the invitee refuses the invitation).
nonisolated enum RefusedIntentPresentation {
    static func title(intentKind: String) -> String {
        switch intentKind {
        case "invite":
            L10n.string("Invitation not sent")
        case "remove_members":
            L10n.string("Member not removed")
        case "update_group_data", "update_app_components":
            L10n.string("Group details not updated")
        case "leave":
            L10n.string("Couldn't leave group")
        case "disband", "enable_disbanding":
            L10n.string("Couldn't end the group")
        case "app_message":
            L10n.string("Message not sent")
        default:
            L10n.string("Group change not made")
        }
    }

    static func message(reason: String, artifact: OversizedArtifactFfi? = nil) -> String {
        switch reason {
        case "event_too_large":
            switch artifact {
            case .welcome:
                L10n.string(
                    "The invitation is too large for this person's inbox relays, so it wasn't sent. Try inviting fewer people at once."
                )
            default:
                L10n.string("This group change is too large for this chat's relays, so it wasn't made.")
            }
        case "not_group_admin":
            L10n.string("You're no longer an admin of this group.")
        case "not_a_member":
            L10n.string("You're no longer a member of this group.")
        case "not_delivered":
            L10n.string("This change didn’t reach any of the group’s relays, so it wasn’t made.")
        case "refused":
            L10n.string("The group’s relays refused this change, so it wasn’t made.")
        default:
            L10n.string("The group changed while this was waiting to send. Check the chat, then try again.")
        }
    }

    /// A change MDK took back because another change of the group won (`GroupChangeSuperseded`).
    static func supersededMessage(changeKind: String, outcome: String) -> String {
        switch (outcome, changeKind) {
        case ("already_satisfied", _):
            L10n.string("Another group update replaced your change. Check the current chat details.")
        case ("not_member", _):
            L10n.string("A group change could not be kept because you are no longer a member of that chat.")
        case (_, "invite"):
            L10n.string("A group invitation was superseded. Check the chat members before inviting again.")
        case (_, "remove_members"):
            L10n.string("A member removal was superseded. Check the chat members before trying again.")
        default:
            L10n.string("A group update was superseded. Check the current chat details before trying again.")
        }
    }
}

/// Raises a toast when MDK drops a queued send because the settled group refused it, gives up a group
/// change whose call had already returned (since 0.18.0, `GroupChangeNotDelivered`), or takes one back
/// because another change of the group won (`GroupChangeSuperseded`).
/// The given-up changes are also kept in `groupChangesNotDelivered` for a host that misses the
/// event; reading and acknowledging those on start is not adopted yet.
///
/// MDK can deliver the same refusal more than once, so each intent id is announced once (the last
/// 64 are remembered). Owned by `AccountScope`, so an account switch discards it.
@MainActor
@Observable
final class RefusedIntentNoticesViewModel {
    static let displayDuration: Duration = .seconds(6)
    private static let rememberedIntentLimit = 64

    /// The notice to show now. MDK can report several changes at once, so the others wait behind it.
    var notice: ModerationReportNotice? { waitingNotices.first }

    private var waitingNotices: [ModerationReportNotice] = []
    @ObservationIgnored private let accountIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var announcedIntentIds: [String] = []

    init(accountIdHex: String, runtime: (any MarmotRuntime)?) {
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
    }

    func start() {
        guard eventsTask == nil, let runtime else { return }
        let subscription = runtime.subscribeEvents()
        eventsTask = Task { [weak self] in
            await self?.observe(subscription)
        }
    }

    func stop() {
        eventsTask?.cancel()
        eventsTask = nil
        waitingNotices = []
    }

    func dismissNotice(_ id: ModerationReportNotice.ID) {
        guard notice?.id == id else { return }
        waitingNotices.removeFirst()
    }

    /// Shows the notice, after any already waiting, unless this intent was announced before or a waiting
    /// notice says the same.
    func announce(intentIdHex: String, title: String, message: String) {
        let intentId = intentIdHex.lowercased()
        guard !announcedIntentIds.contains(intentId) else { return }
        announcedIntentIds.append(intentId)
        if announcedIntentIds.count > Self.rememberedIntentLimit {
            announcedIntentIds.removeFirst(announcedIntentIds.count - Self.rememberedIntentLimit)
        }
        guard !waitingNotices.contains(where: { $0.title == title && $0.message == message }) else { return }
        waitingNotices.append(ModerationReportNotice(kind: .failure, title: title, message: message))
    }

    private func observe(_ subscription: EventsSubscription) async {
        guard let runtime else { return }
        while !Task.isCancelled {
            let event: MarmotEventFfi?
            do {
                event = try await runtime.nextEvent(subscription: subscription)
            } catch {
                return
            }
            guard let event else { return }
            switch event {
            case .groupEvent(let eventAccountIdHex, _, _, let groupEvent)
            where eventAccountIdHex.lowercased() == accountIdHex:
                announceRefusal(in: groupEvent)
            case .groupChangeSuperseded(let eventAccountIdHex, _, _, let commitIdHex, let kind, let outcome, _)
            where eventAccountIdHex.lowercased() == accountIdHex && outcome != "reissued":
                // MDK sends a "reissued" change again by itself.
                announce(
                    intentIdHex: commitIdHex,
                    title: L10n.string("Review group changes"),
                    message: RefusedIntentPresentation.supersededMessage(changeKind: kind, outcome: outcome))
            default:
                break
            }
        }
    }

    private func announceRefusal(in groupEvent: GroupEventKindFfi) {
        switch groupEvent {
        case .queuedIntentRefused(let intentIdHex, let intentKind, let reason, let artifact, _):
            announce(
                intentIdHex: intentIdHex,
                title: RefusedIntentPresentation.title(intentKind: intentKind),
                message: RefusedIntentPresentation.message(reason: reason, artifact: artifact))
        case .groupChangeNotDelivered(let commitIdHex, let intentKind, let reason):
            announce(
                intentIdHex: commitIdHex,
                title: RefusedIntentPresentation.title(intentKind: intentKind),
                message: RefusedIntentPresentation.message(reason: reason))
        default:
            break
        }
    }
}
