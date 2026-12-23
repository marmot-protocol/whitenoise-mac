//
//  ButtonLabelContrastTests.swift
//  whitenoise-macTests
//

import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// A working or disabled push button keeps a readable label.
///
/// Prominent glass and `.borderedProminent` fade to a light capsule when disabled, whatever their
/// tint, so a label that names the ink fill's content colour (white in Light) vanishes on it. The
/// labels are measured as drawn, because the colours are right on their own and only their pairing
/// with the bezel AppKit picked is wrong.
///
/// `.serialized` and `@MainActor` because these switch `NSAppearance` to rasterize.
@Suite(.serialized) @MainActor struct ButtonLabelContrastTests {
    /// The bar for an in-flight title on the ink-filled button ("Signing In…"). In-flight titles on
    /// the neutral bezel ("Saving…", "Accepting…") are held to `disabledContrast`.
    private static let workingContrast = 4.5
    /// WCAG exempts disabled controls; the app still wants the title read, so it holds them to the
    /// large-text bar.
    private static let disabledContrast = 3.0

    /// The setup steps disable their buttons while a call is out, the working one included.
    @Test(
        arguments: [NSAppearance.Name.aqua, .darkAqua], [OnboardingActionTier.primary, .secondary])
    func aWorkingOnboardingButtonStaysReadableWhenItsCallerDisablesIt(
        appearance: NSAppearance.Name, tier: OnboardingActionTier
    ) throws {
        let contrast = try Self.labelContrast(appearance) {
            OnboardingActionButton(title: "Checking…", tier: tier, isLoading: true) {}
                .disabled(true)
                .controlSize(.extraLarge)
        }
        #expect(
            contrast >= (tier == .primary ? Self.workingContrast : Self.disabledContrast),
            "contrast was \(contrast)")
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aDisabledOnboardingButtonStaysReadable(appearance: NSAppearance.Name) throws {
        let contrast = try Self.labelContrast(appearance) {
            OnboardingActionButton(title: "Sign In") {}
                .disabled(true)
                .controlSize(.extraLarge)
        }
        #expect(contrast >= Self.disabledContrast, "contrast was \(contrast)")
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [true, false])
    func aDisabledSharedButtonStaysReadable(appearance: NSAppearance.Name, isPrimary: Bool) throws {
        let contrast = try Self.labelContrast(appearance) {
            let button = Button {
            } label: {
                Text(verbatim: "Saving…").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .disabled(true)
            if isPrimary {
                button.wnPrimaryButtonStyle()
            } else {
                button.wnSecondaryButtonStyle()
            }
        }
        #expect(contrast >= Self.disabledContrast, "contrast was \(contrast)")
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aDisabledDestructiveButtonStaysReadable(appearance: NSAppearance.Name) throws {
        let contrast = try Self.labelContrast(appearance) {
            Button(role: .destructive) {
            } label: {
                Text(verbatim: "Delete Profile").frame(maxWidth: .infinity)
            }
            .wnDestructiveButtonStyle()
            .controlSize(.large)
            .disabled(true)
        }
        #expect(contrast >= Self.disabledContrast, "contrast was \(contrast)")
    }

    /// Both answers are disabled while either is out, so the working Accept is one of them.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [true, false])
    func anInviteBeingAcceptedStaysReadable(appearance: NSAppearance.Name, usesGlass: Bool) throws {
        let contrast = try Self.labelContrast(appearance, trailingHalf: true) {
            PendingInviteActionButtons(
                accept: {}, decline: { _ in }, isAccepting: true, isDeclining: false, usesGlass: usesGlass
            )
            .controlSize(.extraLarge)
        }
        #expect(contrast >= Self.disabledContrast, "contrast was \(contrast)")
    }

    /// An unavailable Accept (a held invitation) draws the quiet bezel, not white on light grey.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aHeldInvitesAcceptStaysReadable(appearance: NSAppearance.Name) throws {
        let contrast = try Self.labelContrast(appearance, trailingHalf: true) {
            PendingInviteActionButtons(
                accept: {}, decline: { _ in }, isAccepting: false, isDeclining: false, isAcceptDisabled: true,
                usesGlass: true
            )
            .controlSize(.extraLarge)
        }
        #expect(contrast >= Self.disabledContrast, "contrast was \(contrast)")
    }

    /// Sign Up's photo pill is disabled while the profile is being created. Its label alone, because
    /// `ImageRenderer` paints a yellow placeholder for the `NSView` the menu hangs from.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aDisabledSignUpPhotoPillStaysReadable(appearance: NSAppearance.Name) throws {
        let contrast = try Self.pillContrast(appearance) {
            Button {
            } label: {
                ProfileImageSourcePullDownLabel { Text(verbatim: "Add Photo") }
            }
            .onboardingActionTier(.secondary)
            .controlSize(OnboardingLayout.signUpPhotoPillControlSize)
            .disabled(true)
        }
        #expect(contrast >= Self.disabledContrast, "contrast was \(contrast)")
    }

