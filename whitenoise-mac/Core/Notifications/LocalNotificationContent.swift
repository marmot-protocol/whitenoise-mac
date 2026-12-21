import Foundation
import MarmotKit

/// Turns a core `NotificationUpdateFfi` into the banner the app posts: title, body, thread and
/// the routing `userInfo` a click reads back. A pure function of its inputs, with no workspace
/// state in it, so the copy and its privacy rules are tested directly. The caller supplies what
/// only it can look up: the preview mode in force, the sender's name as the receiving account
/// knows them (`NotificationSenderName`), and the names of the people the preview mentions.
///
/// For an E2EE messenger, notification content is rendered as banners, persisted in Notification
/// Center, and shown on the lock screen — i.e. it leaves the app's control. `.hidden` reveals
/// nothing, `.senderOnly` keeps who-it's-from but never the decrypted message text, and `.full`
/// shows the message. See #30.
enum LocalNotificationContent {
    /// `mentionNames` (npub → display name) names the `@npub1…` mentions in the preview text; an
    /// unnamed one is shortened, never shown whole (`NotificationMentionText`).
    static func request(
        for update: NotificationUpdateFfi,
        previewMode: NotificationPreviewMode,
        senderName: String,
        mentionNames: MarkdownMentionNames = [:]
    ) -> LocalNotificationRequest {
        let senderTemplateName = PeerDisplayText.templateFragment(senderName)
        let groupName = PeerDisplayText.sanitize(update.groupName)
        // A GIF's envelope would otherwise put a GIPHY CDN URL on the banner and the lock screen.
        let previewText =
            PeerDisplayText.sanitize(
                update.previewText.map {
                    RemoteGiphyMedia.envelopePreviewText(for: $0)
                        ?? NotificationMentionText.resolve($0, mentionNames: mentionNames)
                }
            ) ?? (update.sticker != nil ? L10n.string("Sticker") : L10n.string("New message"))
        let previewTemplateText = PeerDisplayText.templateFragment(previewText)

        let genericBody = L10n.string("New message")

        let title: String
        let body: String
        switch update.trigger {
        case .groupInvite:
            if previewMode == .hidden {
                title = L10n.string("White Noise")
                body = L10n.string("New group invite")
            } else {
                // Matches iOS: the invite names the group it is for, never who sent it. A direct
                // invite has no name, and its inviter is usually a bare key nobody has accepted
                // yet, so it says what arrived — the chat list's own copy for an unnamed invite —
                // rather than printing an npub on the lock screen. It does not tell the reader to
                // open the app: the banner usually arrives while White Noise is already open.
                title = L10n.string("Group invite")
                body =
                    groupName.map {
                        String(format: L10n.string("Invitation to %@"), PeerDisplayText.templateFragment($0))
                    } ?? L10n.string("You have been invited to a secure chat")
            }
        case .newMessage:
            switch previewMode {
            case .full:
                if update.isDm {
                    title = senderName
                    body = previewText
                } else {
                    title = groupName ?? L10n.string("New message")
                    body = "\(senderTemplateName): \(previewTemplateText)"
                }
            case .senderOnly:
                if update.isDm {
                    title = senderName
                    body = genericBody
                } else {
                    title = groupName ?? L10n.string("New message")
                    body = senderName
                }
            case .hidden:
                title = L10n.string("White Noise")
                body = genericBody
            }
        // The core raises these three only when the local account is the subject, and
        // never with a `previewText`: the event *is* the whole content, so there is no
        // decrypted message text to withhold and `.senderOnly` reads the same as
        // `.full`. Copy matches the timeline's own system rows (`MarmotMapping`) so the
        // banner and the row behind it say the same thing.
        case .removedFromGroup:
            (title, body) = groupStateText(
                notice: L10n.string("You were removed from this group"),
                groupName: groupName,
                previewMode: previewMode
            )
        case .madeAdmin:
            (title, body) = groupStateText(
                notice: L10n.string("You were made an admin"),
                groupName: groupName,
                previewMode: previewMode
            )
        case .removedAsAdmin:
            (title, body) = groupStateText(
                notice: L10n.string("You are no longer an admin"),
                groupName: groupName,
                previewMode: previewMode
            )
        }

        let hasMessageID = update.messageIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        // Only expose Reply / Mark as Read on banners that identify the chat/sender (`.full` or
        // `.senderOnly`). Hidden previews withhold both sender and chat so inline actions cannot
        // blindly target an unidentified conversation.
        let categoryIdentifier: String? =
            update.trigger == .newMessage && hasMessageID && previewMode != .hidden
            ? LocalNotificationCategory.messageActions
            : nil

        return LocalNotificationRequest(
            identifier: update.notificationKey,
            title: title,
            body: body,
            threadIdentifier: update.groupIdHex,
            userInfo: userInfo(for: update),
            categoryIdentifier: categoryIdentifier
        )
    }

    /// Title and body for a group-state notice. The notice itself is the body — it is the
    /// only content such an update carries — and the group it happened in is the title. An
    /// unknown group (the core reports no name) degrades to the generic title rather than
    /// inventing a placeholder.
    ///
    /// `.hidden` withholds the notice as well as the group name: unlike a `.groupInvite`,
    /// which only names a category, "You were made an admin" would put this account's
    /// membership and admin status on the lock screen by itself. So a hidden group-state
    /// banner reads exactly like a withheld message — which is all Settings promises hidden
    /// previews will ever say.
    private static func groupStateText(
        notice: String,
        groupName: String?,
        previewMode: NotificationPreviewMode
    ) -> (title: String, body: String) {
        guard previewMode != .hidden else {
            return (L10n.string("White Noise"), L10n.string("New message"))
        }
        return (groupName ?? L10n.string("White Noise"), notice)
    }

    private static func userInfo(for update: NotificationUpdateFfi) -> [String: String] {
        var userInfo = [
            "accountRef": update.accountRef,
            "accountIdHex": update.accountIdHex,
            "groupIdHex": update.groupIdHex,
            "conversationKey": update.conversationKey,
            "notificationKey": update.notificationKey,
            "senderAccountIdHex": update.sender.accountIdHex,
        ]
        if let messageIdHex = update.messageIdHex {
            userInfo["messageIdHex"] = messageIdHex
        }
        return userInfo
    }
}
