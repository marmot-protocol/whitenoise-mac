//
//  ProfileImageSourceMenu.swift
//  whitenoise-mac
//
//  Where a profile picture can come from, hung off the avatar that will wear it.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Lets sign-up and Settings choose a profile photo from a file or the web.
struct ProfileImageSourceMenu<Label: View>: View {
    @Environment(WorkspaceState.self) private var workspace

    let destination: WorkspaceState.ProfileImagePickerDestination
    var isEnabled = true
    var removePhoto: (() -> Void)?
    var draftCrop: Binding<AvatarCropViewModel?>?
    var draftPhotoError: Binding<String?>?
    @ViewBuilder var label: () -> Label

    @State private var isFileImporterPresented = false
    @State private var filePickerAccountId: String?
    @State private var cropModel: AvatarCropViewModel?

    var body: some View {
        ProfileImageSourcePullDown(chooseFile: chooseFile, findOnWeb: findOnWeb, removePhoto: removePhoto, label: label)
            .disabled(!isEnabled)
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
                    switch destination {
                    case .activeAccount:
                        workspace.setSettingsError(UserFacingError.message(for: error))
                    case .signUpDraft:
                        draftPhotoError?.wrappedValue = OnboardingPhotoImport.message(for: error)
                    }
                }
            }
            .avatarCropSheet($cropModel)
    }

    private func chooseFile() {
        switch destination {
        case .activeAccount:
            filePickerAccountId = workspace.activeAccountId
            guard workspace.prepareProfileImageDestination(destination) else {
                filePickerAccountId = nil
                return
            }
        case .signUpDraft:
            // Preparing the destination clears the last submission error. Wait for the crop
            // commit so cancelling the panel or failing to import a file keeps that error.
            guard workspace.authenticationMode == .signUp, !workspace.isAuthenticating,
                !workspace.isUploadingProfileImage
            else { return }
            draftPhotoError?.wrappedValue = nil
        }
        isFileImporterPresented = true
    }

    /// Opens the picked file in the crop editor. The destination is claimed at commit time,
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
        let editor = AvatarCropViewModel(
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
        if let draftCrop, destination == .signUpDraft {
            draftCrop.wrappedValue = editor
        } else {
            cropModel = editor
        }
    }

    private func findOnWeb() {
        switch destination {
        case .activeAccount:
            workspace.showProfileImagePicker()
        case .signUpDraft:
            draftPhotoError?.wrappedValue = nil
            workspace.showSignUpImagePicker()
        }
    }
}

/// The available sources in a native pull-down, with removal in its own group for draft photos.
///
/// A `Button` rather than a SwiftUI `Menu`: inside a grouped form, macOS draws a menu button the
/// way System Settings draws its pop-ups — the title as plain text beside a small chevron chip,
/// with the bezel only while it is pressed — whatever button style it is handed. A push button
/// keeps the neutral capsule at rest like the other Settings buttons, and the menu it opens is
/// still AppKit's own, with its highlight and keyboard handling.
struct ProfileImageSourcePullDown<Label: View>: View {
    let chooseFile: () -> Void
    var findOnWeb: (() -> Void)?
    var removePhoto: (() -> Void)?
    @ViewBuilder var label: () -> Label

    @State private var anchor = ProfileImageSourceMenuAnchor()

    var body: some View {
        Button {
            anchor.popUp(chooseFile: chooseFile, findOnWeb: findOnWeb, removePhoto: removePhoto)
        } label: {
            ProfileImageSourcePullDownLabel(title: label)
        }
        .background(ProfileImageSourceMenuAnchorView(anchor: anchor))
        .fixedSize()
    }
}

/// The pull-down's title and its indicator.
///
/// Disabled, it names its own colour on both, inside the button: the system's disabled label is
/// barely legible on glass in Light, and a colour set outside the button is dimmed again.
struct ProfileImageSourcePullDownLabel<Title: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @ViewBuilder var title: () -> Title

    var body: some View {
        HStack(spacing: 6) {
            title()
            // The pull-down indicator, inside the capsule with the title.
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(isEnabled ? AnyShapeStyle(.foreground) : AnyShapeStyle(WNColor.fillContentDisabled))
    }
}

#Preview("Pull-down label") {
    HStack {
        Button {
        } label: {
            ProfileImageSourcePullDownLabel { Text(verbatim: "Add Photo") }
        }
        Button {
        } label: {
            ProfileImageSourcePullDownLabel { Text(verbatim: "Add Photo") }
        }
        .disabled(true)
    }
    .onboardingActionTier(.secondary)
    .padding()
}

/// Holds the AppKit view the source menu is positioned from, and builds and runs the menu.
@MainActor
private final class ProfileImageSourceMenuAnchor {
    weak var view: NSView?

    /// The gap between the anchor's bottom edge and the menu. Larger than the visible gap a
    /// pull-down leaves, because the capsule's bezel draws a few points past the frame the anchor
    /// measures; at 4 the menu's top edge landed on the capsule's bottom edge.
    private static let gap: CGFloat = 8

    func popUp(chooseFile: @escaping () -> Void, findOnWeb: (() -> Void)?, removePhoto: (() -> Void)?) {
        guard let view else { return }
        let target = ProfileImageSourceMenuTarget()
        let menu = NSMenu()
        menu.autoenablesItems = false
        target.addItem(L10n.string("Choose File…"), to: menu, action: chooseFile)
        if let findOnWeb {
            target.addItem(L10n.string("Find Image on Web…"), to: menu, action: findOnWeb)
        }
        if let removePhoto {
            menu.addItem(.separator())
            target.addItem(L10n.string("Remove Photo"), to: menu, action: removePhoto)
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

/// Each item gets its action's index, independent of separators and optional sources.
@MainActor
private final class ProfileImageSourceMenuTarget: NSObject {
    private var actions: [() -> Void] = []

    func addItem(_ title: String, to menu: NSMenu, action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.tag = actions.count
        actions.append(action)
        menu.addItem(item)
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
