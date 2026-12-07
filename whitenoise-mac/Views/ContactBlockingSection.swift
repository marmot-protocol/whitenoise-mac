import SwiftUI

/// Block-list controls for a surface that is already about one resolved account.
/// The subscription belongs to `AccountScope`; this view only presents its live state.
struct ContactBlockingSection: View {
    let model: BlockedUsersViewModel?
    let accountID: String
    /// Adds Block and Report when this build can reach the White Noise team.
    var reporter: ModerationReporter? = nil
    /// Draws the control as a chat info row, matching the inspector's Leave row beneath it, instead
    /// of a default form button. The confirmation and actions are the same either way.
    var drawsAsDetailsRow = false
    /// Draws only the rows, for a caller that places Block User inside its own terminal
    /// destructive section; the explanation then sits under the row instead of in a footer.
    /// Implies `drawsAsDetailsRow`. Callers keep a blocked person's neutral Unblock in a section
    /// of its own, so this is meant for the not-yet-blocked state.
    var drawsWithoutSection = false
    /// Sends plain Block through `reporter` too (whenever there is one), which reports a block
    /// that did not take instead of failing silently. Used for a pending invite's inviter, the
    /// route the invite prompt's own Block button used to take.
    var blocksThroughReporter = false

    @State private var pendingIntent: Bool?

    var body: some View {
        Group {
            if drawsWithoutSection {
                // One row inside the caller's section, so the confirmation below is attached once
                // rather than to each of the error, Retry and Block rows.
                VStack(alignment: .leading, spacing: 6) {
                    ContactBlockingRows(
                        model: model,
                        accountID: accountID,
                        drawsAsDetailsRow: true,
                        showsCaption: true,
                        onRequest: { pendingIntent = $0 },
                        onRetry: retry
                    )
                }
            } else if model?.isBlocked(accountID: accountID) == true {
                // Already blocked: the blocked notice above says what blocking means, so the
                // explanation isn't repeated under Unblock.
                Section {
                    rows
                }
            } else {
                Section {
                    rows
                } footer: {
                    Text(ContactBlockingRows.explanation)
                }
            }
        }
        .contactBlockConfirmation(
            intent: $pendingIntent, model: model, accountID: accountID, reporter: reporter,
            blocksThroughReporter: blocksThroughReporter)
    }

    /// The rows inside this view's own section.
    private var rows: ContactBlockingRows {
        ContactBlockingRows(
            model: model,
            accountID: accountID,
            drawsAsDetailsRow: drawsAsDetailsRow,
            showsCaption: false,
            onRequest: { pendingIntent = $0 },
            onRetry: retry
        )
    }

    private func retry() {
        if let uncertainIntent = model?.uncertainIntent,
            uncertainIntent.accountID == accountID.lowercased()
        {
            // A retried Block for a pending invite's inviter asks again, so a Block and Report
            // whose block went uncertain is not finished as a bare block that never reports.
            if blocksThroughReporter, uncertainIntent.blocked {
                pendingIntent = true
                return
            }
            Task {
                await model?.setBlocked(uncertainIntent.blocked, accountID: uncertainIntent.accountID)
            }
        } else {
            model?.start()
        }
    }
}

extension View {
    /// The Block / Unblock question for one account: Block and Report when this build can reach the
    /// White Noise team, then Block User or Unblock User, and Cancel. `intent` is the pending
    /// answer — `true` to block, `false` to unblock, `nil` while nothing is asked. `blocksThroughReporter` sends a plain Block through the reporter as well (a pending invite's inviter). Shared by the
    /// block rows and a group member's menu, so both ask the same question.
    func contactBlockConfirmation(
        intent: Binding<Bool?>,
        model: BlockedUsersViewModel?,
        accountID: String,
        reporter: ModerationReporter?,
        blocksThroughReporter: Bool = false,
        onFailure: ((String) -> Void)? = nil
    ) -> some View {
        modifier(
            ContactBlockConfirmation(
                intent: intent, model: model, accountID: accountID, reporter: reporter,
                blocksThroughReporter: blocksThroughReporter, onFailure: onFailure))
    }
}

