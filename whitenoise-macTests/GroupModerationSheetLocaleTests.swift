import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// The admin Reports sheet speaks the app language it was presented in. A sheet's window starts
/// from the system locale, so the section has to hand its own `\.locale` on.
@MainActor
struct GroupModerationSheetLocaleTests {
    @Test func theReportsSheetUsesThePresentersLocaleNotTheSystemOne() async throws {
        // German is neither the system language nor any app language this Mac is likely to have
        // persisted, so only the injected locale can produce it.
        let german = Locale(identifier: "de")
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = GroupSafetyViewModel(accountRef: "account", groupIdHex: "group", runtime: runtime)
        await model.load(canModerate: true)

        let host = HostedViewWindow(
            Form { GroupModerationSection(model: model, memberName: { $0 }) }
                .formStyle(.grouped)
                .environment(\.locale, german),
            size: CGSize(width: 520, height: 200))
        defer {
            if let sheet = host.window.attachedSheet { host.window.endSheet(sheet) }
            host.close()
        }

        let reports = L10n.string("Reports", locale: german)
        let emptyState = L10n.string("No reports to review.", locale: german)
        try #require(reports != "Reports" && emptyState != "No reports to review.")

        #expect(await host.clickLabel(reports))
        try #require(await host.settle { host.window.attachedSheet != nil })
        let sheet = try #require(host.window.attachedSheet)

        var drawing: NSBitmapImageRep?
        let drewGerman = await host.settle {
            drawing = host.snapshot(of: sheet)
            return drawing.map { DrawnText.contains(emptyState, in: $0) } == true
        }
        let recognized = drawing.map { DrawnText.recognized(in: $0) } ?? ""
        #expect(drewGerman, "The sheet drew: \(recognized)")
        #expect(!DrawnText.contains("No reports to review.", in: try #require(drawing)))
    }
}
