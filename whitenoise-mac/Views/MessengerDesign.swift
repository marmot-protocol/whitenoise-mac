//
//  MessengerDesign.swift
//  whitenoise-mac
//
//  Shared design-system components: avatars, palettes, Messages-style
//  backgrounds, and the Glass* chrome + View modifiers. Extracted verbatim
//  from MessengerShellView.swift (no behavior change).
//

import AppKit
import SwiftUI

struct AvatarView: View {
    let seed: String
    let initials: String
    let size: CGFloat
    let isSelected: Bool
    /// Whether this view draws its own selection ring. Set to `false` when a wrapper
    /// (e.g. `ProfileImageAvatarView`) already owns the chrome, to avoid double-drawing it.
    var drawsChrome = true

    var body: some View {
        let colors = AvatarPalette.colors(for: seed)

        return Text(DisplayText.initials(for: initials, fallback: seed))
            .wnFont(.custom(size: size * 0.34, weight: .bold))
            .foregroundStyle(colors.content)
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(colors.fill)
            }
            .modifier(
                AvatarChromeModifier(isSelected: isSelected, isEnabled: drawsChrome, ringColor: colors.border))
    }
}

/// Applies the shared avatar selection ring and scale; avatars draw no drop shadow anywhere.
/// Centralized so `AvatarView` and
/// `ProfileImageAvatarView` stay visually identical and only one of them draws it.
struct AvatarChromeModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    let isSelected: Bool
    var isEnabled = true
    /// The selection ring's colour in Light (see `strokeColor`). Initials avatars pass their
    /// accent's border token; photo avatars keep `neutralRing`. An unselected avatar draws no ring
    /// at all (M-119).
    var ringColor: Color = neutralRing

    /// The selection ring for avatars that are showing a picture rather than initials.
    static let neutralRing = WNColor.borderTertiary

    /// How much the selected avatar grows. Size is the affordance that reads in both appearances,
    /// so it carries selection on its own where the ring cannot, and is applied as a scale so no
    /// neighbour is pushed around when the selection moves.
    static let selectedScale: CGFloat = 1.15

    /// How far this chrome reaches *outside* the avatar's own frame, per side: half of the width
    /// `selectedScale` adds.
    ///
    /// The scaled ring draws beyond the frame they are applied to, so an avatar seated flush against
    /// a clipping container's edge loses that much of its ring — a circle with a flat side, which
    /// is what it looks like rather than a subtle one. Any container that clips (a `ScrollView`,
    /// a `clipShape`) has to leave this much slack around an avatar on its edge.
    static func overhang(forAvatarSize size: CGFloat) -> CGFloat {
        size * (selectedScale - 1) / 2
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .overlay {
                    // Only a selected avatar is outlined: at rest an avatar is its fill alone, with no
                    // hairline and no shadow (M-36, M-119).
                    if isSelected {
                        Circle()
                            .strokeBorder(strokeColor, lineWidth: 3)
                    }
                }
                .scaleEffect(isSelected ? Self.selectedScale : 1)
        } else {
            content
        }
    }

    /// The one place in the app that reads the appearance to pick a token, and it is deliberate:
    /// what the selection ring has to contrast with is the avatar's own accent fill, and that fill
    /// is itself inverted between appearances (the ramp's `950` step in dark, `50` in light). In
    /// dark, `borderPrimary` is white and a white ring on a deep fill is the clearest selection
    /// mark in the app. In light the same token is near-black, and a heavy near-black ring around a
    /// pale disc reads as an outlined object rather than a selected one — so light keeps the
    /// avatar's own ring and lets `selectedScale` say which one is active.
    private var strokeColor: Color {
        guard isSelected, colorScheme == .dark else { return ringColor }
        return WNColor.borderPrimary
    }
}

nonisolated enum AvatarPalette {
    /// The twelve accents in the other clients' `AvatarColor` declaration order.
    /// `accentIndex(for:)` indexes into this array with that client's arithmetic, so reordering
    /// these silently recolors every avatar on one platform.
    ///
    /// The ramp values themselves live once, in `WNAccentColors` — these are the same sets the
    /// palette hands to mentions and anything else that identifies a person, viewed through the
    /// three tokens an avatar needs.
    private static let accents: [WNAccentColorSet] = [
        WNAccentColors.blue,
        WNAccentColors.cyan,
        WNAccentColors.emerald,
        WNAccentColors.fuchsia,
        WNAccentColors.indigo,
        WNAccentColors.lime,
        WNAccentColors.orange,
        WNAccentColors.rose,
        WNAccentColors.sky,
        WNAccentColors.teal,
        WNAccentColors.violet,
        WNAccentColors.amber,
    ]

    /// For seeds that do not start with a hex digit. The other clients log and fall back here too;
    /// the only such seed in this app is the still-unnamed group in the compose flow, which is
    /// keyed on its typed title because it has no group id yet.
    ///
    /// Group chats never land here: their seed is the hex group id. Only previews without an id do
    /// (a group being named in the compose flow, the web image search's placeholder).
    ///
    /// With no ring to outline it (M-119), the disc has to stand off the sidebar's gray glass on
    /// its own: white in Light, and in Dark two steps up from the sidebar's neutral 800, the
    /// lightness of the accents' deep fills.
    static let neutral = AvatarColorSet(
        fill: Color(
            nsColor: .wnDynamic(
                "wn.avatarNeutralFill", light: WNColorRamp.white, dark: WNColorRamp.neutral650)),
        // The selection ring, kept well off the fill in both appearances (`AvatarPaletteTests`).
        border: Color(
            nsColor: .wnDynamic(
                "wn.avatarNeutralBorder", light: WNColorRamp.neutral200, dark: WNColorRamp.neutral400)),
        content: WNColor.fillContentSecondary)

    static var accentCount: Int { accents.count }

    static func colors(for seed: String) -> AvatarColorSet {
        guard let index = accentIndex(for: seed) else { return neutral }
        return AvatarColorSet(accents[index])
    }

    /// The whole accent set at `index`, for the callers that need a rung the three avatar ones do
    /// not carry, and the only way to enumerate the ramps from outside — which is what the palette
    /// tests walk to hold every accent to the same contrast floor.
    static func accent(at index: Int) -> WNAccentColorSet {
        accents[index]
    }

    /// The other clients' mapping: the value of the seed's **first hex digit**, modulo the accent
    /// count, or `nil` when that character is not one. Only the first character participates — two
    /// pubkeys sharing a leading nibble share a color, by design on every platform.
    ///
    /// Note the inherited skew: a nibble spans 0...15 but there are twelve accents, so `c`-`f` wrap
    /// onto blue, cyan, emerald, and fuchsia, leaving those four twice as likely as the other
    /// eight. Kept as-is deliberately — matching the other clients' assignment is the point, and
    /// `% accents.count` is exactly what they compute.
    static func accentIndex(for seed: String) -> Int? {
        guard let first = seed.first, first.isASCII, let nibble = first.hexDigitValue else { return nil }
        return nibble % accents.count
    }
}

