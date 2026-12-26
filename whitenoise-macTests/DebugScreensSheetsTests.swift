import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct DebugScreensSheetsTests {
    @Test func newChat() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["New Chat"]) }
    @Test func findPeople() async {
        await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["New Chat Search"])
    }
    @Test func newGroup() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["New Group"]) }
    @Test func setup() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Set Up Group"]) }
    @Test func members() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Add Members"]) }
    @Test func groups() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Add to Group"]) }
    @Test func editGroup() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Edit Group"]) }
    @Test func report() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Report Message"]) }
    @Test func reviewReports() async {
        // A dismissal confirmation can shield the controls in the other hosted windows.
        let reports = DebugSheetsPart.reviewReports
        for screen in reports.screens {
            let section = DebugSection(reports.title, [screen])
            await HostedDebugApp.openEveryState(of: DebugPart(title: DebugSheetsPart.part.title, sections: [section]))
        }
    }
    @Test func web() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Group Image Search"]) }
    @Test func crop() async { await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Crop Image"]) }
    @Test func sharedMedia() async {
        await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Shared Media Library"])
    }
    @Test func accountMedia() async {
        await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Media and Files"])
    }
    @Test func viewer() async {
        await HostedDebugApp.openEveryState(of: DebugSheetsPart.part, in: ["Shared Media Viewer"])
    }
}
