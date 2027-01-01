import Foundation
import MarmotKit

/// What the guided account-setup pane shows for one onboarding snapshot: every step as a named row
/// with its state, which step (if any) the user has to review, and the header copy.
///
/// Derived, never stored. The snapshot is the authority (see `OnboardingCoordinator`), so this is
/// rebuilt from it on every render and cannot drift from what MarmotKit says. The shape follows
/// `whitenoise-ios`'s `AccountSetupPresentation` — same step titles, same header copy, same
/// three-way split of the "needs attention" statuses, same vertical checklist with one reviewable
/// row that opens that step's own screen.
struct AccountSetupGuide: Equatable {
    enum Phase: Equatable {
        /// The saved checkpoint is unreadable; the only way forward is recovery.
        case recovery
        /// A cancellation was requested and MarmotKit is still finishing it.
        case cancelling
        /// Every check passed or was skipped. The user opens their chats.
        case ready
        /// The focused step needs the user before onboarding can continue.
        case attention(OnboardingStepStateFfi)
        /// MarmotKit is working through the checks; nothing to do but wait.
        case working(OnboardingStepStateFfi?)
        /// Loading or running the checks failed without a step to review.
        case stopped
    }

    /// One row's state, as iOS's `AccountSetupPresentation.CheckState` names it. The three
    /// "needs attention" cases are the same MarmotKit statuses split by what the user is asked
    /// for: an acknowledgment, an optional review, or a fix that cannot be skipped.
    enum CheckState: Equatable {
        case pending, checking, passed, skipped
        case optionalReview, requiredFix, acknowledgment

        /// A catalog key.
        var subtitleKey: String {
            switch self {
            case .pending: "Waiting"
            case .checking: "Checking…"
            case .passed: "Done"
            case .skipped: "Skipped"
            case .optionalReview: "Review or skip"
            case .requiredFix: "Fix to continue"
            case .acknowledgment: "Review to continue"
            }
        }

        var symbol: String {
            switch self {
            case .pending, .checking: "circle"
            case .passed: "checkmark.circle.fill"
            case .skipped: "minus.circle"
            // Skippable, so nothing about it reads as a fault: the warning triangle is kept for
            // the one consent the user has to give, and the red cross for a fix.
            case .optionalReview: "arrow.forward.circle.fill"
            case .acknowledgment: "exclamationmark.triangle.fill"
            case .requiredFix: "xmark.circle.fill"
            }
        }

        var needsAttention: Bool {
            switch self {
            case .optionalReview, .requiredFix, .acknowledgment: true
            case .pending, .checking, .passed, .skipped: false
            }
        }
    }

    let steps: [OnboardingStepStateFfi]
    let phase: Phase

    /// `acknowledgesSingleDeviceAutomatically` is a device-group build, where the coordinator
    /// acknowledges "Chats on this device" itself and setup ends by offering a link instead. The step
    /// then has no row, and while it waits for that acknowledgement setup reads as working, not as
    /// needing the user. A failed check still shows: its Try Again is the user's.
    init(
        snapshot: OnboardingSnapshotFfi?, recoveryRequired: Bool, acknowledgesSingleDeviceAutomatically: Bool = false,
        isClosingSignIn: Bool = false, hasFailure: Bool = false
    ) {
        let allSteps = snapshot?.steps ?? []
        steps =
            acknowledgesSingleDeviceAutomatically
            ? allSteps.filter { $0.step != .singleDevice || Self.needsSingleDeviceRetry($0) }
            : allSteps
        if isClosingSignIn {
            phase = .cancelling
        } else if hasFailure && snapshot?.cancellationPending == true {
            // If observation failed, offer a fresh read. Recovery and cancellation are unavailable.
            phase = .stopped
        } else if recoveryRequired {
            phase = .recovery
        } else if snapshot?.cancellationPending == true {
            phase = .cancelling
        } else if snapshot?.ready == true {
            phase = .ready
        } else if let open = allSteps.first(where: { !Self.isComplete($0.status) }) {
            let handledAutomatically =
                acknowledgesSingleDeviceAutomatically && open.step == .singleDevice
                && !Self.needsSingleDeviceRetry(open)
            if Self.checkState(open).needsAttention && !handledAutomatically {
                phase = .attention(open)
            } else {
                phase = hasFailure ? .stopped : .working(open)
            }
        } else {
            phase = hasFailure ? .stopped : .working(nil)
        }
    }

    /// The footer carries progress only when no visible row can show it.
    var checkingStep: OnboardingStepFfi? {
        switch phase {
        case .working, .attention: steps.first { $0.status == .checking }?.step
        case .cancelling, .stopped, .recovery, .ready: nil
        }
    }

    /// Keep completed results when checks stop. An unfinished row then has only an empty circle.
    func rowState(_ step: OnboardingStepStateFfi) -> CheckState? {
        if !Self.isComplete(step.status), phase == .cancelling || phase == .stopped { return nil }
        if step.status == .checking, step.step != checkingStep { return nil }
        return Self.checkState(step)
    }

    /// The one step whose row opens its review screen, and which Review and Continue opens: the
    /// first unfinished step, when it needs the user. Later steps cannot be reviewed out of order.
    var reviewStep: OnboardingStepFfi? {
        guard case .attention(let step) = phase else { return nil }
        return step.step
    }

    /// The single-device check failed with nothing to acknowledge: only the user's Try Again moves on.
    static func needsSingleDeviceRetry(_ step: OnboardingStepStateFfi) -> Bool {
        step.step == .singleDevice && !step.actions.contains(.continueAnyway) && step.actions.contains(.retry)
    }

