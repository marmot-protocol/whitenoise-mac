import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Delete Profile's confirmation card as drawn (M-135): one typeable field across the card, and the
/// hint and error lines come and go with the model's state. Measured rather than inspected: the test host builds no accessibility tree.
///
/// `.serialized` and `@MainActor` because hosting switches `NSAppearance`-dependent drawing, which
/// off the main thread takes the test host down.
@Suite(.serialized) @MainActor
struct DeleteProfileViewTests {
    private let account = AccountItem.samples[0]

    private var challenge: String {
        AccountWipeConfirmation.challenge(for: account, fallback: L10n.string("WIPE"))
    }

    /// An empty field must not look filled in: its placeholder asks for the profile name in a
    /// sentence rather than showing the bare name, which read as already typed beside a button
    /// that stayed off.
    @Test func theEmptyFieldDoesNotShowTheNameToType() {
        let prompt = DeleteProfileConfirmationHint.prompt(challenge: challenge)
        #expect(prompt != challenge)
        #expect(prompt.contains(challenge))
    }

    /// The card holds one editable box: its prompt is a real placeholder on the field that takes
    /// typing, and the box spans the card's column rather than sitting in a trailing half.
    @Test func theCardHasOneTypeableBoxAcrossIt() throws {
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        let (host, window) = Self.hosted(card(model))
        defer { withExtendedLifetime(window) {} }

        let fields = Self.textFields(in: host).filter(\.isEditable)
        let field = try #require(fields.first)
        #expect(fields.count == 1)
        // The phrase to type is a label above the field, so the placeholder is a neutral one.
        #expect(field.placeholderString == L10n.string("Profile name"))
        // The box spans the form's column; a label-plus-field row leaves it in the trailing half.
        #expect(field.convert(field.bounds, to: nil).minX < host.bounds.width / 4)
    }

    /// An unnamed profile is asked for the fallback word, which is no profile name, so the
    /// field's placeholder must not ask for one; it stays neutral rather than showing the word.
    @Test func anUnnamedProfilesFieldDoesNotAskForAProfileName() throws {
        let hex = "93f7d85ef9279a03e21b7a0f0716db579d45bbab0a664707d0af6c2e2d25aa11"
        let unnamed = AccountItem(
            id: hex,
            accountRef: hex,
            displayName: AccountDisplayName.shortKey(accountIdHex: hex, npub: nil),
            accountIdHex: hex,
            npub: nil
        )
        let usesFallback = AccountWipeConfirmation.usesFallback(for: unnamed)
        #expect(usesFallback)
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        let (host, window) = Self.hosted(
            DeleteProfileConfirmationCard(
                model: model,
                account: unnamed,
                challenge: AccountWipeConfirmation.challenge(for: unnamed, fallback: L10n.string("WIPE")),
                usesFallbackChallenge: usesFallback,
                isAccountMutationInProgress: false,
                onClose: {}
            ))
        defer { withExtendedLifetime(window) {} }

        let fields = Self.textFields(in: host).filter(\.isEditable)
        let field = try #require(fields.first)
        #expect(field.placeholderString == L10n.string("Confirmation phrase"))
        #expect(field.placeholderString != L10n.string("Profile name"))
        #expect(field.placeholderString != L10n.string("WIPE"))
    }

    /// The view hosted in a borderless window, which the caller keeps alive while it reads the
    /// hosting view.
    private static func hosted(_ view: some View) -> (host: NSHostingView<AnyView>, window: NSWindow) {
        let host = NSHostingView(rootView: AnyView(view.environment(WorkspaceState.preview())))
        host.frame = NSRect(x: 0, y: 0, width: 380, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }

    private static func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(textFields(in:))
    }

    /// Stray spaces around the right name get a line saying why the button stays off; the exact
    /// name, or nothing typed yet, does not.
    @Test func onlyAPaddedNameDrawsTheWhitespaceHint() {
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        let empty = cardHeight(model)

        model.confirmation = challenge
        let exact = cardHeight(model)

        model.confirmation = " \(challenge) "
        let padded = cardHeight(model)

        #expect(exact == empty)
        #expect(padded > exact)
    }

    /// A refused deletion draws its reason under the field, and the next edit takes it away again.
    @Test func aFailedDeletionDrawsItsReasonUntilTheNextEdit() async {
        let model = DeleteProfileViewModel(removeAccount: { _ in "The relay refused." })
        model.confirmation = challenge
        let before = cardHeight(model)

        let removed = await model.delete(account: account, challenge: challenge, isAccountMutationInProgress: false)
        let failed = cardHeight(model)

        model.confirmation = String(challenge.dropLast())
        let edited = cardHeight(model)

        #expect(!removed)
        #expect(failed > before)
        #expect(edited == before)
    }

    private func card(_ model: DeleteProfileViewModel) -> DeleteProfileConfirmationCard {
        DeleteProfileConfirmationCard(
            model: model,
            account: account,
            challenge: challenge,
            usesFallbackChallenge: AccountWipeConfirmation.usesFallback(for: account),
            isAccountMutationInProgress: false,
            onClose: {}
        )
    }

    private func cardHeight(_ model: DeleteProfileViewModel) -> CGFloat {
        Self.fittingSize(card(model)).height
    }

    private static func fittingSize(_ view: some View) -> CGSize {
        let host = NSHostingView(rootView: view.environment(WorkspaceState.preview()))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }
}
