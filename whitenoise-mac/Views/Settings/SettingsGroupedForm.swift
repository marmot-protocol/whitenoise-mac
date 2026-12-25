//
//  SettingsGroupedForm.swift
//  whitenoise-mac
//
//  The row vocabulary every grouped settings page is written in: a group, the note under
//  it, a read-only value, a row that opens another page, and a one-line result. The switch
//  is not here — it is `WNToggle` — and neither are the rows of a choice, which are
//  `WNSelect`'s: settings is not the only surface that shows either one.
//
//  The one idea here is that a group's explanation belongs outside the card, not inside
//  it — under a titled group's title, or under an untitled group's card. Each page used to end a `Section` with a bare `Text` in secondary grey, which put a
//  paragraph on the same visual tier as the toggle it described — inside the same card, in
//  the same row rhythm, reachable by the same keyboard focus. Worse, the eleven pages
//  disagreed about which rung that paragraph was set at: `.medium10` on some, `.medium12`
//  on others, the form's inherited body size on the rest. `SettingsSection` takes it out of
//  the card, decides where it sits, and settles the rung in one place.
//
//  A group here holds one decision. Two toggles that explain themselves differently are
//  two groups — a `Divider()` between rows of one `Section` was standing in for that
//  split, and a divider cannot carry a footer.
//

import SwiftUI

/// A group of settings rows, with an optional name above it and an optional note below it.
///
/// Where an explanation goes (owner rule, after System Settings' Notification Center and Relays'
/// Account Relays): a titled group carries it directly under the title and above the card; a
/// group with no title carries it under the card. The section settles this itself, so the rule
/// holds whichever slot a caller passes:
/// - titled, with a `footer` and no `description`: the footer is drawn as the description;
/// - untitled, with a `description`: the description is drawn as the footer;
/// - titled, with both: the description goes above the card, the footer stays under it.
///
/// A control-specific explanation stays beneath its control, even in a titled group.
/// A selectable footer (`isFooterSelectable`) is a value to copy — a path under the button that
/// opens it — not an explanation, so it stays under the card even in a titled group.
///
/// The note is the reason this exists: `Section`'s own header and footer render outside the
/// group's card, which is where an explanation belongs. Prefer one `SettingsSection` per decision
/// so each one can be explained on its own.
///
/// A list's actions (Add Relay…, Clear…) go in `footerActions`: regular buttons trailing under
/// the card (and any note left there), the way System Settings ends a list (M-33). They stay below
/// the card even when a titled group's note moves above it. An action that opens a
/// sheet keeps its ellipsis. The footer cuts them to the Settings capsule and makes them neutral
/// by default; a style named on one button — `.wnPrimaryButtonStyle()`, say — overrides that
/// default for that button alone.
///
/// Write the actions unconditionally and say whether they show with `showsFooterActions`, rather
/// than wrapping them in an `if`: the section cannot see that an `if`, `ForEach` or `Group` came
/// out empty, and would keep a blank band under the card. With no footer text and
/// `showsFooterActions` false, no footer is built at all.
struct SettingsSection<Content: View, FooterActions: View>: View {
    var title: String?
    /// Explains the whole group, under its title. Without a `title` it is drawn as the footer.
    var description: String?
    /// The note under the card. With a `title` and no `description` it is drawn as the
    /// description instead, unless it is selectable.
    var footer: String?
    /// Passed through to the footer — see `SettingsFooterText.isSelectable`.
    var isFooterSelectable = false
    /// Whether `footerActions` is drawn. Always false for a section built without actions.
    let showsFooterActions: Bool
    let content: Content
    let footerActions: FooterActions

    init(
        title: String? = nil,
        description: String? = nil,
        footer: String? = nil,
        isFooterSelectable: Bool = false,
        keepsFooterBelowControls: Bool = false,
        showsFooterActions: Bool = true,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footerActions: () -> FooterActions
    ) {
        self.title = title
        if title == nil {
            // Untitled, the explanation belongs under the card.
            self.description = nil
            self.footer = footer ?? description
        } else if description == nil, !isFooterSelectable, !keepsFooterBelowControls {
            // Titled, the explanation belongs under the title, above the card.
            self.description = footer
            self.footer = nil
        } else {
            self.description = description
            self.footer = footer
        }
        self.isFooterSelectable = isFooterSelectable
        self.showsFooterActions = showsFooterActions
        self.content = content()
        self.footerActions = footerActions()
    }

    /// Whether anything is drawn under the card — see `body` for why an empty footer is not
    /// merely blank.
    private var hasFooter: Bool {
        footer != nil || showsFooterActions
    }

