import SwiftUI

/// The compact window replaces the traffic lights with the same Close as Welcome.
/// A launch into a saved account keeps its regular window and splash.
struct OnboardingEntryCard: ViewModifier {
    @Environment(\.isStandaloneOnboarding) private var isStandalone
    let isOffline: Bool
    var scrollsIndependently = false

    func body(content: Content) -> some View {
        if isStandalone {
            OnboardingCard {
                VStack(spacing: 0) {
                    OnboardingCardHeader(exit: .closeWindow { ConversationWindowIdentity.window?.performClose(nil) })
                        .padding([.top, .horizontal], OnboardingLayout.cardEdgeInset)
                    if scrollsIndependently {
                        // The profile chooser owns the scroll view containing its rows and Add Profile.
                        content
                    } else {
                        OnboardingCardScroll { _ in
                            content
                                .frame(width: OnboardingLayout.contentWidth)
                                .padding(.vertical, OnboardingLayout.cardBottomInset)
                        }
                    }
                }
            }
            .environment(\.onboardingCardIsOffline, isOffline)
        } else {
            content
        }
    }
}

#Preview {
    ProgressView()
        .modifier(OnboardingEntryCard(isOffline: true))
        .environment(\.isStandaloneOnboarding, true)
}
