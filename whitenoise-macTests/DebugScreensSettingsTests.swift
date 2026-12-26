import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct DebugScreensSettingsTests {
    @Test func window() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Settings Window"])
    }
    @Test func profile() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Profile Settings"])
    }
    @Test func addresses() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Profile Addresses"])
    }
    @Test func notifications() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Notification Settings"])
    }
    @Test func keys() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Keys on This Mac"])
    }
    @Test func backup() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Private Key Backup"])
    }
    @Test func signer() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Remote Signer Settings"])
    }
    @Test func relays() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Settings Relays"])
    }
    @Test func details() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Settings Relay Details"])
    }
    @Test func adding() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Adding a Relay"])
    }
    @Test func data() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Download Settings"])
    }
    @Test func usage() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Storage by Chat"])
    }
    @Test func files() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Stored Attachments"])
    }
    @Test func removeFiles() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Removing Stored Files"])
    }
    @Test func privacy() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Privacy Settings"])
    }
    @Test func logSettings() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Diagnostic Log Settings"])
    }
    @Test func help() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Sharing Diagnostics"])
    }
    @Test func developer() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Developer Settings"])
    }
    @Test func packages() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Settings Key Packages"])
    }
    @Test func recovery() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Group Recovery Settings"])
    }
    @Test func blocked() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Blocked People in Settings"])
    }
    @Test func preferences() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["General Preferences"])
    }
    @Test func appearance() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Appearance Settings"])
    }
    @Test func translation() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Translation Preferences"])
    }
    @Test func speech() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Dictation Preferences"])
    }
    @Test func sidebar() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Settings Profile Card"])
    }
    @Test func qr() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Profile QR Codes"])
    }
    @Test func deletion() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Deleting a Profile"])
    }
    @Test func signOut() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Signing Out in Settings"])
    }
    @Test func search() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Searching Settings"])
    }
    @Test func agents() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Agent Settings"])
    }
    @Test func donation() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Donation Settings"])
    }
    @Test func support() async {
        await HostedDebugApp.openEveryState(of: DebugSettingsPart.part, in: ["Support Settings"])
    }
}
