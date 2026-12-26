// coverage:ignore-file
//
//  DebugChatInfoPart+Ending.swift
//
//  Chat Info for people and groups in Debug Screens.
//
#if DEBUG
    import SwiftUI
    import MarmotKit
    extension DebugChatInfoPart {
        static func ending(_ app: DebugApp) { app.runtime.groupManagementStateById[id]?.canDisband = true }
        static func blockers(_ people: [Person], own: Bool = false) -> @MainActor (DebugApp) -> Void {
            { app in
                app.runtime.groupManagementStateById[id]?.disbandingBlockers =
                    people.map(\.id) + (own ? [DebugFixtures.accountIdHex] : [])
                app.runtime.groupManagementStateById[id]?.ownAccountBlocksDisbanding = own
            }
        }
        static func end(_ failure: MarmotKitError? = nil) -> @MainActor (DebugApp) async -> Void {
            { app in
                guard let state = app.workspace.groupDetailsSnapshot?.disband,
                    let model = app.session.accountScope?.disbandModel(groupIdHex: id)
                else { return }
                app.runtime.disbandGroupError = failure
                if failure == nil { app.hold(app.runtime.groupMutationGate) }
                _ = await model.endGroup(state, advisory: nil)
            }
        }
        static func failed(_ reason: DisbandFailureReasonFfi) -> DebugChat {
            club.with { chat in
                chat.isMine = false
                chat.changeGroup = {
                    $0.disbandRequest = .failed(requestedAtMs: DebugFixtures.minutesAgo(8) * 1000, reason: reason)
                }
                if reason == .noLongerMember { chat.membership = .removed }
            }
        }
        static func dismissFailure(_ fail: Bool) -> @MainActor (DebugApp) async -> Void {
            { app in
                if fail {
                    app.runtime.acknowledgeDisbandFailureError = MarmotKitError.TransportClosed
                } else {
                    holdAction(app)
                }
                _ = await app.session.accountScope?.disbandModel(groupIdHex: id).dismissFailure()
            }
        }
        static func alert(_ app: DebugApp) -> Bool {
            app.session.accountScope?.disbandModel(groupIdHex: id).alert != nil
        }
        static let endingGroup = DebugSection(
            "Ending a Group",
            [
                info(
                    "confirm ending", "You chose to end the group for everyone.", bottom: true, prepare: { ending($0) },
                    act: press("End Group…"), place: .sheet, check: showing("End Group")),
                info(
                    "your devices", "One of your devices needs an update.", bottom: true,
                    prepare: blockers([], own: true),
                    see: ["Update White Noise on your other devices before you can end this group."]),
                info(
                    "two members", "Two people need to update first.", bottom: true, prepare: blockers([.carol, .dan]),
                    see: [GroupDisbandPresentation.updateRequiredMessage(count: 2)]),
                info(
                    "you and another member", "Both you and Carol need to update.", bottom: true,
                    prepare: blockers([.carol], own: true),
                    see: [GroupDisbandPresentation.updateRequiredMessage(count: 2)]),
                info(
                    "many members", "Several members need to update first.", crowd, bottom: true,
                    prepare: blockers(Person.named), see: [GroupDisbandPresentation.updateRequiredMessage(count: 8)]),
                info(
                    "sending request", "Your request to end the group is being sent.", bottom: true,
                    prepare: { ending($0) }, act: end(), check: { $0.runtime.groupMutationGate.didReach }),
                info(
                    "members need updates", "Some members can’t receive the change.", bottom: true,
                    prepare: { ending($0) },
                    act: end(.DisbandingUnsupportedMembers(groupIdHex: id, memberIdsHex: [Person.carol.id])),
                    place: .sheet, check: { alert($0) }),
                info(
                    "unavailable", "This group doesn’t support ending yet.", bottom: true, prepare: { ending($0) },
                    act: end(.DisbandingNotEnabled(groupIdHex: id)), place: .sheet, check: { alert($0) }),
                info(
                    "already ending", "Another admin got there first.", bottom: true, prepare: { ending($0) },
                    act: end(.GroupDisbanding(groupIdHex: id)), place: .sheet, check: { alert($0) }),
                info(
                    "couldn’t end", "The connection closed while sending the request.", bottom: true,
                    prepare: { ending($0) }, act: end(.TransportClosed), place: .sheet, check: { alert($0) }),
            ])
        static let endStatus = DebugSection(
            "Group Ending Status",
            [
                info(
                    "accepted", "The group is closing for everyone.",
                    club.with {
                        $0.changeGroup = {
                            $0.disbanding = true
                            $0.disbandRequest = .pending(requestedAtMs: DebugFixtures.minutesAgo(1) * 1000)
                        }
                        $0.changeWindow = {
                            $0.header.disbanding = true
                            $0.header.capabilities.canSend = false
                        }
                    }, see: ["Ending Group…"]),
                info(
                    "ended", "Nobody can send new messages.",
                    club.with {
                        $0.changeGroup = { $0.disbanded = true }
                        $0.changeWindow = {
                            $0.header.lifecycle = .disbanded
                            $0.header.capabilities.canSend = false
                        }
                    }, see: ["Group ended"]),
                info(
                    "no longer an admin", "You lost your admin role before the group could end.",
                    failed(.noLongerAdmin), see: [GroupDisbandPresentation.failureMessage(.noLongerAdmin)]),
                info(
                    "no longer a member", "You left before the group could end.", failed(.noLongerMember),
                    see: [GroupDisbandPresentation.failureMessage(.noLongerMember)]),
                info(
                    "dismissing", "You dismissed the failed request.", failed(.noLongerAdmin),
                    act: dismissFailure(false), check: { waiting($0) }),
                info(
                    "couldn’t dismiss", "The failed request couldn’t be cleared.", failed(.noLongerAdmin),
                    act: dismissFailure(true), place: .sheet, check: { alert($0) }),
            ])
    }
#endif
