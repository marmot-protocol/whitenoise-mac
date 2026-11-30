//
//  ProfileImageSourceMenu.swift
//  whitenoise-mac
//
//  Where a profile picture can come from, hung off the avatar that will wear it.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The avatar, as the menu of places a picture can come from.
///
/// This is `wn-ios-prototype`'s `SignUpView` menu — **Choose from Photos**, **Choose from Files**,
/// **Find Image on Web** — minus the source a Mac does not have. There is no camera roll here and
/// no camera, so the phone's first entry collapses into the second: a file on this machine, or an
/// image found on the web. Two sources, named the way the prototype names them.
///
/// Splitting the two apart is what lets the sheet behind **Find image on web** become the
/// prototype's web picker rather than a hybrid — see `ProfileImagePickerSheet`. Files never needed
/// the sheet: the system's open panel *is* the picker, and routing it through a window that then
/// has to be dismissed only put a step in front of it.
///
/// **Why a popover and not a `Menu`.** A `Menu` on macOS coerces its label into a *menu title*: an
/// avatar handed to one comes out as the badge glyph and the monogram letter set side by side in
/// menu-title type, with the circle, the ring, and the layout all discarded. It renders that way
/// under every menu style, and `ImageRenderer` cannot show it — a `Menu` rasterizes as the
/// unsupported-view placeholder, so this is only visible by running the app. A `Button` keeps the
/// label exactly as written, and the popover carries the same two rows.
///
/// `destination` is the same one `WorkspaceState.ProfileImagePickerDestination` carries, because
/// the file path skips `presentProfileImagePicker(destination:)` and has to say where the bytes
/// land some other way.
struct ProfileImageSourceMenu<Label: View>: View {
    /// How the control that opens the source list is drawn.
    ///
    /// Two, because the two screens that pick a profile picture ask for the affordance in two
    /// different shapes and both shapes come from the same place. Settings → Profile hangs it off
    /// the avatar — the label *is* the picture, so the control has no chrome of its own and
    /// borrows its name from `help`. The sign-up pane puts a pill under the avatar, which is what
    /// `wn-ios-prototype`'s `SignUpView` does: its menu hangs off a `Text("Add Photo")` /
    /// `Text("Change Photo")` button rather than off the face above it.
    enum Appearance {
        /// The label draws itself; this adds nothing but a hit area. Settings → Profile.
        case avatar
        /// A push button whose label is its own words, wearing whichever tier the screen around it
        /// asked for. The sign-up hero.
        ///
        /// **This case names no style on purpose.** Not because there are two secondary tiers to
        /// choose between any more — there is one, `.wnSecondaryButtonStyle()` — but because naming
        /// it here would be a second copy of a decision `OnboardingActionTier` already owns. Leaving
        /// it out lets the caller hand the tier over: `OnboardingSignUpAvatar` does, with
        /// `.onboardingActionTier(.secondary)`. The capsule comes from `wnButtonShape` in the
        /// environment, which the pane sets for all of them at once.
        case pushButton
        /// A pull-down push button whose label is its own words, opening the system menu of the two
        /// sources. Settings → Profile's **Add Photo** / **Change Photo** button. Like `pushButton`
        /// it names no tier and draws through the one the screen hands down.
        case menu
    }

    @Environment(WorkspaceState.self) private var workspace

    let destination: WorkspaceState.ProfileImagePickerDestination
    var appearance: Appearance = .avatar
    var isEnabled = true
    @ViewBuilder var label: () -> Label

    @State private var isSourceListPresented = false
    @State private var isFileImporterPresented = false
    @State private var filePickerAccountId: String?
    @State private var cropModel: AvatarCropViewModel?

