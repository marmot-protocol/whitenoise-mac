import SwiftUI

extension View {
    /// Both drafts keep import errors under the photo control, aligned with the field labels.
    func onboardingPhotoControl(error: String?) -> some View {
        VStack(spacing: WNInputMetrics.labelSpacing) {
            self
                .onboardingActionTier(.secondary)
                .controlSize(OnboardingLayout.signUpPhotoPillControlSize)

            if let error {
                OnboardingMessageLine(message: error, minimumHeight: 0)
                    .padding(.leading, WNInputMetrics.horizontalPadding)
            }
        }
        .frame(maxWidth: OnboardingLayout.contentWidth)
    }
}
