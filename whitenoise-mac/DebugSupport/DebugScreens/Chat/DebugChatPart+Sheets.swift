// coverage:ignore-file
//
//  DebugChatPart+Sheets.swift
//
//  Earlier versions of a message and the people who voted in a poll.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugChatPart {
        private enum Page {
            case full, more, moreLoading, moreFailed, empty, loading, failed, deleted, retrying, moreRetrying
        }

        static let history = DebugSection(
            "Message Edit History",
            [
                history("all versions", "The sender changed the meeting time twice.", .full),
                history("own message", "You changed the meeting time twice.", .full, own: true),
                history("earlier versions", "There are more changes to read.", .more),
                history("loading earlier versions", "Load More was pressed.", .moreLoading),
                history("couldn’t load earlier versions", "The versions already read stay.", .moreFailed),
                history("no versions", "This Mac doesn’t have the older versions.", .empty),
                history("loading versions", "The changes are still loading.", .loading),
                history("couldn’t load versions", "The earlier messages couldn’t be read.", .failed),
                history("trying again", "Retry was pressed after the versions couldn’t be read.", .retrying),
                history(
                    "trying again for earlier versions", "Retry was pressed below the versions read.", .moreRetrying),
            ])

        private static func history(_ title: String, _ note: String, _ page: Page, own: Bool = false)
            -> DebugScreen
        {
            let current = "Meet by the library at half past six."
            let scenario = DebugScenario.chat([
                DebugMessage(.dan, "Where shall we meet?", 45),
                DebugMessage(own ? .me : .carol, current, 38).edited(times: 2),
            ]).preparing { app in
                guard let record = app.runtime.timelinePagesByGroupId[DebugFixtures.groupIdHex]?.messages.last else {
                    return
                }
                let versions = [current, "Meet by the library at six.", "Meet at five."].enumerated().map { i, text in
                    TimelineEditVersionFfi(
                        messageIdHex: i == 2 ? record.messageIdHex : "\(record.messageIdHex)-edit-\(i)",
                        editedAt: record.timelineAt + UInt64(2 - i) * 30, plaintext: text)
                }
                switch page {
                case .loading: app.runtime.editHistoryReadGate = app.holdRead()
                case .failed, .retrying:
                    app.runtime.editHistoryReadError = MarmotKitError.StorageBusy(details: "Reading history")
                case .empty, .deleted: break
                case .full, .more, .moreLoading, .moreFailed, .moreRetrying:
                    app.runtime.messageEditHistoryPages[record.messageIdHex] = versions.splitPages(more: page != .full)
                }
            }.then { app in
                func retry() async {
                    await app.wait { app.canPress("Retry") }
                    app.runtime.editHistoryReadGate = app.holdRead()
                    await app.press("Retry")
                }
                app.workspace.messagePendingEditHistory = await app.lastMessage()
                if page == .retrying { await retry() }
                guard [.moreLoading, .moreFailed, .moreRetrying].contains(page) else { return }
                await app.wait { app.canPress("Load More") }
                if page == .moreLoading {
                    app.runtime.editHistoryReadGate = app.holdRead()
                } else {
                    app.runtime.editHistoryReadError = MarmotKitError.StorageBusy(details: "Reading history")
                }
                await app.press("Load More")
                if page == .moreRetrying { await retry() }
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                switch page {
                case .retrying, .moreRetrying:
                    app.runtime.editHistoryReadGate?.didReach == true && app.shows("Retry")
                        && app.showsText("Meet by the library at six.") == (page == .moreRetrying)
                case .full: app.showsText("Meet at five.") && app.showsText("You") == own
                case .more: app.shows("Load More")
                case .loading: app.runtime.editHistoryReadGate?.didReach == true
                case .moreLoading: app.runtime.editHistoryReadGate?.didReach == true && app.showsText(current)
                case .failed: app.shows("Retry") && !app.showsText("Meet by the library at six.")
                case .moreFailed: app.shows("Retry") && app.showsText("Meet by the library at six.")
                case .empty, .deleted: app.shows("Earlier versions aren’t available on this Mac.")
                }
            }
        }

        static let votes = DebugSection(
            "Chat Poll Votes",
            [
                votes("by option", "The group can see who chose each day.", .full),
                votes("blocked voter", "Dan’s vote still counts after you block him.", .full, blocked: true),
                votes("more votes", "The list continues on another page.", .more),
                votes("loading more votes", "Load More was pressed.", .moreLoading),
                votes("couldn’t load more votes", "The votes already read stay.", .moreFailed),
                votes("no votes", "Nobody has chosen a day yet.", .empty),
                votes("poll deleted", "The poll was deleted while you were reading the votes.", .deleted),
                votes("loading votes", "The list of voters is still loading.", .loading),
                votes("couldn’t load votes", "The list couldn’t be read.", .failed),
                votes("trying again", "Retry was pressed after the list couldn’t be read.", .retrying),
                votes("trying again for more votes", "Retry was pressed below the votes read.", .moreRetrying),
            ])

        private static let meeting = DebugMessage(.carol, "When can you meet?", 30)
            .poll([("Thursday", 2), ("Friday", 1)], endsAt: DebugFixtures.daysAgo(-2))

        private static func votes(_ title: String, _ note: String, _ page: Page, blocked: Bool = false) -> DebugScreen {
            let empty = DebugMessage(.carol, "When can you meet?", 30).poll([("Thursday", 0), ("Friday", 0)])
            let scenario = DebugScenario.chat([page == .empty ? empty : meeting]).preparing { app in
                if blocked {
                    app.runtime.blockedUsers = [
                        .init(
                            publicKey: DebugChats.Person.dan.id, isPrivate: true,
                            createdAtMs: Int64(DebugFixtures.minutesAgo(10)) * 1000)
                    ]
                }
                let votes = [DebugChats.Person.carol, .dan, .erin].enumerated().map { i, person in
                    PollVoteFfi(
                        voterAccountIdHex: person.id, optionIds: [i == 1 ? "option-1" : "option-0"],
                        votedAt: DebugFixtures.minutesAgo(Double(25 - i * 5)))
                }
                switch page {
                case .loading: app.runtime.pollVotesGates = [app.holdRead()]
                case .failed, .retrying:
                    if page == .retrying { app.runtime.pollVotesGates = [BlockingFfiGate(), app.holdRead()] }
                    app.runtime.pollVotesError = MarmotKitError.NoUsableRelay
                case .empty: break
                case .full, .deleted: app.runtime.pollVotePages = [.init(votes: votes, hasMoreAfter: false)]
                case .more, .moreLoading, .moreFailed, .moreRetrying:
                    // The first page comes through, the next one waits.
                    if page == .moreLoading { app.runtime.pollVotesGates = [BlockingFfiGate(), app.holdRead()] }
                    if page == .moreRetrying {
                        app.runtime.pollVotesGates = [BlockingFfiGate(), BlockingFfiGate(), app.holdRead()]
                    }
                    app.runtime.pollVotePages = [
                        .init(votes: Array(votes.prefix(2)), hasMoreAfter: true),
                        .init(votes: Array(votes.suffix(1)), hasMoreAfter: false),
                    ]
                }
            }.then { app in
                func retry() async {
                    await app.wait { app.canPress("Retry") }
                    await app.press("Retry")
                }
                guard let item = await app.lastMessage(), let poll = item.poll else { return }
                app.chatModel?.showPollVotes(messageIdHex: item.id, poll: poll)
                if page == .deleted {
                    await app.wait { app.chatModel?.pollVotes?.votes.isEmpty == false }
                    app.removeLastMessage()
                }
                if page == .retrying { await retry() }
                guard [.moreLoading, .moreFailed, .moreRetrying].contains(page) else { return }
                await app.wait { app.canPress("Load More") }
                if page != .moreLoading { app.runtime.pollVotesError = MarmotKitError.NoUsableRelay }
                await app.press("Load More")
                if page == .moreRetrying { await retry() }
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                guard let model = app.chatModel?.pollVotes else { return false }
                switch page {
                case .full: return model.votes.count == 3 && (!blocked || app.showsText("Blocked"))
                case .more: return model.hasMoreAfter
                case .empty: return model.showsNoVotes && model.poll != nil
                case .deleted: return model.showsNoVotes && model.poll == nil
                case .loading: return model.isLoading && app.heldChatReads.first?.didReach == true
                case .moreLoading:
                    return model.isLoading && model.votes.count == 2 && app.heldChatReads.first?.didReach == true
                case .failed: return model.failed && !model.isLoading && model.votes.isEmpty
                case .retrying, .moreRetrying:
                    return model.failed && model.isLoading && model.votes.isEmpty == (page == .retrying)
                        && app.heldChatReads.first?.didReach == true
                case .moreFailed: return model.failed && model.votes.count == 2
                }
            }
        }

        static let voting = DebugSection(
            "Voting in Chat",
            [
                DebugScreen(
                    "already voted", "The reader has chosen one day.",
                    .chat([DebugMessage(.carol, "Which day?", 45).poll([("Thursday", 2), ("Friday", 1)], chosen: [0])])
                ).shows { $0.hasLoadedChat },
                DebugScreen(
                    "read only", "The group has invited the reader, who can’t vote yet.",
                    .chat([meeting]) {
                        $0.isInvitation = true
                        $0.isMine = false
                        $0.admins = [.carol]
                    }
                ).shows { $0.chatModel?.snapshot?.pendingConfirmation == true },
                DebugScreen(
                    "sending a vote", "The reader has just chosen Friday.",
                    .chat([meeting]).preparing { $0.runtime.pollVoteGates = [$0.holdAction()] }.then { app in
                        guard let item = await app.lastMessage(), let poll = item.poll else { return }
                        try? await app.chatModel?.votePoll(option: "option-1", messageIdHex: item.id, poll: poll)
                    }
                ).shows {
                    $0.chatModel?.pendingPollSelections.isEmpty == false && $0.heldChatActions.first?.didReach == true
                },
            ])
    }

    private extension Array where Element == TimelineEditVersionFfi {
        func splitPages(more: Bool) -> [TimelineEditHistoryPageFfi] {
            guard more else { return [.init(versions: reversed(), hasMoreBefore: false)] }
            return [
                .init(versions: prefix(2).reversed(), hasMoreBefore: true),
                .init(versions: Array(suffix(1)), hasMoreBefore: false),
            ]
        }
    }
#endif
