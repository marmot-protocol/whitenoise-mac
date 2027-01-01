import Foundation
import MarmotKit

/// What the profile step's review screen offers for one snapshot. Ported from `whitenoise-ios`'s
/// `AccountSetupProfilePresentation`: a profile that can be edited shows the form and saves it; a
/// lookup that failed offers a retry; an optional step offers Not Now; a publication that was
/// interrupted can only be finished.
struct AccountSetupProfilePlan: Equatable {
    enum Action: Equatable { case save, retry, reconnectSigner }

    /// The profile a pending proposal would publish, to pre-fill the form with.
    let profile: UserProfileMetadataFfi?
    let canEdit: Bool
    let canRetry: Bool
    let canReconnectSigner: Bool
    let canSkip: Bool
    let canCancelRepair: Bool
    let isInterrupted: Bool
    private let lookupIssue: OnboardingIssueFfi?
    private let signerIssue: OnboardingIssueFfi?

    init(snapshot: OnboardingSnapshotFfi?) {
        let step = snapshot?.steps.first { $0.step == .profile }
        let actions = step?.actions ?? []
        let proposal = snapshot?.proposal.flatMap { $0.step == .profile ? $0 : nil }
        profile = proposal?.profile
        isInterrupted = proposal != nil && !actions.contains(.approveRepair) && !actions.contains(.cancelRepair)
        canEdit = !isInterrupted && (actions.contains(.editProfile) || actions.contains(.approveRepair))
        canRetry = actions.contains(.retry)
        canReconnectSigner = actions.contains(.reconnectSigner)
        canSkip = !isInterrupted && actions.contains(.continueWithout)
        canCancelRepair = actions.contains(.cancelRepair)
        lookupIssue = step?.findings.lazy.map(\.issue).first { [.timedOut, .unreachable, .malformed].contains($0) }
        signerIssue = step?.findings.lazy.map(\.issue).first { $0 == .signerUnavailable || $0 == .signerRejected }
    }

    var primaryAction: Action? {
        if canEdit { return .save }
        if canRetry { return .retry }
        return canReconnectSigner ? .reconnectSigner : nil
    }

    /// Whether the screen has no button to offer: no Save, Try Again, Reconnect Signer, Not Now, or Discard.
    var offersNoAction: Bool { primaryAction == nil && !canReconnectSigner && !canSkip && !canCancelRepair }

    var titleKey: String {
        if isInterrupted { return "Your Profile Update Didn’t Finish" }
        if profile != nil { return "Review Your Profile" }
        return canEdit ? "Add Your Profile" : "Couldn’t Load Your Profile"
    }

    /// The heading over the editable form, which tells adding a profile from reviewing one; nil
    /// when there is no form, where the screen stands under the step's own heading.
    var headingKey: String? {
        guard canEdit else { return nil }
        return profile != nil ? "Review Your Profile" : "Add Your Profile"
    }

    var retryProgressKey: String {
        isInterrupted ? "Finishing Profile Update…" : "Checking Your Profile…"
    }

    var resultKey: String {
        if !isInterrupted, let signerIssue, let reason = AccountSetupGuide.issueKey(signerIssue) { return reason }
        return profileResultKey
    }

    /// A failed command can leave old findings in the snapshot. Keep the publication
    /// state and explicitly historical timeout, never another current-sounding failure.
    var actionErrorContextKey: String? {
        if isInterrupted || profile != nil { return profileResultKey }
        return lookupIssue == .timedOut ? "The earlier profile check timed out." : nil
    }

    var reconnectKey: String? {
        guard canReconnectSigner else { return nil }
        if primaryAction == .retry { return "Reconnect your signer or try again." }
        return isInterrupted
            ? "Reconnect your signer to finish publishing your changes." : "Reconnect your signer to continue."
    }

    var profileResultKey: String {
        if isInterrupted { return titleKey }
        if profile != nil { return "These changes haven’t been shared yet." }
        switch lookupIssue {
        case .timedOut: return "The service we checked took too long to respond."
        case .unreachable: return "We couldn’t connect to the service that provides your profile."
        case .malformed: return "We found profile information, but couldn’t read it."
        default: return "We couldn’t get your profile details."
        }
    }