/// The three tokens an avatar needs from its accent ramp. Mirrors the other clients'
/// `AvatarColorSet` minus `contentSecondary`, the `500` step no avatar draws — reach for
/// `WNAccentColors` directly if you need that one.
nonisolated struct AvatarColorSet {
    let fill: Color
    let border: Color
    let content: Color

    init(fill: Color, border: Color, content: Color) {
        self.fill = fill
        self.border = border
        self.content = content
    }

    fileprivate init(_ accent: WNAccentColorSet) {
        self.init(fill: accent.fill, border: accent.border, content: accent.contentPrimary)
    }
}

/// `nonisolated` for the same reason `AttachmentRowPalette` below is: the bubble fills are read
/// while a message's display content is built off the main actor.
nonisolated enum MessagesPalette {
    /// The sent bubble's fill: `fillPrimary`, the same token the primary button takes.
    /// It is inverted against the surface rather than an accent hue, which is why a sent
    /// bubble is near-black in light appearance and white in dark — White Noise has no
    /// blue "my messages" color, on any client.
    static let sentBubble = WNColor.fillPrimary

    /// Content on the sent bubble. Pairs with `sentBubble` and crosses over with it, so it
    /// is white on the light appearance's dark bubble and near-black on the dark
    /// appearance's white one. Never substitute a literal `.white` here.
    static let sentBubbleContent = WNColor.fillContentPrimary

    /// The received bubble's fill, and the content that goes on it.
    static let receivedBubble = WNColor.backgroundMessageIncoming
    static let receivedBubbleContent = WNColor.backgroundContentPrimary

    static func bubbleFill(isOutgoing: Bool) -> Color {
        isOutgoing ? sentBubble : receivedBubble
    }

    static func bubbleContent(isOutgoing: Bool) -> Color {
        isOutgoing ? sentBubbleContent : receivedBubbleContent
    }
}

/// Which text bubble a view is drawn on, and the foreground set that goes with it (F02, T02, T07).
///
/// Everything drawn inside a text bubble takes its color from here: body, footer metadata, the
/// quoted-reply inset and its text, links, and Markdown's secondary runs. A role from the window's
/// own family looks right on one bubble and fails on the other, because the sent bubble inverts
/// against the window and the received one does not.
///
/// The received bubble uses native roles (`secondarySystemFill`, `labelColor`,
/// `secondaryLabelColor`, `systemFill`, `linkColor`). The sent bubble keeps the inverted primary
/// fill and its paired content, with its secondary roles crossing over the same way.
/// Rich message cards (polls, unsupported events, link/Nostr previews) and attachment rows share
/// these same roles across both polarities (#1113).
nonisolated enum MessageBubblePolarity: Hashable, Sendable {
    case sent
    case received

    init(isOutgoing: Bool) {
        self = isOutgoing ? .sent : .received
    }

    var fill: Color { Color(nsColor: nsFill) }

    /// The body text and any glyph that has to read at full strength.
    var content: Color { Color(nsColor: nsContent) }

    /// Footer metadata, the quoted body, a deleted message's label, and Markdown's quieter runs.
    var secondaryContent: Color { Color(nsColor: nsSecondaryContent) }

    var quoteFill: Color { Color(nsColor: nsQuoteFill) }

    var link: Color { Color(nsColor: nsLink) }

    /// A file card inside the bubble (iOS `MessageBubbleReplyLayout`: the bubble's foreground at
    /// 0.16 sent, 0.09 received).
    var cardFill: Color {
        switch self {
        case .sent: content.opacity(0.16)
        case .received: content.opacity(0.09)
        }
    }

    /// The pill behind a mention (iOS: the bubble's foreground at 0.2 sent, 0.1 received).
    var mentionFill: Color {
        switch self {
        case .sent: content.opacity(0.2)
        case .received: content.opacity(0.1)
        }
    }

    /// The single dynamic `NSColor` mapping for each bubble role, shared by both SwiftUI views
    /// (via `Color(nsColor:)`) and contrast tests.
    var nsFill: NSColor {
        switch self {
        case .sent: WNNSColor.fillPrimary
        case .received: WNNSColor.messageReceivedFill
        }
    }

    var nsContent: NSColor {
        switch self {
        case .sent: WNNSColor.fillContentPrimary
        case .received: WNNSColor.textPrimary
        }
    }

    var nsSecondaryContent: NSColor {
        switch self {
        case .sent: WNNSColor.messageSentSecondaryContent
        case .received: WNNSColor.messageReceivedSecondaryContent
        }
    }

    var nsQuoteFill: NSColor {
        switch self {
        case .sent: WNNSColor.messageSentQuoteFill
        case .received: WNNSColor.messageReceivedQuoteFill
        }
    }

    var nsLink: NSColor {
        switch self {
        case .sent: WNNSColor.messageSentLink
        case .received: WNNSColor.messageReceivedLink
        }
    }
}

extension EnvironmentValues {
    /// The bubble the text below is drawn on, set by `MessageBubble` around its text content. Nil
    /// outside a bubble, where text keeps the window's roles.
    @Entry var messageBubblePolarity: MessageBubblePolarity? = nil
}

/// The native text styles of a chat message (F04, T02). Every caller that draws a message's text
/// reads its style from here. The footer under a bubble is iOS's medium caption (M-196). The transcript measures each
/// row through SwiftUI at the column width, so these sizes and the cached row heights always agree.
nonisolated enum MessageTypography {
    static let body: Font = .body
    static let bodySemibold: Font = .body.weight(.semibold)
    static let senderName: Font = .callout.weight(.medium)
    static let footer: Font = .caption.weight(.medium)
    static let quoteSender: Font = .callout.weight(.semibold)
    static let quoteBody: Font = .callout
    static let dayDivider: Font = .footnote.weight(.medium)
}

/// Shared color roles for cards embedded inside a message bubble (link previews, Nostr event
/// previews), falling back to standard surface tokens when rendered outside a bubble (#1113).
nonisolated struct MessageEmbeddedCardPalette {
    let polarity: MessageBubblePolarity?

    var surfaceFill: Color { polarity?.quoteFill ?? WNColor.backgroundPrimary }
    var primaryContent: Color { polarity?.content ?? WNColor.textPrimary }
    var secondaryContent: Color { polarity?.secondaryContent ?? WNColor.messageReceivedSecondaryContent }
    var imageSlotFill: Color { polarity.map { $0.content.opacity(0.08) } ?? WNColor.fillSecondary }
    var hairlineStroke: Color { polarity.map { $0.content.opacity(0.12) } ?? WNColor.borderTertiary }
}