    /// The setup step's photo pill, which stands under the avatar.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aDisabledSetupPhotoPillStaysReadable(appearance: NSAppearance.Name) throws {
        let contrast = try Self.pillContrast(
            appearance, below: OnboardingLayout.signUpAvatarSize + OnboardingLayout.signUpAvatarToPickerSpacing
        ) {
            AccountSetupProfileAvatar(
                avatar: nil, displayName: "", isEnabled: false, choosePhoto: {}, removePhoto: {})
        }
        #expect(contrast >= Self.disabledContrast, "contrast was \(contrast)")
    }

    // MARK: - Helpers

    private static let width: CGFloat = 360
    private static let padding: CGFloat = 8
    private static let scale: CGFloat = 4

    /// The WCAG contrast between a button's bezel and its label's strongest pixel, both as drawn.
    ///
    /// The bezel is sampled left of the centred label. The label is the pixel furthest from it in
    /// the title's own band, which starts right of the spinner so the spinner cannot stand in for it.
    private static func labelContrast<Content: View>(
        _ appearance: NSAppearance.Name, trailingHalf: Bool = false, @ViewBuilder content: () -> Content
    ) throws -> Double {
        let rep = try rasterize(appearance, content: content)

        let start = trailingHalf ? 0.5 : 0
        let span = trailingHalf ? 0.5 : 1
        func column(_ fraction: Double) -> Int { Int(Double(rep.pixelsWide) * (start + span * fraction)) }
        let midY = rep.pixelsHigh / 2
        let bezel = try luminance(rep, x: column(0.2), y: midY)
        var strongest = 1.0
        for x in column(0.5)..<column(0.62) {
            for y in (midY - Int(6 * scale))...(midY + Int(6 * scale)) {
                strongest = max(strongest, contrast(try luminance(rep, x: x, y: y), bezel))
            }
        }
        return strongest
    }

    /// The same measure for a pill that hugs its title, centred `below` points under the top of
    /// `content`. Too narrow for a fixed bezel column, so the bezel is the commonest luminance in
    /// the middle of the pill, which the title's thin strokes never outnumber.
    private static func pillContrast<Content: View>(
        _ appearance: NSAppearance.Name, below: CGFloat = 0, @ViewBuilder content: () -> Content
    ) throws -> Double {
        let rep = try rasterize(appearance, content: content)
        let midX = rep.pixelsWide / 2
        let midY = (Int((padding + below) * scale) + rep.pixelsHigh - Int(padding * scale)) / 2
        var luminances: [Double] = []
        for x in (midX - Int(24 * scale))...(midX + Int(24 * scale)) {
            for y in (midY - Int(6 * scale))...(midY + Int(6 * scale)) {
                luminances.append(try luminance(rep, x: x, y: y))
            }
        }
        let counts = Dictionary(grouping: luminances) { Int($0 * 200) }
        let bezel = try #require(counts.values.max { $0.count < $1.count }?.first)
        return luminances.map { contrast($0, bezel) }.max() ?? 1
    }

    private static func contrast(_ first: Double, _ second: Double) -> Double {
        (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func rasterize<Content: View>(
        _ appearance: NSAppearance.Name, @ViewBuilder content: () -> Content
    ) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(
            content: content()
                .frame(width: width)
                .padding(padding)
                .background(WNColor.backgroundPrimary)
                .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
                .environment(\.appearsActive, true))
        renderer.scale = scale
        var image: NSImage?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance { image = renderer.nsImage }
        let tiff = try #require(image?.tiffRepresentation)
        return try #require(NSBitmapImageRep(data: tiff))
    }

    private static func luminance(_ rep: NSBitmapImageRep, x: Int, y: Int) throws -> Double {
        let color = try #require(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        func linear(_ channel: CGFloat) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }
}