    /// The lines under the title, in order.
    var messageKeys: [String] {
        if isInterrupted {
            var keys: [String] = []
            if let signerIssue, let reason = AccountSetupGuide.issueKey(signerIssue) { keys.append(reason) }
            if let reconnectKey {
                keys.append(reconnectKey)
            } else if canRetry {
                keys.append(
                    signerIssue == nil
                        ? "We couldn’t finish sharing your changes. Try again to complete the update."
                        : "Try again to continue.")
            }
            return keys
        }
        if canEdit {
            guard profile != nil else { return [AccountSetupGuide.descriptionKey(.profile)] }
            return [
                "These changes haven’t been shared yet. Check the details below, then save to update your public profile."
            ]
        }
        var keys = [resultKey]
        if let reconnectKey { keys.append(reconnectKey) }
        if canRetry && !canReconnectSigner && profile == nil {
            keys.append(
                canSkip ? "Try again, or continue signing in without changing your profile." : "Try again to continue.")
        } else if canSkip {
            keys.append("You can continue signing in without changing your profile.")
        }
        return keys
    }

    /// The metadata Save publishes, or nil when the form holds nothing to publish. The single Name
    /// field is authoritative for both Nostr spellings whenever it is filled, as on iOS; fields the
    /// form does not show are carried over from the proposal it was pre-filled from.
    static func metadata(
        displayName: String,
        about: String,
        pictureURL: String?,
        existing: UserProfileMetadataFfi?
    ) -> UserProfileMetadataFfi? {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let about = about.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty || !about.isEmpty || pictureURL != nil else { return nil }
        return UserProfileMetadataFfi(
            name: name.isEmpty ? existing?.name : name,
            displayName: name.isEmpty ? existing?.displayName : name,
            about: about.isEmpty ? nil : about,
            picture: pictureURL ?? existing?.picture,
            banner: existing?.banner,
            nip05: existing?.nip05,
            lud16: existing?.lud16
        )
    }
}

/// What a relay step's review screen offers for one snapshot — the relays step or the message
/// inbox step. Ported from `whitenoise-ios`'s `AccountSetupRelayStepPresentation`, keeping its
/// choice of primary and secondary actions; MDK's typed relay-repair preview and "Suggest a Fix"
/// are not offered here yet.
struct AccountSetupRelayPlan: Equatable {
    enum Action: Hashable {
        case approve, useDefaults, retry, reconnectSigner, discard, edit, discovery, searchDefaults
    }

    /// One address in a list the screen shows, with the uses the relays step gives it.
    struct Entry: Equatable, Identifiable {
        let address: String
        let reads: Bool
        let writes: Bool
        var id: String { address }

        /// A catalog key, or nil on the inbox step, where relays have no roles.
        var roleKey: String? {
            switch (reads, writes) {
            case (true, true): "Read and write"
            case (false, true): "Write only"
            case (true, false): "Read only"
            case (false, false): nil
            }
        }
    }

    let step: OnboardingStepFfi
    let actions: [OnboardingActionFfi]
    let proposal: OnboardingRepairProposalFfi?
    let findings: [OnboardingFindingFfi]
    private let reviewedSnapshot: OnboardingSnapshotFfi?
    private let status: OnboardingStatusFfi?
    private(set) var error: String?
    private var retryFailed = false

    init(model: OnboardingCoordinator, step: OnboardingStepFfi) {
        self.init(snapshot: model.settledSnapshot, step: step)
        let retryError = model.retryError(for: step)
        error = retryError ?? model.error
        retryFailed = retryError != nil
    }

    init(snapshot: OnboardingSnapshotFfi?, step: OnboardingStepFfi) {
        reviewedSnapshot = snapshot
        self.step = step
        let state = snapshot?.steps.first { $0.step == step }
        actions = state?.actions ?? []
        findings = state?.findings ?? []
        status = state?.status
        proposal = snapshot?.proposal.flatMap { $0.step == step ? $0 : nil }
    }

    /// Save Anyway covers only the checkpoint behind the alert. A subscription can
    /// replace it while the alert is open or before the button's task runs.
    func approveIfCurrent(using model: OnboardingCoordinator, confirmed: Bool) async {
        guard primaryAction == .approve, let reviewedSnapshot, reviewedSnapshot == model.snapshot,
            !reviewedSnapshot.cancellationPending, !model.recoveryRequired, !model.isBusy
        else { return }
        await model.approveRepair(acceptingInconclusiveCheck: confirmed)
    }

    var isInbox: Bool { step == .inboxRelays }

    /// A proposal MarmotKit neither lets the user approve nor withdraw: its publication started
    /// and has to be finished with a retry.
    var isInterrupted: Bool { proposal != nil && !allows(.approveRepair) && !allows(.cancelRepair) }