/// Sent and received colors for audio players, attachment status controls and document cards.
nonisolated enum AttachmentRowPalette {
    static func fill(isOutgoing: Bool) -> Color {
        Color(nsColor: nsFill(isOutgoing: isOutgoing))
    }

    static func content(isOutgoing: Bool) -> Color {
        Color(nsColor: nsContent(isOutgoing: isOutgoing))
    }

    /// The disc behind a play/status glyph, and the unplayed waveform. Derived from the row's own
    /// content color so it steps away from the fill in whichever direction that fill has room —
    /// the alternative, a fixed white or black wash, is only correct in one of the four
    /// fill × appearance combinations.
    ///
    /// The opacities below are set against measured contrast, not by eye. `content` over `fill` is
    /// a ~14:1 pair in all four fill × appearance combinations, so an opacity here reads almost
    /// directly as a fraction of that: 0.14 left the disc at 1.4:1, invisible enough that the well
    /// the play button sits in read as an artifact of the fill rather than as a control.
    static let controlFillOpacity = 0.24

    static func controlFill(isOutgoing: Bool) -> Color {
        content(isOutgoing: isOutgoing).opacity(controlFillOpacity)
    }

    /// 0.58 is the iOS client's own figure for this bar, and it is the step that clears 3:1
    /// against every bubble fill — 0.42 held only where the content color was the light one
    /// (4.05:1 outgoing in light appearance) and fell to 2.84:1 where it was the dark one, which
    /// is how a waveform came to read as washed-out grey on half the rows in the app.
    static let waveformBarOpacity = 0.58

    static func waveformBar(isOutgoing: Bool) -> Color {
        content(isOutgoing: isOutgoing).opacity(waveformBarOpacity)
    }

    /// Full ink, as iOS draws the played part of a voice note.
    static let waveformPlayedBarOpacity = 1.0

    static func waveformPlayedBar(isOutgoing: Bool) -> Color {
        content(isOutgoing: isOutgoing).opacity(waveformPlayedBarOpacity)
    }

    /// Detail text inside an attachment row — file size, duration — stepped back from the row's
    /// primary content at 0.72 opacity so both outgoing and incoming rows clear WCAG AA 4.5:1
    /// contrast in both appearances.
    static let detailContentOpacity = 0.72

    static func nsFill(isOutgoing: Bool) -> NSColor {
        MessageBubblePolarity(isOutgoing: isOutgoing).nsFill
    }

    static func nsContent(isOutgoing: Bool) -> NSColor {
        MessageBubblePolarity(isOutgoing: isOutgoing).nsContent
    }

    static func nsDetailContent(isOutgoing: Bool) -> NSColor {
        NSColor(name: nil) { _ in
            nsContent(isOutgoing: isOutgoing).withAlphaComponent(detailContentOpacity)
        }
    }

    static func detailContent(isOutgoing: Bool) -> Color {
        Color(nsColor: nsDetailContent(isOutgoing: isOutgoing))
    }
}