    var body: some View {
        control
            .disabled(!isEnabled)
            // Only the two popover appearances raise this; the menu lists the sources itself.
            .popover(isPresented: $isSourceListPresented, arrowEdge: .bottom) {
                ProfileImageSourceList(chooseFile: chooseFile, findOnWeb: showWebPicker)
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    cropFile(at: url)
                case .failure(let error):
                    let message = UserFacingError.message(for: error)
                    switch destination {
                    case .activeAccount:
                        workspace.setSettingsError(message)
                    case .signUpDraft:
                        workspace.reportUserActionError(message)
                    }
                }
            }
            .avatarCropSheet($cropModel)
    }

    /// The button, wearing whichever of the two appearances was asked for.
    ///
    /// The push button needs no `help` and no `accessibilityLabel`: its label already says what
    /// pressing it does, and adding either would only repeat that word for word — once as a
    /// tooltip over a button that is already legible, and once as a VoiceOver name that overrides
    /// the one the title supplies. It takes no `buttonStyle` either; see `Appearance.pushButton`.
    @ViewBuilder
    private var control: some View {
        switch appearance {
        case .avatar:
            button
                .buttonStyle(.plain)
                .help(L10n.string("Change profile image"))
                .accessibilityLabel(L10n.string("Change profile image"))
        case .pushButton:
            button
        case .menu:
            ProfileImageSourcePullDown(chooseFile: chooseFile, findOnWeb: showWebPicker, label: label)
        }
    }

    private var button: some View {
        Button {
            isSourceListPresented = true
        } label: {
            label()
        }
    }

    private func chooseFile() {
        isSourceListPresented = false
        filePickerAccountId = destination == .activeAccount ? workspace.activeAccountId : nil
        guard workspace.prepareProfileImageDestination(destination) else {
            filePickerAccountId = nil
            return
        }
        isFileImporterPresented = true
    }

    /// Opens the picked file in the crop editor. The destination is claimed again at commit time,
    /// because the web picker can point the shared machinery elsewhere while this sheet is open.
    /// It is not claimed at all while something else is saving there, so the editor can stay open
    /// over the wait instead of closing on a picture that was never saved.
    private func cropFile(at url: URL) {
        let destination = destination
        let expectedAccountId = destination == .activeAccount ? filePickerAccountId : nil
        filePickerAccountId = nil
        if destination == .activeAccount {
            guard let expectedAccountId, workspace.activeAccountId == expectedAccountId else { return }
        }
        cropModel = AvatarCropViewModel(
            loadData: { try await AvatarImageCropSource.data(fromFileURL: url) },
            commit: { [workspace] data in
                if let expectedAccountId, workspace.activeAccountId != expectedAccountId { return }
                let isSigningUp = destination == .signUpDraft && workspace.isAuthenticating
                guard !workspace.isUploadingProfileImage, !isSigningUp else {
                    throw AvatarImageCropper.CommitError.busy
                }
                guard workspace.prepareProfileImageDestination(destination) else { return }
                try await workspace.setProfileImage(croppedImageData: data, expectedAccountId: expectedAccountId)
            }
        )
    }

    private func showWebPicker() {
        isSourceListPresented = false
        switch destination {
        case .activeAccount:
            workspace.showProfileImagePicker()
        case .signUpDraft:
            workspace.showSignUpImagePicker()
        }
    }
}

/// The two sources as a native pull-down: a push button that opens the system's menu, with
/// title-case items that end in an ellipsis because each opens a further window.
///
/// A `Button` rather than a SwiftUI `Menu`: inside a grouped form, macOS draws a menu button the
/// way System Settings draws its pop-ups — the title as plain text beside a small chevron chip,
/// with the bezel only while it is pressed — whatever button style it is handed. A push button
/// keeps the neutral capsule at rest like the other Settings buttons, and the menu it opens is
/// still AppKit's own, with its highlight and keyboard handling.
private struct ProfileImageSourcePullDown<Label: View>: View {
    let chooseFile: () -> Void
    let findOnWeb: () -> Void
    @ViewBuilder var label: () -> Label

    @State private var anchor = ProfileImageSourceMenuAnchor()

