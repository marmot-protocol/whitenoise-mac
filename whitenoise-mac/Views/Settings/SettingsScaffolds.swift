//
//  SettingsScaffolds.swift
//  whitenoise-mac
//
//  The chrome every settings page is built from: the page header, the two page
//  scaffolds — native grouped `Form` rows, or a plain scrolling column — and the one
//  shape an error takes on any of them.
//

import SwiftUI

extension EnvironmentValues {
    /// True inside the Settings window, whose toolbar Back/Forward and window title replace a
    /// page's own back chevron, title and subtitle (M-33). That includes a step a page draws in
    /// place of itself (a relay's detail, a chat's attachments): it is a `SettingsStep` in the
    /// window's history, so it needs no header of its own there either.
    @Entry var settingsWindowOwnsNavigation = false
}

/// Sets a settings page's title and subtitle on the window, unless the Settings window already
/// titles itself from the selected page.
private struct SettingsPageTitle: ViewModifier {
    @Environment(\.settingsWindowOwnsNavigation) private var windowOwnsNavigation
    let title: String
    let subtitle: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if windowOwnsNavigation {
            content
        } else {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle ?? "")
        }
    }
}

struct SettingsHeader: View {
    @Environment(\.locale) private var locale
    let title: String
    var subtitle: String?
    var backAction: (() -> Void)?
    /// What the chevron says it returns to, as a catalog *key* — a page reached from another
    /// settings page names that page, because "Back to settings" would describe the wrong
    /// destination.
    var backHelp: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if let backAction {
                    Button(action: backAction) {
                        Image(systemName: "chevron.backward")
                    }
                    .buttonStyle(.bordered)
                    // A circle, like every icon-only control in the pill family (C15).
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .help(L10n.string(backHelp ?? "Back to settings", locale: locale))
                    .accessibilityLabel(Text(L10n.string(backHelp ?? "Back to settings", locale: locale)))
                }

                Text(title)
                    .font(.title3.weight(.semibold))

                Spacer()
            }

            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }
}

/// Where a nested settings page's back chevron goes, and what it announces.
///
/// One value rather than a closure beside a help string, so a page cannot return to one place
/// while naming another.
struct SettingsBackDestination {
    /// The page the chevron returns to. Key Packages, for one, is a `SettingsPage` in its own
    /// right that the drawer simply does not list, so leaving it is a page change. Handing the
    /// scaffold a page keeps the caller from having to reach for `WorkspaceState`.
    enum Route {
        case page(SettingsPage)
    }

    let route: Route
    /// A catalog *key*, not localized text: `SettingsHeader` localizes it against the active locale.
    let help: String

    /// Key Packages' parent. `wn-ios-prototype` reaches Key Packages from Developer Tools and
    /// from nowhere else, so this is the whole way out of that page.
    static var developerMode: SettingsBackDestination {
        SettingsBackDestination(route: .page(.developerMode), help: "Back to Developer Tools")
    }
}