enum MessagesLayout {
    /// Room a top-of-window header leaves for the traffic lights, which float over the content
    /// in a `.hiddenTitleBar` window.
    nonisolated static let sidebarTitlebarTopPadding: CGFloat = 42
    /// The same header once a window-level notice band holds the top edge. The band contains the
    /// traffic lights, so a header below it needs only its own breathing room — keeping the full
    /// clearance would open 42pt of dead air under the band.
    nonisolated static let sidebarTitlebarPaddingBelowNoticeBand: CGFloat = 12
    /// Least height at which a full-width top notice still covers the traffic lights rather than
    /// being crossed by them: measured with `standardWindowButton`, the buttons run from 9pt to
    /// 23pt below the window's top edge, so this leaves 15pt under them. A *minimum* — the
    /// notice's own padding wins when its content is taller.
    static let windowTopNoticeBandMinimumHeight: CGFloat = 38
    /// Horizontal strip the traffic lights own: they end 69pt in, plus their own 9pt margin
    /// again on the far side. Centred notice content is held out of it so a narrow window
    /// slides the text right rather than under the buttons.
    static let windowTrafficLightZoneWidth: CGFloat = 78
    static let chatRowAvatarSize: CGFloat = 38
    /// The active profile's avatar in Settings' sidebar.
    ///
    /// Deliberately the same value as `chatRowAvatarSize`: those are the app's identity rows, and
    /// an identity should not be a different size depending on which list it is standing in.
    static let settingsProfileAvatarSize: CGFloat = 38
    /// The Settings window's fixed content size (M-33): it never resizes, and the detail scrolls.
    static let settingsWindowSize = CGSize(width: 760, height: 620)
    /// The Settings sidebar's fixed width (M-33): it cannot be resized or collapsed.
    static let settingsSidebarWidth: CGFloat = 270
    /// Footprint of `GlassCircleCloseButton`. Named because a pane header has to reserve the
    /// same width on the opposite side to keep its title centred in the pane.
    static let circleControlSize: CGFloat = 28
    /// The group's avatar at the top of group info.
    static let groupDetailsAvatarSize: CGFloat = 72
    /// The chat list's one fixed width (owner decision M-19).
    static let chatListColumnWidth: CGFloat = 300
    /// The glass controls over the chat list (the Filter and Search capsule, the New Chat circle)
    /// and the sidebar search field in its row under them: one height for every shape, the large
    /// pill field's.
    static let sidebarToolbarPillHeight: CGFloat = 36
    /// Between the Filter and Search capsule and the New Chat circle.
    static let sidebarToolbarControlSpacing: CGFloat = 8
    /// Between the traffic lights' strip and the first toolbar item, where the toolbar places it
    /// (measured at about 15 pt).
    static let sidebarToolbarLeadingGap: CGFloat = 16
    /// The chat list's toolbar item before its real leading edge has been measured: from where the
    /// toolbar starts it to the chat rows' trailing inset. Once laid out, the item sizes itself from
    /// its measured window position instead (`SidebarToolbarPill`).
    static let sidebarToolbarWidth: CGFloat =
        chatListColumnWidth - windowTrafficLightZoneWidth - sidebarToolbarLeadingGap - sidebarListRowInset
    /// Where the chat list's toolbar controls end in the window: the chat rows' trailing inset in the
    /// pinned column (M-19), so they, the search field, the selection fills and the foot share one
    /// trailing edge.
    static let sidebarToolbarTrailingX: CGFloat = chatListColumnWidth - sidebarListRowInset
    /// The capsule search fields' focus cue, a line just outside the capsule (`capsuleFocusHalo`).
    static let focusHaloWidth: CGFloat = 1
    /// How strongly the focus line shows: a quiet ink line in the app's monochrome, never the
    /// accent ring or a heavy black border.
    static let focusHaloOpacity: Double = 0.3
    /// The outline on the compose picker row the keyboard reached from the field.
    static let composeKeyboardOutlineWidth: CGFloat = 1.25
    /// Between a chat row's avatar and its text column; separators start at that column (M-21).
    static let chatRowAvatarTextSpacing: CGFloat = 12
    /// Inside the open chat's selection fill, between its edge and the row's avatar and badges.
    static let chatRowSelectionPadding: CGFloat = 8
    /// Above and below a chat row's content, inside its selection fill. People rows elsewhere (the
    /// member pickers) take the same, so a person reads at one size in every list.
    static let chatRowVerticalPadding: CGFloat = 8
    /// Between a chat row's name and the line under it (the preview, or a person's npub).
    static let chatRowTextLineSpacing: CGFloat = 2
    /// The open chat's selection fill, the rounded rectangle the system sidebar draws (M-22).
    static let chatRowSelectionCornerRadius: CGFloat = 10
    /// How far a chat row's fill reaches past the sidebar list's own 16 pt row inset, on both
    /// sides: the fill runs 12 pt from each column edge, so the avatar, 8 pt inside it, starts
    /// 20 pt in, on the traffic lights' leading edge, with the same margin on the right.
    static let chatRowFillOutset: CGFloat = 4
    /// Chat info's one fixed width: it does not resize, like the chat list (owner decision M-19).
    static let chatInfoColumnWidth: CGFloat = 340
    /// The composer's round buttons and its one-line field share this height (M-28).
    static let composerControlSize: CGFloat = 36
    /// The controls inside the composer field (+, Emoji, Dictate, Send): one size, so the
    /// field's one-line height is this plus 4 pt above and below.
    static let composerInlineControlSize: CGFloat = 28
    /// Half the one-line height, so a one-line field is a capsule and a taller one keeps the same
    /// ends as it grows.
    static let composerFieldCornerRadius: CGFloat = composerControlSize / 2
    /// The open chat's avatar in the conversation header, the size iOS uses in its header bar,
    /// so the chat reads as the window's subject rather than a toolbar glyph.
    static let conversationHeaderAvatarSize: CGFloat = 40
    /// Room around the conversation header's identity, so the avatar clears the toolbar's leading
    /// and top edges instead of sitting flush against them.
    static let conversationHeaderInset: CGFloat = 8
    /// From the column edge to a chat row's selection fill: the sidebar list's own 16 pt row
    /// inset, less the fill's outset. The profile switcher at the foot of the sidebar starts at the
    /// same edge, so its avatar starts on the chat avatars' line, the traffic lights' leading edge.
    static let sidebarListRowInset: CGFloat = 16 - chatRowFillOutset
    /// The active profile's avatar in the sidebar's profile switcher, centered in the chat rows'
    /// avatar column.
    static let sidebarProfileAvatarSize: CGFloat = 28
    /// The height of the sidebar's foot bar, whichever control holds the slot: the profile switcher
    /// (its avatar plus 8 pt above and below) or the batch-selection bar, so swapping them never
    /// changes the foot's silhouette.
    static let sidebarFootBarHeight: CGFloat = sidebarProfileAvatarSize + 16
    /// The open profile-switcher panel's glass radius (and the batch-selection bar's). The resting
    /// switcher bar is a true capsule (half `sidebarFootBarHeight`), only 2 pt rounder, so the glass
    /// keeps nearly the same corners through the morph.
    static let sidebarProfileSwitcherCornerRadius: CGFloat = 20
    /// Between the open switcher panel's edge and its rows' highlight; the highlight's corners are
    /// the panel's less this, so the two stay concentric.
    static let sidebarProfileSwitcherPanelInset: CGFloat = 4
    /// What the open switcher panel leaves free at the top of the sidebar: the titlebar strip and
    /// the toolbar under it, plus a little room, so the panel never covers the toolbar.
    static let sidebarProfileSwitcherPanelTopClearance: CGFloat = sidebarTitlebarTopPadding + 12
    /// The identity's leading room: the toolbar already sets its item 4 pt in from the pane, so the
    /// avatar starts 16 pt in, on the side line the transcript and the composer keep.
    static let conversationHeaderLeadingInset: CGFloat = 12

    /// Top padding for a header on the window's top edge, given whether a window-level notice
    /// band is already there holding the traffic lights.
    nonisolated static func sidebarTitlebarPadding(hasWindowTopNoticeBand: Bool) -> CGFloat {
        hasWindowTopNoticeBand ? sidebarTitlebarPaddingBelowNoticeBand : sidebarTitlebarTopPadding
    }
}

/// Semantic type ramp for the messenger chrome, naming the roles the shell uses so a view
/// asks for "the row title" rather than for a size.
enum MessagesType {
    static let paneTitle = WNTextStyle.semiBold18
    static let rowTitle = WNTextStyle.semiBold14
    static let rowLabel = WNTextStyle.medium14
    static let preview = WNTextStyle.medium12
    static let meta = WNTextStyle.medium12
    static let sectionHeader = WNTextStyle.semiBold12
    static let badge = WNTextStyle.semiBold12
}

/// The chat list row's two type styles, shared with the rows that list people the same way (the
/// member pickers), so a name and the line under it look the same wherever they stand.
enum MessagesRowFont {
    /// The chat's or person's name.
    static let title = Font.body.weight(.semibold)
    /// The line under the name: a chat's preview, a person's npub.
    static let secondary = Font.callout
}

struct MessagesSearchField<Accessory: View>: View {
    /// How the field draws its capsule.
    enum Chrome {
        /// The quiet filled capsule of sidebar and sheet searches.
        case filled
        /// A 36 pt Liquid Glass capsule (material before macOS 26), for a field that sits among the
        /// floating glass controls of a bar, at their height (the conversation's Find bar).
        case floatingGlass
    }