    // Each combination builds a *different* `Section`, rather than one `Section` whose header and
    // footer are `if let`s. An `if let` yields `_ConditionalContent<Text, EmptyView>`, and only a
    // literal `EmptyView` is reliably read as "there is no header" — the conditional can still be
    // allotted the header's space, leaving a blank band above a group that has no name. Passing
    // no header at all cannot be misread.
    var body: some View {
        switch (title, hasFooter) {
        case (let title?, true):
            Section {
                content
            } header: {
                SettingsSectionHeader(title: title, description: description)
            } footer: {
                SettingsSectionFooter(
                    text: footer,
                    isSelectable: isFooterSelectable,
                    showsActions: showsFooterActions,
                    actions: footerActions
                )
            }

        case (let title?, false):
            Section {
                content
            } header: {
                SettingsSectionHeader(title: title, description: description)
            }

        case (nil, true):
            Section {
                content
            } footer: {
                SettingsSectionFooter(
                    text: footer,
                    isSelectable: isFooterSelectable,
                    showsActions: showsFooterActions,
                    actions: footerActions
                )
            }

        case (nil, false):
            Section {
                content
            }
        }
    }
}

extension SettingsSection where FooterActions == EmptyView {
    init(
        title: String? = nil,
        description: String? = nil,
        footer: String? = nil,
        isFooterSelectable: Bool = false,
        keepsFooterBelowControls: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            description: description,
            footer: footer,
            isFooterSelectable: isFooterSelectable,
            keepsFooterBelowControls: keepsFooterBelowControls,
            showsFooterActions: false,
            content: content,
            footerActions: { EmptyView() }
        )
    }
}

/// A group's title, and under it the optional description of the whole group, the way System
/// Settings introduces a group (Notification Center). The title stays unstyled so it takes the
/// form's header style like every other group title.
private struct SettingsSectionHeader: View {
    let title: String
    let description: String?

    var body: some View {
        if let description {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                SettingsSectionDescriptionText(text: description)
            }
        } else {
            Text(title)
        }
    }
}

/// The description under a group's title: System Settings' explanatory size (subheadline, one
/// step under the title it follows), in the system secondary label colour at regular weight, the
/// same voice as the footer note under a card.
struct SettingsSectionDescriptionText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .fontWeight(.regular)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            .textCase(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What sits under a group's card: the note, then the list's actions trailing beneath it.
///
/// The actions are cut to the Settings button (M-4) and default to the neutral tier, so a
/// caller writes plain `Button`s; one that needs the primary tier names it on that button.
private struct SettingsSectionFooter<Actions: View>: View {
    let text: String?
    let isSelectable: Bool
    let showsActions: Bool
    let actions: Actions

    var body: some View {
        VStack(alignment: .leading) {
            if let text {
                SettingsFooterText(text, isSelectable: isSelectable)
            }

            if showsActions {
                HStack {
                    actions
                }
                .wnSecondaryButtonStyle()
                .wnSettingsRowButton()
                .frame(maxWidth: .infinity, alignment: .trailing)
                // The form insets its footers to the rows' text edge; System Settings ends a
                // list's buttons on the card's edge instead, so they reach past that inset.
                .padding(.trailing, -SettingsSectionFooterMetrics.groupedFormFooterInset)
            }
        }
    }
}

/// The grouped form's own geometry, which SwiftUI does not expose.
private enum SettingsSectionFooterMetrics {
    /// How far a grouped form insets a section footer from the card's edges, matching the rows'
    /// text edge (about 10 pt, measured). Not a spacing choice, so it sits outside the 0–24 scale.
    static let groupedFormFooterInset: CGFloat = 10
}

/// The note under a group. The single place the footer's rung and colour are decided, so
/// the pages cannot drift apart again.
///
/// Caption at regular weight in the system secondary label colour (translucent, so it reads
/// lighter than an opaque gray, as in System Settings). It adds no padding of its own: the
/// grouped form owns the gap between the card and the note.
struct SettingsFooterText: View {
    let text: String
    /// For a note that is a value rather than a sentence — a storage path under the button that
    /// opens it. Prose is not worth selecting; a path is the thing a developer came to copy.
    var isSelectable = false

    init(_ text: String, isSelectable: Bool = false) {
        self.text = text
        self.isSelectable = isSelectable
    }

    var body: some View {
        // `textSelection` is generic over its argument, so the two selectabilities are two
        // types and cannot meet in a ternary — the branch has to be over the view.
        let note =
            Text(text)
            .font(.caption)
            .fontWeight(.regular)
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            // A note is prose, so it wraps rather than truncating, and it stays left-aligned
            // against the group above it however wide the pane gets.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

        if isSelectable {
            note.textSelection(.enabled)
        } else {
            note
        }
    }
}

/// A row that opens another settings page, drawn as the disclosure row it is.
///
/// The whole row is the link (M-33): the page's name, then — when the page has one worth
/// reading before going in — its value or count as trailing secondary text before the chevron
/// (M-24), never in a capsule. No leading symbol: the sidebar is where pages wear one.
///
/// Rare on purpose: the drawer lists most pages, so this exists for a page that belongs
/// *inside* another — Key Packages inside Developer mode, which is how `wn-ios-prototype`
/// reaches it, by a `NavigationLink` in Developer Tools rather than by a row in the settings hub.
struct SettingsNavigationRow: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    // Same reason as `SettingsSidebarRow`: the title is the only language-dependent thing in
    // the body, so reading the locale here is what re-renders it on a language switch.
    @Environment(\.locale) private var locale
    let page: SettingsPage
    /// Already-localized text — a count ("3") or a summary ("On") — shown before the chevron.
    var value: String?

    var body: some View {
        SettingsActionNavigationRow(title: page.title(in: locale), value: value) {
            settings?.navigate(to: page)
        }
    }
}