    var body: some View {
        Button {
            anchor.popUp(chooseFile: chooseFile, findOnWeb: findOnWeb)
        } label: {
            HStack(spacing: 6) {
                label()
                // The pull-down indicator, inside the capsule with the title.
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .background(ProfileImageSourceMenuAnchorView(anchor: anchor))
        .fixedSize()
    }
}

/// Holds the AppKit view the source menu is positioned from, and builds and runs the menu.
@MainActor
private final class ProfileImageSourceMenuAnchor {
    weak var view: NSView?

    /// The gap between the anchor's bottom edge and the menu. Larger than the visible gap a
    /// pull-down leaves, because the capsule's bezel draws a few points past the frame the anchor
    /// measures; at 4 the menu's top edge landed on the capsule's bottom edge.
    private static let gap: CGFloat = 8

    func popUp(chooseFile: @escaping () -> Void, findOnWeb: @escaping () -> Void) {
        guard let view else { return }
        let target = ProfileImageSourceMenuTarget(actions: [chooseFile, findOnWeb])
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, title) in [L10n.string("Choose File…"), L10n.string("Find Image on Web…")].enumerated() {
            let item = NSMenuItem(
                title: title,
                action: #selector(ProfileImageSourceMenuTarget.choose(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.tag = index
            menu.addItem(item)
        }
        // Top-left of the menu, in the anchor view's own coordinates: below the button, at its
        // leading edge.
        let location = NSPoint(
            x: view.bounds.minX,
            y: view.isFlipped ? view.bounds.maxY + Self.gap : view.bounds.minY - Self.gap
        )
        // Tracking is synchronous, so `target` stays alive for the whole menu.
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: location, in: view)
        }
    }
}

/// The menu items' target: runs the chosen source's action.
@MainActor
private final class ProfileImageSourceMenuTarget: NSObject {
    let actions: [() -> Void]

    init(actions: [() -> Void]) {
        self.actions = actions
    }

    @objc func choose(_ item: NSMenuItem) {
        guard actions.indices.contains(item.tag) else { return }
        actions[item.tag]()
    }
}

/// A zero-content view behind the button, so the menu can be positioned from its frame.
private struct ProfileImageSourceMenuAnchorView: NSViewRepresentable {
    let anchor: ProfileImageSourceMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

#Preview("Pull-down") {
    Form {
        ProfileImageSourcePullDown(chooseFile: {}, findOnWeb: {}) {
            Text(L10n.string("Add Photo"))
        }
        .wnSecondaryButtonStyle()
        .wnSettingsRowButton()
    }
    .formStyle(.grouped)
    .frame(width: 360)
}

/// The two sources, as the popover draws them.
///
/// Sized explicitly: a popover with no width takes the system's minimum content size — 312x237 on
/// this OS — which is a dialog-sized card around two rows of text.
struct ProfileImageSourceList: View {
    let chooseFile: () -> Void
    let findOnWeb: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ProfileImageSourceButton(
                title: L10n.string("Choose from Files"),
                systemImage: "folder",
                action: chooseFile
            )

            ProfileImageSourceButton(
                title: L10n.string("Find image on web"),
                systemImage: "globe",
                action: findOnWeb
            )
        }
        .padding(6)
        .frame(width: Self.width)
    }

    /// Wide enough for the longest of the two titles in every language the app ships, which is
    /// Russian's "Найти изображение в интернете" at 198pt in the 12pt medium face — measured with
    /// `NSString.size(withAttributes:)` rather than eyeballed against the English, which is 80pt
    /// shorter. Plus the 16pt symbol gutter, its 8pt gap, the row's 16pt padding, and the list's
    /// own 12pt.
    static let width: CGFloat = 252
}

/// One row of the source popover, drawn to read as a menu item: a symbol in a fixed gutter so the
/// two titles line up, and a highlight that follows the pointer.
private struct ProfileImageSourceButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.subheadline)
                    .frame(width: 16)

                Text(title)
                    .font(.subheadline)

                Spacer(minLength: 0)
            }
            .foregroundStyle(WNColor.backgroundContentPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovering ? WNColor.fillSecondaryHover : .clear,
                in: .rect(cornerRadius: 6)
            )
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