    @Binding var text: String
    var accessibilityIdentifier: String?
    var placeholder: String
    var autofocus: Bool
    /// Each new value puts focus back in the field, for a search reopened while already showing.
    var focusRequest: UUID?
    var chrome: Chrome
    /// Trailing secondary content drawn inside the field, before the clear button (Find's match
    /// count, as Safari's find field shows it).
    let accessory: Accessory
    /// Fills the field from the clipboard. When set, the field shows a Paste button while it is
    /// empty; once it has text, the clear button takes that trailing slot instead (as on iOS).
    var onPaste: (() -> Void)?
    /// Reports whether the field's editor really has focus, read from the window's first responder
    /// (SwiftUI focus does not follow focus that AppKit hands over). A picker gates its keyboard
    /// route on this.
    var onEditingChanged: ((Bool) -> Void)?
    @FocusState private var isFocused: Bool
    @State private var isEditing = false
    @State private var pendingFocusRequest: UUID?
    private var observesFirstResponder: Bool { autofocus || onEditingChanged != nil || focusRequest != nil }
    @Environment(\.isEnabled) private var isEnabled
    /// `.large` draws the big field (New Chat and New Group's "Name or npub"): the large pill
    /// height and inset. Every other size keeps the field's compact measures.
    @Environment(\.controlSize) private var controlSize
    /// The field had focus when a `.disabled` ancestor took it. AppKit resigns a disabled field's
    /// editor and SwiftUI never hands it back, so without this the user has to click back in after
    /// every disable (the add-members sheet disables the field while Invite resolves a paste).
    @State private var regainsFocusWhenEnabled = false

    init(
        text: Binding<String>,
        accessibilityIdentifier: String? = nil,
        placeholder: String = L10n.string("Search"),
        autofocus: Bool = false,
        focusRequest: UUID? = nil,
        onPaste: (() -> Void)? = nil,
        onEditingChanged: ((Bool) -> Void)? = nil,
        chrome: Chrome = .filled,
        @ViewBuilder accessory: () -> Accessory
    ) {
        _text = text
        self.accessibilityIdentifier = accessibilityIdentifier
        self.placeholder = placeholder
        self.autofocus = autofocus
        self.focusRequest = focusRequest
        self.onPaste = onPaste
        self.onEditingChanged = onEditingChanged
        self.chrome = chrome
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: MessagesSearchFieldLayout.glyphSpacing) {
            Image(systemName: MessagesSearchFieldLayout.glyph)
                .font(MessagesSearchFieldLayout.glyphFont)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(.primary)
                .focused($isFocused)
                // Searches take names, npubs and pasted keys: a correction or a capitalized first
                // letter offered over "npub1…" is never what the user meant.
                .autocorrectionDisabled()
                .accessibilityIdentifier(accessibilityIdentifier ?? "search.field")
                // SwiftUI focus alone loses to the open chat's composer, which already holds the
                // caret when New Chat opens; AppKit's first responder is set once the field is in
                // the key window.
                .background {
                    if observesFirstResponder {
                        SearchFieldFirstResponderBridge(
                            wantsInitialFocus: autofocus,
                            focusRequest: pendingFocusRequest,
                            onFocusRequestHandled: { request in
                                if pendingFocusRequest == request { pendingFocusRequest = nil }
                            },
                            onEditingChanged: { editing in
                                if editing {
                                    isFocused = true
                                } else if isEditing {
                                    // AppKit moved first responder elsewhere (the composer, another
                                    // control): drop SwiftUI's focus too, so the halo can't stay lit
                                    // on a field nobody is typing in. Only after editing had begun,
                                    // so the bridge's first "not yet" report can't undo autofocus.
                                    isFocused = false
                                }
                                isEditing = editing
                                onEditingChanged?(editing)
                            }
                        )
                    }
                }

            accessory

            if !text.isEmpty {
                Button {
                    text = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(L10n.string("Clear search"))
            } else if let onPaste {
                Button(action: onPaste) {
                    Label(L10n.string("Paste"), systemImage: "doc.on.clipboard")
                        .labelStyle(.iconOnly)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(L10n.string("Paste"))
                .accessibilityIdentifier("\(accessibilityIdentifier ?? "search.field").paste")
            }
        }
        .padding(
            .horizontal, chrome == .floatingGlass ? 12 : MessagesSearchFieldLayout.horizontalPadding(for: controlSize)
        )
        .padding(.vertical, 6)
        .frame(
            minHeight: chrome == .floatingGlass
                ? Self.floatingGlassHeight : (controlSize == .large ? WNPillFieldMetrics.height(for: .large) : nil)
        )
        .background {
            // The large compose field stands on the grey sidebar, where the quiet fill read as
            // disabled (z17yvtt): it takes the toolbar controls' glass instead.
            if chrome == .floatingGlass {
                Color.clear.wnFloatingGlass(in: Capsule(style: .continuous))
            } else if controlSize == .large {
                MessagesComposeFieldBackground()
            } else {
                MessagesSearchFieldBackground()
            }
        }
        // A plain text field draws no focus ring; the shared monochrome focus line says where typing
        // goes, the same as the sidebar search field (M-22).
        .capsuleFocusHalo(observesFirstResponder ? isEditing : isFocused)
        .task {
            if autofocus {
                isFocused = true
            }
        }
        .onChange(of: focusRequest) { _, request in
            guard let request else { return }
            pendingFocusRequest = request
            isFocused = true
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                regainsFocusWhenEnabled = true
            } else if isEnabled {
                // Lost while enabled: the user moved on, so a later re-enable must not pull focus back.
                regainsFocusWhenEnabled = false
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if enabled, regainsFocusWhenEnabled {
                isFocused = true
            }
        }
    }
}

extension MessagesSearchField {
    /// The glass field's height: the composer's 36 pt controls, so it lines up with glass circles.
    static var floatingGlassHeight: CGFloat { 36 }
}

extension MessagesSearchField where Accessory == EmptyView {
    init(
        text: Binding<String>,
        accessibilityIdentifier: String? = nil,
        placeholder: String = L10n.string("Search"),
        autofocus: Bool = false,
        focusRequest: UUID? = nil,
        onPaste: (() -> Void)? = nil,
        onEditingChanged: ((Bool) -> Void)? = nil
    ) {
        self.init(
            text: text,
            accessibilityIdentifier: accessibilityIdentifier,
            placeholder: placeholder,
            autofocus: autofocus,
            focusRequest: focusRequest,
            onPaste: onPaste,
            onEditingChanged: onEditingChanged
        ) {
            EmptyView()
        }
    }
}

/// The leading layout of `MessagesSearchField`: its glyph and the padding before it.
private enum MessagesSearchFieldLayout {
    static let glyph = "magnifyingglass"
    static let glyphFont = Font.callout
    static let glyphSpacing: CGFloat = 6

    static func horizontalPadding(for controlSize: ControlSize) -> CGFloat {
        controlSize == .large ? WNPillFieldMetrics.horizontalPadding : 10
    }
}

/// The round icon controls in the composer, the account rail, and the conversation header.
///
/// These are the other clients' `WnIconButton` in its `outline` form: a `fillSecondary` disc inside a
/// `borderTertiary` ring, stepping to the active fill when selected. There is no destructive form:
/// a live microphone replaces the whole composer with `VoiceRecordingComposerView` rather than
/// recoloring this control, and nothing else here is destructive.
struct MessagesCircleControlBackground: View {
    var isSelected = false

