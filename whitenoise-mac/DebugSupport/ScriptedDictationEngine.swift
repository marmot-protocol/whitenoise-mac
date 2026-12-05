// coverage:ignore-file
//  A scripted dictation recognizer for DEBUG launches, so the composer's dictation can be shown
//  and captured without a microphone. Ignored by coverage: it is a test double.

#if DEBUG
    import Foundation

    extension DictationEngine {
        /// `-uiFixtureDictation "<words>"` (or `words_like_this`): dictation "hears" these words, one at a time, the last
        /// one still a guess, and keeps listening until stopped; nil without the argument.
        static var uiFixtureScripted: DictationEngine? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-uiFixtureDictation"), index + 1 < arguments.count
            else { return nil }
            // Underscores stand for spaces, for launchers that split arguments on spaces.
            let words = arguments[index + 1].split(whereSeparator: { $0 == " " || $0 == "_" }).map(String.init)
            return DictationEngine { _, onUpdate, _ in
                var transcript = DictationTranscript()
                let feed = Task { @MainActor in
                    for (offset, word) in words.enumerated() {
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled else { return }
                        let isLast = offset == words.count - 1
                        transcript.apply((offset == 0 ? "" : " ") + word, isFinal: !isLast)
                        onUpdate(transcript)
                    }
                }
                return DictationSession(
                    finish: {
                        feed.cancel()
                        return DictationResult(text: words.joined(separator: " "), isComplete: true)
                    },
                    cancel: { feed.cancel() }
                )
            }
        }
    }
#endif