/// `SettingsNavigationRow` for a step inside the current page rather than another page — Manage
/// Storage's Largest Attachments, say. The same row: the name, an optional value, the chevron.
struct SettingsActionNavigationRow: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    /// Already-localized text — a count ("3") or a summary ("On") — shown before the chevron.
    var value: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(isEnabled ? WNColor.backgroundContentPrimary : WNColor.backgroundContentTertiary)

                Spacer(minLength: 0)

                if let value {
                    Text(value)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WNColor.backgroundContentTertiary)
                    .accessibilityHidden(true)
            }
            // The whole row is the target, not just the words in it — the shape the account
            // switcher's rows and the group panel's rows already take.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// How a read-only value is reported beside its name: the name at the row's weight, the
/// value de-emphasised at the trailing edge.
///
/// `truncatesMiddle` keeps both ends of a value whose middle is the disposable part, which
/// is a path or an identifier rather than a sentence.
///
/// A middle-truncated value always shares the name's line: the grouped form's `LabeledContent`
/// moves a long value under its name before it truncates, which breaks the column a reader scans.
/// The name keeps its full width and the value gives way in the middle instead.
struct SettingsValueRow: View {
    let title: String
    let value: String
    var truncatesMiddle = false
    var isSelectable = false

    var body: some View {
        if truncatesMiddle {
            SettingsSingleLineValueRow(title: title) {
                SettingsValueText(
                    value: value,
                    truncatesMiddle: true,
                    isSelectable: isSelectable
                )
            }
            // Read as one element, name then value, the way `LabeledContent` is.
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent(title) {
                SettingsValueText(
                    value: value,
                    truncatesMiddle: false,
                    isSelectable: isSelectable
                )
            }
        }
    }
}

/// A value row kept on one line: the name at its full width, then the value (and any trailing
/// control) at the trailing edge, with the value the part that gives way.
struct SettingsSingleLineValueRow<Value: View>: View {
    let title: String
    @ViewBuilder let value: Value

    var body: some View {
        // First baseline, so a value that runs to more than one line (a list of relays) starts
        // level with its name rather than centring the name against it.
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .fixedSize()
            Spacer(minLength: 8)
            value
        }
    }
}

/// The de-emphasised value of `SettingsValueRow`.
private struct SettingsValueText: View {
    let value: String
    let truncatesMiddle: Bool
    let isSelectable: Bool

    var body: some View {
        // See `SettingsFooterText` for why selectability is a branch and not a ternary.
        let readout =
            Text(value)
            .foregroundStyle(WNColor.backgroundContentSecondary)
            .lineLimit(truncatesMiddle ? 1 : nil)
            .truncationMode(truncatesMiddle ? .middle : .tail)

        if isSelectable {
            readout.textSelection(.enabled)
        } else {
            readout
        }
    }
}

/// The outcome of something the reader just did — space reclaimed, a file uploaded, a login
/// item that still needs approval.
///
/// One shape for all of them, because the pages had four: a bare tinted `Label`, a `Label`
/// at `.medium10`, an untinted one, and a `VStack` that also owned a button. The caller chooses
/// the `intention`, which picks the symbol. Colour is monochrome (M-22): a success or a warning
/// is secondary text the symbol tells apart, and only a failure is red, because it is an error.
struct SettingsStatusNote: View {
    enum Intention {
        case success
        case warning
        case failure

        var color: Color {
            switch self {
            case .success, .warning: WNColor.backgroundContentSecondary
            case .failure: WNColor.intentionErrorContent
            }
        }

