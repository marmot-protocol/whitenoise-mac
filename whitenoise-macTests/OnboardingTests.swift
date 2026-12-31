//
//  OnboardingTests.swift
//  whitenoise-macTests
//

import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Guards the three things about the onboarding panes that fail *silently*.
///
/// The panes themselves are layout, and layout is reviewed by looking at it. These are the parts
/// that look fine and are wrong: a mark that grows without limit on a big display, a pair of
/// buttons a few points apart, a template asset that stopped being a template, and a field that
/// quietly refuses a key the core would have accepted.
///
/// `.serialized` and `@MainActor` because several of these switch `NSAppearance` to rasterize:
/// `performAsCurrentDrawingAppearance` off the main thread takes the test host down with it, and
/// the failure lands on whichever suite happened to be running.
@Suite(.serialized) @MainActor struct OnboardingTests {

    @Test func escapeLeavesLinkCheckingWithoutEditorFocus() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let workspace = WorkspaceState(clientFactory: { runtime })
        workspace.showRemoteSigner()
        let host = HostedViewWindow(
            OnboardingSignInView()
                .environment(\.submittedPastedLink, .constant(true))
                .environment(workspace)
                .environment(SessionState()),
            size: CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight))
        defer { host.close() }

        try #require(await host.steadyDrawing() != nil)
        try #require(workspace.authenticationMode == .remoteSigner)
        let escape = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        _ = host.window.performKeyEquivalent(with: escape)
        #expect(await host.settle { workspace.authenticationMode == .login })
    }

    // MARK: - The mark keeps its proportions

    /// 171 × 132 is the source SVG's `viewBox`. Spelled out here rather than read from the view, so
    /// a mark squashed into a square frame fails against the artwork instead of agreeing with
    /// itself.
    @Test func theMarkKeepsTheArtworksProportions() {
        #expect(abs(WhiteNoiseMarkView.aspectRatio - 171.0 / 132.0) < 0.0001)
    }

    // MARK: - The mark is ink, not a tile

    /// The defect this replaced: `WhiteNoiseLogo` was an opaque `#2C2C2C` rounded tile with the
    /// mark knocked out of it, so it could not follow the appearance and the pane behind it had to
    /// be chosen to hide the seam.
    ///
    /// Two things are asserted per appearance, and the first is the one that matters: **every
    /// opaque pixel is the ink token and nothing else**. A tile would put a second opaque colour in
    /// the frame; a template asset that quietly stopped being a template would put `#0A0A0A` in
    /// the dark render, where white is expected.
    @Test(arguments: [
        (NSAppearance.Name.aqua, WNColorRamp.neutral950),
        (NSAppearance.Name.darkAqua, WNColorRamp.white),
    ])
    func theMarkDrawsAsInkWithNothingBehindIt(appearance: NSAppearance.Name, expected: NSColor) throws {
        let rep = try Self.rasterize(appearance: appearance) {
            WhiteNoiseMarkView(width: 120)
        }

        let target = try #require(expected.usingColorSpace(.sRGB))
        var opaque = 0
        var transparent = 0

        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }

                if pixel.alphaComponent > 0.99 {
                    opaque += 1
                    #expect(
                        Self.channelDistance(pixel, target) < 0.04,
                        "opaque pixel at (\(x), \(y)) is not the ink token"
                    )
                } else if pixel.alphaComponent < 0.01 {
                    transparent += 1
                }
            }
        }

        // A blank render would satisfy the loop above by drawing nothing at all, and a tile would
        // leave no transparent pixels. Both halves have to hold.
        #expect(opaque > 0, "the mark drew nothing")
        #expect(transparent > opaque / 4, "too little of the frame is empty — is there a tile behind the mark?")
    }

    // MARK: - The two action tiers are the same height

    /// The card supplies the same native control size to both action tiers.
    @Test func bothActionTiersDrawTheSameHeight() throws {
        let heights = try [OnboardingActionTier.primary, .secondary].map { tier in
            let button = OnboardingActionButton(title: "Sign Up", tier: tier) {}
                .onboardingPaneControls()
                .frame(width: OnboardingLayout.contentWidth)
            return try #require(ImageRenderer(content: button).nsImage?.size.height)
        }
        #expect(heights[0] == heights[1], "the tiers drew \(heights)")
    }

    // MARK: - The onboarding buttons are pills

    /// The mismatch this fixes. `wn-ios-prototype`'s `WelcomeView` puts its two actions on
    /// `.glass` and `.glassProminent` and names **no** `buttonBorderShape`, so Liquid Glass draws
    /// its own default — a capsule. The mac pane overrode that back to a 12pt rounded rectangle.
    ///
    /// Asserted on the drawn pixels rather than on the metric, because the metric being right is
    /// not the part that broke: a tier that forgot to *read* it would still pass a value check.
    ///
    /// The probe is how far in the ground starts 6pt below the button's top edge, at the panes'
    /// own control size. A pill's corner is half the button's height and is still turning there;
    /// a 12pt rounded rectangle of the same size has almost finished turning. The rounded
    /// rectangle is drawn as a plain shape rather than as a button: every push button in the app is
    /// a pill now (M-80), and Liquid Glass draws one whatever shape it is handed, so no button is
    /// left to stand in as the positive control.
    @Test(.enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26))
    func theOnboardingTiersDrawAPill() throws {
        let button = OnboardingActionButton(title: "Sign In", tier: .primary) {}
            .controlSize(.extraLarge)
            .frame(width: OnboardingLayout.contentWidth)
        let buttonRep = try Self.rasterize(appearance: .aqua) { button }
        let pill = try Self.leftEdgeOnset(in: buttonRep)
        let height = CGFloat(Self.inkedRowSpan(in: buttonRep)) / Self.renderScale

        let rounded = try Self.leftEdgeOnset(
            in: try Self.rasterize(appearance: .aqua) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.black)
                    .frame(width: OnboardingLayout.contentWidth, height: height)
            })

        #expect(pill >= 3, "the onboarding button's edge starts at \(pill)pt — that is not a pill")
        #expect(
            rounded <= 2.5,
            "a 12pt rounded rectangle's edge starts at \(rounded)pt — this test can no longer tell the two apart")
    }

    /// The panes get the shape from the scaffold they are built on, which sets it on the whole
    /// pane, in the card window and in the card over the app alike. A pane built outside the scaffold,
    /// or a scaffold layout that stopped setting it, would ship rounded buttons under a capsule
    /// field — or a pill above a rounded rectangle, had a pane set it on one of two buttons.
    @Test func everyOnboardingPaneHandsItsControlsAnExtraLargePill() throws {
        for pane: SourceContract.ViewUnit in [.onboardingWelcome, .onboardingSignIn, .onboardingSignUp] {
            let source = try SourceContract.source(of: pane)
            #expect(source.contains("OnboardingScaffold("), "\(pane) is no longer built on the onboarding scaffold")
        }

        let recorder = OnboardingControlEnvironmentRecorder()
        _ = OnboardingFixtures.hostedSize(
            OnboardingScaffold(
                hero: { EmptyView() },
                content: { OnboardingControlEnvironmentProbe(recorder: recorder) },
                actions: { EmptyView() }
            )
        )
        #expect(recorder.shape == .capsule)
        #expect(recorder.controlSize == .extraLarge)
    }

    @Test func aTallOnboardingPaneCanScrollToItsAction() throws {
        let size = CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
        let card = OnboardingCard {
            OnboardingScaffold {
                EmptyView()
            } content: {
                ProfilePrivacyNote(isExpanded: true)
                    .frame(minHeight: size.height)
            } actions: {
                OnboardingActionButton(title: "Create Profile") {}
            }
        }
        let geometry = try #require(OnboardingFixtures.scrollGeometry(card, size: size))
        #expect(geometry.documentHeight > geometry.viewportHeight)
        #expect(abs(geometry.visibleTop) <= 1)
        #expect(abs(geometry.maximumVisibleBottom - geometry.documentHeight) <= 1)
    }

    // MARK: - Offline

    /// The shell holds its own offline notice back under the sheet, so the card has to carry one: without it,
    /// adding a profile offline fails with nothing on screen saying why.
    @Test(arguments: [OnboardingPresentation.sheet, .window])
    func theCardSaysWhenTheNetworkIsDown(presentation: OnboardingPresentation) async {
        let notice = "Waiting for internet connection"
        // No profile signed in: with several, `.window` is the overlay card, not the window itself.
        let workspace = WorkspaceState(
            appActivityProvider: { false },
            conversationWindowVisibilityProvider: { false }
        )
        let hosted = HostedViewWindow(
            OnboardingView(model: nil, chatLinkNotice: ChatLinkNoticeViewModel())
                .environment(\.onboardingPresentation, presentation)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(workspace)
                .environment(SessionState()),
            size: CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
        )
        defer { hosted.close() }

        // The pane itself is drawn before the notice's absence means anything.
        let online = await hosted.settleDrawing { DrawnText.contains("White Noise", in: $0) }
        #expect(online.map { DrawnText.contains(notice, in: $0) } == false)

        workspace.isOffline = true
        let offline = await hosted.settleDrawing { DrawnText.contains(notice, in: $0) }
        #expect(offline != nil, "the offline notice is missing from the card")
        #expect(offline.map { DrawnText.contains("White Noise", in: $0) } == true)
    }

    /// The notice shipped above the header row, which pushed the ✕ out of its corner and hung the
    /// notice over it.
    @Test(arguments: [WorkspaceState.AuthenticationMode.landing, .login, .remoteSigner, .signUp])
    func theOfflineNoticeSitsUnderTheHeaderRow(mode: WorkspaceState.AuthenticationMode) async throws {
        let workspace = WorkspaceState(
            appActivityProvider: { false },
            conversationWindowVisibilityProvider: { false }
        )
        workspace.authenticationMode = mode
        workspace.isOffline = true
        try await Self.expectNoticeUnderHeaderRow(
            OnboardingView(model: nil, chatLinkNotice: ChatLinkNoticeViewModel())
                .environment(\.onboardingPresentation, .sheet)
                .environment(workspace)
                .environment(SessionState())
        )
    }

    /// On glass, the notice came out a shade darker than the Dark card and lost its capsule. The
    /// probe is the capsule's inside, left of the glyph, against the card beside it.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theCardsOfflineNoticeStandsOutAsAPill(appearance: NSAppearance.Name) throws {
        let rep = try Self.rasterize(appearance: appearance) {
            OfflineNoticeBubble(ground: .card)
                .environment(\.locale, Locale(identifier: "en"))
                .frame(width: OnboardingLayout.cardWidth)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        let row = rep.pixelsHigh / 2
        let card = try #require(rep.colorAt(x: 4, y: row)?.usingColorSpace(.sRGB))
        let edge = try #require(
            (4..<rep.pixelsWide / 2).first { x in
                rep.colorAt(x: x, y: row)?.usingColorSpace(.sRGB).map { Self.channelDistance($0, card) > 0.01 } == true
            })
        // 6pt in: past the antialiased edge, short of the glyph's 14pt.
        let inside = try #require(
            rep.colorAt(x: edge + Int(6 * Self.renderScale), y: row)?.usingColorSpace(.sRGB))
        #expect(Self.channelDistance(inside, card) > 0.05, "the notice has no visible capsule on the card")
        if appearance == .darkAqua {
            #expect(inside.redComponent > card.redComponent, "the notice is darker than the Dark card")
        }
    }

    /// The loading card has no way out to draw, but still has to say why it is taking so long.
    @Test func theLoadingCardCarriesTheOfflineNotice() async throws {
        try await Self.expectNoticeUnderHeaderRow(
            OnboardingCard { OnboardingLoadingPane() }
                .environment(\.onboardingCardIsOffline, true)
        )
    }

    private static func expectNoticeUnderHeaderRow(_ card: some View) async throws {
        let localized = card.environment(\.locale, Locale(identifier: "en"))
        let hosted = HostedViewWindow(localized, size: OnboardingFixtures.hostedSize(localized))
        defer { hosted.close() }

        var noticeCenter: CGPoint?
        _ = await hosted.settleDrawing {
            noticeCenter = DrawnText.center(of: "Waiting for internet connection", in: $0)
            return noticeCenter != nil
        }
        let center = try #require(noticeCenter, "the offline notice is missing from the card")
        let headerBottom = OnboardingLayout.cardEdgeInset + MessagesLayout.circleControlSize
        #expect(center.y > headerBottom, "the notice is level with or above the header row")
        #expect(center.y < headerBottom + 40, "the notice has left the header")
    }

    /// The sheet's card says the network is down, so the window under it does not say so again.
    @Test func theWindowUnderAddProfileDoesNotRepeatTheOfflineNotice() async {
        let notice = "Waiting for internet connection"
        let workspace = WorkspaceState.preview()
        let addProfile = AddProfileSheetModel()
        workspace.isOffline = true
        let hosted = HostedViewWindow(
            MessengerShellView(settings: SettingsWindowCoordinator(workspace: workspace), addProfile: addProfile)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(workspace)
                .environment(SessionState()),
            size: CGSize(width: 1000, height: 640)
        )
        defer { hosted.close() }

        let before = await hosted.settleDrawing { DrawnText.contains(notice, in: $0) }
        #expect(before != nil, "the window's own notice is missing")

        addProfile.begin(in: workspace)
        #expect(addProfile.isPresented(in: workspace))
        let covered = await hosted.settleDrawing { !DrawnText.contains(notice, in: $0) }
        #expect(covered != nil, "the window repeats the notice under the sheet")

        workspace.leaveAccountOnboarding()
        let after = await hosted.settleDrawing { DrawnText.contains(notice, in: $0) }
        #expect(after != nil, "the window's notice did not come back")
    }

    // MARK: - The secondary tier uses native neutral bordered chrome, never a dark outline

    /// The secondary push button uses native `.bordered` rather than a custom black outline.
    /// A ringed copy stands in as the positive control so the scanline check proves it can still
    /// detect a dark stroke.
    @Test func theSecondaryTierUsesNativeBorderedChromeWithoutADarkOutline() throws {
        let native = try Self.edgeScanline(ringed: false)
        let ringed = try Self.edgeScanline(ringed: true)

        #expect(
            ringed.contains(where: { $0 < 0.75 }),
            "the ringed control drew no outline — this test can no longer see a ring at all")
        #expect(
            !native.contains(where: { $0 < 0.75 }),
            "the secondary tier drew a dark outline")
    }

    // MARK: - What the sign-in field makes of what is in it

    /// The field signs in with a private key and nothing else. An `npub1…` is a public key: the
    /// core would add it as an account that cannot sign, which the pane does not offer.
    @Test func onlyAnNsecIsAValidIdentity() {
        #expect(LoginIdentityDraft("nsec1" + String(repeating: "q", count: 58)) == .valid)
        #expect(LoginIdentityDraft("npub1" + String(repeating: "q", count: 58)) == .invalid)
        #expect(LoginIdentityDraft("NPUB1ABC").isSubmittable == false)
    }

    @Test func aDraftIsEmptyBeforeItIsWrong() {
        #expect(LoginIdentityDraft("") == .empty)
        #expect(LoginIdentityDraft("   \n ") == .empty)
        #expect(LoginIdentityDraft("").isSubmittable == false)
    }

    @Test func aDraftIgnoresSurroundingWhitespaceAndCase() {
        #expect(LoginIdentityDraft("  nsec1abc  ") == .valid)
        #expect(LoginIdentityDraft("NSEC1ABC") == .valid)
        #expect(LoginIdentityDraft("\nNsec1AbC\t") == .valid)
    }

    @Test func aDraftRejectsAnythingThatIsNotOneOfTheTwoPrefixes() {
        // No separator: `nsec` alone is not a bech32 string.
        #expect(LoginIdentityDraft("nsec") == .invalid)
        #expect(LoginIdentityDraft("hello") == .invalid)
        // A hex private key, which the core does not take through this door.
        #expect(LoginIdentityDraft(String(repeating: "a", count: 64)) == .invalid)
        #expect(LoginIdentityDraft("note1abc") == .invalid)
    }

    /// A key pasted across several lines goes into the one-line field as one line: the breaks and
    /// the indentation around them are dropped, and the pieces join back into the key.
    @Test func aKeyPastedAcrossLinesIsJoinedOntoOneLine() {
        #expect(OnboardingKeyField.singleLine("nsec1abc\ndef") == "nsec1abcdef")
        #expect(OnboardingKeyField.singleLine("nsec1abc  \r\n  def\n\nghi\n") == "nsec1abcdefghi")
        #expect(OnboardingKeyField.singleLine("\u{2028}nsec1abc") == "nsec1abc")
        #expect(LoginIdentityDraft(OnboardingKeyField.singleLine("nsec1abc\ndef")) == .valid)
    }

    /// Without a line break nothing changes — including a space typed mid-entry, which a
    /// per-keystroke trim would eat from under the caret.
    @Test func aSingleLineEntryIsLeftAlone() {
        #expect(OnboardingKeyField.singleLine("nsec1abc ") == "nsec1abc ")
        #expect(OnboardingKeyField.singleLine("") == "")
    }

    /// The paste button beside the key field. A key copied wrapped across lines lands as one key,
    /// with the whitespace around it dropped; an empty pasteboard leaves the field as it was.
    /// Exercised on a private pasteboard so the test never touches the clipboard of whoever runs it.
    @Test func thePasteButtonPutsAWrappedKeyInTheFieldOnOneLine() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("onboarding-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        #expect(OnboardingKeyField.pastedKey(from: pasteboard) == nil)

        pasteboard.setString("  nsec1abc\n  def  \n", forType: .string)
        #expect(OnboardingKeyField.pastedKey(from: pasteboard) == "nsec1abcdef")

        pasteboard.clearContents()
        pasteboard.setString("  nsec1abc  ", forType: .string)
        #expect(OnboardingKeyField.pastedKey(from: pasteboard) == "nsec1abc")
    }

    // MARK: - The sign-in pane holds still

    /// The key field is as tall as every other single-line input in the app, and stays that height
    /// when it fills: the disc beside it turns from paste into clear and the show/hide toggle
    /// appears inside it, and neither may change the row the Sign In button sits under.
    @Test func theKeyFieldKeepsOneHeightWhetherEmptyOrFilled() throws {
        var heights: [CGFloat] = []
        for key in ["", "nsec1" + String(repeating: "q", count: 58)] {
            let field = OnboardingKeyField(text: .constant(key), onSubmit: {})
                .wnButtonShape(.capsule)
                .frame(width: OnboardingLayout.contentWidth)
            heights.append(try #require(ImageRenderer(content: field).nsImage?.size.height))
        }
        #expect(heights == [WNInputMetrics.singleLineHeight, WNInputMetrics.singleLineHeight])
    }

    /// The hint and a short error share one slot under the field, so swapping one for the other —
    /// a refused sign-in replacing "It starts with nsec." — does not move the button below.
    @Test func theHintAndAShortErrorTakeTheSameHeight() throws {
        func height(showing message: String?) throws -> CGFloat {
            let line = OnboardingMessageLine(
                message: message,
                hint: L10n.string("It starts with nsec."),
                minimumHeight: OnboardingMessageLine.singleLineReservedHeight
            )
            .frame(width: OnboardingLayout.contentWidth - OnboardingKeyField.textInset)
            return try #require(ImageRenderer(content: line).nsImage?.size.height)
        }

        let withHint = try height(showing: nil)
        #expect(withHint >= OnboardingMessageLine.singleLineReservedHeight)
        #expect(try height(showing: SignInFailure.message) == withHint)
    }

    /// The core's complaint about the last attempt belongs to the field that attempt was made
    /// from, and `login()` empties that field on failure (issue #32). Anything in the field
    /// afterwards is a different identity, so the draft stops standing behind the complaint —
    /// without this a replacement key sits under the rejected key's error, and the pane reads as
    /// having refused a key it has not been given yet.
    @Test func onlyAnEmptyDraftStandsBehindTheLastAttemptsError() {
        #expect(LoginIdentityDraft("").showsLastAttemptError)
        #expect(LoginIdentityDraft("   \n ").showsLastAttemptError)

        #expect(LoginIdentityDraft("nsec1" + String(repeating: "q", count: 58)).showsLastAttemptError == false)
        #expect(LoginIdentityDraft("npub1" + String(repeating: "q", count: 58)).showsLastAttemptError == false)
        #expect(LoginIdentityDraft("hello").showsLastAttemptError == false)
    }

    // MARK: - The sign-up hero

    /// The draft's face is the *inverted* disc, in both appearances.
    ///
    /// This one is invisible in exactly one appearance, which is how it shipped: the draft used to
    /// be drawn through `AvatarPalette`, and that ramp's light step is `50` — a pale wash that read
    /// as an empty placeholder rather than as the subject of the pane, while the dark step (`950`)
    /// looked perfectly deliberate. `wn-ios-prototype`'s `ProfileEditorAvatarView` fills the same
    /// disc with `AccentColor`, black on light and white on dark, which is `fillPrimary` here.
    ///
    /// Sampled off-centre so the probe reads the ground rather than the initials sitting on it, and
    /// asserted against the ramp step rather than against "is it dark", because the failure this
    /// guards against is a *different* token that happens to be dark in one appearance.
    ///
    /// Both of the disc's states are asserted, and the empty one is the half that shipped wrong:
    /// it used to take `fillSecondary` — the prototype's `.secondarySystemFill` — so in light the
    /// pane opened on a near-white circle and turned black the moment a name was typed under it.
    /// The prototype's `SignUpView` passes no `emptySystemImage`, so its disc is `AccentColor`
    /// from the first frame; this is that.
    @Test(arguments: [
        (NSAppearance.Name.aqua, WNColorRamp.neutral950),
        (NSAppearance.Name.darkAqua, WNColorRamp.white),
    ])
    func theSignUpAvatarIsTheInvertedDisc(appearance: NSAppearance.Name, expected: NSColor) throws {
        let named = Self.signUpWorkspace()
        // One word, so `DisplayText.initials` yields a single letter and the probe band below
        // stays clear of it.
        named.signUpDraft.displayName = "Pepi"

        try Self.expectDiscGround(
            of: named,
            appearance: appearance,
            is: expected,
            "the sign-up avatar's ground is not `fillPrimary`")

        try Self.expectDiscGround(
            of: Self.signUpWorkspace(),
            appearance: appearance,
            is: expected,
            "the *empty* sign-up avatar's ground is not `fillPrimary`")
    }

    /// And what is *on* the ground runs the other way: light content on a dark disc in light mode,
    /// dark content on a light one in dark mode.
    ///
    /// The inversion is the whole point of the pairing, and it is the half a token swap breaks
    /// without breaking the other: `fillSecondary` under `fillContentSecondary` is a perfectly
    /// self-consistent pair that happens to run in the opposite direction, which is what the empty
    /// frame used to draw. Asserted as a *direction* rather than against two ramp steps, so the
    /// glyph's antialiasing and `ImageRenderer`'s own colour shifts cannot decide the outcome — a
    /// pair that inverts clears half a luminance unit; a pair that does not cannot.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theSignUpAvatarsMarkInvertsItsGround(appearance: NSAppearance.Name) throws {
        // Both marks the disc can carry: the person glyph of the empty first frame, and the
        // initials that replace it.
        let named = Self.signUpWorkspace()
        named.signUpDraft.displayName = "Pepi"

        for (workspace, mark) in [(Self.signUpWorkspace(), "person glyph"), (named, "initials")] {
            let (ground, ink) = try Self.discGroundAndMarkLuminance(of: workspace, appearance: appearance)
            // In light the ground is `neutral950` (~0.04) under white ink; in dark it is white
            // under `neutral950`. Either way the two are nearly a full unit apart, so half a unit
            // is a threshold no same-direction pair can reach.
            let inverts = appearance == .aqua ? ink - ground > 0.5 : ground - ink > 0.5
            #expect(
                inverts,
                "the \(mark) is \(ink) on a \(ground) ground in \(appearance.rawValue) — no inversion")
        }
    }

    /// The picture-picking affordance is a control *under* the avatar, not a badge on it.
    ///
    /// `wn-ios-prototype`'s `SignUpView` hangs its source menu off an `Add Photo` / `Change Photo`
    /// pill and leaves the face inert; the badge this replaced sat inside the avatar's own frame,
    /// so the hero was exactly `signUpAvatarSize` tall. Measuring the hero is what tells the two
    /// apart: a regression to an overlaid badge cannot make the group taller than the avatar.
    @Test func theSignUpHeroCarriesAPillUnderTheAvatar() throws {
        let hero = OnboardingSignUpAvatar()
            .environment(Self.signUpWorkspace())
            .frame(width: OnboardingLayout.contentWidth)

        let height = try #require(ImageRenderer(content: hero).nsImage?.size.height)
        let floor = OnboardingLayout.signUpAvatarSize + OnboardingLayout.signUpAvatarToPickerSpacing
        #expect(
            height > floor,
            "the hero is \(height)pt — nothing is drawn below the \(OnboardingLayout.signUpAvatarSize)pt avatar")
    }

    /// The pill's two labels have to be two different strings in every language, since the whole
    /// reason it is a label rather than a camera glyph is that it carries the state.
    @Test func thePickerPillSaysWhetherThereIsAlreadyAPhoto() {
        #expect(L10n.string("Add Photo") != L10n.string("Change Photo"))
    }

    /// Compare the actual picker with the onboarding secondary button on the same OS.
    /// Native glass can leave the label as the first dark pixel in an ImageRenderer scanline.
    @Test func thePhotoPillWearsThePanesSecondaryTier() throws {
        let actual = try Self.pickerSample(of: OnboardingSignUpAvatar())
        let secondary = try Self.pickerSample(of: Self.referencePicker(ringed: false))
        let ringed = try Self.pickerSample(of: Self.referencePicker(ringed: true))
        try #require(actual.row.count == secondary.row.count && actual.row.count == ringed.row.count)

        // Confirm this renderer can distinguish the old outlined control. Compare the actual
        // height and complete row with the native button so a plain label cannot pass either.
        #expect(zip(ringed.row, secondary.row).contains { abs($0 - $1) > 0.1 })
        #expect(actual.height == secondary.height)
        let largestDifference = zip(actual.row, secondary.row).map { abs($0 - $1) }.max() ?? 0
        #expect(largestDifference < 0.02)
    }

    private static func referencePicker(ringed: Bool) -> some View {
        VStack(spacing: OnboardingLayout.signUpAvatarToPickerSpacing) {
            SignUpAvatarView(size: OnboardingLayout.signUpAvatarSize)

            Button {
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.string("Add Photo"))
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
            }
            .fixedSize()
            .onboardingActionTier(.secondary)
            .overlay {
                if ringed {
                    ringOverlay(.capsule, for: OnboardingLayout.signUpPhotoPillControlSize)
                }
            }
            .controlSize(OnboardingLayout.signUpPhotoPillControlSize)
        }
        .frame(maxWidth: .infinity)
    }

    /// The ring the app no longer draws on a push button, for use as a positive control.
    ///
    /// `borderSecondary` at 1pt on the shared shape table: what the ringed secondary tier stroked
    /// before it was folded into the raised one. It lives here, in the tests, because that is the
    /// only thing it is still for — a probe looking for the absence of an outline needs one
    /// outline to prove it can see one.
    private static func ringOverlay(_ shape: WNButtonShape, for controlSize: ControlSize) -> some View {
        WNButtonMetrics.backgroundShape(shape, for: controlSize)
            .stroke(WNColor.borderSecondary, lineWidth: 1)
    }

    /// The luminance of the avatar's ground, and of the pixel on it that is furthest from it.
    ///
    /// The second number is the mark — the initials or the person glyph — found rather than
    /// sampled at a fixed point, because neither one fills a predictable pixel: a `P` is mostly
    /// counter and the glyph's shoulders are antialiased. Searching the middle of the disc for the
    /// pixel that departs furthest from the ground is what a reader's eye does with it, and it
    /// cannot be fooled by a mark that happens to miss the centre.
    ///
    /// The search box is the middle 40% of the frame, which is inside the disc on every row and
    /// well clear of `AvatarChromeModifier`'s ring.
    private static func discGroundAndMarkLuminance(
        of workspace: WorkspaceState,
        appearance: NSAppearance.Name
    ) throws -> (ground: CGFloat, mark: CGFloat) {
        let rep = try rasterize(appearance: appearance) {
            SignUpAvatarView(size: OnboardingLayout.signUpAvatarSize)
                .environment(workspace)
        }

        // The same band `expectDiscGround` reads: on the centre row the disc spans the full width,
        // and 18% in is past the ring and short of either mark.
        let ground = try #require(
            rep.colorAt(x: rep.pixelsWide * 18 / 100, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        ).brightnessComponent

        var mark = ground
        for y in stride(from: rep.pixelsHigh * 30 / 100, to: rep.pixelsHigh * 70 / 100, by: 1) {
            for x in stride(from: rep.pixelsWide * 30 / 100, to: rep.pixelsWide * 70 / 100, by: 1) {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(pixel.brightnessComponent - ground) > abs(mark - ground) {
                    mark = pixel.brightnessComponent
                }
            }
        }

        return (ground, mark)
    }

    /// Aligned samples across the middle of the photo control, including both capsule edges.
    private static func pickerSample(of hero: some View) throws -> (height: Int, row: [CGFloat]) {
        let rep = try rasterize(appearance: .aqua) {
            hero
                .environment(signUpWorkspace())
                .frame(width: OnboardingLayout.contentWidth)
                .padding(.horizontal, 20)
                .wnButtonShape(.capsule)
                .background(WNColor.backgroundPrimary)
        }
        let pickerTop = Int(
            (OnboardingLayout.signUpAvatarSize + OnboardingLayout.signUpAvatarToPickerSpacing) * renderScale)
        try #require(pickerTop < rep.pixelsHigh)
        let row = (pickerTop + rep.pixelsHigh) / 2
        let samples = try (0..<rep.pixelsWide).map { x in
            try #require(rep.colorAt(x: x, y: row)?.usingColorSpace(.sRGB)).brightnessComponent
        }
        return (rep.pixelsHigh - pickerTop, samples)
    }

    /// Rasterize `SignUpAvatarView` for `workspace` and assert its ground is `expected`.
    ///
    /// The probe walks a band along the vertical centre between 12% and 25% of the width. Every
    /// point of it is inside the circle — on the centre row the disc spans the full width, so the
    /// only thing near the edge there is the chrome's 1pt ring — and the band stops short of both
    /// glyphs the disc can carry: at `signUpAvatarSize` the initial starts around 40% of the width
    /// and `person.fill`, the wider of the two, around 30%.
    private static func expectDiscGround(
        of workspace: WorkspaceState,
        appearance: NSAppearance.Name,
        is expected: NSColor,
        _ message: @autoclosure () -> String
    ) throws {
        let rep = try rasterize(appearance: appearance) {
            SignUpAvatarView(size: OnboardingLayout.signUpAvatarSize)
                .environment(workspace)
        }

        let target = try #require(expected.usingColorSpace(.sRGB))
        let row = rep.pixelsHigh / 2
        var sampled = 0

        for x in stride(from: rep.pixelsWide * 12 / 100, to: rep.pixelsWide * 25 / 100, by: 2) {
            let pixel = try #require(rep.colorAt(x: x, y: row)?.usingColorSpace(.sRGB))
            sampled += 1
            #expect(
                channelDistance(pixel, target) < 0.04,
                "\(message()) — pixel at (\(x), \(row)) is \(pixel)")
        }

        #expect(sampled > 0, "the avatar drew nothing")
    }

    // MARK: - The sign-up pane fits the window it has to fit

    /// `Learn more` opens the card and the chevron closes it: the closed card offers only the link,
    /// the open card only the chevron, and the chevron says what it does in the reader's language.
    @Test func thePrivacyCardOpensFromLearnMoreAndClosesFromTheChevron() {
        var disclosure = ProfilePrivacyDisclosure()
        #expect(!disclosure.isExpanded)
        #expect(disclosure.showsLearnMore)
        #expect(!disclosure.showsChevron, "the closed card has no chevron")

        disclosure.expand()
        #expect(disclosure.isExpanded)
        #expect(!disclosure.showsLearnMore, "the open card offers the chevron alone")
        #expect(disclosure.showsChevron)

        disclosure.collapse()
        #expect(disclosure == ProfilePrivacyDisclosure(), "the chevron closes it again")

        #expect(ProfilePrivacyDisclosure.chevronSymbol == "chevron.up")
        let key = ProfilePrivacyDisclosure.collapseLabelKey
        for code in Bundle.main.localizations where !["Base", "en"].contains(code) {
            #expect(L10n.string(key, locale: Locale(identifier: code)) != key, "\(key) is untranslated in \(code)")
        }
    }

    /// The open card's chevron sits in its top-right corner: on the summary's first line the card's
    /// last column of ink is the chevron's, inside the 14pt trailing padding. Closed, nothing is
    /// drawn there — the summary is all the first line holds.
    @Test func thePrivacyChevronIsTheOpenCardsTrailingControl() throws {
        let width = OnboardingLayout.contentWidth
        func lastInk(expanded: Bool) throws -> (first: CGFloat, last: CGFloat) {
            let card = try Self.rasterize(appearance: .aqua) {
                ProfilePrivacyNote(isExpanded: expanded).frame(width: width)
            }
            let row = Int(18 * Self.renderScale)
            let ground = try #require(card.colorAt(x: Int(7 * Self.renderScale), y: row)?.usingColorSpace(.sRGB))
            var inked: [Int] = []
            for x in Int(10 * Self.renderScale)..<Int((width - 10) * Self.renderScale) {
                let pixel = try #require(card.colorAt(x: x, y: row)?.usingColorSpace(.sRGB))
                if Self.channelDistance(pixel, ground) > 0.15 { inked.append(x) }
            }
            let first = try #require(inked.first, "nothing is drawn on the card's first line")
            let last = try #require(inked.last)
            return (CGFloat(first) / Self.renderScale, CGFloat(last) / Self.renderScale)
        }

        let open = try lastInk(expanded: true)
        // The eye starts at the 14pt padding.
        #expect(
            open.first >= 14 && open.first < 18,
            "the first glyph starts at \(open.first)pt — the eye is not leading")
        // The summary ends at least 8pt before the 12pt chevron column, which ends at the padding:
        // only the chevron can ink the last 12pt.
        #expect(
            open.last > width - 14 - 12 && open.last <= width - 14,
            "the last glyph ends at \(open.last)pt of \(width)pt — the chevron is not trailing")

        let closed = try lastInk(expanded: false)
        #expect(closed.last <= width - 14 - 12, "the closed card draws something at \(closed.last)pt")
    }

    @Test func theProfilePrivacyNoteExpandsInPlace() throws {
        let collapsed = try #require(
            ImageRenderer(content: ProfilePrivacyNote().frame(width: OnboardingLayout.contentWidth))
                .nsImage?.size.height)
        let expanded = try #require(
            ImageRenderer(
                content: ProfilePrivacyNote(isExpanded: true).frame(width: OnboardingLayout.contentWidth)
            ).nsImage?.size.height)
        #expect(expanded > collapsed + 30, "expanded \(expanded)pt vs collapsed \(collapsed)pt")

        let spanish = Locale(identifier: "es")
        for key in [ProfilePrivacyNote.summaryKey, "Learn more"] + ProfilePrivacyNote.detailKeys {
            #expect(L10n.string(key, locale: spanish) != key, "\(key) is not translated")
        }
    }

    /// The card is gray, and stays gray: a standing sentence about privacy must not be the most
    /// colorful thing on a form whose most colorful thing is the button that publishes it.
    /// Sampled against a swatch rendered the same way, with a tinted callout as the control that
    /// proves the probe can tell the two grounds apart.
    @Test func theProfilePrivacyNoteIsDrawnOnNeutralGround() throws {
        let ground = try Self.noticeGround { ProfilePrivacyNote() }
        let tinted = try Self.noticeGround {
            WNCallout(title: "Tinted", message: "A control the probe must tell apart.", intent: .info)
        }
        let swatchRep = try Self.rasterize(appearance: .aqua) {
            WNColor.backgroundSecondary.frame(width: 40, height: 40)
        }
        let neutral = try #require(swatchRep.colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB))
        #expect(Self.channelDistance(ground, neutral) < 0.02, "the card drew on \(ground), not \(neutral)")
        #expect(Self.channelDistance(tinted, neutral) > 0.02, "the probe cannot see a tinted ground")
    }

    /// The color the notice's box is drawn on, sampled in the padding strip left of the glyph —
    /// the one place inside the box that no glyph or line of text can reach.
    private static func noticeGround<Notice: View>(@ViewBuilder _ notice: () -> Notice) throws -> NSColor {
        let rep = try Self.rasterize(appearance: .aqua) {
            notice().frame(width: OnboardingLayout.contentWidth)
        }
        return try #require(
            rep.colorAt(x: Int(7 * Self.renderScale), y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }

    /// The multi-line field's height comes out of `WNInputMetrics.height(forLineLimit:)`, which multiplies a
    /// *named* line height — a number that is right until the type ramp moves under it. Measured
    /// against what three lines of `medium14` actually draw, with the single-line case as the
    /// control: that one is pinned to `OnboardingKeyField`'s 40pt and must not be computed at all.
    @Test func aFieldIsAsTallAsItsMetricsSay() throws {
        for lineLimit in [1, OnboardingLayout.aboutFieldLineLimit] {
            let field = WNInput(
                label: "About",
                prompt: "Introduce yourself",
                text: .constant(""),
                lineLimit: lineLimit
            )
            .wnButtonShape(.capsule)
            .frame(width: OnboardingLayout.contentWidth)

            let drawn = try #require(ImageRenderer(content: field).nsImage?.size.height)
            // The label and the gap above the field are the view's, not the metric's.
            let box = drawn - Self.measuredFieldLabelBlockHeight
            let expected = WNInputMetrics.height(forLineLimit: lineLimit)
            #expect(
                abs(box - expected) <= 1,
                "a \(lineLimit)-line field drew a \(box)pt box; the metrics say \(expected)pt")
        }
    }

    /// The label plus the gap under it, measured once so the field test can subtract it.
    private static var measuredFieldLabelBlockHeight: CGFloat {
        let label = Text("About")
            .font(.subheadline.weight(.semibold))
            .frame(width: OnboardingLayout.contentWidth, alignment: .leading)
        let height = ImageRenderer(content: label).nsImage?.size.height ?? 0
        return height + WNInputMetrics.labelSpacing
    }

    /// A capsule field and the rounded box under it agree on their corner. Asserted on the metric
    /// rather than on pixels because the metric is the whole mechanism: `WNInput`
    /// reads the capsule's radius from the single-line height, and the two only look like one
    /// family while that stays true.
    @Test func bothSignUpFieldsShareOneCorner() {
        #expect(WNInputMetrics.multilineCornerRadius == WNInputMetrics.singleLineHeight / 2)
    }

    // MARK: - What the sign-up draft makes of what is in it

    /// A name is the bar, and it is the same bar Flutter's `signup_create_profile_button` sets.
    /// Whitespace is not a name: without the trim, a space bar press would enable a button that
    /// publishes a profile with a blank `display_name`.
    @Test func aNameIsTheOnlyThingSignUpInsistsOn() {
        #expect(SignUpDraft().isSubmittable == false)
        #expect(SignUpDraft(displayName: "   \n\t ").isSubmittable == false)
        #expect(SignUpDraft(displayName: "Marmota").isSubmittable)
        // Everything else is optional — a name alone is enough.
        #expect(SignUpDraft(displayName: " Marmota ").trimmedDisplayName == "Marmota")
        #expect(SignUpDraft(displayName: "Marmota", about: "  ").trimmedAbout.isEmpty)
    }

    /// `SignUpProfileImage` sits in observable state that SwiftUI diffs on every keystroke in the
    /// name field, and it carries the whole image. The synthesized `Equatable` would compare those
    /// bytes; this one compares the digest. A regression is invisible — the pane still works — and
    /// costs a multi-megabyte `memcmp` per character typed.
    @Test func aStagedPhotoComparesByDigestNotByBytes() {
        let bytes = Data(repeating: 0xAB, count: 4096)
        let first = SignUpProfileImage(attachment: Self.imageAttachment(bytes))
        let second = SignUpProfileImage(attachment: Self.imageAttachment(bytes))
        let other = SignUpProfileImage(attachment: Self.imageAttachment(Data(repeating: 0xCD, count: 4096)))

        // Same bytes, different `PendingMediaAttachment` ids: equal, because the digest is equal.
        #expect(first == second)
        #expect(first != other)
        #expect(first.preview.id == second.preview.id)
    }

    private static func imageAttachment(_ data: Data) -> PendingMediaAttachment {
        PendingMediaAttachment(fileName: "avatar.png", mediaType: "image/png", data: data, dim: nil)
    }

    /// A workspace on the sign-up pane, with the fields empty — the state the pane is in when it
    /// opens, and its shortest: a name long enough to wrap would make the pane taller, and the
    /// field it wraps in is one line either way.
    @MainActor
    private static func signUpWorkspace() -> WorkspaceState {
        let workspace = WorkspaceState(
            appActivityProvider: { false },
            conversationWindowVisibilityProvider: { false }
        )
        workspace.authenticationMode = .signUp
        return workspace
    }

    // MARK: - Rendering helpers

    /// Rasterize `content` in `appearance`.
    ///
    /// **Both** halves of the appearance have to be set, and this is the part that is easy to get
    /// wrong: `performAsCurrentDrawingAppearance` switches what `NSColor` dynamic providers
    /// resolve to, but a `Color(nsColor:)` inside a SwiftUI body is resolved by SwiftUI against
    /// `\.colorScheme` instead. Setting only the `NSAppearance` renders the whole palette in its
    /// light values under a dark appearance — which is exactly the "mark is invisible in dark
    /// mode" defect this suite is here to catch, so a helper that reproduced it would report the
    /// bug against every render including the correct ones.
    private static func rasterize<Content: View>(
        appearance: NSAppearance.Name,
        @ViewBuilder content: () -> Content
    ) throws -> NSBitmapImageRep {
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let renderer = ImageRenderer(content: content().environment(\.colorScheme, scheme))
        renderer.scale = renderScale

        var image: NSImage?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            image = renderer.nsImage
        }

        let tiff = try #require(image?.tiffRepresentation)
        return try #require(NSBitmapImageRep(data: tiff))
    }

    /// Luminances along a horizontal line through the vertical centre of a button drawn in the
    /// middle of a `backgroundPrimary` pane, walking from the pane's margin inwards across the
    /// button's left edge.
    ///
    /// The vertical centre is the one row where a rounded rectangle's edge is a straight vertical
    /// line, so a stroke there is a solid column of pixels rather than an antialiased curve.
    private static func edgeScanline(ringed: Bool) throws -> [CGFloat] {
        let pane = OnboardingActionButton(title: "Sign In", tier: .secondary) {}
            .onboardingPaneControls()
            .overlay {
                if ringed { Self.ringOverlay(.capsule, for: .extraLarge) }
            }
            .frame(width: 360)
            .frame(width: 400, height: 84)
            .background { MessagesWindowBackground() }

        let rep = try rasterize(appearance: .aqua) { pane }
        let midY = rep.pixelsHigh / 2

        // 20pt of margin each side at scale 2: the button's left edge is at pixel 40. Sample the
        // four pixels before it and the four after.
        return try (36...44).map { x in
            let pixel = try #require(rep.colorAt(x: x, y: midY)?.usingColorSpace(.sRGB))
            return pixel.brightnessComponent
        }
    }

    /// How far in from the left edge, in points, a button's ground starts 6pt below its top edge.
    ///
    /// Probes `.primary` (opaque monochrome `.borderedProminent`) so `alphaComponent` reads the
    /// native `buttonBorderShape` directly in `ImageRenderer`.
    private static func leftEdgeOnset(in rep: NSBitmapImageRep) throws -> CGFloat {
        let top =
            (0..<rep.pixelsHigh).first { y in
                (0..<rep.pixelsWide).contains { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }
            } ?? 0
        let row = top + Int(6 * Self.renderScale)

        for x in 0..<rep.pixelsWide {
            guard let pixel = rep.colorAt(x: x, y: row)?.usingColorSpace(.sRGB) else { continue }
            if pixel.alphaComponent > 0.5 { return CGFloat(x) / Self.renderScale }
        }

        Issue.record("nothing was drawn on the row the probe reads")
        return .infinity
    }

    /// How many pixel rows carry anything opaque: the drawn shape's height.
    private static func inkedRowSpan(in rep: NSBitmapImageRep) -> Int {
        (0..<rep.pixelsHigh).filter { y in
            (0..<rep.pixelsWide).contains { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }
        }.count
    }

    /// Everything here rasterizes at 2×, so a probe can convert pixels back to points.
    private static let renderScale: CGFloat = 2

    private static func channelDistance(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        max(
            abs(lhs.redComponent - rhs.redComponent),
            max(
                abs(lhs.greenComponent - rhs.greenComponent),
                abs(lhs.blueComponent - rhs.blueComponent)))
    }
}

/// What the onboarding scaffold's content reads from the environment, written by
/// `OnboardingControlEnvironmentProbe` as it is laid out.
@MainActor private final class OnboardingControlEnvironmentRecorder {
    var shape: WNButtonShape?
    var controlSize: ControlSize?

    func record(shape: WNButtonShape, controlSize: ControlSize) {
        self.shape = shape
        self.controlSize = controlSize
    }
}

/// Stands where a pane's controls stand and reports the shape and size they would be drawn at.
private struct OnboardingControlEnvironmentProbe: View {
    @Environment(\.wnButtonShape) private var shape
    @Environment(\.controlSize) private var controlSize
    let recorder: OnboardingControlEnvironmentRecorder

    var body: some View {
        let _ = recorder.record(shape: shape, controlSize: controlSize)
        Color.clear.frame(width: 1, height: 1)
    }
}
