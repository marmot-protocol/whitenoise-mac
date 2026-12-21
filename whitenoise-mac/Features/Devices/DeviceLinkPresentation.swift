import Foundation
import MarmotKit

/// Wording for device linking: link states, why a link ended, device status and MDK's
/// `device group refused: <reason>` refusals. Kept apart from the views so it can be tested and so
/// every state the bindings can produce has copy.
nonisolated enum DeviceLinkPresentation {
    static let maxLabelBytes = 64

    /// A typed device name as a rename saves it (`DeviceLinkingViewModel.rename`): trimmed.
    static func savedLabel(_ typed: String) -> String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: New device (this device asked to be linked)

    static func title(for state: NewDeviceLinkStateFfi) -> String {
        switch state {
        case .waitingForAnswer: L10n.string("Open White Noise on Your Other Device")
        case .comparing: L10n.string("Compare the Emoji")
        case .waitingForOtherDevice: L10n.string("Waiting for Your Other Device")
        case .joining: L10n.string("Linking…")
        case .linked: L10n.string("This Mac Is Linked")
        case .ended: L10n.string("Linking Stopped")
        }
    }

    static func message(for state: NewDeviceLinkStateFfi) -> String {
        switch state {
        case .waitingForAnswer:
            L10n.string(
                "Open White Noise on a device that’s already signed in to this profile. It needs to be online, with device linking on. The request appears there and expires after 10 minutes."
            )
        case .comparing:
            L10n.string("Check that your other device shows the same emoji, in the same order.")
        case .waitingForOtherDevice:
            L10n.string("Choose Link Device on your other device to finish.")
        case .joining:
            L10n.string("Your other device is adding this Mac. This can take a minute.")
        case .linked:
            L10n.string(
                "Chats that support linked devices appear here when “Add to all my chats” is on. Older chats turn on automatically once everyone updates White Noise."
            )
        case .ended(let reason):
            message(for: reason)
        }
    }

    /// Whether the new device's link is still running, so the sheet offers Cancel rather than Done.
    static func isActive(_ state: NewDeviceLinkStateFfi) -> Bool {
        switch state {
        case .waitingForAnswer, .comparing, .waitingForOtherDevice, .joining: true
        case .linked, .ended: false
        }
    }

    // MARK: Prompt (another device asked this one)

    static func title(for state: DeviceLinkPromptStateFfi) -> String {
        switch state {
        case .preparing, .comparing, .competingRequests, .rateLimited, .cannotLink, .updateNewDevice,
            .updateThisDevice, .tooManyDevices:
            L10n.string("Link a New Device?")
        case .linking: L10n.string("Linking…")
        case .linked, .addedElsewhere: L10n.string("Device Linked")
        case .ended(reason: .answeredElsewhere): L10n.string("Answered on Another Device")
        case .ended: L10n.string("Linking Stopped")
        }
    }

    static func message(for state: DeviceLinkPromptStateFfi, now: Date = Date()) -> String {
        switch state {
        case .preparing:
            L10n.string("A device signed in to your profile is asking to be linked. Getting the code…")
        case .comparing:
            L10n.string("Only link it if both screens show the same emoji, in the same order.")
        case .competingRequests:
            L10n.string(
                "More than one device is asking to be linked at once, so none can be. Try again from one device.")
        case .rateLimited(let retryAt):
            String(
                format: L10n.string("Too many link requests. Try again %@."),
                relative(retryAt, now: now))
        case .cannotLink(let missing):
            if missing.contains(where: { $0.hasPrefix("device_group:") }) {
                L10n.string(
                    "This account’s device group needs a reset before new devices can join. Reset it in Settings → Devices, then link again."
                )
            } else {
                L10n.string(
                    "This account’s device group needs a reset before new devices can join, or one of your devices needs an update."
                )
            }
        case .updateNewDevice:
            L10n.string("Update White Noise on the new device first, then try linking again.")
        case .updateThisDevice:
            L10n.string("Update White Noise on this Mac first, then try linking again.")
        case .tooManyDevices:
            L10n.string("You’ve linked 20 devices. Remove one to link another.")
        case .linking:
            L10n.string("Waiting for the new device to join. You can close this; linking carries on.")
        case .linked:
            L10n.string("The new device is linked to your profile.")
        case .addedElsewhere(let deviceLabel, let addedByLabel):
            String(
                format: L10n.string("%1$@ was added by %2$@."),
                deviceLabel.isEmpty ? L10n.string("A new device") : deviceLabel,
                addedByLabel.isEmpty ? L10n.string("another device") : addedByLabel)
        case .ended(let reason):
            message(for: reason)
        }
    }

    /// Prompt states that want the user's attention via a non-intrusive notice (or in-place when the
    /// user explicitly opened Add a New Device).
    static func needsAttention(_ state: DeviceLinkPromptStateFfi) -> Bool {
        switch state {
        case .preparing, .comparing, .competingRequests, .rateLimited, .cannotLink, .updateNewDevice,
            .updateThisDevice, .tooManyDevices:
            true
        case .linking, .linked, .addedElsewhere, .ended: false
        }
    }

    /// Prompt states that can advance through pre-emoji confirmation and Touch ID / password auth.
    static func requiresInitiatorConfirmation(_ state: DeviceLinkPromptStateFfi) -> Bool {
        switch state {
        case .preparing, .comparing: true
        case .competingRequests, .rateLimited, .cannotLink, .updateNewDevice, .updateThisDevice, .tooManyDevices,
            .linking, .linked, .addedElsewhere, .ended:
            false
        }
    }

    /// Prompt states that indicate a link request was approved or handled legitimately elsewhere,
    /// so it should be excluded from the repeated unanswered/declined counter.
    static func isApprovedPromptState(_ state: DeviceLinkPromptStateFfi) -> Bool {
        switch state {
        case .linking, .linked, .addedElsewhere, .ended(reason: .answeredElsewhere), .ended(reason: .linkFailed):
            true
        case .preparing, .comparing, .competingRequests, .rateLimited, .cannotLink, .updateNewDevice,
            .updateThisDevice, .tooManyDevices, .ended:
            false
        }
    }

    /// Snapshot prompt states that represent a request that finished unanswered or declined.
    /// In-progress requests (`.preparing`, `.comparing`, etc.) are never counted here so a single
    /// timed-out attempt followed by a legitimate retry never triggers a false repeated-request alarm.
    static func isEndedUnansweredOrDeclinedPromptState(_ state: DeviceLinkPromptStateFfi) -> Bool {
        switch state {
        case .ended(reason: .timedOut), .ended(reason: .cancelled), .ended(reason: .cancelledElsewhere),
            .ended(reason: .rejected), .ended(reason: .codesDiffer), .ended(reason: .verificationFailed):
            true
        default:
            false
        }
    }

    /// Original timestamp for a prompt when MDK reported `requestedAt`, falling back to `now`.
    static func promptOccurredAt(for prompt: DeviceLinkPromptFfi, fallback now: Date) -> Date {
        prompt.requestedAt > 0 ? Date(timeIntervalSince1970: TimeInterval(prompt.requestedAt)) : now
    }

    static func needsAttention(_ state: DeviceLinkAttemptStateFfi) -> Bool {
        switch state {
        case .pending, .cannotLink:
            true
        case .linking, .linked, .ended:
            false
        }
    }

    static func isEndedUnansweredOrDeclinedAttemptState(_ state: DeviceLinkAttemptStateFfi) -> Bool {
        switch state {
        case .ended(reason: .timedOut), .ended(reason: .cancelled), .ended(reason: .cancelledElsewhere),
            .ended(reason: .rejected), .ended(reason: .codesDiffer), .ended(reason: .verificationFailed):
            true
        default:
            false
        }
    }

    static func attemptOccurredAt(for attempt: DeviceLinkAttemptFfi, fallback now: Date) -> Date {
        attempt.receivedAt > 0 ? Date(timeIntervalSince1970: TimeInterval(attempt.receivedAt)) : now
    }

    static func preEmojiWarningMessage(locale: Locale = AppLanguage.currentLocale) -> String {
        L10n.string(
            "Only continue if you’re setting up White Noise on another device yourself and it’s in front of you now. White Noise never contacts you to ask you to link a device or check emoji. If someone asked you to do this, it’s a scam.",
            locale: locale
        )
    }

    /// Formatted arrival time for a device-link prompt, e.g. "Requested 2 minutes ago (1:14 PM)".
    static func requestTime(
        for requestedAt: UInt64,
        now: Date = Date(),
        locale: Locale = AppLanguage.currentLocale
    ) -> String? {
        guard requestedAt > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(requestedAt))
        let relativeText = relative(requestedAt, now: now, locale: locale)
        let timeFormatter = DateFormatter()
        timeFormatter.locale = locale
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short
        return String(
            format: L10n.string("Requested %1$@ (%2$@)", locale: locale),
            relativeText,
            timeFormatter.string(from: date)
        )
    }

    /// Title for the 72-hour sidebar notice after a new device is linked to the account.
    static func recentlyLinkedDevicesTitle(
        for devices: [LinkedDeviceFfi],
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        let names = devices.map(name(of:)).joined(separator: ", ")
        return String(
            format: L10n.string("New device linked: %@", locale: locale),
            names
        )
    }

    static func isFinished(_ state: DeviceLinkPromptStateFfi) -> Bool {
        switch state {
        case .linked, .addedElsewhere, .ended: true
        default: false
        }
    }

    static func message(for reason: DeviceLinkEndReasonFfi) -> String {
        switch reason {
        case .cancelled: L10n.string("Linking was cancelled.")
        case .cancelledElsewhere: L10n.string("Linking was cancelled on the other device.")
        case .codesDiffer: L10n.string("The emoji didn’t match, so the devices weren’t linked.")
        case .verificationFailed:
            L10n.string("The devices couldn’t verify each other, so they weren’t linked. Try again.")
        case .timedOut: L10n.string("Linking timed out. Try again.")
        case .answeredElsewhere:
            L10n.string("Another of your devices is handling this link request. Approve it on the device you intended.")
        case .cannotLink:
            L10n.string("This account’s device group needs a reset before new devices can join.")
        case .updateOtherDevice:
            L10n.string("Update White Noise on your other device first, then try again.")
        case .rejected: L10n.string("This sign-in was rejected on one of your devices.")
        case .linkFailed: L10n.string("Linking didn’t finish. Try again.")
        }
    }

    // MARK: Devices

    static func name(of device: LinkedDeviceFfi) -> String {
        if !device.label.isEmpty { return device.label }
        return appDescription(platform: device.platform, client: device.client) ?? L10n.string("Unnamed device")
    }

    /// The platform and app a device runs, such as "iOS · White Noise", or nil when MDK knows neither.
    static func appDescription(platform: String, client: String) -> String? {
        let detail = [platform, clientName(client)].filter { !$0.isEmpty }.joined(separator: " · ")
        return detail.isEmpty ? nil : detail
    }

    /// MDK reports the app as its client identifier. White Noise's own identifier is spoken as the
    /// product name, untranslated like it is everywhere else; any other app keeps what it reported.
    static func clientName(_ client: String) -> String {
        let trimmed = client.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "whitenoise", "white-noise", "white_noise": return "White Noise"
        default: return trimmed
        }
    }

    /// The status line under a device's name, or nil for an active device with nothing to say.
    static func status(of device: LinkedDeviceFfi, now: Date = Date()) -> String? {
        if device.removalPending { return L10n.string("Removing…") }
        switch device.status {
        case .leaving: return L10n.string("Signing out")
        case .moved: return L10n.string("Moved to another device list")
        case .inactive: return L10n.string("Inactive")
        case .active: break
        }
        if device.inactive { return L10n.string("Not seen for 30 days") }
        if let lastActiveAt = device.lastActiveAt {
            return String(format: L10n.string("Last active %@"), relative(lastActiveAt, now: now))
        }
        return nil
    }

    /// The roster marked it inactive and nothing keeps it: offer Remove and Keep.
    static func offersKeepOrRemove(_ device: LinkedDeviceFfi) -> Bool {
        device.status == .inactive && !device.keepWhileInactive && !device.isThisDevice && !device.removalPending
    }

    /// A label MDK accepts for `link_device` and `rename_linked_device`: not blank, at most 64 bytes.
    static func isValidLabel(_ label: String) -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.utf8.count <= maxLabelBytes
    }

    // MARK: Sign-ins

    static func title(for signIn: UnrecognizedSignInFfi) -> String {
        signIn.beforeThisDevice ? L10n.string("Do You Still Have This Device?") : L10n.string("Was This You?")
    }

    /// The self-reported client claim for an unrecognized sign-in, bidi-isolated and length-capped.
    static func clientClaim(for signIn: UnrecognizedSignInFfi) -> String {
        let raw = signIn.client.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return L10n.string("Unknown app") }
        let resolved = clientName(raw)
        let capped = resolved.count > 40 ? String(resolved.prefix(39)) + "…" : resolved
        return String(
            format: L10n.string("Says it’s: %@"),
            PeerDisplayText.templateFragment(capped)
        )
    }

    /// The line under a sign-in, on the link suggestion and in Settings → Devices alike:
    /// "Says it’s: White Noise · Signed in before this Mac. Last seen 2 hours ago."
    static func subtitle(for signIn: UnrecognizedSignInFfi, now: Date = Date()) -> String {
        [
            clientClaim(for: signIn),
            message(for: signIn, now: now),
        ].joined(separator: " · ")
    }

    static func message(for signIn: UnrecognizedSignInFfi, now: Date = Date()) -> String {
        switch signIn.state {
        case .linkedElsewhere: return L10n.string("Linked on another of your devices.")
        case .rejectedElsewhere: return L10n.string("Rejected on another of your devices.")
        case .prompt, .notNow: break
        }
        if signIn.beforeThisDevice {
            return String(
                format: L10n.string("Signed in before this Mac. Last seen %@."), relative(signIn.lastSeenAt, now: now))
        }
        return String(
            format: L10n.string("A new sign-in to your profile appeared %@."), relative(signIn.appearedAt, now: now))
    }

    // MARK: Compromise warning

    static func message(for item: CompromiseWarningItemFfi, now: Date = Date()) -> String {
        switch item.reason {
        case .rejectedSignIn:
            String(format: L10n.string("A sign-in was marked as not you %@."), relative(item.occurredAt, now: now))
        case .foreignOwnSlotKeyPackage:
            String(
                format: L10n.string("A key package this Mac didn’t make appeared in its place %@. It was replaced."),
                relative(item.occurredAt, now: now))
        @unknown default:
            String(
                format: L10n.string("Unusual activity was detected on your account %@."),
                relative(item.occurredAt, now: now))
        }
    }

    static var compromiseNextSteps: [String] {
        [
            L10n.string("1. Remove any device you don’t recognise."),
            L10n.string("2. If you use a signer app, remove apps you don’t recognise there."),
            L10n.string("3. Move to a new account; your contacts will need to add it."),
        ]
    }

    // MARK: Moves

    static func title(for state: DeviceGroupMoveStateFfi) -> String {
        switch state {
        case .waitingForWelcome: L10n.string("Waiting to join your other device’s list")
        case .joining: L10n.string("Joining your other device’s list")
        case .made: L10n.string("Moved to your other device’s list")
        case .failed: L10n.string("Couldn’t move to your other device’s list")
        }
    }

    // MARK: Post-link chat sync progress

    static func syncedChatCount(for progress: LinkChatProgressFfi) -> UInt32 {
        progress.total >= progress.remaining ? progress.total - progress.remaining : 0
    }

    /// Concise status line for a newly linked Mac, combining synced/total progress with the count
    /// of the approving device's chats that cannot take linked devices yet.
    static func newDeviceProgressSummary(
        for progress: LinkChatProgressFfi,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        let synced = Int64(syncedChatCount(for: progress))
        let total = Int64(progress.total)
        let closed = Int64(progress.closed)
        if progress.remaining > 0 {
            let syncing = String(
                format: L10n.string("Syncing chats: %1$lld of %2$lld", locale: locale),
                synced,
                total
            )
            if closed > 0 {
                let closedPart = L10n.plural("%lld not ready yet", closed, locale: locale)
                return "\(syncing) · \(closedPart)"
            }
            return syncing
        }
        if closed > 0 {
            if total > 0 {
                let syncedPart = L10n.plural("%lld chats synced", synced, locale: locale)
                let closedPart = L10n.plural("%lld not ready yet", closed, locale: locale)
                return "\(syncedPart) · \(closedPart)"
            }
            return L10n.plural("%lld chats not ready yet", closed, locale: locale)
        }
        return L10n.string("All chats synced", locale: locale)
    }

    static func postLinkNoticeTitle(
        for progress: LinkChatProgressFfi?,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        guard let progress else {
            return L10n.string("Missing older chats?", locale: locale)
        }
        if progress.remaining > 0 {
            return L10n.string("Syncing chats from your other device", locale: locale)
        }
        if progress.closed > 0 {
            return newDeviceProgressSummary(for: progress, locale: locale)
        }
        return L10n.string("Missing older chats?", locale: locale)
    }

    static func postLinkNoticeMessage(
        for progress: LinkChatProgressFfi?,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        guard let progress else {
            return L10n.string(
                "Chats that support linked devices sync when “Add to all my chats” is on. Older chats turn on automatically once everyone updates White Noise.",
                locale: locale
            )
        }
        if progress.remaining > 0 {
            let summary = newDeviceProgressSummary(for: progress, locale: locale)
            if progress.closed > 0 {
                return String(
                    format: L10n.string(
                        "%@. Chats not ready yet will turn on automatically once everyone updates White Noise.",
                        locale: locale
                    ),
                    summary
                )
            }
            return String(
                format: L10n.string(
                    "%@. Eligible chats appear here as your other device adds this Mac.",
                    locale: locale
                ),
                summary
            )
        }
        if progress.closed > 0 {
            return L10n.string(
                "Older chats turn on automatically once everyone updates White Noise. Check Devices settings on your other device to see what each chat is waiting on.",
                locale: locale
            )
        }
        return L10n.string(
            "Chats that support linked devices sync when “Add to all my chats” is on. Older chats turn on automatically once everyone updates White Noise.",
            locale: locale
        )
    }

    /// Subtitle for a linked device row on the approving Mac while eligible chats are still being
    /// added to that device or while some chats could not be added yet. Nil once every chat is
    /// synced with none closed.
    static func approverProgressDetail(
        for progress: LinkChatProgressFfi,
        locale: Locale = AppLanguage.currentLocale
    ) -> String? {
        guard !progress.onNewDevice else { return nil }
        let synced = Int64(syncedChatCount(for: progress))
        let total = Int64(progress.total)
        let closed = Int64(progress.closed)
        if progress.remaining > 0 {
            let adding = String(
                format: L10n.string("Adding to chats: %1$lld of %2$lld", locale: locale),
                synced,
                total
            )
            if closed > 0 {
                let closedPart = L10n.plural("%lld not ready yet", closed, locale: locale)
                return "\(adding) · \(closedPart)"
            }
            return adding
        }
        if closed > 0 {
            if total > 0 {
                let syncedPart = L10n.plural("%lld chats synced", synced, locale: locale)
                let closedPart = L10n.plural("%lld not ready yet", closed, locale: locale)
                return "\(syncedPart) · \(closedPart)"
            }
            return L10n.plural("%lld chats not ready yet", closed, locale: locale)
        }
        return nil
    }

    // MARK: Errors

    static let refusalPrefix = DeviceGroupRefusal.prefix

    static func errorMessage(for error: Error) -> String {
        guard case MarmotKitError.Runtime(let details) = error, details.hasPrefix(refusalPrefix) else {
            return UserFacingError.message(for: error)
        }
        return refusalMessage(String(details.dropFirst(refusalPrefix.count)))
    }

    static func refusalMessage(_ reason: String) -> String {
        switch reason {
        case "roster_unsupported", "pairing_unsupported":
            L10n.string("Device linking isn’t available in this build.")
        case "no_device_group": L10n.string("This Mac isn’t linked to any other devices yet.")
        case "unknown_device": L10n.string("That device is no longer in your device list.")
        case "this_device": L10n.string("To remove this Mac, sign out instead.")
        case "device_link_pending": L10n.string("That device is still being linked. Try again once it finishes.")
        case "roster_unavailable": L10n.string("Your device list couldn’t be read. Try again.")
        case "device_group_busy":
            L10n.string("Your devices are still syncing an earlier change. Try again in a moment.")
        case "label_too_long": L10n.string("That name is too long.")
        case "label_invalid": L10n.string("Enter a name for the device.")
        case "pairing_in_progress": L10n.string("A link is already in progress.")
        case "no_link_in_progress": L10n.string("There’s no link in progress.")
        case "key_package_not_published":
            L10n.string("This Mac hasn’t published its key package yet. Try again in a moment.")
        case "unknown_prompt": L10n.string("That link request has expired.")
        case "link_unavailable": L10n.string("This request can’t be linked right now.")
        case "device_already_linked": L10n.string("That device is already linked.")
        case "sign_in_rejected": L10n.string("This sign-in was rejected on one of your devices.")
        case "too_many_devices": L10n.string("You’ve linked 20 devices. Remove one to link another.")
        case "sign_ins_unchecked":
            L10n.string("White Noise hasn’t finished checking your sign-ins. Try again in a moment.")
        case "device_group_exists": L10n.string("This Mac is already linked to your other devices.")
        default: L10n.string("Device linking ran into a problem. Try again.")
        }
    }

    private static func relative(
        _ unixSeconds: UInt64,
        now: Date,
        locale: Locale = AppLanguage.currentLocale
    ) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        return formatter.localizedString(for: Date(timeIntervalSince1970: TimeInterval(unixSeconds)), relativeTo: now)
    }
}
