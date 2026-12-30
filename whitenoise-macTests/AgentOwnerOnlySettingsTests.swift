import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
struct AgentOwnerOnlySettingsTests {
    private typealias F = AgentPreviewFixtures

    private static let ownerHex = String(repeating: "1", count: 64)
    private static let memberHex = String(repeating: "2", count: 64)

    @Test func decodesOwnerOnlyTrueFalseAndMissingDefaultingToFalse() throws {
        let record = F.record(
            id: F.eventId(1),
            event: [
                "type": "session",
                "state": "done",
                "title": "Session",
                "body": [
                    "owner": Self.ownerHex,
                    "settings": [
                        [
                            "id": "answers",
                            "label": "Answers in this group",
                            "value": "mentions",
                            "options": ["mentions", "all"],
                            "owner_only": true,
                        ],
                        [
                            "id": "model",
                            "label": "Model",
                            "value": "claude-opus",
                            "options": ["claude-opus", "claude-sonnet"],
                            "owner_only": false,
                        ],
                        [
                            "id": "mode",
                            "label": "Mode",
                            "value": "auto",
                            "options": ["auto", "plan"],
                        ],
                        [
                            "id": "prompt",
                            "label": "Who may prompt",
                            "value": "owner",
                            "options": ["default", "owner", "everyone"],
                            "owner_only": true,
                        ],
                        [
                            "id": "legacy_malformed",
                            "label": "Legacy",
                            "value": "on",
                            "owner_only": "yes",
                        ],
                    ],
                ],
            ]
        )

        let item = try #require(MessageAgentContext.make(record: record)?.item)
        guard case .session(let session) = item.body else {
            Issue.record("expected session body")
            return
        }
        let byId = Dictionary(uniqueKeysWithValues: (session.settings ?? []).map { ($0.id, $0) })
        #expect(byId["answers"]?.owner_only == true)
        #expect(byId["model"]?.owner_only == false)
        #expect(byId["mode"]?.owner_only == false)
        #expect(byId["prompt"]?.owner_only == true)
        #expect(byId["legacy_malformed"]?.owner_only == false)

        // Codable round-trip preserves owner_only.
        let encoded = try JSONEncoder().encode(byId["answers"])
        let decoded = try JSONDecoder().decode(AgentSetting.self, from: encoded)
        #expect(decoded.owner_only == true)
    }