    static func checkState(_ step: OnboardingStepStateFfi) -> CheckState {
        switch step.status {
        case .pending: return .pending
        case .checking: return .checking
        case .passed: return .passed
        case .skipped: return .skipped
        case .needsInput, .retryableFailure, .waitingForSigner:
            if step.step == .singleDevice, step.actions.contains(.continueAnyway) {
                return .acknowledgment
            }
            // Only describe skipping when the snapshot offers an action the pane supports.
            if step.step == .profile || step.step == .follows, step.actions.contains(.continueWithout) {
                return .optionalReview
            }
            return .requiredFix
        }
    }

    static func isComplete(_ status: OnboardingStatusFfi) -> Bool {
        status == .passed || status == .skipped
    }

    // MARK: - Copy (catalog keys)

    var titleKey: String {
        switch phase {
        case .recovery: "Sign-In Setup Needs Recovery"
        case .attention: "A Little More to Do"
        case .cancelling: "Closing Sign-In…"
        case .ready: "You’re Ready to Chat"
        case .working: "Getting Ready to Chat"
        case .stopped: steps.isEmpty ? "Couldn’t Load Setup" : "Couldn’t Continue Setup"
        }
    }

    var subtitleKey: String? {
        switch phase {
        case .recovery: "This profile’s saved sign-in setup needs recovery."
        case .cancelling: "Your saved identity and completed changes will be kept."
        case .ready: "Open Chats to start messaging."
        case .stopped: nil
        case .attention: "Review the item below to continue."
        case .working: "We’re checking your profile and connection."
        }
    }

    /// Whether the header draws `subtitleKey` under the title. Not once setup is ready: the title
    /// and the Open Chats button under it already say all there is to say.
    var showsSubtitle: Bool {
        phase != .ready
    }

    /// The step's checklist row label, in sentence case like every row label.
    static func titleKey(_ step: OnboardingStepFfi) -> String {
        switch step {
        case .profile: "Your profile"
        case .follows: "People you follow"
        case .relays: "Your relays"
        case .inboxRelays: "Message inbox"
        case .singleDevice: "Chats on this Mac"
        case .keyPackage: "Secure messaging"
        }
    }

    /// The same name as the heading of the step's own screen, in title case like every heading.
    static func headingKey(_ step: OnboardingStepFfi) -> String {
        switch step {
        case .profile: "Your Profile"
        case .follows: "People You Follow"
        case .relays: "Your Relays"
        case .inboxRelays: "Message Inbox"
        case .singleDevice: "Chats on This Mac"
        case .keyPackage: "Secure Messaging"
        }
    }

    /// What the step is for, shown on its review screen.
    static func descriptionKey(_ step: OnboardingStepFfi) -> String {
        switch step {
        case .profile:
            "A name and photo help people recognize you. You can add them now or later in Settings."
        case .follows: "You can continue without changing the people you follow."
        case .relays:
            "Read relays find public information. Write relays publish your public information. A relay can do both."
        case .inboxRelays: "Inbox relays receive invitations to new chats and groups."
        // MDK 0.15's suggested copy: say what signing in alone restores, not that multi-device use
        // is unsupported.
        case .singleDevice:
            "Signing in alone does not restore your existing chats or messages. If you use another device, keep its app and data until you’ve checked your chats here."
        case .keyPackage: "Secure messaging must be ready before you can open Chats."
        }
    }

    /// The single-device step's consent button: plain Continue when nothing else was found.
    static func deviceActionKey(_ discovery: OnboardingDeviceDiscoveryFfi?) -> String {
        discovery == .noneFound ? "Continue" : "Continue Anyway"
    }

    static func deviceNoticeKey(_ discovery: OnboardingDeviceDiscoveryFfi) -> String {
        switch discovery {
        case .otherInstallationPossible:
            "Other sign-in records were found. They may belong to another installation or an earlier one."
        case .noneFound:
            "No other installation was found on the sources we checked. This does not guarantee that the profile is unused elsewhere."
        case .unknown:
            "Other sign-ins could not be checked."
        }
    }

    /// The line a finding prints under its step, or `nil` for one that is not a fault.
    static func issueKey(_ issue: OnboardingIssueFfi) -> String? {
        switch issue {
        case .missing: "No published settings were found."
        case .malformed: "The published settings could not be read."
        case .futureDated: "The published settings have a future date. Check the date and time on this Mac."
        case .invalidRelay: "A relay address is invalid."
        case .retiredRelay: "A relay is no longer supported."
        case .unsafeRelay: "A relay address is not safe to connect to."
        case .unreachable: "A relay could not be reached."
        case .timedOut: "A relay did not respond in time. Your existing settings have not been replaced."
        case .authenticationRequired: "A relay requires authentication."
        case .paymentRequired: "A relay requires payment."
        case .accessRestricted: "A relay restricted access."
        case .rateLimited: "A relay is limiting requests. Try again in a moment."
        case .noUsableRoute: "No usable relay route was found."
        case .publicationFailed: "Publishing did not finish. Retry to continue from the saved progress."
        case .signerUnavailable: "Your signer is unavailable."
        case .signerRejected: "Your signer declined the request."
        case .recordChanged: "The published settings changed. Check again before approving a repair."
        case .interrupted: "This check was interrupted. Your progress is saved."
        case .tooManyRelays: "The relay list is too large."
        case .multiDeviceUnsupported: "Conversations do not sync across devices yet."
        case .otherInstallationPossible: "Another installation may exist."
        case .discoveryIncomplete: "Some discovery sources could not be checked."
        // MDK records only that the relay answered, not that it accepts writes: nothing to report.
        case .inspectionCompleted: nil
        }
    }
}