    var canEdit: Bool {
        guard !isInterrupted else { return false }
        return proposal == nil ? allows(.editRelays) : allows(.cancelRepair)
    }

    var canDiscover: Bool { !isInterrupted && allows(.editDiscoveryRelays) }

    /// Searching the default relays for existing settings, offered when defaults are not.
    var canSearchDefaults: Bool { proposal == nil && canDiscover && !allows(.useRecommendedRelays) }

    var primaryAction: Action? {
        if isInterrupted {
            if allows(.retry) { return .retry }
            return allows(.reconnectSigner) ? .reconnectSigner : nil
        }
        if proposal != nil, allows(.approveRepair) { return .approve }
        if allows(.useRecommendedRelays) { return .useDefaults }
        if canSearchDefaults { return .searchDefaults }
        if allows(.retry) { return .retry }
        if allows(.reconnectSigner) { return .reconnectSigner }
        return canEdit ? .edit : nil
    }

    /// Whether the screen has no button to offer.
    var offersNoAction: Bool { primaryAction == nil && secondaryActions.isEmpty }

    var secondaryActions: [Action] {
        let primary = primaryAction
        var result: [Action] = []
        // Searching only the defaults narrows the lookup, so a broader retry stays on offer.
        if primary == .searchDefaults, allows(.retry) { result.append(.retry) }
        if allows(.reconnectSigner), primary != .reconnectSigner { result.append(.reconnectSigner) }
        if canEdit, primary != .edit { result.append(.edit) }
        if canDiscover, primary != .discovery { result.append(.discovery) }
        if proposal != nil, allows(.cancelRepair) { result.append(.discard) }
        return result
    }

    func titleKey(_ action: Action, isPrimary: Bool) -> String {
        switch action {
        case .approve:
            if proposal?.inconclusive == true {
                isInbox ? "Use These Relays…" : "Save Relay Changes…"
            } else {
                isInbox ? "Use These Relays" : "Save Relay Changes"
            }
        case .useDefaults: "Use Default Relays"
        case .retry: "Try Again"
        case .reconnectSigner: "Reconnect Signer"
        case .discard: "Discard Changes"
        case .edit:
            isInbox ? (proposal == nil && !isPrimary ? "Choose Inbox Relays" : "Edit Inbox Relays") : "Edit Relays"
        case .discovery: "Find My Relays"
        case .searchDefaults: "Search Default Relays"
        }
    }

    func progressKey(_ action: Action) -> String {
        switch action {
        case .approve, .useDefaults: "Saving…"
        case .discard: "Discarding Changes…"
        case .searchDefaults: "Searching…"
        case .retry:
            if isInterrupted {
                "Finishing Relay Update…"
            } else {
                isInbox ? "Checking Your Inbox Relays…" : "Checking Your Relays…"
            }
        case .edit, .discovery, .reconnectSigner: "Loading…"
        }
    }

    /// An incomplete lookup is not evidence that a list is missing or needs to be changed.
    private var checkFailed: Bool {
        proposal == nil && (status == .retryableFailure || status == .waitingForSigner)
    }

    private var hasSingleProblem: Bool {
        findings.lazy.filter { AccountSetupGuide.issueKey($0.issue) != nil }.prefix(2).count == 1
    }

    private var hasPublicationFailure: Bool {
        findings.contains { $0.issue == .publicationFailed }
    }

    private var offersRetry: Bool {
        primaryAction == .retry || secondaryActions.contains(.retry)
    }

    private var signerHintKey: String? {
        guard !retryFailed, !isInterrupted, status == .waitingForSigner || signerReasonKey != nil else { return nil }
        if allows(.reconnectSigner) {
            return offersRetry ? "Reconnect your signer or try again." : "Reconnect your signer to continue."
        }
        return offersRetry ? "Try again to continue." : nil
    }

    /// A single fault explains the failure directly. Signer recovery takes precedence.
    private var needsCheckRetryHint: Bool {
        !retryFailed && checkFailed && offersRetry && !hasSingleProblem && signerHintKey == nil
    }

    var checkHintKey: String? {
        guard needsCheckRetryHint else { return signerHintKey }
        if findings.contains(where: { $0.issue == .rateLimited }) {
            return AccountSetupGuide.issueKey(.rateLimited)
        }
        return "Try again to continue."
    }