    var body: some View {
        Circle()
            .fill(isSelected ? WNColor.fillSecondaryActive : WNColor.fillSecondary)
            .overlay {
                Circle()
                    .stroke(WNColor.borderTertiary, lineWidth: 1)
            }
    }
}

extension View {
    /// The keyboard-focus cue for the app's capsule search fields: a 1 pt monochrome line just
    /// outside the capsule at 30% ink, like the system focus ring but in the app's ink instead of
    /// the accent color (M-22). One modifier for the sidebar search and `MessagesSearchField`; an
    /// inner stroke would read as a heavy black border.
    func capsuleFocusHalo(_ isFocused: Bool) -> some View {
        overlay {
            if isFocused {
                Capsule(style: .continuous)
                    .stroke(
                        Color.primary.opacity(MessagesLayout.focusHaloOpacity), lineWidth: MessagesLayout.focusHaloWidth
                    )
                    // Centred on a path half its width outside the capsule: the line runs from the
                    // capsule's edge outward, leaving the field's own fill and glass untouched.
                    .padding(-MessagesLayout.focusHaloWidth / 2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Finds the nearest editable text field around it once it is in a window, makes it AppKit's first
/// responder when asked, and reports whether it is really being edited by watching the window's
/// first responder (KVO-compliant), so a focus cue follows AppKit's real focus whether it came from
/// here, a click or the keyboard. A few short retries cover the field attaching after SwiftUI's
/// update (a toolbar item reaches its window late, an onboarding pane crossfades in). Shared by
/// `MessagesSearchField`, the sidebar search field (`SidebarSearchField`), `WNInput` and
/// `OnboardingKeyField`.
struct SearchFieldFirstResponderBridge: NSViewRepresentable {
    /// Make the field first responder once it is in the window, once per appearance (autofocus).
    /// Turning this off and on again asks once more.
    let wantsInitialFocus: Bool
    /// A pending request to put focus in the field, honoured whether or not it holds text: each new
    /// non-nil value makes the field first responder once more. `nil` asks for nothing.
    var focusRequest: UUID?
    var selectionOnFocus: NSRange?
    /// Called once a `focusRequest` has been honoured, so its owner can clear it; a request left
    /// set would otherwise focus the field again whenever it next appears.
    var onFocusRequestHandled: (UUID) -> Void = { _ in }
    /// How many superviews up to look for the field. A field in a toolbar item sits deeper in its
    /// item's hosting views than an inline field does.
    var ancestorSearchDepth = 6
    /// Called with the field's real editing state whenever it changes.
    let onEditingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onEditingChanged = onEditingChanged
        coordinator.onFocusRequestHandled = onFocusRequestHandled
        coordinator.ancestorSearchDepth = ancestorSearchDepth
        if !wantsInitialFocus { coordinator.didFocus = false }
        coordinator.wantsInitialFocus = wantsInitialFocus
        coordinator.pendingFocusRequest = focusRequest == coordinator.handledFocusRequest ? nil : focusRequest
        coordinator.selectionOnFocus = selectionOnFocus
        coordinator.attach(from: view, remaining: 8)
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var didFocus = false
        var wantsInitialFocus = false
        var pendingFocusRequest: UUID?
        var selectionOnFocus: NSRange?
        private var isDetached = false
        private(set) var handledFocusRequest: UUID?
        var ancestorSearchDepth = 6
        var onEditingChanged: (Bool) -> Void = { _ in }
        var onFocusRequestHandled: (UUID) -> Void = { _ in }
        private weak var field: NSTextField?
        private var observation: NSKeyValueObservation?
        private var lastReported: Bool?
        private var isAttaching = false

        func attach(from view: NSView, remaining: Int) {
            if let field, field.window != nil {
                // Out of the SwiftUI update that called us: focusing reports editing, and that
                // writes the field's state.
                DispatchQueue.main.async { [weak self] in self?.focusIfWanted() }
                return
            }
            guard !isAttaching else { return }
            isAttaching = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak view] in
                guard let self, !self.isDetached else { return }
                self.isAttaching = false
                guard let view else { return }
                if let window = view.window, let field = self.nearestTextField(to: view) {
                    self.field = field
                    self.observe(window)
                    self.focusIfWanted()
                } else if remaining > 0 {
                    self.attach(from: view, remaining: remaining - 1)
                }
            }
        }

        func stopObserving() {
            isDetached = true
            field = nil
            pendingFocusRequest = nil
            observation?.invalidate()
            observation = nil
        }

        private func focusIfWanted() {
            guard !isDetached else { return }
            let wantsFocus = (wantsInitialFocus && !didFocus) || pendingFocusRequest != nil
            if wantsFocus, let field, let window = field.window {
                let focused =
                    window.attachedSheet == nil && field.isEnabled && field.isEditable
                    && (field.currentEditor() != nil || window.makeFirstResponder(field))
                if focused { didFocus = true }
                if let request = pendingFocusRequest {
                    if focused, let selectionOnFocus, let editor = field.currentEditor() as? NSTextView {
                        let length = (editor.string as NSString).length
                        let location = min(selectionOnFocus.location, length)
                        editor.setSelectedRange(
                            NSRange(location: location, length: min(selectionOnFocus.length, length - location)))
                    }
                    pendingFocusRequest = nil
                    handledFocusRequest = request
                    // attach calls us on a later run-loop turn, outside the SwiftUI update.
                    onFocusRequestHandled(request)
                }
            }
            report()
        }

        private func observe(_ window: NSWindow) {
            observation?.invalidate()
            observation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.report() }
            }
        }

        private func report() {
            guard !isDetached else { return }
            let editing = isEditing
            guard editing != lastReported else { return }
            lastReported = editing
            onEditingChanged(editing)
        }

        /// The field is being edited when it, or the field editor working for it, is first responder.
        private var isEditing: Bool {
            guard let field, let responder = field.window?.firstResponder else { return false }
            if responder === field { return true }
            if let editor = responder as? NSTextView, editor.delegate === field { return true }
            return false
        }

        private func nearestTextField(to view: NSView) -> NSTextField? {
            guard let window = view.window, !view.bounds.isEmpty else { return nil }
            let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            var ancestor = view.superview
            for _ in 0..<ancestorSearchDepth {
                guard let current = ancestor else { break }
                if let field = Self.editableField(at: center, in: current, window: window) { return field }
                ancestor = current.superview
            }
            return nil
        }

        /// The bridge is the search field's background. Only its own field contains the bridge's
        /// center, even when the nearest hosting view also holds the other pane's search.
        private static func editableField(at center: CGPoint, in view: NSView, window: NSWindow) -> NSTextField? {
            guard !view.isHidden, view.window === window else { return nil }
            if let field = view as? NSTextField, field.isEditable,
                field.bounds.contains(field.convert(center, from: nil))
            {
                return field
            }
            for child in view.subviews {
                if let field = editableField(at: center, in: child, window: window) { return field }
            }
            return nil
        }
    }
}

struct MessagesSearchFieldBackground: View {
    var body: some View {
        // A filled capsule with no outline, the same quiet field as the sidebar search.
        Capsule(style: .continuous)
            .fill(Color(nsColor: .quaternarySystemFill))
    }
}

/// The large compose field's ground (New Chat's and New Group's "Name or npub"): the toolbar glass
/// controls' Liquid Glass on macOS 26, so the field stands out from the grey sidebar instead of
/// sinking into it; before macOS 26, the white control background with a hairline separator edge.
struct MessagesComposeFieldBackground: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(.regular, in: Capsule(style: .continuous))
        } else {
            Capsule(style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1 / max(displayScale, 1))
                }
        }
    }
}

