import SwiftUI

/// Drops the transcripts of recordings that left the conversation's window, in a zero-size observer
/// leaf so `ConversationView` neither reads the window's messages nor builds their set: that happens
/// here, and only while some recording has a transcript or one under way.
struct AudioTranscriptionWindowObserver: View {
    let workspace: WorkspaceState
    let transcriptions: AudioTranscriptionsViewModel

    var body: some View {
        if transcriptions.hasWork {
            AudioTranscriptionWindowSync(workspace: workspace, transcriptions: transcriptions)
        }
    }
}

private struct AudioTranscriptionWindowSync: View {
    let workspace: WorkspaceState
    let transcriptions: AudioTranscriptionsViewModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: AudioTranscriptionSources.liveMessageIDs(in: workspace.transcript.messages), initial: true) {
                _, liveMessageIDs in
                transcriptions.retain(liveMessageIDs: liveMessageIDs)
            }
    }
}

#Preview("Audio transcription window observer") {
    let workspace = WorkspaceState.preview()
    let transcriptions = AudioTranscriptionsViewModel(
        engine: AudioTranscriptionEngine(isAvailable: true) { _, _ in
            try await Task.sleep(for: .seconds(3_600))
            return ""
        },
        localeIdentifiers: { [] },
        requestModelDownload: { _ in .unknown }
    )
    // A recording in the window, mid-transcription: the observer mounts the sync, which keeps it.
    let key = AudioTranscriptionKey(
        messageID: workspace.transcript.messages.first?.id ?? "preview", attachmentID: "audio", contentID: "sha")
    transcriptions.transcribe(key, audio: Data())
    return Text(verbatim: "Transcript window")
        .padding()
        .background {
            AudioTranscriptionWindowObserver(workspace: workspace, transcriptions: transcriptions)
        }
}
