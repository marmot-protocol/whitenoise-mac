import AppKit
import SwiftUI

/// Transient confirmation for an attachment download, pinned to the window's bottom-leading
/// corner beside the report and refused-change toasts, in the same chrome.
///
/// The right-click menu and the gallery have no control of their own to report in, and a
/// remembered folder takes the file without any panel, so this is their only feedback — and, for
/// every entry point, the only way back to what was saved, through Show in Finder. Unlike its
/// neighbours it takes clicks, but only on the card itself: the padding around it never does.
struct MediaDownloadToast: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: MediaDownloadNoticesViewModel?
    /// The timer holds while the pointer is on the card or the toast has keyboard or VoiceOver
    /// focus, so Show in Finder is still there when the user reaches it.
    @State private var isHovering = false
    @State private var isToastFocused = false

    private var isHeld: Bool {
        isHovering || isToastFocused
    }

    var body: some View {
        Group {
            if let model, let notice = model.notice {
                MediaDownloadToastContent(notice: notice) { isToastFocused = $0 }
                    .onHover { isHovering = $0 }
                    .onDisappear {
                        isHovering = false
                        isToastFocused = false
                    }
                    .padding(.leading, 16)
                    .padding(.bottom, 16)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                    // A new notice (another gesture folded in), or the pointer or focus leaving,
                    // restarts it.
                    .task(id: MediaDownloadToastTimer(noticeID: notice.id, isHeld: isHeld)) {
                        guard !isHeld else { return }
                        try? await Task.sleep(for: MediaDownloadNoticesViewModel.displayDuration)
                        // SwiftUI cancels this task on the next update, not when the state changes,
                        // so a hover or focus arriving just as the timer wakes must not dismiss it.
                        // `dismissNotice` ignores a notice that has since been replaced.
                        guard !Task.isCancelled, !isHeld else { return }
                        model.dismissNotice(notice.id)
                    }
            }
        }
        .animation(reduceMotion ? .none : .smooth(duration: 0.2), value: model?.notice)
    }
}

private struct MediaDownloadToastTimer: Equatable {
    let noticeID: MediaDownloadNotice.ID
    let isHeld: Bool
}

struct MediaDownloadToastContent: View {
    @Environment(\.locale) private var locale
    @FocusState private var isButtonKeyboardFocused: Bool
    @AccessibilityFocusState private var isButtonAccessibilityFocused: Bool
    /// VoiceOver reads the status before it reaches the button, so focus there holds the toast too.
    @AccessibilityFocusState private var isStatusAccessibilityFocused: Bool
    let notice: MediaDownloadNotice
    /// Whether the toast holds keyboard or VoiceOver focus.
    var focusChanged: (Bool) -> Void = { _ in }

    private var isFocused: Bool {
        isButtonKeyboardFocused || isButtonAccessibilityFocused || isStatusAccessibilityFocused
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: notice.hasFailures ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(
                    notice.hasFailures ? WNColor.intentionWarningContent : WNColor.intentionSuccessContent
                )
                // Decorative: the sentence beside it already says whether anything failed.
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                if notice.savedCount > 0 {
                    Text(L10n.plural("%lld files downloaded", Int64(notice.savedCount), locale: locale))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
                if notice.hasFailures {
                    // The headline when nothing was saved; under the saved count otherwise.
                    Text(L10n.plural("%lld files couldn't be downloaded", Int64(notice.failedCount), locale: locale))
                        .font(notice.savedCount > 0 ? .caption : .subheadline.weight(.medium))
                        .foregroundStyle(notice.savedCount > 0 ? .secondary : .primary)
                    if let location = notice.failedChat?.downloadFailureLocation(locale: locale) {
                        Text(location)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityFocused($isStatusAccessibilityFocused)

            if !notice.savedFileURLs.isEmpty {
                Button(L10n.string("Show in Finder", locale: locale)) {
                    NSWorkspace.shared.activateFileViewerSelecting(notice.savedFileURLs)
                }
                .buttonStyle(.link)
                .font(.subheadline)
                .focused($isButtonKeyboardFocused)
                .accessibilityFocused($isButtonAccessibilityFocused)
            }
        }
        .onChange(of: isFocused) { _, focused in focusChanged(focused) }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // Material first, cap second: capping before the background would paint a full-width card
        // behind "1 file downloaded".
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WNColor.borderTertiary, lineWidth: 1)
        }
        .frame(maxWidth: 360, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

#Preview("Downloaded") {
    MediaDownloadToastContent(
        notice: MediaDownloadNotice(
            id: UUID(),
            savedFileURLs: [URL(filePath: "/Users/preview/Downloads/photo.jpg")],
            failedCount: 0,
            failedChatIds: [],
            failedChat: nil
        )
    )
    .padding()
}

#Preview("Partly failed in another chat") {
    MediaDownloadToastContent(
        notice: MediaDownloadNotice(
            id: UUID(),
            savedFileURLs: [URL(filePath: "/Users/preview/Downloads/photo.jpg")],
            failedCount: 1,
            failedChatIds: ["group"],
            failedChat: .namedGroup("Weekend plans")
        )
    )
    .padding()
}

#Preview("Failed") {
    MediaDownloadToastContent(
        notice: MediaDownloadNotice(
            id: UUID(),
            savedFileURLs: [],
            failedCount: 2,
            failedChatIds: ["direct"],
            failedChat: .directChat(peerName: "Alice")
        )
    )
    .padding()
}