#Preview("Compose field background") {
    MessagesComposeFieldBackground()
        .frame(width: 260, height: 36)
        .padding()
}

/// The composer's text field: a Liquid Glass pill on macOS 26+ (material fallback on macOS 15.6)
/// so scrolled transcript content refracts softly behind the floating composer.
struct MessagesComposerFieldBackground: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(
                    .regular,
                    in: RoundedRectangle(cornerRadius: MessagesLayout.composerFieldCornerRadius, style: .continuous)
                )
                // Over a white transcript the glass alone leaves the field's edge almost invisible;
                // a faint hairline keeps its outline without reading as a border or focus ring.
                .overlay {
                    RoundedRectangle(cornerRadius: MessagesLayout.composerFieldCornerRadius, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
        } else {
            RoundedRectangle(cornerRadius: MessagesLayout.composerFieldCornerRadius, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: MessagesLayout.composerFieldCornerRadius, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 1)
                }
        }
    }
}

extension View {
    /// The look every symbol inside the composer field shares (+, Emoji, Dictate): a plain
    /// secondary glyph on the field's own glass, never a second glass disc on top of it.
    func composerInlineControlLabel() -> some View {
        font(.body)
            .foregroundStyle(.secondary)
            .frame(width: MessagesLayout.composerInlineControlSize, height: MessagesLayout.composerInlineControlSize)
            .contentShape(Circle())
    }
}

/// The shared "liquid glass" recipe used by every chrome surface: a blurred
/// material under a scheme-aware tint. Each surface wraps this with its own
/// background-extension / safe-area composition (the order differs between the
/// `Messages*` and `Glass*` families), so only the duplicated inner fill lives
/// here.
struct GlassFill: View {
    @Environment(\.colorScheme) private var colorScheme
    var material: Material = .regularMaterial
    var darkOpacity: Double
    var lightOpacity: Double
    /// The wash laid over the material. `backgroundPrimary` already inverts between
    /// appearances — white over the light material, black over the dark one — so only the
    /// strength of the wash still has to be chosen per appearance.
    var tint: Color = WNColor.backgroundPrimary

    var body: some View {
        ZStack {
            Rectangle()
                .fill(material)
            tint
                .opacity(colorScheme == .dark ? darkOpacity : lightOpacity)
        }
    }
}

/// The window's base surface, behind every pane (F02/F03: native `windowBackgroundColor`).
struct MessagesWindowBackground: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .windowBackgroundColor))
            .ignoresSafeArea()
    }
}

/// The transcript, the detail panes, and the settings pages: native macOS window reading surface.
struct MessagesTranscriptBackground: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .windowBackgroundColor))
            .ignoresSafeArea()
    }
}

/// The conversation header, which reads as part of the transcript below it.
struct MessagesHeaderBackground: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .windowBackgroundColor))
    }
}

struct MessagesComposerBarBackground: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .windowBackgroundColor))
    }
}

/// The app's hairline. `borderTertiary` is the resting border on every other client — by a wide
/// margin the most-used border token there — and a separator is exactly that: a border with nothing
/// on either side of it.
struct GlassSeparator: View {
    enum Axis {
        case horizontal
        case vertical
    }

    var axis: Axis = .vertical

    var body: some View {
        Rectangle()
            .fill(WNColor.borderTertiary)
            .frame(
                width: axis == .vertical ? 1 : nil,
                height: axis == .horizontal ? 1 : nil
            )
    }
}

struct LiquidGlassBackground: View {
    var body: some View {
        GlassFill(darkOpacity: 0.18, lightOpacity: 0.28)
            .ignoresSafeArea()
    }
}

struct GlassRoundedBackground: View {
    var cornerRadius: CGFloat = 8
    var material: Material = .ultraThinMaterial
    var borderColor: Color?

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(material)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(borderColor ?? WNColor.borderTertiary, lineWidth: 1)
            }
    }
}

struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 8
    var material: Material = .ultraThinMaterial
    var borderColor: Color?

    func body(content: Content) -> some View {
        content
            .background {
                GlassRoundedBackground(
                    cornerRadius: cornerRadius,
                    material: material,
                    borderColor: borderColor
                )
            }
    }
}

struct GlassCapsuleBackground: View {
    /// The pill's surface. Defaults to the secondary fill; a reaction chip passes its own.
    var fill: Color = WNColor.fillSecondary
    var borderColor: Color?

    var body: some View {
        // Flat fill instead of `.ultraThinMaterial`. A material capsule renders a
        // `CABackdropLayer` blur per instance — fine once, but these are per-row chrome
        // (reaction pills), and rendering every visible one was a measurable slice
        // of initial-render / scroll cost (Instruments: CA::Render::copy_image / -[CAFilter
        // CA_copyRenderValue]). See the #205 scroll-performance work. `fillSecondary` keeps that
        // property — it is a plain opaque color, so there is no backdrop pass at all — and it is
        // the token the other clients put behind a pill, where `.quaternary` was the system's
        // hierarchical gray and belonged to no palette.
        Capsule(style: .continuous)
            .fill(fill)
            .overlay {
                if let borderColor {
                    Capsule(style: .continuous)
                        .stroke(borderColor, lineWidth: 1)
                }
            }
    }
}