struct SettingsNativeForm<Content: View>: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        // The reader lets a control that Settings search reveals scroll itself into view
        // (`settingsSearchTarget`).
        ScrollViewReader { proxy in
            Form {
                content
            }
            .formStyle(.grouped)
            .environment(\.settingsFormScrollProxy, proxy)
            // A grouped form is table-backed and draws only the rows in view, so a control far
            // below the fold has no task of its own to reveal it yet. The form scrolls to it
            // first; once drawn, the control outlines and focuses itself.
            .task(id: settings?.searchReveal?.id) {
                guard let target = settings?.searchReveal?.target else { return }
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                proxy.scrollTo(target, anchor: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SettingsScaffold<Content: View>: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    @Environment(\.settingsWindowOwnsNavigation) private var windowOwnsNavigation
    let title: String
    var subtitle: String?
    /// One already-localized paragraph on what the page is for, drawn at the top of the form
    /// (`SettingsPurposeHeader`), for a page whose first group has no title. M-33 allows a purpose
    /// only on Relays, Profile Keys and Developer Tools; Profile Keys, whose first group is titled,
    /// puts it in that group's header with `SettingsPurposeTitleHeader` instead, and Relays gives it
    /// as the "Account Relays" group's description.
    var purpose: String?
    var errorSectionTitle: String?
    /// An error the page already draws inside its own content — Notifications' permission
    /// guidance, in the permission card — so the error group at the bottom skips that one message
    /// rather than showing it twice. Any other error still draws there.
    var inlineError: String?
    /// Shown as a chevron before the title outside the Settings window, for a page reached from
    /// another page rather than from the sidebar — Key Packages and Blocked Users are two of these.
    var back: SettingsBackDestination?
    let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        purpose: String? = nil,
        errorSectionTitle: String? = nil,
        inlineError: String? = nil,
        back: SettingsBackDestination? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.purpose = purpose
        self.errorSectionTitle = errorSectionTitle
        self.inlineError = inlineError
        self.back = back
        self.content = content()
    }

    /// A back route is the toolbar's job inside the Settings window.
    private var showsHeader: Bool {
        back != nil && !windowOwnsNavigation
    }

    /// The error for the bottom group: the window's, unless the page draws it itself.
    private var bottomError: String? {
        guard let error = settings?.lastError, error != inlineError else { return nil }
        return error
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader {
                SettingsHeader(
                    title: title,
                    subtitle: subtitle,
                    backAction: back.map { destination in
                        switch destination.route {
                        case .page(let page): { settings?.navigate(to: page) }
                        }
                    },
                    backHelp: back?.help
                )
                Divider()
            }

            SettingsNativeForm {
                if let purpose {
                    SettingsPurposeHeader(text: purpose)
                }
                content
                SettingsErrorSection(title: errorSectionTitle, error: bottomError)
            }
            // Buttons styled `.wnPrimaryButtonStyle()`, `.wnSecondaryButtonStyle()` or
            // `.wnDestructiveButtonStyle()` on a settings page are capsules (M-4), at the regular
            // size the form already gives its controls. An unstyled or plain `.bordered` button
            // keeps the native shape. `WNInput` also reads this shape, so a field pins `.rounded`.
            .wnButtonShape(.capsule)
        }
        .modifier(SettingsPageTitle(title: title, subtitle: subtitle))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A page's compact purpose header (M-33): one paragraph of secondary callout text at the top of
/// the form, with no title — the window already names the page — and no art.
///
/// This form is for a page whose first group has no title (Relays, Developer Tools): the text is
/// the header of a section with no rows, since a grouped form draws its card around rows whatever
/// their background, so text in a row would read as an empty or disabled row. A page whose first
/// group has a title passes no `purpose` to the scaffold and gives that group
/// `SettingsPurposeTitleHeader` instead: after an empty section the form demotes the next
/// section's title to a small caption glued to the paragraph.
struct SettingsPurposeHeader: View {
    let text: String

    var body: some View {
        Section {
            EmptyView()
        } header: {
            SettingsPurposeText(text: text)
        }
    }
}

/// The header of a page's first titled group when the page has a purpose paragraph: the
/// paragraph, then the group's own title in the form's ordinary header style.
struct SettingsPurposeTitleHeader: View {
    let purpose: String
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsPurposeText(text: purpose)
            // Unstyled, so it takes the same header style as every other group title on the page.
            Text(title)
        }
    }
}

/// The purpose paragraph itself, shared by both header forms.
struct SettingsPurposeText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .fontWeight(.regular)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .textCase(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SettingsErrorSection: View {
    let title: String?
    let error: String?

    var body: some View {
        if let error {
            SettingsSection(title: title) {
                SettingsErrorView(error: error)
            }
        }
    }
}

/// The scaffold for a settings page that lays its own controls out rather than filling native
/// grouped `Form` rows: same header, same error surface, but the content sits in a plain
/// scrolling column.
struct SettingsStackScaffold<Content: View>: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let title: String
    var subtitle: String?
    let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content

                    if let error = settings?.lastError {
                        SettingsErrorView(error: error)
                    }
                }
                // A form reads badly when its fields stretch the full width of a wide window,
                // so the column is capped and centred while the scroll view keeps the pane.
                .frame(maxWidth: 460, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
            }
            // Same capsule as `SettingsScaffold` (M-4).
            .wnButtonShape(.capsule)
        }
        .modifier(SettingsPageTitle(title: title, subtitle: subtitle))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SettingsErrorView: View {
    let error: String?

    var body: some View {
        if let error {
            Text(error)
                .font(.subheadline)
                .foregroundStyle(WNColor.intentionErrorContent)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#Preview("Settings scaffold") {
    SettingsScaffold(title: "Appearance", subtitle: "Choose the appearance and language White Noise uses.") {
        SettingsSection(title: "Example") {
            SettingsValueRow(title: "Mode", value: "System")
        }
    }
    .frame(width: 560, height: 320)
}

#Preview("Purpose and first group title") {
    Form {
        Section {
            SettingsValueRow(title: "npub1example", value: "")
        } header: {
            SettingsPurposeTitleHeader(
                purpose: "Your profile is a pair of keys: a public key and a private key.",
                title: "Public Key"
            )
        }
        Section("Private Key") {
            SettingsValueRow(title: "••••••••", value: "")
        }
    }
    .formStyle(.grouped)
    .frame(width: 520)
}

#Preview("Settings scaffold with purpose header") {
    SettingsScaffold(
        title: "Relays",
        purpose: "Relays carry your messages. White Noise connects to the relays listed here."
    ) {
        SettingsSection {
            SettingsValueRow(title: "wss://relay.example.com", value: "Connected")
        } footerActions: {
            Button {
            } label: {
                Text(verbatim: "Add Relay…")
            }
        }
    }
    .frame(width: 560, height: 360)
}