    @Test func canEditSettingAppliesOwnerOnlyRuleUniformlyWithoutHardcodedIds() {
        let ownerOnlyStandard = AgentSetting(
            id: "future_group_read_scope",
            label: "Group reading",
            value: "mentions",
            options: ["mentions", "whole_group"],
            owner_only: true
        )
        let ownerOnlyPermission = AgentSetting(
            id: "prompt",
            label: "Who may prompt",
            value: "owner",
            options: ["owner", "everyone"],
            owner_only: true
        )
        let unrestrictedPermission = AgentSetting(
            id: "approve",
            label: "Who may approve",
            value: "everyone",
            options: ["owner", "everyone"],
            owner_only: false
        )
        let unrestrictedStandard = AgentSetting(
            id: "model",
            label: "Model",
            value: "claude-opus",
            options: ["claude-opus", "claude-sonnet"],
            owner_only: false
        )

        // Owner (case-insensitive hex match) can edit every setting.
        let upperOwner = Self.ownerHex.uppercased()
        #expect(
            AgentItemPresentation.canEditSetting(
                ownerOnlyStandard, ownerAccountIdHex: upperOwner, localAccountIdHex: Self.ownerHex))
        #expect(
            AgentItemPresentation.canEditSetting(
                ownerOnlyPermission, ownerAccountIdHex: upperOwner, localAccountIdHex: Self.ownerHex))
        #expect(
            AgentItemPresentation.canEditSetting(
                unrestrictedPermission, ownerAccountIdHex: upperOwner, localAccountIdHex: Self.ownerHex))
        #expect(
            AgentItemPresentation.canEditSetting(
                unrestrictedStandard, ownerAccountIdHex: upperOwner, localAccountIdHex: Self.ownerHex))

        // Another member cannot edit any `owner_only: true` setting (standard or permission),
        // while `owner_only: false` stays editable regardless of setting id.
        #expect(
            !AgentItemPresentation.canEditSetting(
                ownerOnlyStandard, ownerAccountIdHex: Self.ownerHex, localAccountIdHex: Self.memberHex))
        #expect(
            !AgentItemPresentation.canEditSetting(
                ownerOnlyPermission, ownerAccountIdHex: Self.ownerHex, localAccountIdHex: Self.memberHex))
        #expect(
            AgentItemPresentation.canEditSetting(
                unrestrictedPermission, ownerAccountIdHex: Self.ownerHex, localAccountIdHex: Self.memberHex))
        #expect(
            AgentItemPresentation.canEditSetting(
                unrestrictedStandard, ownerAccountIdHex: Self.ownerHex, localAccountIdHex: Self.memberHex))

        // Undeclared or blank owner leaves every setting editable as before.
        for missingOwner: String? in [nil, "", "   "] {
            #expect(
                AgentItemPresentation.canEditSetting(
                    ownerOnlyStandard, ownerAccountIdHex: missingOwner, localAccountIdHex: Self.memberHex))
            #expect(
                AgentItemPresentation.canEditSetting(
                    ownerOnlyPermission, ownerAccountIdHex: missingOwner, localAccountIdHex: Self.memberHex))
        }
    }

    @Test func readOnlySettingAccessibilityFormatsLabelOptionLabelSubtitleAndFallback() {
        let labeled = AgentSetting(
            id: "answers",
            label: "Answers in this group",
            value: "mentions",
            options: ["mentions", "all"],
            option_labels: ["mentions": "Mentions", "all": "All messages"],
            owner_only: true
        )
        let labeledA11y = AgentItemPresentation.readOnlySettingAccessibility(for: labeled)
        #expect(labeledA11y.label == "Answers in this group")
        #expect(labeledA11y.value == "Mentions")
        #expect(
            AgentItemPresentation.readOnlySettingHelpText(for: labeled)
                == "Answers in this group: Mentions")

        let parameterized = AgentSetting(
            id: "model",
            label: "Model",
            value: "grok[reasoning_effort=high]",
            option_labels: ["grok[reasoning_effort=high]": "grok-4.7"],
            owner_only: true
        )
        let paramA11y = AgentItemPresentation.readOnlySettingAccessibility(for: parameterized)
        #expect(paramA11y.label == "Model")
        #expect(paramA11y.value == "grok-4.7, reasoning_effort=high")
        #expect(
            AgentItemPresentation.readOnlySettingHelpText(for: parameterized)
                == "Model: grok-4.7 · reasoning_effort=high")

        let longFreeText = AgentSetting(
            id: "instructions",
            label: "Instructions",
            value: "Always summarize security risks before proposing changes.",
            options: nil,
            owner_only: true
        )
        #expect(
            AgentItemPresentation.readOnlySettingHelpText(for: longFreeText)
                == "Instructions: Always summarize security risks before proposing changes.")

        let permission = AgentSetting(
            id: "prompt",
            label: "Who may prompt",
            value: "owner",
            options: ["default", "owner", "everyone"],
            owner_only: true
        )
        let permA11y = AgentItemPresentation.readOnlySettingAccessibility(for: permission)
        #expect(permA11y.label == "Who may prompt")
        #expect(permA11y.value == L10n.string("Owner"))

        let empty = AgentSetting(id: "note", label: "Note", value: nil, owner_only: true)
        let emptyA11y = AgentItemPresentation.readOnlySettingAccessibility(for: empty)
        #expect(emptyA11y.label == "Note")
        #expect(emptyA11y.value == "—")
    }

    @Test func hostedNonOwnerSeesReadOnlyOwnerOnlySettingsWithoutMenuOrEditor() async throws {
        let session = AgentSessionBody(
            settings: [
                AgentSetting(
                    id: "answers",
                    label: "Answers in this group",
                    value: "mentions",
                    options: ["mentions", "all"],
                    option_labels: ["mentions": "Mentions", "all": "All messages"],
                    owner_only: true
                ),
                AgentSetting(
                    id: "custom_note",
                    label: "Custom Note",
                    value: "Keep short",
                    options: nil,
                    owner_only: true
                ),
                AgentSetting(
                    id: "model",
                    label: "Model",
                    value: "claude-opus",
                    options: ["claude-opus", "claude-sonnet"],
                    owner_only: false
                ),
                AgentSetting(
                    id: "prompt",
                    label: "Who may prompt",
                    value: "owner",
                    options: ["default", "owner", "everyone"],
                    owner_only: true
                ),
            ],
            owner: Self.ownerHex
        )
        let item = try makeSessionItem(session: session)
        var sentRequests: [AgentRequest] = []
        var actions = AgentRowActions.inert
        actions.localAccountIdHex = Self.memberHex
        actions.send = { sentRequests.append($0) }

        let view = AgentSessionControls(item: item, session: session, actions: actions)
            .padding(16)
            .frame(width: 480, height: 280, alignment: .topLeading)

        let host = HostedViewWindow(view, size: CGSize(width: 480, height: 280))
        defer { host.close() }
        let rep = try #require(await host.steadyDrawing(timeout: .seconds(5)))

        // Non-owner sees every label and value, including read-only owner-only settings.
        #expect(DrawnText.contains("Answers in this group", in: rep))
        #expect(DrawnText.contains("Mentions", in: rep))
        #expect(DrawnText.contains("Custom Note", in: rep))
        #expect(DrawnText.contains("Keep short", in: rep))
        #expect(DrawnText.contains("Who may prompt", in: rep))
        #expect(DrawnText.contains("Model", in: rep))

        // Only the unrestricted `Menu` setting (`model`) hosts an AppKit menu-button control;
        // none of the `owner_only` settings host a menu control.
        let controlLabels = appKitControlLabels(in: host.window.contentView)
        #expect(controlLabels.contains("Model: claude-opus"))
        #expect(!controlLabels.contains { $0.contains("Answers in this group") })
        #expect(!controlLabels.contains { $0.contains("Who may prompt") })
        #expect(!controlLabels.contains { $0.contains("Custom Note") })

        // Clicking a read-only free-text `owner_only` setting opens no popover and sends no request.
        let notePoint = try #require(DrawnText.center(of: "Custom Note", in: rep))
        host.click(at: notePoint)
        let openedPopover = await host.settle(timeout: .milliseconds(250)) {
            !(host.window.childWindows ?? []).isEmpty
        }
        #expect(!openedPopover)
        #expect(sentRequests.isEmpty)
    }

    @Test func hostedOwnerAndUndeclaredOwnerKeepInteractiveMenusAndPopoverEditors() async throws {
        let settings = [
            AgentSetting(
                id: "answers",
                label: "Answers in this group",
                value: "mentions",
                options: ["mentions", "all"],
                option_labels: ["mentions": "Mentions", "all": "All messages"],
                owner_only: true
            ),
            AgentSetting(
                id: "custom_note",
                label: "Custom Note",
                value: "Keep short",
                options: nil,
                owner_only: true
            ),
            AgentSetting(
                id: "prompt",
                label: "Who may prompt",
                value: "owner",
                options: ["owner", "everyone"],
                owner_only: true
            ),
        ]

        for (sessionOwner, localViewer) in [
            (Self.ownerHex as String?, Self.ownerHex),
            (nil as String?, Self.memberHex),
        ] {
            let session = AgentSessionBody(settings: settings, owner: sessionOwner)
            let item = try makeSessionItem(session: session)
            var actions = AgentRowActions.inert
            actions.localAccountIdHex = localViewer

            let view = AgentSessionControls(item: item, session: session, actions: actions)
                .padding(16)
                .frame(width: 480, height: 260, alignment: .topLeading)

            let host = HostedViewWindow(view, size: CGSize(width: 480, height: 260))
            defer { host.close() }
            let rep = try #require(await host.steadyDrawing(timeout: .seconds(5)))

            // Both option-based `owner_only` settings remain interactive AppKit menu controls.
            let controlLabels = appKitControlLabels(in: host.window.contentView)
            #expect(controlLabels.contains("Answers in this group: Mentions"))
            #expect(controlLabels.contains("Who may prompt: \(L10n.string("Owner"))"))

            // Clicking the free-text `owner_only` setting opens its editor popover.
            let notePoint = try #require(DrawnText.center(of: "Custom Note", in: rep))
            host.click(at: notePoint)
            let openedPopover = await host.settle(timeout: .seconds(2)) {
                !(host.window.childWindows ?? []).isEmpty
            }
            #expect(openedPopover)
            for child in host.window.childWindows ?? [] {
                child.close()
            }
        }
    }

    private func makeSessionItem(session: AgentSessionBody) throws -> AgentItem {
        let record = F.record(
            id: F.eventId(42),
            event: ["type": "session", "state": "done", "title": "Session", "body": [:]]
        )
        return try #require(MessageAgentContext.make(record: record)?.item)
    }

    /// Collects the labels exposed by AppKit menu-button accessibility children (SwiftUI
    /// `.menuStyle(.button)`), which exist for interactive menu controls and are absent for
    /// read-only `Text`.
    private func appKitControlLabels(in root: AnyObject?) -> [String] {
        guard let root else { return [] }
        var visited = Set<ObjectIdentifier>()
        var queue: [AnyObject] = [root]
        var labels: [String] = []
        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard visited.insert(ObjectIdentifier(current)).inserted else { continue }
            if let object = current as? NSObject {
                for selector in [
                    #selector(NSAccessibilityProtocol.accessibilityValue),
                    #selector(NSAccessibilityProtocol.accessibilityTitle),
                ] {
                    if object.responds(to: selector),
                        let text = object.perform(selector)?.takeUnretainedValue() as? String,
                        !text.isEmpty
                    {
                        labels.append(text)
                    }
                }
                for selector in [
                    #selector(NSAccessibilityProtocol.accessibilityChildren),
                    #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder),
                ] {
                    if object.responds(to: selector),
                        let children = object.perform(selector)?.takeUnretainedValue() as? [AnyObject]
                    {
                        queue.append(contentsOf: children)
                    }
                }
            }
            if let view = current as? NSView {
                queue.append(contentsOf: view.subviews)
            }
        }
        return labels
    }
}
