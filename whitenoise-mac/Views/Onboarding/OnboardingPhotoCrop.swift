import SwiftUI

/// Keep the draft in place when a picked file cannot be decoded. The sheet reuses
/// the decoded image and still commits only when the user accepts the crop.
struct OnboardingPhotoCrop: ViewModifier {
    @Binding var pending: AvatarCropViewModel?
    @Binding var error: String?
    @State private var editor: AvatarCropViewModel?

    func body(content: Content) -> some View {
        content
            .environment(\.pendingPhotoImport, pending == nil ? nil : $pending)
            .task(id: pending?.id) {
                guard let candidate = pending else { return }
                await candidate.load(errorMessage: OnboardingPhotoImport.message)
                guard !Task.isCancelled, pending === candidate else { return }
                pending = nil
                switch candidate.phase {
                case .ready: editor = candidate
                case .failed(let message): error = message
                case .loading: break
                }
            }
            .avatarCropSheet($editor)
    }
}

extension EnvironmentValues {
    @Entry var pendingPhotoImport: Binding<AvatarCropViewModel?>?
}

/// Replace just the picker so typing can continue while a slow file loads.
struct PhotoImportControl: ViewModifier {
    @Environment(\.pendingPhotoImport) private var pending
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        if let pending {
            HStack {
                ProgressView().controlSize(.small)
                Button(L10n.string("Cancel", locale: locale)) { pending.wrappedValue = nil }
            }
        } else {
            content
        }
    }
}