    /// Leave a result with no details in the heading. The shared no-action notice owns recovery
    /// when there is nothing to press, even for a publication that was interrupted.
    var showsFailureNotice: Bool {
        guard !offersNoAction else { return false }
        return isInterrupted
            || (checkFailed && (hasSingleProblem || signerReasonKey != nil || checkHintKey != nil || retryFailed))
    }

    /// The coordinator's general error may come from the checklist or observation. Only a
    /// failed retry identifies this step and supersedes its previous recovery instructions.
    var errorTitleKey: String {
        retryFailed ? "Couldn’t Finish Relay Setup" : "Couldn’t Continue Setup"
    }

    /// A save keeps the proposal or known result in view. A failed lookup can also offer
    /// defaults; its failure is no longer the title once that save starts.
    func headingKey(isBusy: Bool, active: Action?) -> String? {
        guard !offersNoAction || isInterrupted else { return nil }
        if showsFailureNotice, error == nil || retryFailed || isInterrupted { return nil }
        switch active {
        case .approve, .useDefaults: return checkFailed ? nil : statusTitleKey
        case .discard, .edit: return proposal == nil ? nil : statusTitleKey
        case nil: return isBusy ? nil : statusTitleKey
        default: return nil
        }
    }

    var statusTitleKey: String {
        if isInterrupted {
            return retryFailed ? "Couldn’t Finish Publishing" : "Your Relay Update Didn’t Finish"
        }
        if proposal != nil { return "Review Your Relay Changes" }
        // A finding can report unfinished publishing even without a retained proposal.
        if hasPublicationFailure { return "Your Relay Update Didn’t Finish" }
        if checkFailed { return isInbox ? "Couldn’t Check Your Inbox Relays" : "Couldn’t Check Your Relays" }
        if primaryAction == .useDefaults {
            return isInbox ? "No Usable Inbox Relays Found" : "No Usable Relay List Found"
        }
        return isInbox ? "Your Inbox Relays Need Attention" : "Your Relays Need Attention"
    }

    private static let signerIssues: [OnboardingIssueFfi] = [.signerUnavailable, .signerRejected]

    var signerReasonKey: String? {
        guard !retryFailed, let finding = findings.first(where: { Self.signerIssues.contains($0.issue) }) else {
            return nil
        }
        return AccountSetupGuide.issueKey(finding.issue)
    }

    /// Only describe choices available on this step. A proposal replaces a list, while
    /// Use Default Relays adds to it. A search never publishes either one.
    var messageKeys: [String] {
        if isInterrupted {
            // The title and proposal still identify the unfinished update. The latest
            // error replaces the checkpoint's signer reason and recovery instructions.
            guard !retryFailed else { return [] }
            var keys: [String] = []
            // An explicit publication failure appears with its findings, including any signer response.
            if !hasPublicationFailure, let signerReasonKey { keys.append(signerReasonKey) }
            if primaryAction == .reconnectSigner {
                keys.append("Reconnect your signer to finish publishing your changes.")
            } else if primaryAction == .retry {
                if !hasPublicationFailure {
                    keys.append("Your relay changes haven’t finished publishing. Try again to complete the update.")
                } else if !hasSingleProblem {
                    keys.append("Try again to continue.")
                }
            }
            return keys
        }
        var keys: [String] = []
        if proposal != nil, let signerReasonKey { keys.append(signerReasonKey) }
        if !showsFailureNotice || error != nil, let checkHintKey { keys.append(checkHintKey) }
        return keys + contextKeys
    }

    /// These explanations still apply while the pressed action works. Earlier failures and
    /// instructions to retry or reconnect do not.
    var contextKeys: [String] {
        guard !isInterrupted else { return [] }
        var keys: [String] = []
        if isInbox, proposal != nil || primaryAction == .useDefaults {
            keys.append("Inbox relays receive invitations to new chats and groups.")
        }
        if let publicationKey { keys.append(publicationKey) }
        // Make room for the error on the defaults screen. Keep what using the list publishes.
        if error != nil, proposal == nil, primaryAction == .useDefaults { return keys }
        if canSearchDefaults {
            keys.append(
                "Search Default Relays looks for your settings on White Noise’s default relays. Find My Relays checks an address you enter. Neither search publishes changes."
            )
        } else if canDiscover {
            keys.append("Find My Relays checks an address you enter for your settings without publishing changes.")
        }
        return keys
    }

    struct Issues {
        struct Group: Identifiable {
            let endpoint: String?
            var reasons: [String]
            var id: String? { endpoint }
        }

