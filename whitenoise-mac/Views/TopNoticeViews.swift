//
//  TopNoticeViews.swift
//  whitenoise-mac
//
//  The notices that belong to the window rather than to a screen: they are true
//  wherever the user happens to be, so they hang off the shell's top edge
//  instead of being repeated on each surface.
//
//  The two are shaped by how long each of them is true. Being offline is a standing
//  condition with no dismiss button, so it is laid out in the pane's top safe area, below the
//  title or conversation header, as a small bubble the content starts under — never floating
//  over the header for as long as the network stays down. A background-task failure is
//  transient and dismissible, so it floats over the transcript. In the standalone onboarding
//  window it sits below Close or Back to leave the mark and fields clear.
//

import SwiftUI

/// "Waiting for internet connection"
///
/// A capsule centred under the pane's title or conversation header, on the same control layer as
/// the toolbar's glass controls, rather than a full-width warning band: a band reads as the window
/// being broken, while the condition only means new messages wait until the network returns —
/// reading, scrolling and drafting all keep working (E06). The hosts place it in a top safe-area
/// inset, so the content starts below it instead of being covered by it.
///
/// It is not interactive, so it lets clicks through to whatever scrolls beneath it.
struct OfflineNoticeBubble: View {
    /// What the bubble stands on.
    enum Ground {
        /// A pane whose content can scroll beneath the bubble.
        case pane
        /// The onboarding card, which is one flat colour.
        case card
    }

    @Environment(\.locale) private var locale
    var ground = Ground.pane

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(L10n.string("Waiting for internet connection", locale: locale))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background { OfflineNoticeBubbleBackground(ground: ground) }
        .accessibilityElement(children: .combine)
        // Centred, with room on both sides so a narrow pane truncates the wording instead of
        // running the capsule into the pane's edges.
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, MessagesLayout.offlineNoticeBubbleTopPadding)
        .padding(.bottom, MessagesLayout.offlineNoticeBubbleBottomPadding)
        .allowsHitTesting(false)
    }
}

/// On a pane, Liquid Glass on macOS 26, like the toolbar controls above it; before that, a material capsule
/// with a hairline edge and a soft shadow so it still lifts off the transcript.
///
/// On the card, a solid system fill. Glass has nothing to refract there, and over the flat Dark card
/// it comes out a shade darker than the card itself, so the notice read as loose text, not a pill.
private struct OfflineNoticeBubbleBackground: View {
    @Environment(\.displayScale) private var displayScale
    let ground: OfflineNoticeBubble.Ground

    var body: some View {
        if ground == .card {
            Capsule(style: .continuous)
                .fill(Color(nsColor: .secondarySystemFill))
        } else if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: Capsule(style: .continuous))
        } else {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(WNColor.borderTertiary, lineWidth: 1 / max(displayScale, 1))
                }
                .shadow(color: WNColor.shadow.opacity(0.08), radius: 6, y: 2)
        }
    }
}

/// A queued chat link or a failure from a background task such as read-marking.
///
/// Background failures stay separate from form errors so a failure doesn't read as a
/// rejection of the button the user just pressed.
struct BackgroundStatusBanner: View {
    @Environment(\.isStandaloneOnboarding) private var isStandalone
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let chatLinkNotice: ChatLinkNoticeViewModel

    private var showsChatLink: Bool {
        chatLinkNotice.showsBanner(in: workspace)
    }

    private var visibleStatus: String? {
        showsChatLink ? L10n.string("Chat link received.", locale: locale) : workspace.backgroundStatus
    }