/// The chat bubble's silhouette: one continuous radius on all four corners, clamped to half the
/// bubble's height so a short message resolves to a capsule.
///
/// This replaced an `UnevenRoundedRectangle` that tucked the sender's bottom corner in to 6pt —
/// a tail. The iOS prototype draws no tail: both bubbles are the same symmetric shape and the
/// side they are pinned to is what says who sent them. Clamping is why the shape is a `Shape`
/// rather than a rounded rectangle at a fixed radius — the radius depends on the rect, and a
/// one-line bubble is exactly the case the clamp is for.
struct MessageBubbleShape: Shape {
    /// The resting radius, for content tall enough to take it.
    nonisolated static let cornerRadius: CGFloat = 18

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(
            cornerRadius: min(rect.height / 2, Self.cornerRadius),
            style: .continuous
        )
        .path(in: rect)
    }
}

/// The pin marker on a pinned chat's avatar: the outline pin in the primary content colour on the
/// base surface's disc (a black pin on white in Light, white on black in Dark), with no ring, the unread badge's size, centred on the avatar's edge at its bottom-trailing point
/// so it never covers the initials (M-120).
///
/// It sits on the avatar rather than beside the title — the prototype's placement — for two
/// reasons. The title line is where a chat's *name* competes with its timestamp and its status
/// capsules, and pinning is the one row state that is true of the whole row rather than of its
/// last message; and the avatar corner is a slot the collapsed row already uses, so the same mark
/// survives the drawer narrowing to avatars.
///
/// The disc is opaque rather than a wash because it is drawn over an avatar whose fill is an accent
/// ramp step — a translucent mark would take that accent's hue and stop reading as chrome. A mid
/// gray disc was tried and read low-contrast in both appearances (board round 2026-12-04c).
struct ChatAvatarPinBadge: View {
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .caption2) private var diameter = WNBadge.Metrics.circleDiameter

    var body: some View {
        // The overlay is aligned at the avatar's corner. Move the disc's centre to the 45°
        // point of the avatar's edge and round the displacement to the display's pixel grid.
        let radius = MessagesLayout.chatRowAvatarSize / 2
        let exactOffset = diameter / 2 - radius * (1 - cos(.pi / 4))
        let offset = (exactOffset * displayScale).rounded() / displayScale
        // Fitted by its drawn shape, then nudged down half a point: the pin's head carries its
        // weight, so a box-centred pin reads high in the circle (board round 2026-12-03d).
        WNCenteredSymbol(name: "pin", size: WNBadge.Metrics.symbolSize, opticalOffset: 0.5)
            .foregroundStyle(WNColor.backgroundContentPrimary)
            .frame(width: diameter, height: diameter)
            .background(WNColor.backgroundPrimary, in: Circle())
            .offset(x: offset, y: offset)
            .accessibilityLabel(L10n.string("Pinned"))
    }
}

extension View {
    func menuLabelIcons() -> some View {
        labelStyle(.titleAndIcon)
    }

    /// Native macOS 26+ Liquid Glass floating control chrome with a clean material fallback on
    /// macOS 15.6 (no hard dark ring around translucent controls).
    @ViewBuilder
    func wnFloatingGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        }
    }

    func glassCard(
        cornerRadius: CGFloat = 8,
        material: Material = .ultraThinMaterial,
        borderColor: Color? = nil
    ) -> some View {
        modifier(
            GlassCardModifier(
                cornerRadius: cornerRadius,
                material: material,
                borderColor: borderColor
            ))
    }

    @ViewBuilder
    func nativeGlassButtonStyle() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// A circular glass icon button (e.g. close / cancel "✕" controls).
    @ViewBuilder
    func nativeGlassCircleButtonStyle() -> some View {
        self
            .buttonBorderShape(.circle)
            .nativeGlassButtonStyle()
    }

    @ViewBuilder
    func nativeWindowGlassBackground() -> some View {
        if #available(macOS 26.0, *) {
            self
                .containerBackground(.windowBackground, for: .window)
                .toolbarBackgroundVisibility(.automatic, for: .windowToolbar)
        } else {
            self.background(.regularMaterial)
        }
    }
}

/// Shared 28×28 circular dismiss/back control for sheet and column chrome.
///
/// Two appearances, because the two jobs are not the same weight. A **close** ✕ is the only
/// control in its corner and takes the glass disc. A **back** ‹ is navigation sitting beside a
/// title, and glass gives it the emphasis of a filled control — so it takes `outline` instead:
/// `MessagesCircleControlBackground`, the `WnIconButton.outline` disc this app already draws for
/// the composer and account-rail controls. That puts every back affordance on the secondary tier,
/// matching the settings header's chevron and `.wnSecondaryButtonStyle()`.
///
/// Note that circle control still strokes `borderTertiary`, which is the same value as its own
/// `fillSecondary` in Dark Aqua — so its ring is invisible there. The push tier moved to native
/// `.bordered` chrome (`.wnSecondaryButtonStyle()`). The demotion from glass holds either way; giving
/// the discs a visible edge — or a lift — is a separate change, because it also restyles the
/// composer and the account rail.
struct GlassCircleCloseButton: View {
    enum Appearance {
        /// The glass disc. For a ✕ that dismisses and is meant to read as prominent.
        case glass
        /// The palette's outline circle. For a ‹ that navigates back, or a ✕ that should not
        /// compete with the content it sits above.
        case outline
    }

    let symbol: String
    let helpText: String
    let appearance: Appearance
    let action: () -> Void

    init(
        symbol: String = "xmark",
        help: String = "Close",
        appearance: Appearance = .glass,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.helpText = help
        self.appearance = appearance
        self.action = action
    }

    var body: some View {
        switch appearance {
        case .glass:
            Button(action: action) {
                Image(systemName: symbol)
                    .wnFont(.semiBold12)
                    .frame(width: MessagesLayout.circleControlSize, height: MessagesLayout.circleControlSize)
            }
            // Named for the same reason `WNPrimaryButton` names it: `.glass` carries no colour and
            // tints from the environment, whose only app-wide source is `ContentView`. Every
            // caller of this branch is inside a `sheet`, which inherits none of it — so the disc
            // did not draw at all and the ✕ was left as a bare glyph.
            .tint(WNColor.fillPrimary)
            .nativeGlassCircleButtonStyle()
            .help(L10n.string(helpText))

        case .outline:
            Button(action: action) {
                Image(systemName: symbol)
                    .wnFont(.semiBold12)
                    // Named rather than inherited: the glyph sits on `fillSecondary`, so it is
                    // the `fill` family's content token that pairs with it. The app-wide default
                    // is `backgroundContentPrimary`, which currently resolves to the same value —
                    // true by coincidence, not by construction. See the pairing rule in `WNNSColor`.
                    .foregroundStyle(WNColor.fillContentSecondary)
                    .frame(width: MessagesLayout.circleControlSize, height: MessagesLayout.circleControlSize)
                    .background { MessagesCircleControlBackground() }
            }
            .buttonStyle(.plain)
            .help(L10n.string(helpText))
        }
    }
}