private struct ContactBlockConfirmation: ViewModifier {
    @Binding var intent: Bool?
    let model: BlockedUsersViewModel?
    let accountID: String
    let reporter: ModerationReporter?
    let blocksThroughReporter: Bool
    let onFailure: ((String) -> Void)?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            intent == true
                ? L10n.string("Block this user?")
                : L10n.string("Unblock this user?"),
            isPresented: Binding(
                get: { intent != nil },
                set: { isPresented in
                    if !isPresented { intent = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            if intent == true, let reporter = availableReporter, let reportedAccountId {
                Button(L10n.string("Block and Report"), role: .destructive) {
                    reporter.startBlocking(accountIdHex: reportedAccountId, reporting: true)
                }
            }
            if let intent {
                Button(
                    intent ? L10n.string("Block User") : L10n.string("Unblock User"),
                    role: intent ? .destructive : nil
                ) {
                    if intent, blocksThroughReporter, let reporter, let reportedAccountId {
                        reporter.startBlocking(accountIdHex: reportedAccountId, reporting: false)
                    } else {
                        Task {
                            guard let model else { return }
                            await model.setBlocked(intent, accountID: accountID)
                            let pending = BlockedUserMutationIntent(accountID: accountID.lowercased(), blocked: intent)
                            if let onFailure, !Task.isCancelled,
                                model.uncertainIntent == pending || model.isBlocked(accountID: accountID) != intent
                            {
                                onFailure(model.error ?? L10n.string("Please try again."))
                            }
                        }
                    }
                }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            if intent == true {
                BlockUserConfirmationMessage(reportsToTeam: availableReporter != nil)
            }
        }
    }

    /// The reporter, when this build can reach the White Noise team about this contact's key.
    private var availableReporter: ModerationReporter? {
        guard let reporter, reporter.isAvailable, reportedAccountId != nil else { return nil }
        return reporter
    }

    /// Only a well-formed key can be reported, matching the message path.
    private var reportedAccountId: String? {
        MessageModerationEligibility.normalizedAccountId(accountID)
    }
}

/// The block control's rows: an error with Retry, progress while a change runs, then Block or
/// Unblock. The confirmation stays with `ContactBlockingSection`, which owns the pending intent.
private struct ContactBlockingRows: View {
    let model: BlockedUsersViewModel?
    let accountID: String
    let drawsAsDetailsRow: Bool
    /// Puts the explanation under Block User when no section footer carries it.
    let showsCaption: Bool
    let onRequest: (Bool) -> Void
    let onRetry: () -> Void

    static var explanation: String {
        L10n.string(
            "Blocking hides this person’s messages and prevents sending to them in direct chats. Existing history is retained."
        )
    }

    private var isBlocked: Bool {
        model?.isBlocked(accountID: accountID) == true
    }

    var body: some View {
        if let error = model?.error {
            SettingsErrorView(error: error)
            Button(L10n.string("Retry")) {
                onRetry()
            }
            .disabled(model?.mutatingUserIDs.isEmpty == false)
        }

        if let model, model.mutatingUserIDs.contains(accountID.lowercased()) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(
                    model.isBlocked(accountID: accountID)
                        ? L10n.string("Unblock User")
                        : L10n.string("Block User")
                )
                .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        } else if drawsAsDetailsRow, !isBlocked {
            DetailsDestructiveRow(
                title: L10n.string("Block User…"),
                systemImage: "hand.raised",
                caption: showsCaption ? Self.explanation : nil
            ) {
                onRequest(true)
            }
            .disabled(model?.canMutate(accountID: accountID) != true)
        } else if drawsAsDetailsRow {
            // Unblocking is not destructive: a neutral full-width row, like Archive.
            Button {
                onRequest(false)
            } label: {
                Label(L10n.string("Unblock User…"), systemImage: "person.crop.circle.badge.checkmark")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(model?.canMutate(accountID: accountID) != true)
        } else {
            Button(role: isBlocked ? nil : .destructive) {
                onRequest(!isBlocked)
            } label: {
                Label(
                    isBlocked ? L10n.string("Unblock User…") : L10n.string("Block User…"),
                    systemImage: isBlocked
                        ? "person.crop.circle.badge.checkmark"
                        : "hand.raised"
                )
            }
            .disabled(model?.canMutate(accountID: accountID) != true)
        }
    }
}

struct BlockedContactNotice: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(WNColor.backgroundContentDestructive)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string("You blocked this user"))
                    .font(.subheadline.weight(.semibold))
                Text(
                    L10n.string(
                        "Blocking hides this person’s messages and prevents sending to them in direct chats. Existing history is retained."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

struct BlockedConversationComposerNotice: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.backgroundContentDestructive)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string("You blocked this user"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(
                    L10n.string(
                        "Blocking hides this person’s messages and prevents sending to them in direct chats. Existing history is retained."
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(WNColor.backgroundPrimary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WNColor.borderTertiary, lineWidth: 1)
        }
        .accessibilityIdentifier("composer.blockedPeer")
    }
}

#Preview("Block control loading") {
    Form {
        ContactBlockingSection(model: nil, accountID: "peer")
    }
    .frame(width: 520, height: 260)
}

#Preview("Block row in a terminal section") {
    Form {
        Section {
            ContactBlockingSection(model: nil, accountID: "peer", drawsWithoutSection: true)
        }
    }
    .formStyle(.grouped)
    .frame(width: 320, height: 200)
}

#Preview("Blocked contact notice") {
    BlockedContactNotice()
        .frame(width: 520)
}

#Preview("Blocked conversation composer") {
    BlockedConversationComposerNotice()
        .padding()
        .frame(width: 620)
}
