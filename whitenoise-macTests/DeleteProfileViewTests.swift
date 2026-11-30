import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The Delete Profile page's confirmation form as drawn: its hint and error rows come and go with
/// the model's state. Measured rather than inspected: the test host builds no accessibility tree.
///
/// `.serialized` and `@MainActor` because hosting switches `NSAppearance`-dependent drawing, which
/// off the main thread takes the test host down.
@Suite(.serialized) @MainActor
struct DeleteProfileViewTests {
    private let account = AccountItem.samples[0]

    private var challenge: String {
        AccountWipeConfirmation.challenge(
            displayName: account.displayName,
            accountRef: account.accountRef,
            fallback: L10n.string("WIPE")
        )
    }

    /// An empty field must not look filled in: its placeholder asks for the profile name in a
    /// sentence rather than showing the bare name, which read as already typed beside a button
    /// that stayed off.
    @Test func theEmptyFieldDoesNotShowTheNameToType() {
        let prompt = DeleteProfileConfirmationHint.prompt(challenge: challenge)
        #expect(prompt != challenge)
        #expect(prompt.contains(challenge))
    }

    /// Inside the page's grouped `Form`, the field is one editable box: its prompt is a real
    /// placeholder on the field that takes typing, not a static row label with an unmarked
    /// editable strip beside it — which is what made the page look filled in and untypeable.
    @Test func theFieldInsideTheFormIsTheTypeableBox() throws {
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        let host = NSHostingView(
            rootView: Form {
                DeleteProfileConfirmationForm(
                    model: model,
                    account: account,
                    challenge: challenge,
                    isAccountMutationInProgress: false
                )
            }
            .formStyle(.grouped)
            .frame(width: 520, height: 400)
            .environment(WorkspaceState.preview())
        )
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        let fields = Self.textFields(in: host).filter(\.isEditable)
        let field = try #require(fields.first)
        #expect(fields.count == 1)
        // The phrase to type is a label above the field, so the placeholder is a neutral one.
        #expect(field.placeholderString == L10n.string("Profile name"))
        // The box spans the form's column; a label-plus-field row leaves it in the trailing half.
        #expect(field.convert(field.bounds, to: nil).minX < host.bounds.width / 4)
    }

    private static func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(textFields(in:))
    }

    /// Stray spaces around the right name get a line saying why the button stays off; the exact
    /// name, or nothing typed yet, does not.
    @Test func onlyAPaddedNameDrawsTheWhitespaceHint() {
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        let empty = formHeight(model)

        model.confirmation = challenge
        let exact = formHeight(model)

        model.confirmation = " \(challenge) "
        let padded = formHeight(model)

        #expect(exact == empty)
        #expect(padded > exact)
    }

    /// A refused deletion draws its reason under the field, and the next edit takes it away again.
    @Test func aFailedDeletionDrawsItsReasonUntilTheNextEdit() async {
        let model = DeleteProfileViewModel(removeAccount: { _ in "The relay refused." })
        model.confirmation = challenge
        let before = formHeight(model)

        let removed = await model.delete(account: account, challenge: challenge, isAccountMutationInProgress: false)
        let failed = formHeight(model)

        model.confirmation = String(challenge.dropLast())
        let edited = formHeight(model)

        #expect(!removed)
        #expect(failed > before)
        #expect(edited == before)
    }

    /// The whole page lays out around the form: identity, the six consequences, then the gate.
    @Test func thePageIsTallerThanItsConfirmationForm() {
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        let page = Self.fittingSize(
            DeleteProfileSettingsView(model: model, account: account, isAccountMutationInProgress: false)
                .frame(width: 640)
        )

        #expect(page.height > formHeight(model))
    }

    private func formHeight(_ model: DeleteProfileViewModel) -> CGFloat {
        Self.fittingSize(
            DeleteProfileConfirmationForm(
                model: model,
                account: account,
                challenge: challenge,
                isAccountMutationInProgress: false
            )
            .frame(width: 520)
        ).height
    }

    private static func fittingSize(_ view: some View) -> CGSize {
        let host = NSHostingView(rootView: view.environment(WorkspaceState.preview()))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }
}