        var systemImage: String {
            switch self {
            case .success: "checkmark.circle"
            case .warning: "exclamationmark.triangle"
            case .failure: "xmark.circle"
            }
        }
    }

    let text: String
    var intention: Intention = .success
    var systemImage: String?

    var body: some View {
        // Caption, the size of a row's subtitle, so a note under a switch never reads louder
        // than the explanation above it; the glyph sits tight against the first line rather than
        // in `Label`'s icon column, which detached it from the words in a grouped form.
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: systemImage ?? intention.systemImage)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(intention.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A group whose contents are still being read.
struct SettingsLoadingRow: View {
    var body: some View {
        HStack {
            Spacer()
            ProgressView()
                .controlSize(.small)
            Spacer()
        }
        .accessibilityLabel(Text(L10n.string("Loading…")))
    }
}

/// A group whose contents could not be read: why, and Try Again.
struct SettingsRetryRow: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            SettingsStatusNote(text: message, intention: .failure)
            Button(L10n.string("Try Again"), action: retry)
                .wnSecondaryButtonStyle()
        }
    }
}

/// `White Noise · 1.4 (212)`, the line that closes the settings surface.
///
/// Unlocalised on purpose: the product name is a name, and the two numbers are numbers, so
/// there is no sentence here for a catalog to hold.
struct SettingsVersionFooter: View {
    var body: some View {
        Text(verbatim: "White Noise · \(Self.shortVersion) (\(Self.buildNumber))")
            .font(.caption)
            .foregroundStyle(WNColor.backgroundContentTertiary)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }
}

#Preview("Settings section footer actions") {
    Form {
        SettingsSection(
            title: "Relays",
            footer: "White Noise reads and sends messages through these relays."
        ) {
            SettingsValueRow(title: "wss://relay.example.com", value: "Connected")
        } footerActions: {
            Button {
            } label: {
                Text(verbatim: "Add Relay…")
            }
        }

        // The conditional action is hidden by the flag, not by an `if`, so no band is left.
        SettingsSection(showsFooterActions: false) {
            SettingsValueRow(title: "Blocked accounts", value: "None")
        } footerActions: {
            Button {
            } label: {
                Text(verbatim: "Unblock All")
            }
        }

        SettingsSection {
            SettingsValueRow(title: "Defaults", value: "Changed")
        } footerActions: {
            Button {
            } label: {
                Text(verbatim: "Restore Defaults")
            }
            Button {
            } label: {
                Text(verbatim: "Save")
            }
            .wnPrimaryButtonStyle()
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 360)
}

#Preview("Loading and failed groups") {
    Form {
        SettingsSection(title: "Loading") {
            SettingsLoadingRow()
        }
        SettingsSection(title: "Failed") {
            SettingsRetryRow(message: "Couldn't load chats") {}
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 240)
}

#Preview("Settings section description and footer") {
    Form {
        // Titled: the explanation sits under the title, above the card.
        SettingsSection(
            title: "Notification Center",
            description: "Notification Center shows your notifications in the top-right corner of your screen."
        ) {
            SettingsValueRow(title: "Show previews", value: "When Unlocked")
        }

        // Untitled: the explanation sits under the card, as the footer.
        SettingsSection(footer: "Limits apply to this profile. When storage is full, downloads pause.") {
            SettingsValueRow(title: "Download storage limit", value: "4 GB")
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}

#Preview("Settings section description text") {
    SettingsSectionDescriptionText(text: "Explains the whole group, under its title.")
        .padding()
        .frame(width: 320)
}

#Preview("Settings navigation rows") {
    Form {
        SettingsSection {
            SettingsNavigationRow(page: .blockedUsers, value: "3")
            SettingsNavigationRow(page: .keyPackages)
            SettingsActionNavigationRow(title: "Largest Attachments") {}
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 200)
}

#Preview("Settings value rows") {
    Form {
        Section {
            SettingsValueRow(title: "Version", value: "1.4.0 (812)")
            SettingsValueRow(
                title: "Marmot",
                value: "0.19.0 · 3f9c2a1b7e5d4c6a8b0f1e2d3c4b5a69 · 2026-11-28T10:42:17Z",
                truncatesMiddle: true,
                isSelectable: true
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 480)
}

#Preview("Settings status notes") {
    Form {
        SettingsSection {
            SettingsStatusNote(text: "Reclaimed 120 MB.", intention: .success)
            SettingsStatusNote(text: "Approve White Noise in Login Items.", intention: .warning)
            SettingsStatusNote(text: "Couldn't clear the cache. Try again.", intention: .failure)
        }
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 220)
}
