// coverage:ignore-file
//
//  FakeMarmotRuntime+Groups.swift
//
//  Groups, invites, membership management, disbanding, advisories, retention, recovery and moderation reports on `FakeMarmotRuntime`.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension FakeMarmotRuntime {
        func waitUntilGroupManagementStateGateReached() async {
            await groupManagementStateGate.waitUntilReached()
        }
        func installDirectGroup(
            _ group: AppGroupRecordFfi,
            selfAccountIdHex: String,
            otherAccountIdHex: String,
            otherDisplayName: String,
            otherProfile: UserProfileMetadataFfi
        ) {
            groups = [group]
            registerDirectGroupDetails(
                group,
                selfAccountIdHex: selfAccountIdHex,
                otherAccountIdHex: otherAccountIdHex,
                otherDisplayName: otherDisplayName,
                otherProfile: otherProfile
            )
        }
        /// Install a direct group *alongside* the supplied companion groups (which stay raw group
        /// chats) instead of replacing the whole group set. Lets a test keep the direct chat
        /// non-selected while another, more-recent chat is auto-selected on bootstrap.
        func installDirectGroup(
            _ group: AppGroupRecordFfi,
            alongside companions: [AppGroupRecordFfi],
            selfAccountIdHex: String,
            otherAccountIdHex: String,
            otherDisplayName: String,
            otherProfile: UserProfileMetadataFfi
        ) {
            installGroups(companions + [group])
            registerDirectGroupDetails(
                group,
                selfAccountIdHex: selfAccountIdHex,
                otherAccountIdHex: otherAccountIdHex,
                otherDisplayName: otherDisplayName,
                otherProfile: otherProfile
            )
        }
        private func registerDirectGroupDetails(
            _ group: AppGroupRecordFfi,
            selfAccountIdHex: String,
            otherAccountIdHex: String,
            otherDisplayName: String,
            otherProfile: UserProfileMetadataFfi
        ) {
            profilesByAccountId[otherAccountIdHex] = otherProfile
            let details = GroupDetailsFfi(
                group: group,
                members: [
                    GroupMemberDetailsFfi(
                        memberIdHex: selfAccountIdHex,
                        account: "Desktop Account",
                        local: true,
                        isAdmin: true,
                        isSelf: true,
                        npub: "npub1self",
                        displayName: "Desktop Account"
                    ),
                    GroupMemberDetailsFfi(
                        memberIdHex: otherAccountIdHex,
                        account: nil,
                        local: false,
                        isAdmin: false,
                        isSelf: false,
                        npub: "npub1alyce",
                        displayName: otherDisplayName
                    ),
                ]
            )
            groupDetailsById[group.groupIdHex] = details
            groupManagementStateById[group.groupIdHex] = defaultGroupManagementState(for: details)
        }
        func installGroup(_ group: AppGroupRecordFfi) {
            groups = [group]
            let details = GroupDetailsFfi(group: group, members: [])
            groupDetailsById[group.groupIdHex] = details
            groupManagementStateById[group.groupIdHex] = defaultGroupManagementState(for: details)
        }
        func installGroups(_ groups: [AppGroupRecordFfi]) {
            self.groups = groups
            for group in groups {
                let details = GroupDetailsFfi(group: group, members: [])
                groupDetailsById[group.groupIdHex] = details
                groupManagementStateById[group.groupIdHex] = defaultGroupManagementState(for: details)
            }
        }
        func installGroupDetails(_ details: GroupDetailsFfi, managementState: GroupManagementStateFfi? = nil) {
            groups = [details.group]
            groupDetailsById[details.group.groupIdHex] = details
            groupManagementStateById[details.group.groupIdHex] =
                managementState ?? defaultGroupManagementState(for: details)
        }
        func installGroupDetailsRecord(_ details: GroupDetailsFfi, managementState: GroupManagementStateFfi? = nil) {
            if let index = groups.firstIndex(where: { $0.groupIdHex == details.group.groupIdHex }) {
                groups[index] = details.group
            } else {
                groups.append(details.group)
            }
            groupDetailsById[details.group.groupIdHex] = details
            groupManagementStateById[details.group.groupIdHex] =
                managementState ?? defaultGroupManagementState(for: details)
        }
        func quarantinedGroups(accountRef: String) async throws -> [AppQuarantinedGroupFfi] {
            let groups = quarantinedGroupRecords
            await recoveryListGate.passIfArmed()
            await settingsReadGate.passIfArmed()
            // As MarmotKit does for every async call.
            try Task.checkCancellation()
            if let recoveryReadError { throw recoveryReadError }
            return groups
        }
        func retryHydrateQuarantinedGroup(accountRef: String, groupIdHex: String) async throws -> Bool {
            await beforeRecoveryRetry?()
            if let recoveryActionError { throw recoveryActionError }
            let wasPresent = quarantinedGroupRecords.contains { $0.groupIdHex == groupIdHex }
            quarantinedGroupRecords.removeAll { $0.groupIdHex == groupIdHex }
            return wasPresent
        }
        func groupRecoveryStatus(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi {
            if let recoveryReadError { throw recoveryReadError }
            if let groupRecoveryStatusHandler {
                let updated = try await groupRecoveryStatusHandler(accountRef, groupIdHex)
                groupRecoveryStatuses[groupIdHex] = updated
                return updated
            }
            if let groupRecoveryStatusError { throw groupRecoveryStatusError }
            return groupRecoveryStatuses[groupIdHex]
                ?? GroupRecoveryStatusFfi(
                    groupIdHex: groupIdHex,
                    automaticRecoveryFailed: false,
                    pendingReinvites: 0,
                    failedReinvites: 0,
                    rejoinInvitations: []
                )
        }
        func requestSiblingChatResync(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi {
            requestSiblingChatResyncCalls.append(groupIdHex)
            if let requestSiblingChatResyncHandler {
                let updated = try await requestSiblingChatResyncHandler(accountRef, groupIdHex)
                groupRecoveryStatuses[groupIdHex] = updated
                return updated
            }
            if let requestSiblingChatResyncError { throw requestSiblingChatResyncError }
            var status =
                groupRecoveryStatuses[groupIdHex]
                ?? GroupRecoveryStatusFfi(
                    groupIdHex: groupIdHex,
                    automaticRecoveryFailed: false,
                    pendingReinvites: 0,
                    failedReinvites: 0,
                    rejoinInvitations: []
                )
            if status.siblingRecovery == nil {
                status.siblingRecovery = SiblingChatRecoveryStatusFfi(
                    state: .probing,
                    trigger: .manual,
                    startedAt: 1,
                    updatedAt: 1,
                    confirmedMissingOwnMessageIds: [],
                    deliveryUnverified: false,
                    requiresAdminResync: false
                )
            }
            groupRecoveryStatuses[groupIdHex] = status
            return status
        }
        func confirmSiblingChatResync(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi {
            confirmSiblingChatResyncCalls.append(groupIdHex)
            if let confirmSiblingChatResyncHandler {
                let updated = try await confirmSiblingChatResyncHandler(accountRef, groupIdHex)
                groupRecoveryStatuses[groupIdHex] = updated
                return updated
            }
            if let confirmSiblingChatResyncError { throw confirmSiblingChatResyncError }
            return transitionSiblingRecovery(groupIdHex: groupIdHex, to: .granted)
        }
        func cancelSiblingChatResync(accountRef: String, groupIdHex: String) async throws -> GroupRecoveryStatusFfi {
            cancelSiblingChatResyncCalls.append(groupIdHex)
            if let cancelSiblingChatResyncError { throw cancelSiblingChatResyncError }
            return transitionSiblingRecovery(groupIdHex: groupIdHex, to: .cancelled)
        }
        private func transitionSiblingRecovery(
            groupIdHex: String,
            to state: SiblingChatRecoveryStateFfi
        ) -> GroupRecoveryStatusFfi {
            var status =
                groupRecoveryStatuses[groupIdHex]
                ?? GroupRecoveryStatusFfi(
                    groupIdHex: groupIdHex,
                    automaticRecoveryFailed: false,
                    pendingReinvites: 0,
                    failedReinvites: 0,
                    rejoinInvitations: []
                )
            status.siblingRecovery = SiblingChatRecoveryStatusFfi(
                state: state,
                trigger: status.siblingRecovery?.trigger ?? .manual,
                startedAt: status.siblingRecovery?.startedAt ?? 1,
                updatedAt: (status.siblingRecovery?.updatedAt ?? 1) + 1,
                confirmedMissingOwnMessageIds: status.siblingRecovery?.confirmedMissingOwnMessageIds ?? [],
                deliveryUnverified: status.siblingRecovery?.deliveryUnverified ?? false,
                requiresAdminResync: status.siblingRecovery?.requiresAdminResync ?? false
            )
            groupRecoveryStatuses[groupIdHex] = status
            return status
        }
        func historyNotices(accountRef: String) async throws -> [HistoryNoticeFfi] {
            historyNoticesCallCount += 1
            if let historyNoticesError { throw historyNoticesError }
            return historyNoticeRecords
        }
        func dismissHistoryNotice(accountRef: String, noticeId: String) async throws -> Bool {
            await dismissHistoryGate.passIfArmed()
            if let recoveryActionError { throw recoveryActionError }
            dismissedHistoryNoticeIds.append(noticeId)
            guard let index = historyNoticeRecords.firstIndex(where: { $0.noticeId == noticeId }) else { return false }
            historyNoticeRecords.remove(at: index)
            // The chat it was about names it too.
            for (groupId, var status) in groupRecoveryStatuses where status.historyNoticeIds.contains(noticeId) {
                status.historyNoticeIds.removeAll { $0 == noticeId }
                status.historyMayBeIncomplete = !status.historyNoticeIds.isEmpty
                groupRecoveryStatuses[groupId] = status
            }
            return true
        }
        func accountRecoveryStatus(accountRef: String) async throws -> AccountRecoveryStatusFfi {
            let callIndex = recordedStateLock.withLock {
                _accountRecoveryStatusCallCount += 1
                return _accountRecoveryStatusCallCount
            }
            if let handler = accountRecoveryStatusHandler {
                return try await handler(callIndex)
            }
            if let accountRecoveryStatusError { throw accountRecoveryStatusError }
            return AccountRecoveryStatusFfi(
                catchingUpGroupIdsHex: catchingUpGroupIds, inboxCatchingUp: inboxCatchingUp,
                notices: historyNoticeRecords)
        }
        func cancelLeave(accountRef: String, groupIdHex: String) async throws {
            await composerActionGate.passIfArmed()
            cancelLeaveGroupIds.append(groupIdHex)
            if let cancelLeaveError { throw cancelLeaveError }
        }
        func confirmGroupRejoin(
            accountRef: String, welcomeIdHex: String, localStateToken: String
        ) async throws -> GroupRecoveryStatusFfi {
            await chatInfoActionGate.passIfArmed()
            if let recoveryActionError { throw recoveryActionError }
            guard
                let match = groupRecoveryStatuses.values.first(where: {
                    $0.rejoinInvitations.contains {
                        $0.welcomeIdHex == welcomeIdHex && $0.localStateToken == localStateToken
                    }
                })
            else { throw FakeMarmotRuntimeError.unused }
            var updated = match
            updated.rejoinInvitations.removeAll { $0.welcomeIdHex == welcomeIdHex }
            groupRecoveryStatuses[updated.groupIdHex] = updated
            return updated
        }
        func declineGroupRejoin(accountRef: String, welcomeIdHex: String) async throws {
            if let recoveryActionError { throw recoveryActionError }
            for (groupID, var status) in groupRecoveryStatuses {
                status.rejoinInvitations.removeAll { $0.welcomeIdHex == welcomeIdHex }
                groupRecoveryStatuses[groupID] = status
            }
        }
        func reportMessage(
            accountRef: String,
            groupIdHex: String,
            messageId: String,
            reason: ReportReasonFfi,
            explanation: String
        ) async throws -> SendSummaryFfi {
            await reportGate?.passIfArmed()
            if let reportFailure { throw reportFailure }
            reportRequests.append((groupIdHex, messageId, reason, explanation))
            return SendSummaryFfi(published: 1, messageIds: ["report"])
        }
        func moderationReportingAvailable() -> Bool {
            isModerationReportingAvailable
        }
        func submitModerationReport(
            accountRef: String,
            reportedPubkey: String,
            reason: ReportReasonFfi,
            explanation: String,
            origin: ModerationReportOriginFfi
        ) async throws -> ModerationReportOutcomeFfi {
            if let moderationReportError { throw moderationReportError }
            moderationReportRequests.append((reportedPubkey, reason, explanation, origin))
            return ModerationReportOutcomeFfi(
                reportId: "moderation-report-\(moderationReportRequests.count)",
                acceptDisposition: moderationReportDisposition
            )
        }
        func contentReports(
            accountRef: String, groupIdHex: String, messageId: String?, after: String?, limit: UInt32
        ) throws -> ContentReportPageFfi {
            if after != nil { nextReportsGate?.passIfArmed() }
            contentReportRequests.append((groupIdHex, messageId, after))
            if let contentReportsHandler { return try contentReportsHandler() }
            if let contentReportsError { throw contentReportsError }
            return contentReportPage
        }
        func dismissReports(
            accountRef: String, groupIdHex: String, reportIds: [String], explanation: String
        ) async throws -> SendSummaryFfi {
            await dismissReportGate?.passIfArmed()
            if let dismissReportFailure { throw dismissReportFailure }
            dismissedReportIDs.append(reportIds)
            contentReportPage.reports.removeAll { reportIds.contains($0.reportIdHex) }
            return SendSummaryFfi(published: 1, messageIds: ["dismiss-report"])
        }
        func reportedMessage(accountRef: String, groupIdHex: String, messageId: String) throws
            -> TimelineMessageRecordFfi?
        {
            nil
        }
        func forgetGroupLocal(accountRef: String, groupIdHex: String) async throws -> Bool {
            await chatInfoActionGate.passIfArmed()
            if let forgetLocalError { throw forgetLocalError }
            forgottenGroupIDs.append(groupIdHex)
            let existed = groups.contains { $0.groupIdHex == groupIdHex }
            groups.removeAll { $0.groupIdHex == groupIdHex }
            return existed
        }
        /// What MDK's directory resolution reports for one requested member.
        func memberResolutionOutcome(for memberRef: String) -> MemberResolutionOutcomeFfi {
            if let accountIdHex = missingKeyPackageAccountIdHexByMemberRef[memberRef] {
                return MemberResolutionOutcomeFfi(
                    accountIdHex: accountIdHex,
                    status: obsoleteKeyPackageMemberRefs.contains(memberRef) ? .obsoleteKeyPackage : .missingKeyPackage,
                    selectedDeviceCount: 0
                )
            }
            if let outcome = memberResolutionOutcomeByMemberRef[memberRef] { return outcome }
            let accountIdHex =
                normalizedMembersByRef.values.first { $0.memberRef == memberRef || $0.npub == memberRef }?
                .accountIdHex ?? memberRef
            return MemberResolutionOutcomeFfi(accountIdHex: accountIdHex, status: .selected, selectedDeviceCount: 1)
        }
        /// Mirrors MDK: one call that creates an unnamed group with the peer as a founding admin. Unlike
        /// `createGroupWithOptions` it stays all-or-nothing in 0.17, so an unavailable peer is thrown,
        /// not reported.
        func startDirectConversation(accountRef: String, peerAccountId: String) async throws -> String {
            startDirectConversationPeers.append(peerAccountId)
            // MDK reuses the account's canonical direct chat with this peer, archived or not.
            if let startDirectConversationReusedGroupId { return startDirectConversationReusedGroupId }
            if let accountIdHex = missingKeyPackageAccountIdHexByMemberRef[peerAccountId] {
                await createGroupGate.passIfArmed()
                throw MarmotKitError.MissingKeyPackage(
                    account: accountIdHex,
                    reason: obsoleteKeyPackageMemberRefs.contains(peerAccountId) ? .obsoleteOnly : .notFound)
            }
            let result = try await foundGroup(
                name: "", memberRefs: [peerAccountId], description: nil, retentionSecs: 0)
            guard let groupIdHex = result.groupIdHex else { throw FakeMarmotRuntimeError.unused }
            return groupIdHex
        }
        /// Mirrors MarmotKit 0.17: the group is created with every member MDK selects, and each
        /// requested member's outcome is reported in request order. A nonempty roster with nobody
        /// selected creates nothing and returns no group id.
        private func foundGroup(name: String, memberRefs: [String], description: String?, retentionSecs: UInt64)
            async throws -> GroupCreationResultFfi
        {
            createGroupAttempts.append(memberRefs)
            let outcomes = memberRefs.map { memberRef in
                let outcome = memberResolutionOutcome(for: memberRef)
                guard retentionSecs > 0, outcome.status == .selected, retentionIncapableMemberRefs.contains(memberRef)
                else { return outcome }
                return MemberResolutionOutcomeFfi(
                    accountIdHex: outcome.accountIdHex, status: .incompatibleKeyPackage, selectedDeviceCount: 0)
            }
            let selected = zip(memberRefs, outcomes).filter { $0.1.status == .selected }.map(\.0)
            if createGroupFailure != nil || (!memberRefs.isEmpty && selected.isEmpty) {
                // Pass the gate before answering so a test can hold a create that adds nobody in
                // flight and switch accounts under it. Deliberately ahead of every mutation below, so
                // such a create records nothing — the success path keeps its own gate at the end.
                await createGroupGate.passIfArmed()
                if let createGroupFailure { throw createGroupFailure }
                return GroupCreationResultFfi(groupIdHex: nil, memberOutcomes: outcomes)
            }
            createdGroupMemberRefs = selected
            createdGroupName = name
            let group = AppGroupRecordFfi(
                groupIdHex: "created-group",
                endpoint: "",
                name: name,
                description: description ?? "",
                admins: [],
                relays: MarmotClient.seedRelays,
                nostrGroupIdHex: "",
                avatarUrl: nil,
                avatarDim: nil,
                avatarThumbhash: nil,
                imageHashHex: nil,
                encryptedMedia: encryptedMediaComponent(),
                disappearingMessageSecs: retentionSecs,
                archived: false,
                pendingConfirmation: false,
                selfMembership: .member,
                welcomerAccountIdHex: nil,
                viaWelcomeMessageIdHex: nil
            )
            installGroupDetailsRecord(GroupDetailsFfi(group: group, members: []))
            // As in MDK, a group just founded has a conversation window to open: an empty one.
            // Without it the projection's open fails and the new chat's transcript is left on
            // "Loading messages…" (the demo's New Chat and Settings → Support → Start Chat).
            if conversationWindowInitialSnapshots[group.groupIdHex] == nil {
                conversationWindowInitialSnapshots[group.groupIdHex] = Self.emptyConversationWindow(
                    title: name, groupIdHex: group.groupIdHex)
            }
            await createGroupGate.passIfArmed()
            return GroupCreationResultFfi(groupIdHex: "created-group", memberOutcomes: outcomes)
        }

        /// The window MDK opens on a group with no messages yet.
        private static func emptyConversationWindow(title: String, groupIdHex: String) -> ConversationWindowSnapshotFfi
        {
            ConversationWindowSnapshotFfi(
                revision: ConversationWindowRevisionFfi(generation: "fake-\(groupIdHex)", sequence: 1),
                header: ConversationHeaderFfi(
                    selected: ConversationPresentationFfi(
                        title: .literal(text: title),
                        avatar: .placeholder(stableSeed: groupIdHex, source: .groupFallback),
                        titleSource: .group,
                        avatarSource: .groupFallback,
                        peerId: nil,
                        resolution: .cached
                    ),
                    memberCount: 2,
                    archived: false,
                    epoch: 1,
                    lifecycle: .stable,
                    disbanding: false,
                    unrecoverable: false,
                    capabilities: ConversationCapabilitiesFfi(
                        participation: .active,
                        isSelfAdmin: true,
                        isLastAdmin: false,
                        canSend: true,
                        canInvite: true,
                        canEditGroup: true,
                        canLeave: true,
                        requiresSelfDemoteBeforeLeave: false,
                        canCancelLeave: false,
                        canEnableDisbanding: false,
                        canDisband: false
                    ),
                    avatarAsset: nil
                ),
                messages: [],
                identities: [],
                readState: ConversationOpenReadStateFfi(
                    initialized: true,
                    lastReadMessageIdHex: nil,
                    lastReadTimelineAt: nil,
                    manuallyMarkedUnread: false,
                    unreadCount: 0,
                    unreadMentionCount: 0,
                    firstUnreadMessageIdHex: nil
                ),
                draft: SelectedMessageDraftFfi(
                    revision: MessageDraftRevisionFfi(noPointer: .init()),
                    draft: nil
                ),
                pendingConfirmation: false,
                anchor: ConversationAnchorOutcomeFfi(kind: .latest, index: nil),
                hasMoreBefore: false,
                hasMoreAfter: false
            )
        }
        /// Mirrors MDK: the timer, picture and founding admins are written into the founding state,
        /// so the created group already carries them and no follow-up commit follows.
        func createGroupWithOptions(
            accountRef: String,
            name: String,
            memberRefs: [String],
            options: CreateGroupOptionsFfi
        ) async throws -> GroupCreationResultFfi {
            let result = try await foundGroup(
                name: name, memberRefs: memberRefs, description: options.description,
                retentionSecs: options.disappearingMessageSecs)
            guard let groupIdHex = result.groupIdHex else { return result }
            createdGroupOptions = options
            guard let initialImage = options.initialImage else { return result }
            let imageHashHex = MessageMediaDiskCacheKey.plaintextDigest(for: initialImage.plaintext)
            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].imageHashHex = imageHashHex
            }
            groupDetailsById[groupIdHex]?.group.imageHashHex = imageHashHex
            // Served back the way `updateGroupImage` serves a changed picture, so the created row
            // resolves the founding bytes through `readAvatarAssets` like any other group image.
            let reference = "avatar:\(groupIdHex):\(imageHashHex)"
            let byteCount = UInt64(initialImage.plaintext.count)
            avatarAssets.removeAll { $0.target == groupIdHex }
            avatarAssets.append(
                AvatarAssetFfi(
                    target: groupIdHex,
                    reference: reference,
                    availability: .ready,
                    acquisition: nil,
                    contentRevision: 1,
                    byteCount: byteCount
                ))
            avatarBytes.removeAll { $0.reference == reference }
            avatarBytes.append(
                AvatarBytesFfi(
                    reference: reference,
                    availability: .ready,
                    contentRevision: 1,
                    byteCount: byteCount,
                    deferred: false,
                    bytes: initialImage.plaintext,
                    mediaType: initialImage.mediaType,
                    width: 1,
                    height: 1
                ))
            return result
        }
        func releaseCreateGroupGate() {
            createGroupGate.release()
        }
        func acceptGroupInvite(accountRef: String, groupIdHex: String) async throws -> AppGroupRecordFfi {
            acceptGroupInviteCallCount += 1
            await groupInviteGate.passIfArmed()
            if let groupInviteAnswerError { throw groupInviteAnswerError }
            acceptedInviteGroupIds.append(groupIdHex)
            guard let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) else {
                throw FakeMarmotRuntimeError.unused
            }
            groups[index].pendingConfirmation = false
            if var details = groupDetailsById[groupIdHex] {
                details.group.pendingConfirmation = false
                groupDetailsById[groupIdHex] = details
                groupManagementStateById[groupIdHex] = defaultGroupManagementState(for: details)
            }
            return groups[index]
        }
        func declineGroupInvite(accountRef: String, groupIdHex: String) async throws -> GroupInviteDeclineResultFfi {
            declineGroupInviteCallCount += 1
            await groupInviteGate.passIfArmed()
            if let groupInviteAnswerError { throw groupInviteAnswerError }
            declinedInviteGroupIds.append(groupIdHex)
            guard let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) else {
                throw FakeMarmotRuntimeError.unused
            }
            var group = groups.remove(at: index)
            group.pendingConfirmation = false
            groupDetailsById[groupIdHex] = nil
            groupManagementStateById[groupIdHex] = nil
            return GroupInviteDeclineResultFfi(
                group: group,
                summary: SendSummaryFfi(published: 1, messageIds: ["group-decline"])
            )
        }
        func groupDetails(accountRef: String, groupIdHex: String) async throws -> GroupDetailsFfi {
            recordedStateLock.withLock { _groupDetailsCallCounts[groupIdHex, default: 0] += 1 }
            // Snapshot the value *before* the gate so a held older load captures the older details and a
            // later mutation cannot retroactively change what it returns (issue #135 last-request-wins).
            let result = try readableGroupDetails(accountRef: accountRef, groupIdHex: groupIdHex)
            await groupDetailsGate.passIfArmed()
            // As MarmotKit does for every async call.
            try Task.checkCancellation()
            return result
        }
        private func readableGroupDetails(accountRef: String, groupIdHex: String) throws -> GroupDetailsFfi {
            if groupDetailsFailureGroupIds.contains(groupIdHex) {
                throw FakeMarmotRuntimeError.unused
            }
            if let details = groupDetailsByAccountRef[accountRef]?[groupIdHex] {
                return details
            } else if let details = groupDetailsById[groupIdHex] {
                return details
            } else if let group = groups.first(where: { $0.groupIdHex == groupIdHex }) {
                return GroupDetailsFfi(group: group, members: [])
            }
            throw FakeMarmotRuntimeError.unused
        }
        /// As in MarmotKit: at most 100 groups a page, and one that cannot be read fails all of it.
        func groupMemberIdsPage(accountRef: String, groupIdsHex: [String]) async throws -> [AppGroupMemberIdsFfi] {
            recordedStateLock.withLock { _groupMemberIdsPages.append(groupIdsHex) }
            guard groupIdsHex.count <= 100 else { throw MarmotKitError.InvalidGroupMembershipPage(maxGroups: 100) }
            if let heldRosterGroupId, groupIdsHex.contains(heldRosterGroupId) { await chatInfoActionGate.passIfArmed() }
            return try groupIdsHex.map { groupIdHex in
                let members = try readableGroupDetails(accountRef: accountRef, groupIdHex: groupIdHex).members
                return AppGroupMemberIdsFfi(
                    groupIdHex: groupIdHex, memberIdsHex: members.map(\.memberIdHex),
                    adminIdsHex: members.filter(\.isAdmin).map(\.memberIdHex))
            }
        }
        func releaseGroupDetailsGate() {
            groupDetailsGate.release()
        }
        func groupManagementState(accountRef: String, groupIdHex: String) async throws -> GroupManagementStateFfi {
            // MarmotKit reads the whole group for this, as `groupDetails` does.
            recordedStateLock.withLock { _groupDetailsCallCounts[groupIdHex, default: 0] += 1 }
            await groupManagementStateGate.passIfArmed()
            if let state = groupManagementStateById[groupIdHex] {
                return state
            }
            let details = try readableGroupDetails(accountRef: accountRef, groupIdHex: groupIdHex)
            let state = defaultGroupManagementState(for: details)
            groupManagementStateById[groupIdHex] = state
            return state
        }
        func groupConversationSnapshot(accountRef: String, groupIdHex: String) async throws
            -> GroupConversationSnapshotFfi
        {
            let managementState = groupManagementStateById[groupIdHex]
            let details = try await groupDetails(accountRef: accountRef, groupIdHex: groupIdHex)
            return GroupConversationSnapshotFfi(
                details: details, managementState: managementState ?? defaultGroupManagementState(for: details))
        }
        /// Mirrors MarmotKit 0.17: the invite commits every member MDK selects and reports each
        /// requested member's outcome. With nobody selected there is no commit and no summary.
        func inviteMembersDetailed(accountRef: String, groupIdHex: String, memberRefs: [String]) async throws
            -> GroupInviteResultFfi
        {
            inviteMembersDetailedCallCount += 1
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            inviteMemberRefAttempts.append(memberRefs)
            let outcomes = memberRefs.map(memberResolutionOutcome(for:))
            let selected = zip(memberRefs, outcomes).filter { $0.1.status == .selected }.map(\.0)
            guard var details = groupDetailsById[groupIdHex] else {
                throw FakeMarmotRuntimeError.unused
            }
            guard !selected.isEmpty else {
                return GroupInviteResultFfi(
                    invite: InviteMembersResultFfi(summary: nil, memberOutcomes: outcomes),
                    details: details,
                    managementState: groupManagementStateById[groupIdHex] ?? defaultGroupManagementState(for: details)
                )
            }
            invitedMemberRefs = selected

            for memberRef in selected {
                let normalized = normalizedMembersByRef.values.first { member in
                    member.memberRef == memberRef || member.npub == memberRef || member.accountIdHex == memberRef
                }
                let memberIdHex = normalized?.accountIdHex ?? memberRef
                guard !details.members.contains(where: { $0.memberIdHex == memberIdHex }) else { continue }
                details.members.append(
                    GroupMemberDetailsFfi(
                        memberIdHex: memberIdHex,
                        account: nil,
                        local: false,
                        isAdmin: false,
                        isSelf: false,
                        npub: normalized?.npub ?? memberRef,
                        displayName: nil
                    )
                )
            }
            groupDetailsById[groupIdHex] = details
            groupManagementStateById[groupIdHex] = defaultGroupManagementState(for: details)
            if let inviteMembersFailureAfterCommit { throw inviteMembersFailureAfterCommit }
            let mutation = try groupMutationResult(groupIdHex: groupIdHex, messageId: "group-invite")
            return GroupInviteResultFfi(
                invite: InviteMembersResultFfi(summary: mutation.summary, memberOutcomes: outcomes),
                details: mutation.details,
                managementState: mutation.managementState
            )
        }
        func leaveGroup(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi {
            leaveGroupCallCount += 1
            groupMutationOrder.append("leave")
            await groupMutationGate.passIfArmed()
            if let leaveGroupError { throw leaveGroupError }
            leftGroupIdHex = groupIdHex
            // The core records a *departure*; it does not drop the conversation. `selfMembership`
            // becomes `Left` as soon as the SelfRemove publishes, and `leaveRequestPending` stays true
            // until a remaining member commits it — which for a group whose others never come back is
            // never. Deleting the row here modelled a state the core does not produce, and hid the fact
            // that a departed chat has to stay actionable so its local copy can be deleted.
            pendingLeaveGroupIds.insert(groupIdHex)
            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].selfMembership = .left
            }
            if var details = groupDetailsById[groupIdHex] {
                details.group.selfMembership = .left
                groupDetailsById[groupIdHex] = details
            }
            if var managementState = groupManagementStateById[groupIdHex] {
                managementState.canLeave = false
                managementState.leaveRequestPending = true
                managementState.leaveRequestedAtMs = 1_700_000_000_000
                groupManagementStateById[groupIdHex] = managementState
            }
            return SendSummaryFfi(published: 1, messageIds: ["group-leave"])
        }
        func promoteAdminDetailed(accountRef: String, groupIdHex: String, memberRef: String) async throws
            -> GroupMutationResultFfi
        {
            promoteAdminDetailedCallCount += 1
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            if let promoteAdminError { throw promoteAdminError }
            groupMutationOrder.append("promote")
            promotedAdminRef = memberRef
            let managementStateBeforePromote = groupManagementStateById[groupIdHex]
            updateMember(groupIdHex: groupIdHex, matching: memberRef) { member in
                member.isAdmin = true
            }
            // `updateMember` recomputes the management state from the new admin set, so a second admin
            // clears both `isLastAdmin` and the leave block — which is exactly what the
            // hand-admin-over-then-leave flow depends on. This knob poses as a core that reports no
            // change at all, so the leave that follows still sees the sole-admin block.
            if keepsManagementStateAfterPromote, let managementStateBeforePromote {
                groupManagementStateById[groupIdHex] = managementStateBeforePromote
            }
            return try groupMutationResult(groupIdHex: groupIdHex, messageId: "group-promote")
        }
        func accountDevicesActivation(accountRef: String, groupIdHex: String) async throws
            -> AccountDevicesReadinessFfi
        {
            if let accountDevicesActivationError { throw accountDevicesActivationError }
            return accountDevicesReadiness[groupIdHex]
                ?? AccountDevicesReadinessFfi(activation: .notAdmin, ownAccount: nil, blockingAccounts: [])
        }
        /// Refused like MDK when the activation is not `eligible`; otherwise a group change that passes
        /// the advisory gate like every other.
        func enableAccountDevices(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi {
            await chatInfoActionGate.passIfArmed()
            if let enableDevicesError { throw enableDevicesError }
            let readiness =
                accountDevicesReadiness[groupIdHex]
                ?? AccountDevicesReadinessFfi(activation: .notAdmin, ownAccount: nil, blockingAccounts: [])
            guard readiness.activation == .eligible else {
                throw MarmotKitError.AccountDevicesActivationRefused(
                    groupIdHex: groupIdHex, reason: readiness.activation)
            }
            try admitGroupChange(groupIdHex: groupIdHex)
            enabledAccountDevicesGroupIds.append(groupIdHex)
            accountDevicesReadiness[groupIdHex] = AccountDevicesReadinessFfi(
                activation: .alreadyEnabled, ownAccount: nil, blockingAccounts: [])
            let normalized = groupIdHex.lowercased()
            deviceLinking.chatsClosedToLinkedDevices.removeAll {
                $0.groupIdHex.lowercased() == normalized && $0.reason == .accountDevicesOff
            }
            return try groupMutationResult(groupIdHex: groupIdHex, messageId: "group-account-devices")
        }
        func demoteAdminDetailed(accountRef: String, groupIdHex: String, memberRef: String) async throws
            -> GroupMutationResultFfi
        {
            demoteAdminDetailedCallCount += 1
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            demotedAdminRef = memberRef
            updateMember(groupIdHex: groupIdHex, matching: memberRef) { member in
                member.isAdmin = false
            }
            return try groupMutationResult(groupIdHex: groupIdHex, messageId: "group-demote")
        }
        func removeMembersDetailed(accountRef: String, groupIdHex: String, memberRefs: [String]) async throws
            -> GroupMutationResultFfi
        {
            removeMembersDetailedCallCount += 1
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            if let removeMembersError { throw removeMembersError }
            removedMemberRefs = memberRefs
            guard var details = groupDetailsById[groupIdHex] else {
                throw FakeMarmotRuntimeError.unused
            }
            details.members.removeAll { member in
                memberRefs.contains { memberMatches(member, ref: $0) }
            }
            groupDetailsById[groupIdHex] = details
            groupManagementStateById[groupIdHex] = defaultGroupManagementState(for: details)
            return try groupMutationResult(groupIdHex: groupIdHex, messageId: "group-remove")
        }
        func selfDemoteAdminDetailed(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi {
            selfDemoteAdminDetailedCallCount += 1
            groupMutationOrder.append("selfDemote")
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            selfDemotedGroupIdHex = groupIdHex
            guard var details = groupDetailsById[groupIdHex] else {
                throw FakeMarmotRuntimeError.unused
            }
            if let index = details.members.firstIndex(where: \.isSelf) {
                details.members[index].isAdmin = false
            }
            groupDetailsById[groupIdHex] = details
            groupManagementStateById[groupIdHex] = defaultGroupManagementState(for: details)
            return try groupMutationResult(groupIdHex: groupIdHex, messageId: "group-self-demote")
        }
        func enableGroupDisbanding(accountRef: String, groupIdHex: String) async throws -> GroupMutationResultFfi {
            enableGroupDisbandingCallCount += 1
            groupMutationOrder.append("enableDisbanding")
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            if let enableGroupDisbandingError { throw enableGroupDisbandingError }
            guard let details = groupDetailsById[groupIdHex] else {
                throw FakeMarmotRuntimeError.unused
            }
            var state = groupManagementStateById[groupIdHex] ?? defaultGroupManagementState(for: details)
            state.disbandingEnabled = true
            state.canEnableDisbanding = false
            state.canDisband = state.isSelfAdmin && canDisbandAfterEnabling
            groupManagementStateById[groupIdHex] = state
            return try groupMutationResult(groupIdHex: groupIdHex, messageId: "group-enable-disbanding")
        }
        /// Mirrors the core's durable acceptance: the request is recorded and every ordinary group
        /// action shuts off at once, while the group itself only reaches `.disbanded` later.
        func disbandGroup(accountRef: String, groupIdHex: String) async throws -> DisbandRequestFfi {
            disbandGroupCallCount += 1
            groupMutationOrder.append("disband")
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            if let disbandGroupError { throw disbandGroupError }
            guard var details = groupDetailsById[groupIdHex] else {
                throw FakeMarmotRuntimeError.unused
            }
            let request = DisbandRequestFfi.pending(requestedAtMs: 1_700_000_000_000)
            guard disbandGroupUpdatesState else { return request }
            details.group.disbanding = true
            details.group.disbandRequest = request
            groupDetailsById[groupIdHex] = details
            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].disbanding = true
                groups[index].disbandRequest = request
            }
            var state = groupManagementStateById[groupIdHex] ?? defaultGroupManagementState(for: details)
            state.disbanding = true
            state.disbandRequest = request
            state.canDisband = false
            state.canEnableDisbanding = false
            state.canInvite = false
            state.canLeave = false
            state.requiresSelfDemoteBeforeLeave = false
            // The core derives every member action from `can_edit_group`, which disbanding turns off.
            state.memberActions = state.memberActions.map { action in
                var action = action
                action.canRemove = false
                action.canPromote = false
                action.canDemote = false
                return action
            }
            groupManagementStateById[groupIdHex] = state
            return request
        }
        func acknowledgeDisbandFailure(accountRef: String, groupIdHex: String) async throws -> Bool {
            await chatInfoActionGate.passIfArmed()
            acknowledgeDisbandFailureCallCount += 1
            if let acknowledgeDisbandFailureError { throw acknowledgeDisbandFailureError }
            // `GroupDisbandState` reads a failure off either record, so either one holding it counts,
            // and clearing it touches every record `disbandGroup` writes.
            let stateFailed = groupManagementStateById[groupIdHex]?.disbandRequest?.isFailure == true
            let detailsFailed = groupDetailsById[groupIdHex]?.group.disbandRequest?.isFailure == true
            guard stateFailed || detailsFailed else { return false }
            if var state = groupManagementStateById[groupIdHex] {
                state.disbandRequest = nil
                state.disbanding = false
                groupManagementStateById[groupIdHex] = state
            }
            if var details = groupDetailsById[groupIdHex] {
                details.group.disbandRequest = nil
                details.group.disbanding = false
                groupDetailsById[groupIdHex] = details
            }
            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].disbandRequest = nil
                groups[index].disbanding = false
            }
            return true
        }
        func setGroupArchived(accountRef: String, groupIdHex: String, archived: Bool) async throws -> AppGroupRecordFfi
        {
            setGroupArchivedCallCount += 1
            await groupMutationGate.passIfArmed()
            if let setGroupArchivedError { throw setGroupArchivedError }
            archivedGroup = ArchivedGroup(groupIdHex: groupIdHex, archived: archived)
            guard let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) else {
                throw FakeMarmotRuntimeError.unused
            }
            groups[index].archived = archived
            if archived {
                // Mirrors mdk's `unpin_chat_when_archived` trigger: archiving drops the pin, and
                // unarchiving does not bring it back.
                for accountRef in pinnedGroupIdsByAccountRef.keys {
                    pinnedGroupIdsByAccountRef[accountRef]?.removeAll { $0 == groupIdHex }
                }
            }
            if var details = groupDetailsById[groupIdHex] {
                details.group.archived = archived
                groupDetailsById[groupIdHex] = details
            }
            return groups[index]
        }
        func updateGroupAvatarUrl(
            accountRef: String, groupIdHex: String, url: String?, dim: String?, thumbhash: String?
        )
            async throws -> SendSummaryFfi
        {
            updateGroupAvatarUrlCallCount += 1
            await groupAvatarUpdateGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            if let updateGroupAvatarUrlError { throw updateGroupAvatarUrlError }

            updatedGroupAvatar = UpdatedGroupAvatar(groupIdHex: groupIdHex, url: url, dim: dim, thumbhash: thumbhash)

            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].avatarUrl = url
                groups[index].avatarDim = dim
                groups[index].avatarThumbhash = thumbhash
            }

            if var details = groupDetailsById[groupIdHex] {
                details.group.avatarUrl = url
                details.group.avatarDim = dim
                details.group.avatarThumbhash = thumbhash
                groupDetailsById[groupIdHex] = details
            }

            return SendSummaryFfi(published: 1, messageIds: ["group-avatar"])
        }
        func updateGroupImage(accountRef: String, groupIdHex: String, plaintext: Data, mediaType: String) async throws
            -> SendSummaryFfi
        {
            updateGroupImageCallCount += 1
            await groupAvatarUpdateGate.passIfArmed()
            // MDK refuses on an advisory before it tries the relay, and the admission is spent.
            try admitGroupChange(groupIdHex: groupIdHex)
            if let groupImageChangeError { throw groupImageChangeError }
            updatedEncryptedGroupImage = plaintext
            updatedEncryptedGroupImageMediaType = mediaType
            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].imageHashHex = "encrypted-image-hash"
            }
            let reference = "avatar:\(groupIdHex):encrypted-image-hash"
            avatarAssets.removeAll { $0.target == groupIdHex }
            avatarAssets.append(
                AvatarAssetFfi(
                    target: groupIdHex,
                    reference: reference,
                    availability: .ready,
                    acquisition: nil,
                    contentRevision: 1,
                    byteCount: UInt64(downloadedGroupImage.count)
                ))
            avatarBytes.removeAll { $0.reference == reference }
            avatarBytes.append(
                AvatarBytesFfi(
                    reference: reference,
                    availability: .ready,
                    contentRevision: 1,
                    byteCount: UInt64(downloadedGroupImage.count),
                    deferred: false,
                    bytes: downloadedGroupImage,
                    mediaType: "image/png",
                    width: 1,
                    height: 1
                ))
            return SendSummaryFfi(published: 1, messageIds: ["group-image"])
        }
        func clearGroupImage(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi {
            clearGroupImageCallCount += 1
            // MDK refuses on an advisory before it tries the relay, and the admission is spent.
            try admitGroupChange(groupIdHex: groupIdHex)
            if let groupImageChangeError { throw groupImageChangeError }
            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].imageHashHex = nil
            }
            let references = Set(avatarAssets.filter { $0.target == groupIdHex }.compactMap(\.reference))
            avatarAssets.removeAll { $0.target == groupIdHex }
            avatarBytes.removeAll { references.contains($0.reference) }
            return SendSummaryFfi(published: 1, messageIds: ["group-image-clear"])
        }
        func releaseGroupAvatarUpdateGate() {
            groupAvatarUpdateGate.release()
        }
        func releaseGroupMutationGate() {
            groupMutationGate.release()
        }
        func releaseGroupManagementStateGate() {
            groupManagementStateGate.release()
        }
        func releaseGroupInviteGate() {
            groupInviteGate.release()
        }
        func updateGroupProfile(accountRef: String, groupIdHex: String, name: String?, description: String?)
            async throws
            -> SendSummaryFfi
        {
            updateGroupProfileCallCount += 1
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            if let updateGroupProfileError { throw updateGroupProfileError }
            updatedGroupProfile = UpdatedGroupProfile(groupIdHex: groupIdHex, name: name, description: description)

            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                if let name {
                    groups[index].name = name
                }
                if let description {
                    groups[index].description = description
                }
            }

            if var details = groupDetailsById[groupIdHex] {
                if let name {
                    details.group.name = name
                }
                if let description {
                    details.group.description = description
                }
                groupDetailsById[groupIdHex] = details
            }

            return SendSummaryFfi(published: 1, messageIds: ["group-profile"])
        }
        func catchUpGroup(accountRef: String, groupIdHex: String, maxWaitMs: UInt32?) async throws
            -> GroupCatchUpOutcomeFfi
        {
            catchUpGroupCalls.append(CatchUpGroupCall(groupIdHex: groupIdHex, maxWaitMs: maxWaitMs))
            await catchUpGroupGate.passIfArmed()
            if let catchUpGroupError { throw catchUpGroupError }
            if catchUpGroupClearsRefusal,
                catchUpGroupOutcome == .caughtUp || catchUpGroupOutcome == .notBehind,
                case .GroupCatchingUp = groupChangeAdvisoryRefusals[groupIdHex]
            {
                groupChangeAdvisoryRefusals.removeValue(forKey: groupIdHex)
            }
            return catchUpGroupOutcome
        }
        func acknowledgeGroupCatchingUp(accountRef: String, groupIdHex: String) async throws -> Bool {
            acknowledgeGroupChangeAdvisory(kind: "catchingUp", groupIdHex: groupIdHex) {
                if case .GroupCatchingUp = $0 { true } else { false }
            }
        }
        func acknowledgeGroupCommitUndelivered(accountRef: String, groupIdHex: String) async throws -> Bool {
            acknowledgeGroupChangeAdvisory(kind: "commitUndelivered", groupIdHex: groupIdHex) {
                if case .GroupCommitUndelivered = $0 { true } else { false }
            }
        }
        private func acknowledgeGroupChangeAdvisory(
            kind: String, groupIdHex: String, matches: (MarmotKitError) -> Bool
        ) -> Bool {
            groupChangeAdvisoryAcknowledgements.append("\(kind):\(groupIdHex)")
            guard let refusal = groupChangeAdvisoryRefusals[groupIdHex], matches(refusal) else { return false }
            admittedGroupChangeAttempts[groupIdHex, default: 0] += 1
            return true
        }
        /// Throws the group's standing advisory refusal unless an acknowledgement admitted this
        /// attempt. Like MDK's, the admission is consumed by the attempt whether or not it succeeds.
        private func admitGroupChange(groupIdHex: String) throws {
            guard let refusal = groupChangeAdvisoryRefusals[groupIdHex] else { return }
            if let admitted = admittedGroupChangeAttempts[groupIdHex], admitted > 0 {
                admittedGroupChangeAttempts[groupIdHex] = admitted - 1
                return
            }
            throw refusal
        }
        private func groupMutationResult(groupIdHex: String, messageId: String) throws -> GroupMutationResultFfi {
            guard let details = groupDetailsById[groupIdHex] else {
                throw FakeMarmotRuntimeError.unused
            }
            let managementState = groupManagementStateById[groupIdHex] ?? defaultGroupManagementState(for: details)
            return GroupMutationResultFfi(
                summary: SendSummaryFfi(published: 1, messageIds: [messageId]),
                details: details,
                managementState: managementState
            )
        }
        private func updateMember(
            groupIdHex: String,
            matching memberRef: String,
            update: (inout GroupMemberDetailsFfi) -> Void
        ) {
            guard var details = groupDetailsById[groupIdHex],
                let index = details.members.firstIndex(where: { memberMatches($0, ref: memberRef) })
            else { return }

            update(&details.members[index])
            groupDetailsById[groupIdHex] = details
            groupManagementStateById[groupIdHex] = defaultGroupManagementState(for: details)
        }
        private func memberMatches(_ member: GroupMemberDetailsFfi, ref: String) -> Bool {
            member.memberIdHex == ref || member.npub == ref || member.account == ref
        }
        private func defaultGroupManagementState(for details: GroupDetailsFfi) -> GroupManagementStateFfi {
            let selfMember = details.members.first(where: \.isSelf)
            let adminCount = details.members.filter(\.isAdmin).count
            let selfIsAdmin = selfMember?.isAdmin ?? true
            let memberActions = details.members.map { member in
                GroupMemberActionStateFfi(
                    memberIdHex: member.memberIdHex,
                    isSelf: member.isSelf,
                    isAdmin: member.isAdmin,
                    canRemove: selfIsAdmin && !member.isSelf,
                    canPromote: selfIsAdmin && !member.isAdmin,
                    canDemote: selfIsAdmin && member.isAdmin && (!member.isSelf || adminCount > 1)
                )
            }

            return GroupManagementStateFfi(
                myAccountIdHex: selfMember?.memberIdHex ?? storedAccounts.first?.accountIdHex ?? "",
                isSelfAdmin: selfIsAdmin,
                isLastAdmin: selfIsAdmin && adminCount <= 1,
                canInvite: selfIsAdmin,
                canLeave: !selfIsAdmin || adminCount > 1,
                requiresSelfDemoteBeforeLeave: selfIsAdmin,
                memberActions: memberActions
            )
        }
        func retryGroupConvergence(accountRef: String, groupIdHex: String) async throws -> SendSummaryFfi {
            retryGroupConvergenceCallCount += 1
            retriedGroupIdHex = groupIdHex
            await messageActionGate.passIfArmed()
            if let retryGroupConvergenceError {
                throw retryGroupConvergenceError
            }
            return SendSummaryFfi(published: 1, messageIds: ["retry"])
        }
        func deleteGroupLocal(accountRef: String, groupIdHex: String) async throws -> Bool {
            deleteGroupLocalCallCount += 1
            await groupMutationGate.passIfArmed()
            if deleteGroupLocalFailingIds.contains(groupIdHex) { throw FakeMarmotRuntimeError.unused }
            locallyDeletedGroupIds.append(groupIdHex)
            guard let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) else { return false }
            groups.remove(at: index)
            groupDetailsById[groupIdHex] = nil
            groupManagementStateById[groupIdHex] = nil
            // MDK finishes a delete whose caller was cancelled; only the caller hears nothing of it.
            try Task.checkCancellation()
            return true
        }
        func updateMessageRetention(accountRef: String, groupIdHex: String, disappearingMessageSecs: UInt64)
            async throws
            -> SendSummaryFfi
        {
            updateMessageRetentionCallCount += 1
            await groupMutationGate.passIfArmed()
            try admitGroupChange(groupIdHex: groupIdHex)
            lastRetentionSecs = disappearingMessageSecs
            return SendSummaryFfi(published: 1, messageIds: ["retention"])
        }
        func sweepExpiredRetention(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepReportFfi {
            // Profiles are swept at the same time.
            recordedStateLock.withLock {
                _sweptRetentionAccountRefs.append(accountRef)
                return _retentionSweepReports.removeValue(forKey: accountRef)
            } ?? RetentionSweepReportFfi(groups: [])
        }
        func nextRetentionSweepDue(accountRef: String, nowMs: UInt64) async throws -> RetentionSweepDueFfi {
            recordedStateLock.withLock { _nextRetentionSweepDueCallCount += 1 }
            await nextRetentionSweepDueGate.passIfArmed()
            if let nextRetentionSweepDueError { throw nextRetentionSweepDueError }
            return nextRetentionSweepDueResult
        }
        func dismissReinitSuccessorNotice(accountRef: String, groupIdHex: String) async throws {
            await composerActionGate.passIfArmed()
            if let dismissReinitSuccessorError { throw dismissReinitSuccessorError }
            dismissedReinitSuccessorGroupIds.append(groupIdHex)
            if let index = groups.firstIndex(where: { $0.groupIdHex == groupIdHex }) {
                groups[index].successorStatus = .dismissed
            }
            if var details = groupDetailsById[groupIdHex] {
                details.group.successorStatus = .dismissed
                groupDetailsById[groupIdHex] = details
            }
        }
    }

    nonisolated struct CatchUpGroupCall: Equatable, Sendable {
        let groupIdHex: String
        let maxWaitMs: UInt32?
    }
    struct UpdatedGroupAvatar: Equatable {
        let groupIdHex: String
        let url: String?
        let dim: String?
        let thumbhash: String?
    }
    struct UpdatedGroupProfile: Equatable {
        let groupIdHex: String
        let name: String?
        let description: String?
    }
    struct ArchivedGroup: Equatable {
        let groupIdHex: String
        let archived: Bool
    }
#endif
