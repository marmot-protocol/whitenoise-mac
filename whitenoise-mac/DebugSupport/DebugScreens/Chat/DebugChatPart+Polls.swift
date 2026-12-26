// coverage:ignore-file
//
//  DebugChatPart+Polls.swift
//
//  Creating a poll from the attachment panel.
//

#if DEBUG
    import AppKit
    import MarmotKit

    extension DebugChatPart {
        private enum Draft { case empty, full, sending, missing, failure }
        static let newPoll = DebugSection(
            "New Poll in Chat",
            [
                create("empty", "The reader has chosen Poll from the attachment panel.", .empty),
                create("ten options", "The poll has reached the limit of ten choices.", .full),
                create("sending", "The poll is on its way to the group.", .sending),
                create("missing question", "The reader pressed Send without a question.", .missing),
                create("couldn’t send", "The group couldn’t receive the poll.", .failure),
            ])

        private static func create(_ title: String, _ note: String, _ state: Draft) -> DebugScreen {
            DebugScreen(
                title, note,
                .chat(club).preparing { app in
                    if state != .missing && state != .empty {
                        let books = [
                            "The Old Mill", "Looking North", "Another Summer", "The Lighthouse", "Beyond the Bay",
                            "The Silent Room", "Pinewood", "Paper Boats", "East of Town", "The Last Apple",
                        ]
                        var draft = PollDraft()
                        draft.question = "Which book should we read next?"
                        draft.options = Array(books.prefix(state == .full ? 10 : 2))
                        app.initialPollDraft = draft
                    }
                    if state == .sending { app.runtime.pollCreationGate = app.holdAction() }
                    if state == .failure { app.runtime.pollActionError = MarmotKitError.NoUsableRelay }
                }.then { app in
                    guard await app.lastMessage() != nil else { return }
                    await app.press("composer.attachments")
                    await app.press("composer.attachments.poll")
                    await app.wait { app.window?.attachedSheet != nil && app.shows("New Poll") }
                    guard !Task.isCancelled, state != .empty, state != .full else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    await app.press("Send")
                }
            ).shows(in: .sheet) { app in
                switch state {
                case .empty: return app.shows("New Poll")
                case .missing: return app.shows("Enter a question.")
                case .full: return app.shows("The Last Apple") && !app.shows("Add Option")
                case .sending: return app.runtime.pollCreationGate?.didReach == true
                case .failure: return !app.runtime.createdPolls.isEmpty && app.canPress("Send")
                }
            }
        }
    }
#endif