    @ViewBuilder
    private func banner(for status: String, onDismiss: @escaping () -> Void) -> some View {
        if showsChatLink {
            let dismiss = WNCalloutAction(title: L10n.string("Dismiss", locale: locale), perform: onDismiss)
            let reminder = WNInlineCallout(
                title: nil, message: status, intent: .primary, systemImage: "link",
                dismiss: dismiss, alignment: .center, detailColor: .primary
            )
            // Keep Dismiss beside short translations. Longer ones wrap within the banner.
            let shape = RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
            let floating = ViewThatFits(in: .horizontal) {
                reminder.fixedSize(horizontal: true, vertical: false)
                reminder
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: shape)
            .overlay { shape.strokeBorder(WNColor.borderTertiary, lineWidth: 1) }
            .shadow(color: WNColor.shadow.opacity(0.08), radius: 8, y: 2)

            // Measure the full banner width so even short messages use the flat notice
            // in the chooser's narrow header. The material stays fitted to the text.
            let bannerWidth: CGFloat = 520
            ViewThatFits(in: .horizontal) {
                floating.frame(width: bannerWidth)
                OnboardingChatLinkNotice(message: status, dismiss: dismiss)
            }
        } else {
            BackgroundStatusBannerContent(status: status, onDismiss: onDismiss)
        }
    }

    var body: some View {
        if let status = visibleStatus {
            banner(for: status) {
                if showsChatLink {
                    chatLinkNotice.dismiss()
                } else {
                    workspace.clearBackgroundStatus()
                }
            }
            // A standalone banner can be the first item in a card without navigation.
            .padding(.top, isStandalone ? OnboardingLayout.cardEdgeInset : 12)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            .animation(reduceMotion ? .none : .smooth(duration: 0.2), value: status)
        }
    }
}

struct BackgroundStatusBannerContent: View {
    @Environment(\.isStandaloneOnboarding) private var isStandalone
    @Environment(\.onboardingCardIsOffline) private var isOffline
    @Environment(\.wnNoteFill) private var noteFill
    let status: String
    let onDismiss: () -> Void

    var body: some View {
        let message = Text(status)
            .font(.subheadline)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        let banner = HStack(alignment: isStandalone ? .top : .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(WNColor.intentionWarningContent)
                .accessibilityHidden(true)
            if isStandalone {
                // Long messages scroll beside Dismiss. When offline, share the space with
                // the pill to keep both notices above the centred loading indicator.
                let noticeHeight = OnboardingLayout.minimumCardHeight / 4
                FittedHeightLayout(maximumHeight: isOffline ? noticeHeight / 2 : noticeHeight) {
                    ViewThatFits(in: .vertical) {
                        message
                        ScrollView {
                            message.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
            } else {
                message
            }
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(L10n.string("Dismiss"))
            .accessibilityLabel(L10n.string("Dismiss"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 520)

        if isStandalone {
            banner
                .background(noteFill, in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous))
        } else {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            banner
                .background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(WNColor.borderTertiary, lineWidth: 1) }
                .shadow(color: WNColor.shadow.opacity(0.08), radius: 8, y: 2)
        }
    }
}

#Preview("Offline notice bubble") {
    OfflineNoticeBubble()
        .frame(width: 600)
        .background(Color(nsColor: .textBackgroundColor))
}

#Preview("Offline notice bubble, narrow pane") {
    OfflineNoticeBubble()
        .frame(width: 220)
        .background(Color(nsColor: .textBackgroundColor))
}

#Preview("Offline notice bubble, card") {
    OfflineNoticeBubble(ground: .card)
        .frame(width: OnboardingLayout.cardWidth)
        .background(Color(nsColor: .windowBackgroundColor))
}

#Preview("Background status banner") {
    BackgroundStatusBannerContent(
        status: "Couldn’t reach your relays. Check your connection and try again.",
        onDismiss: {}
    )
    .padding()
}

#Preview("Background status banner, standalone onboarding") {
    BackgroundStatusBannerContent(
        status: "Couldn’t reach your relays. Check your connection and try again.",
        onDismiss: {}
    )
    .environment(\.isStandaloneOnboarding, true)
    .environment(\.wnNoteFill, WNColor.fillSecondary)
    .frame(width: OnboardingLayout.contentWidth)
    .padding()
    .background(Color(nsColor: .windowBackgroundColor))
}
