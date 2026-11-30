import MarmotKit
import SwiftUI

/// Persistent inline top banner shown to chat admins once every device in the chat supports linked
/// devices (`AccountDevicesActivationFfi.eligible`).
///
/// Sits in the conversation's top notice slot (below Find / `AgentThreadBar`, above the transcript)
/// so it never overlaps messages or the floating composer. Persists across launches until the admin
/// turns linked devices on or explicitly dismisses it; dismissing keeps the option reachable in
/// Group Info.
struct GroupLinkedDevicesReadyBanner: View {
    let model: GroupAccountDevicesViewModel
    var isDisabled = false
    @State private var confirming = false

    var body: some View {
        if model.showsReadyBanner {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.body.weight(.medium))
                        .foregroundStyle(WNColor.backgroundContentPrimary)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string("Linked devices are ready for this chat"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(WNColor.backgroundContentPrimary)
                        // Avoid vertical `fixedSize`: `NavigationSplitView` probes column
                        // min-height at zero width, which wraps vertically-fixed text one
                        // character per line and expands the split view past the window bounds.
                        Text(
                            L10n.string(
                                "Everyone here has updated. Turn it on so members’ linked devices can join."
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        Button {
                            confirming = true
                        } label: {
                            HStack(spacing: 6) {
                                if model.isEnabling {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(L10n.string("Turn On…"))
                            }
                        }
                        .wnPrimaryButtonStyle()
                        .controlSize(.small)
                        .disabled(isDisabled || model.isEnabling)

                        Button {
                            model.dismissBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .disabled(model.isEnabling)
                        .help(L10n.string("Dismiss"))
                        .accessibilityLabel(L10n.string("Dismiss"))
                    }
                }

                if let error = model.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(WNColor.intentionErrorContent)
                        .layoutPriority(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .quaternarySystemFill))
            .overlay(alignment: .bottom) {
                WNColor.borderTertiary
                    .frame(height: 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("conversation.linkedDevicesReadyBanner")
            .confirmationDialog(L10n.string("Turn on linked devices for this chat?"), isPresented: $confirming) {
                Button(L10n.string("Turn On")) {
                    Task { await model.enable() }
                }
            } message: {
                Text(
                    L10n.string(
                        "Each member’s own linked devices can then join this chat without an admin. This can’t be turned off."
                    ))
            }
        }
    }
}

#Preview("Ready") {
    GroupLinkedDevicesReadyBanner(model: .preview(.eligible))
        .frame(width: 600)
}

#Preview("Already enabled (hidden)") {
    GroupLinkedDevicesReadyBanner(model: .preview(.alreadyEnabled))
        .frame(width: 600)
}