        let groups: [Group]
        /// Keep the publication result visible on the step when details open in a sheet.
        var publicationStatusKey: String?
        var count: Int { groups.reduce(0) { $0 + $1.reasons.count } }
    }

    /// Keep the order in which addresses first appeared. A relay may have several problems,
    /// and a successful inspection counts as none. A proposal under review has its own notice,
    /// but an interrupted one can have a confirmed publication failure.
    var issueLists: (details: Issues, cause: Issues) {
        let empty = Issues(groups: [])
        guard proposal == nil || offersNoAction || (isInterrupted && hasPublicationFailure) else {
            return (empty, empty)
        }
        // Keep the signer response beside its recovery action, including any address.
        // Count only the remaining faults in the warning above the search choices.
        let explainFailure = !offersNoAction && (isInterrupted || (checkFailed && !retryFailed))
        var cause = empty
        var indices: [String?: Int] = [:]
        var groups: [Issues.Group] = []
        var publicationStatusKey: String?
        // Give the timing advice once, outside the issue list when the notice can show it.
        let inlineRateLimitTiming = !retryFailed && offersRetry && !needsCheckRetryHint
        for finding in listedFindings {
            guard let key = reasonKey(finding.issue, inlineRateLimitTiming: inlineRateLimitTiming) else { continue }
            if finding.issue == .publicationFailed { publicationStatusKey = key }
            if explainFailure, cause.groups.isEmpty, Self.signerIssues.contains(finding.issue) {
                cause = Issues(groups: [.init(endpoint: finding.endpoint, reasons: [key])])
                continue
            }
            if let index = indices[finding.endpoint] {
                groups[index].reasons.append(key)
            } else {
                indices[finding.endpoint] = groups.count
                groups.append(.init(endpoint: finding.endpoint, reasons: [key]))
            }
        }
        let details = Issues(groups: groups, publicationStatusKey: publicationStatusKey)
        if explainFailure, cause.groups.isEmpty, details.count == 1 { return (empty, details) }
        return (details, cause)
    }

    /// A thrown retry leaves the last checkpoint in place. Keep its facts and addresses, but
    /// let the latest error replace the previous signer response and retry instructions.
    private func reasonKey(_ issue: OnboardingIssueFfi, inlineRateLimitTiming: Bool) -> String? {
        if retryFailed, Self.signerIssues.contains(issue) { return nil }
        if issue == .futureDated, offersNoAction { return "The published settings have a future date." }
        if issue == .rateLimited, !inlineRateLimitTiming { return "A relay is limiting requests." }
        // Retrying an interrupted publication finishes the update instead of checking for a new proposal.
        if issue == .recordChanged, retryFailed || isInterrupted || !offersRetry {
            return "The published settings changed."
        }
        if issue == .publicationFailed {
            return "Your relay changes haven’t finished publishing. Your progress is saved."
        }
        return AccountSetupGuide.issueKey(issue)
    }

    /// The defaults heading already explains a missing list. Keep any other findings.
    var listedFindings: [OnboardingFindingFfi] {
        guard !checkFailed, primaryAction == .useDefaults else { return findings }
        return findings.filter { $0.issue != .missing || $0.endpoint != nil }
    }

    /// The use every listed address shares, as a catalog key, or nil when they differ or have
    /// none. A proposal can then show the shared role without repeating it for every address.
    static func sharedRoleKey(_ entries: [Entry]) -> String? {
        guard let first = entries.first?.roleKey,
            entries.allSatisfy({ $0.roleKey == first })
        else { return nil }
        return first
    }

    var publicationKey: String? {
        switch primaryAction {
        case .useDefaults:
            isInbox
                ? "Use Default Relays adds missing addresses to your public inbox relay list and keeps those already on it."
                : "Use Default Relays adds the relays below to your public relay list and keeps any relays already on it."
        case .approve:
            isInbox
                ? "Use These Relays replaces your published inbox relay list. Relays you leave out will be removed."
                : "Saving publishes this as your public relay list. It replaces the previous list, removing any entries not included here."
        default: nil
        }
    }

    /// The addresses the screen lists under a heading: the proposal under review, the relays a
    /// search would look on, or the defaults Use Default Relays would add.
    func addressList(defaultRelays: [String], searchRelays: [String]) -> (headerKey: String, entries: [Entry])? {
        if let proposal {
            return (isInbox ? "Proposed Inbox Relays" : "Proposed Relays", Self.entries(proposal, isInbox: isInbox))
        }
        if canSearchDefaults {
            return ("Relays to Search", searchRelays.map { Entry(address: $0, reads: false, writes: false) })
        }
        if allows(.useRecommendedRelays) {
            return (
                "Default Relays",
                defaultRelays.map { Entry(address: $0, reads: !isInbox, writes: !isInbox) }
            )
        }
        return nil
    }

