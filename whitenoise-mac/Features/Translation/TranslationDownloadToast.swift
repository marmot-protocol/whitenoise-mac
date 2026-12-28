import SwiftUI

/// The languages being downloaded for translation, pinned to the window's bottom-leading corner
/// with the other toasts and in their chrome: progress for as long as the download runs, then a
/// confirmation that goes by itself.
///
/// Takes clicks on the card only, for hiding it.
struct TranslationDownloadToast: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: TranslationDownloadsViewModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let model {
                ForEach(model.notices) { notice in
                    TranslationDownloadToastContent(notice: notice) { model.dismissNotice(notice.id) }
                        .padding(.leading, 16)
                        .padding(.bottom, 16)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                        .task(id: notice.stage) {
                            // Progress stays up for as long as there is any.
                            guard notice.stage != .downloading else { return }
                            try? await Task.sleep(for: TranslationDownloadsViewModel.displayDuration)
                            guard !Task.isCancelled else { return }
                            model.dismissNotice(notice.id)
                        }
                }
            }
        }
        .animation(reduceMotion ? .none : .smooth(duration: 0.2), value: model?.notices)
    }
}

struct TranslationDownloadToastContent: View {
    @Environment(\.locale) private var locale
    let notice: TranslationDownloadNotice
    let onDismiss: () -> Void

    var body: some View {
        let message = Self.message(for: notice, locale: locale)
        HStack(alignment: .center, spacing: 8) {
            TranslationDownloadStageIcon(stage: notice.stage)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(L10n.string("Dismiss", locale: locale))
            .accessibilityLabel(L10n.string("Dismiss", locale: locale))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        // Material first, cap second, as `MediaDownloadToastContent` does.
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WNColor.borderTertiary, lineWidth: 1)
        }
        // Inside the chat list's column: progress can stay for minutes, and must not cover the
        // composer meanwhile.
        .frame(maxWidth: MessagesLayout.chatListColumnWidth - 32, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("translation.download")
        .onChange(of: message, initial: true) {
            AccessibilityNotification.Announcement(message).post()
        }
    }

    static func message(for notice: TranslationDownloadNotice, locale: Locale) -> String {
        let names = notice.languages.map { MessageTranslationSettingsViewModel.displayName(for: $0, locale: locale) }
        let list = names.formatted(.list(type: .and).locale(locale))
        switch notice.stage {
        case .downloading:
            return String(format: L10n.string("Downloading %@…", locale: locale), list)
        case .ready:
            guard names.count == 2 else {
                return String(format: L10n.string("You can now translate into or from %@", locale: locale), list)
            }
            return String(
                format: L10n.string("You can now translate from %1$@ into %2$@", locale: locale), names[0], names[1])
        case .failed:
            return String(format: L10n.string("Couldn't download %@", locale: locale), list)
        }
    }
}

/// A spinner rather than a bar: Apple Translation does not say how far a download is.
private struct TranslationDownloadStageIcon: View {
    let stage: TranslationDownloadNotice.Stage

    var body: some View {
        switch stage {
        case .downloading:
            ProgressView()
                .controlSize(.small)
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(WNColor.intentionSuccessContent)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(WNColor.intentionWarningContent)
        }
    }
}

#Preview("Language download") {
    let spanish = Locale.Language(identifier: "es")
    let japanese = Locale.Language(identifier: "ja")
    VStack(alignment: .leading) {
        TranslationDownloadToastContent(
            notice: TranslationDownloadNotice(id: UUID(), languages: [japanese], stage: .downloading), onDismiss: {})
        TranslationDownloadToastContent(
            notice: TranslationDownloadNotice(id: UUID(), languages: [japanese], stage: .ready), onDismiss: {})
        TranslationDownloadToastContent(
            notice: TranslationDownloadNotice(id: UUID(), languages: [spanish, japanese], stage: .ready),
            onDismiss: {})
        TranslationDownloadToastContent(
            notice: TranslationDownloadNotice(id: UUID(), languages: [spanish, japanese], stage: .failed),
            onDismiss: {})
    }
    .padding()
}
