// coverage:ignore-file
//
//  DebugSheetsPart+Reports.swift
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSheetsPart {

        private enum Report { case group, direct, ready, unchecked, groupOnly, sending, failed, partial }
        private static func report(_ title: String, _ note: String, _ state: Report) -> DebugScreen {
            let direct = state == .direct
            let scenario = DebugScenario.chat(
                direct ? "" : "Book Club", with: direct ? [.carol] : [.carol, .dan, .erin],
                [DebugMessage(.carol, "Last chance to claim your prize!", 8)]
            ).preparing { app in
                app.runtime.isModerationReportingAvailable = state != .groupOnly
                if state == .sending { app.runtime.reportGate = app.holdAction() }
                if state == .failed { app.runtime.reportFailure = .TransportClosed }
                if state == .partial { app.runtime.moderationReportError = MarmotKitError.TransportClosed }
            }.then { app in
                guard let message = await app.lastMessage(), let cell = app.lastChatCell,
                    let safety = app.session.accountScope?.safetyModel(groupIdHex: DebugChat.id(0))
                else { return }
                let eligibility = safety.moderationEligibility(for: message, isDirectChat: direct)
                let model = ReportMessageViewModel(
                    eligibility: eligibility,
                    dependencies: .live(
                        messageId: message.id, authorAccountIdHex: eligibility.authorAccountIdHex, safety: safety,
                        reporter: safety.moderation))
                let ready = state != .group && !direct
                if ready { model.explanation = "The same prize offer keeps appearing in our group." }
                model.sendsToTeam = state != .unchecked
                app.reportDraft = model
                cell.host.rootView = AnyView(
                    cell.host.rootView.environment(\.initialReport, model)
                        .environment(\.initialReportReason, ready ? .spam : nil))
                if [.partial, .failed, .sending].contains(state) {
                    await app.wait { app.shows("Report Message") }
                    await model.submit()
                }
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                guard let model = app.reportDraft, app.shows("Report Message") else { return false }
                switch state {
                case .partial: return model.error != nil && model.groupOutcome != nil
                case .failed: return model.error != nil && !model.isLocked
                case .sending: return model.isSending && app.runtime.reportGate?.didReach == true
                case .unchecked: return model.canReportToTeam && !model.reportsToTeam
                case .groupOnly: return !model.canReportToTeam
                case .direct: return !model.reportsToGroup
                case .group: return model.reportsToGroup && model.explanation.isEmpty
                case .ready: return !model.explanation.isEmpty && model.canSubmit
                }
            }
        }
        private enum Review { case cards, more, empty, confirm, dismissing, error, loading, paging }
        private static func review(
            _ title: String, _ note: String, _ state: Review, hasOlder: Bool = false
        ) -> DebugScreen {
            let scenario = DebugScenario.chat(DebugChats.all[0].messages).preparing { app in
                let runtime = app.runtime
                let reports = [Person.carol, .dan].enumerated().map { i, person in
                    ContentReportFfi(
                        reportIdHex: DebugChat.id(41 + i), messageIdHex: DebugChat.id(60 + i),
                        messageAuthor: Person.erin.id, reporter: person.id, reason: i == 0 ? .spam : .impersonation,
                        explanation: i == 0 ? "This offer has appeared three times today." : "",
                        reportedAt: DebugFixtures.daysAgo(Double(i)), dismissed: false)
                }
                let paging = state == .paging || state == .loading
                runtime.contentReportPage = .init(
                    reports: state == .empty || state == .loading ? [] : state == .cards ? reports : [reports[0]],
                    nextCursor: paging || hasOlder || state == .more ? "older" : nil)
                if paging { runtime.nextReportsGate = app.holdRead() }
                if state == .dismissing { runtime.dismissReportGate = app.holdAction() }
                if state == .error { runtime.dismissReportFailure = .TransportClosed }
            }.then { app in
                app.resizeWindow(width: 1180, height: 1100)
                await app.openChatInfo(scrollingToEnd: true)
                guard let model = app.session.accountScope?.safetyModel(groupIdHex: DebugChat.id(0)) else { return }
                await app.wait { app.showsText("Reports") }
                // The pane can still be settling, and then a press goes nowhere.
                while app.window?.attachedSheet == nil, !Task.isCancelled {
                    await app.pressDetailsButton(containing: "Reports")
                    try? await Task.sleep(for: .milliseconds(550))
                }
                if state == .paging || state == .loading {
                    await app.wait { model.nextReportCursor != nil }
                    await model.loadMoreReports()
                }
                if [.confirm, .dismissing, .error].contains(state) {
                    await app.press("Dismiss Report")
                    if state != .confirm { await app.press("Dismiss") }
                }
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                guard let model = app.session.accountScope?.safetyModel(groupIdHex: DebugChat.id(0)),
                    app.window?.attachedSheet != nil
                else { return false }
                switch state {
                case .cards: return model.reports.count == 2
                case .more: return app.shows("Load more")
                case .empty: return app.showsText("No reports to review.")
                case .loading, .paging: return model.isLoadingReports && app.runtime.nextReportsGate?.didReach == true
                case .dismissing: return model.isModerating && app.runtime.dismissReportGate?.didReach == true
                case .error:
                    return model.error != nil
                        && app.showsText(UserFacingError.message(for: MarmotKitError.TransportClosed))
                case .confirm: return app.shows("Dismiss")
                }
            }
        }

        static let report = DebugSection(
            "Report Message",
            [
                report("in a group", "The group can read the report.", .group),
                report("in a direct chat", "Only the White Noise team receives the report.", .direct),
                report("ready to send", "A reason and explanation have been added.", .ready),
                report("private copy off", "The sender has chosen to tell only the group.", .unchecked),
                report("group only", "A private copy isn’t available.", .groupOnly),
                report("sending", "The group report is on its way.", .sending),
                report("couldn’t send", "The report can still be edited and sent again.", .failed),
                report("group received it", "Only the private copy needs another try.", .partial),
            ])

        static let reviewReports = DebugSection(
            "Group Reports",
            [
                review("open reports", "One person gave an explanation and another chose only a reason.", .cards),
                review("older reports", "More reports are available below the first one.", .more),
                review("confirm dismissal", "An admin is about to dismiss a report.", .confirm),
                review("nothing to review", "No reports are open.", .empty),
                review(
                    "looking for open reports", "The next page is loading before any open reports appear.", .loading),
                review("loading older reports", "Earlier reports are loading below an open one.", .paging),
                review(
                    "dismissing", "The report is being dismissed, and older ones can’t be loaded meanwhile.",
                    .dismissing,
                    hasOlder: true),
                review("couldn’t dismiss", "The report stays open and the error is partly hidden below it.", .error),
                review("couldn’t dismiss", "", .error, hasOlder: true).askingAgain(
                    "dismissing again", "The report is being dismissed again and the earlier error is still there.",
                    asking: { app in
                        app.runtime.dismissReportGate = app.holdAction()
                        await app.press("Dismiss Report")
                        await app.press("Dismiss")
                    }, isAsking: { $0.runtime.dismissReportGate?.didReach == true }),
            ])

    }
#endif