    static func entries(_ proposal: OnboardingRepairProposalFfi, isInbox: Bool) -> [Entry] {
        var order: [String] = []
        for address in proposal.readRelays + proposal.writeRelays where !order.contains(address) {
            order.append(address)
        }
        return order.map { address in
            Entry(
                address: address,
                reads: !isInbox && proposal.readRelays.contains(address),
                writes: !isInbox && proposal.writeRelays.contains(address)
            )
        }
    }

    private func allows(_ action: OnboardingActionFfi) -> Bool { actions.contains(action) }
}

/// The relay list being edited on a relay step's review screen, before it is proposed.
///
/// MDK caps an explicit selection at 16 unique addresses across both roles, and the relays step
/// needs at least one write relay so the profile can publish; the inbox step has no roles.
struct AccountSetupRelayDraft: Equatable {
    struct Entry: Equatable, Identifiable {
        let id: UUID
        var address: String
        var reads: Bool
        var writes: Bool

        init(id: UUID = UUID(), address: String = "", reads: Bool = true, writes: Bool = true) {
            self.id = id
            self.address = address
            self.reads = reads
            self.writes = writes
        }

        var isValidAddress: Bool {
            RelayURLValidator.classify(normalizedAddress).isAcceptable
        }

        var normalizedAddress: String {
            address.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    enum Problem: Error, Equatable {
        case empty, invalidAddress, missingUse, noWriteRelay, tooMany

        /// A catalog key.
        var messageKey: String {
            switch self {
            case .empty: "Add a relay before continuing."
            case .invalidAddress: "Enter a valid relay URL, like wss://relay.example.com."
            case .missingUse: "Choose Read, Write, or both."
            case .noWriteRelay: "Choose at least one write relay so your profile can publish information."
            case .tooMany: "The relay list is too large."
            }
        }
    }

    static let selectionLimit = 16

    var entries: [Entry]

    init(entries: [Entry] = []) {
        self.entries = entries
    }

    /// The draft a proposal under review becomes when the user chooses to edit it instead.
    init(proposal: OnboardingRepairProposalFfi?, step: OnboardingStepFfi) {
        guard let proposal else {
            entries = []
            return
        }
        let isInbox = step == .inboxRelays
        entries = AccountSetupRelayPlan.entries(proposal, isInbox: isInbox).map {
            Entry(address: $0.address, reads: isInbox || $0.reads, writes: isInbox || $0.writes)
        }
    }

    /// Whether this draft holds the same list as `other`: the rows with an address, in order, with
    /// their Read and Write choices. Blank rows and row identities don't count, so a row added and
    /// left empty is not an edit, while a partly typed address is.
    func hasSameRelays(as other: AccountSetupRelayDraft) -> Bool {
        let mine = entries.filter { !$0.normalizedAddress.isEmpty }
        let theirs = other.entries.filter { !$0.normalizedAddress.isEmpty }
        return mine.count == theirs.count
            && zip(mine, theirs).allSatisfy {
                $0.normalizedAddress == $1.normalizedAddress && $0.reads == $1.reads && $0.writes == $1.writes
            }
    }

    /// The read and write lists to propose, or the first problem that stops them.
    func selection(for step: OnboardingStepFfi) -> Result<(reads: [String], writes: [String]), Problem> {
        let filled = entries.filter { !$0.normalizedAddress.isEmpty }
        guard !filled.isEmpty else { return .failure(.empty) }
        guard filled.allSatisfy(\.isValidAddress) else { return .failure(.invalidAddress) }
        var reads: [String] = []
        var writes: [String] = []
        for entry in filled {
            let address = entry.normalizedAddress
            if step == .inboxRelays {
                if !reads.contains(address) { reads.append(address) }
                continue
            }
            guard entry.reads || entry.writes else { return .failure(.missingUse) }
            if entry.reads, !reads.contains(address) { reads.append(address) }
            if entry.writes, !writes.contains(address) { writes.append(address) }
        }
        guard Set(reads + writes).count <= Self.selectionLimit else { return .failure(.tooMany) }
        if step != .inboxRelays, writes.isEmpty { return .failure(.noWriteRelay) }
        return .success((reads, writes))
    }
}
