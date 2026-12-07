import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
struct SettingsAppPagesTests {
    /// The selectable-text default used by Settings must not swallow clicks on the switch label.
    /// When macOS requires approval, the same click must open Login Items without registering again.
    @Test func loginItemLabelChangesTheSettingOrOpensApproval() async throws {
        let service = FakeLaunchAtLoginService(status: .notRegistered)
        let controller = LaunchAtLoginController(service: service)
        let host = HostedViewWindow(
            LaunchAtLoginRow(controller: controller)
                .textSelection(.enabled)
                .padding()
                .frame(width: 500, alignment: .leading),
            size: CGSize(width: 500, height: 160))
        defer { host.close() }
        let content = try #require(host.window.contentView)
        func findSwitch(in view: NSView) -> NSSwitch? {
            if let control = view as? NSSwitch { return control }
            return view.subviews.compactMap { findSwitch(in: $0) }.first
        }
        let control = try #require(findSwitch(in: content))
        func clickLabel() {
            let switchCenter = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
            host.click(at: CGPoint(x: 65, y: content.bounds.height - switchCenter.y))
        }

        clickLabel()
        #expect(await host.settle { controller.isEnabled })
        service.status = .requiresApproval
        controller.refresh()
        #expect(await host.settle { control.state == .off })
        clickLabel()
        #expect(await host.settle { service.openSystemSettingsCallCount == 1 })
        #expect(service.registerCallCount == 1)
        #expect(service.unregisterCallCount == 0)
    }

    @Test func loginItemErrorsDistinguishMissingRegistrationFromPendingApproval() throws {
        #expect(LaunchAtLoginFailure(turningOn: true, errorMessage: nil, status: .requiresApproval) == nil)
        let missing = try #require(LaunchAtLoginFailure(turningOn: true, errorMessage: nil, status: .notFound))
        let removal = try #require(
            LaunchAtLoginFailure(turningOn: false, errorMessage: "Service refused removal", status: .enabled))
        #expect(!missing.message.isEmpty)
        #expect(missing.title != removal.title)
        #expect(removal.message == "Service refused removal")
    }

    @Test func codexPromptPreviewKeepsCopyTextAndLinksOnlyTheTwoGuides() {
        let prompt = AIAgentConnector.codex.prompt(npub: "npub1test")
        let preview = PromptLinks.attributed(prompt)
        #expect(String(preview.characters) == prompt)
        let linkedText = preview.runs.filter { $0.link != nil }.map { String(preview[$0.range].characters) }
        #expect(linkedText.count == 2)
        #expect(
            Set(linkedText) == [
                "https://github.com/marmot-protocol/mdk/blob/master/integrations/codex/marmot/README.md",
                "https://github.com/marmot-protocol/mdk/blob/master/crates/agent-connector/README.md",
            ])
        #expect(preview.runs.compactMap(\.link).map(\.absoluteString) == linkedText)
    }
}
