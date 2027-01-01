// coverage:ignore-file
//
//  FakeMarmotRuntime+ChatListAndObservability.swift
//
//  Chat-list projections, chat preferences, notifications, audit logs, telemetry and product analytics on `FakeMarmotRuntime`.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension FakeMarmotRuntime {
        func installChatListUpdates(_ updates: [ChatListSubscriptionUpdateFfi]) {
            chatListUpdates = updates
        }
        func auditLogFiles() throws -> [AuditLogFileFfi] {
            if let auditFilesError { throw auditFilesError }
            recordSyncCall("auditLogFiles")
            auditLogFilesGate.passIfArmed()
            return storedAuditLogFiles
        }
        func auditLogSettings() throws -> AuditLogSettingsFfi {
            recordSyncCall("auditLogSettings")
            return storedAuditLogSettings
        }
        func deleteAuditLogFile(path: String) async throws -> AuditLogDeleteResultFfi {
            await beforeAuditDeletion?()
            guard !auditLogDeleteFailurePaths.contains(path) else {
                throw FakeMarmotRuntimeError.auditLogDeleteFailed
            }
            deletedAuditLogFilePaths.append(path)
            storedAuditLogFiles.removeAll { $0.path == path }
            return AuditLogDeleteResultFfi(stillRecording: storedAuditLogSettings.enabled)
        }
        func notificationSettings(accountRef: String) throws -> NotificationSettingsFfi {
            recordSyncCall("notificationSettings")
            if let error = notificationSettingsErrorByAccountRef[accountRef] { throw error }
            let result = notificationSettingsByAccountRef[accountRef] ?? notificationSettings
            passNotificationSettingsGateIfArmed()
            return result
        }
        func installNotificationSettings(accountRef: String, settings: NotificationSettingsFfi) {
            notificationSettingsByAccountRef[accountRef] = settings
        }
        private func passNotificationSettingsGateIfArmed() {
            notificationSettingsGate.passIfArmed()
        }
        func releaseNotificationSettingsGate() {
            notificationSettingsGate.release()
        }
        func auditLogRetention() throws -> AuditLogRetentionFfi {
            recordSyncCall("auditLogRetention")
            if let auditLogRetentionError { throw auditLogRetentionError }
            let read = storedAuditLogRetention
            auditLogRetentionGate.passIfArmed()
            return read
        }
        /// Clamps the way MDK does, so a test sees the value MDK would store.
        func setAuditLogRetention(retention: AuditLogRetentionFfi) throws -> AuditLogRetentionFfi {
            recordSyncCall("setAuditLogRetention")
            setAuditLogRetentionCalls.append(retention)
            if let auditLogRetentionError { throw auditLogRetentionError }
            auditLogRetentionGate.passIfArmed()
            storedAuditLogRetention = AuditLogRetentionFfi(
                maxAgeDays: min(max(retention.maxAgeDays, 1), 30),
                maxBytesPerAccount: max(retention.maxBytesPerAccount, 16 << 20)
            )
            return storedAuditLogRetention
        }
        func postAuditLogTrackerUpdateV5() async throws -> AuditLogTrackerUpdateResultV5Ffi {
            await beforeAuditUpload?()
            didPostAuditLogTrackerUpdate = true
            return nextAuditLogTrackerUpdate
        }
        func setAuditLogSettings(settings: AuditLogSettingsFfi) async throws -> AuditLogSettingsFfi {
            await beforeAuditSave?()
            if let setAuditLogSettingsError { throw setAuditLogSettingsError }
            storedAuditLogSettings = settings
            return storedAuditLogSettings
        }
        func setAuditLogSource(source: AuditLogSourceFfi) throws -> AuditLogSourceFfi {
            recordSyncCall("setAuditLogSource")
            return source
        }
        func setAuditOtlpConfigV5(config: AuditOtlpConfigV5Ffi) throws -> AuditOtlpConfigV5Ffi {
            recordSyncCall("setAuditOtlpConfigV5")
            if let setAuditOtlpConfigV5Error { throw setAuditOtlpConfigV5Error }
            // The core confirms what it stored but never echoes the token back.
            var stored = config
            stored.authorizationBearerToken = nil
            return stored
        }
        func setLocalNotificationsEnabled(accountRef: String, enabled: Bool) throws -> NotificationSettingsFfi {
            recordSyncCall("setLocalNotificationsEnabled")
            localNotificationsEnabledSet = enabled
            var updated = notificationSettingsByAccountRef[accountRef] ?? notificationSettings
            updated.localNotificationsEnabled = enabled
            if notificationSettingsByAccountRef[accountRef] != nil {
                notificationSettingsByAccountRef[accountRef] = updated
            } else {
                notificationSettings = updated
            }
            passSetLocalNotificationsGateIfArmed()
            return updated
        }
        func setNativePushEnabled(accountRef: String, enabled: Bool) async throws -> NotificationSettingsFfi {
            if let setNativePushEnabledError { throw setNativePushEnabledError }
            nativePushEnabledSet = enabled
            setNativePushEnabledCallCount += 1
            var updated = notificationSettingsByAccountRef[accountRef] ?? notificationSettings
            updated.nativePushEnabled = enabled
            if notificationSettingsByAccountRef[accountRef] != nil {
                notificationSettingsByAccountRef[accountRef] = updated
            } else {
                notificationSettings = updated
            }
            return updated
        }
        private func passSetLocalNotificationsGateIfArmed() {
            setLocalNotificationsGate.passIfArmed()
        }
        func releaseSetLocalNotificationsGate() {
            setLocalNotificationsGate.release()
        }
        func releaseAuditLogFilesGate() {
            auditLogFilesGate.release()
        }
        func setRelayTelemetryRuntimeConfig(config: RelayTelemetryRuntimeConfigFfi) async throws {
            relayTelemetryRuntimeConfigSetCallCount += 1
            relayTelemetryRuntimeConfig = config
        }
        func usageDiagnosticsSettings() throws -> UsageDiagnosticsSettingsFfi {
            if let usageDiagnosticsSettingsError { throw usageDiagnosticsSettingsError }
            return usageSettings
        }
        func usageDiagnosticsStatus() throws -> UsageDiagnosticsStatusFfi {
            if let usageDiagnosticsStatusError { throw usageDiagnosticsStatusError }
            return usageStatus
        }
        func setUsageDiagnosticsConsent(enabled: Bool) throws -> UsageDiagnosticsSettingsFfi {
            beforeConsentSave?()
            if let setUsageDiagnosticsConsentError { throw setUsageDiagnosticsConsentError }
            usageSettings.decision = enabled ? .granted : .declined
            usageSettings.previouslyEnabled = usageSettings.previouslyEnabled || enabled
            usageStatus.consent = usageSettings.decision
            return usageSettings
        }
        func recordHostTiming(
            name: String,
            durationMs: UInt64,
            outcome: HostPerformanceOutcomeFfi
        ) throws -> ProductRecordResultFfi {
            recordedHostTimings.append((name, durationMs, outcome))
            return productRecordResult
        }
        func recordProductEvent(event: ProductEventFfi) throws -> ProductRecordResultFfi {
            recordedProductEvents.append(event)
            return productRecordResult
        }
        func setProductAnalyticsRuntimeConfig(config: ProductAnalyticsRuntimeConfigFfi) throws {
            recordSyncCall("setProductAnalyticsRuntimeConfig")
            productAnalyticsRuntimeConfigGate.passIfArmed()
            if let productAnalyticsRuntimeConfigError {
                throw productAnalyticsRuntimeConfigError
            }
        }
        func setProductAnalyticsActivity(activity: ProductAnalyticsActivityFfi) async throws {
            productAnalyticsActivity = activity
            productAnalyticsActivities.append(activity)
        }
        func flushProductAnalytics() async throws {
            productAnalyticsFlushCount += 1
        }
        func releaseProductAnalyticsRuntimeConfigGate() {
            productAnalyticsRuntimeConfigGate.release()
        }
        func openChatListWindow(accountRef: String, view: ChatListViewFfi, initialRows: UInt32?) async throws
            -> ChatListWindowSubscription
        {
            chatListWindowSubscriptionCount += 1
            lastChatListWindowInitialRows = initialRows
            if !openChatListWindowErrors.isEmpty { throw openChatListWindowErrors.removeFirst() }
            await openChatListWindowGate.passIfArmed()
            if !chatListWindowSubscriptions.isEmpty {
                return chatListWindowSubscriptions.removeFirst()
            }
            let snapshot =
                chatListWindowInitialSnapshot
                ?? ChatListWindowSnapshotFfi(
                    subscriptionGeneration: "window",
                    sequence: 1,
                    view: view,
                    rows: makePresentedChatListSnapshot(includeArchived: false, for: accountRef).rows,
                    hasMoreBefore: false,
                    hasMoreAfter: false,
                    anchor: .top
                )
            var rawRows = snapshot.rows.map(\.row)
            let mirroredLegacyUpdates = chatListUpdates.enumerated().map { index, update in
                switch update {
                case .row(_, let row):
                    if let existing = rawRows.firstIndex(where: { $0.groupIdHex == row.groupIdHex }) {
                        rawRows[existing] = row
                    } else {
                        rawRows.append(row)
                    }
                case .removeRow(_, let groupIdHex):
                    rawRows.removeAll { $0.groupIdHex == groupIdHex }
                case .snapshot(_, let rows):
                    rawRows = rows
                }
                return ChatListWindowSnapshotFfi(
                    subscriptionGeneration: snapshot.subscriptionGeneration,
                    sequence: snapshot.sequence + UInt64(index + 1),
                    view: view,
                    rows: makePresentedChatListSnapshot(rows: rawRows, includeArchived: false).rows,
                    hasMoreBefore: false,
                    hasMoreAfter: false,
                    anchor: snapshot.anchor
                )
            }
            return FakeChatListWindowSubscription(
                initial: snapshot,
                updates: chatListWindowUpdates.isEmpty ? mirroredLegacyUpdates : chatListWindowUpdates,
                pages: chatListWindowPageSnapshots
            )
        }
        func chatListIds(accountRef: String, view: ChatListViewFfi) async throws -> [String] {
            chatListIdsCallCount += 1
            if !chatListIdsErrors.isEmpty { throw chatListIdsErrors.removeFirst() }
            return ownsChats(accountRef) ? fakeChatListIds(view: view) : []
        }
        func revalidateChatListIds(accountRef: String, view: ChatListViewFfi, groupIds: [String]) async throws
            -> [String]
        {
            revalidateChatListIdsCalls.append((view, groupIds))
            if !chatListIdsErrors.isEmpty { throw chatListIdsErrors.removeFirst() }
            let inView = Set(fakeChatListIds(view: view))
            var seen = Set<String>()
            return groupIds.filter { inView.contains($0) && seen.insert($0).inserted }
        }
        func chatListQueryIds(accountRef: String, query: ChatListViewQueryFfi) async throws -> [String] {
            chatListQueryIdsCalls.append(query)
            if let chatListQueryIdsHandler {
                return try await chatListQueryIdsHandler(query)
            }
            if !chatListQueryErrors.isEmpty { throw chatListQueryErrors.removeFirst() }
            return fakeChatListQueryIds(query)
        }
        func revalidateChatListQueryIds(accountRef: String, query: ChatListViewQueryFfi, groupIds: [String])
            async throws -> [String]
        {
            revalidateChatListQueryIdsCalls.append((query, groupIds))
            if !chatListQueryErrors.isEmpty { throw chatListQueryErrors.removeFirst() }
            let matching = Set(fakeChatListQueryIds(query))
            var seen = Set<String>()
            return groupIds.filter { matching.contains($0) && seen.insert($0).inserted }
        }
        /// Mirrors MDK's refusals: a `MessageText` node, or more than 500 group ids, never opens.
        /// Rows are the installed groups in the view whose ids a `GroupIds` node lists.
        func openChatListQueryWindow(accountRef: String, query: ChatListViewQueryFfi, initialRows: UInt32?) async throws
            -> ChatListWindowSubscription
        {
            openChatListQueryWindowCalls.append((query, initialRows))
            if !openChatListQueryWindowErrors.isEmpty { throw openChatListQueryWindowErrors.removeFirst() }
            if !chatListQueryErrors.isEmpty { throw chatListQueryErrors.removeFirst() }
            if !scriptedChatListQueryWindows.isEmpty {
                let window = scriptedChatListQueryWindows.removeFirst()
                chatListQueryWindows.append(window)
                return window
            }
            var listed: [String]?
            for node in query.filter {
                switch node {
                case .messageText:
                    throw MarmotKitError.InvalidChatListQuery(reason: .messageTextInWindow)
                case .groupIds(let ids):
                    listed = (listed ?? []) + ids
                default:
                    continue
                }
            }
            if let listed, listed.count > 500 {
                throw MarmotKitError.InvalidChatListQuery(reason: .tooManyGroupIds)
            }
            let inView = Set(fakeChatListIds(view: query.view))
            let wanted = listed.map(Set.init)
            let rows = chatListRows(includeArchived: true).filter { row in
                inView.contains(row.groupIdHex) && wanted?.contains(row.groupIdHex) != false
            }
            let presented = makePresentedChatListSnapshot(rows: rows, includeArchived: true).rows
            let limit = chatListQueryWindowRowLimit ?? Int(initialRows ?? 50)
            let window = FakeChatListWindowSubscription(
                initial: ChatListWindowSnapshotFfi(
                    subscriptionGeneration: "query-window-\(chatListQueryWindows.count + 1)",
                    sequence: 1,
                    view: query.view,
                    rows: Array(presented.prefix(limit)),
                    hasMoreBefore: false,
                    hasMoreAfter: presented.count > limit,
                    anchor: .top
                ),
                pages: chatListQueryWindowPages,
                pageErrors: chatListQueryWindowPageErrors,
                nextErrors: chatListQueryWindowNextErrors,
                advancesSequence: chatListQueryWindowAdvancesSequence,
                endsWhenExhausted: chatListQueryWindowEndsWhenExhausted
            )
            chatListQueryWindowPages = []
            chatListQueryWindowPageErrors = []
            chatListQueryWindowNextErrors = []
            chatListQueryWindows.append(window)
            return window
        }
        /// The installed groups' presented rows, in the order of `groupIds`, for scripting window
        /// snapshots.
        func presentedChatRows(groupIds: [String]) -> [PresentedChatRowFfi] {
            let presented = makePresentedChatListSnapshot(
                rows: chatListRows(includeArchived: true), includeArchived: true
            )
            .rows
            return groupIds.compactMap { id in presented.first { $0.row.groupIdHex == id } }
        }
        private func fakeChatListQueryIds(_ query: ChatListViewQueryFfi) -> [String] {
            if let scripted = chatListQueryIdsByQuery[query] { return scripted }
            if query.filter.isEmpty { return fakeChatListIds(view: query.view) }
            let needles = query.filter.compactMap { node -> String? in
                if case .text(let text) = node { return text }
                return nil
            }
            let conditions = query.filter.compactMap { node -> ChatListConditionFfi? in
                if case .condition(let condition) = node { return condition }
                return nil
            }
            guard !needles.isEmpty || !conditions.isEmpty else { return [] }
            guard needles.isEmpty || answersTextFiltersFromTitles else { return [] }
            let inView = Set(fakeChatListIds(view: query.view))
            return chatListRows(includeArchived: true)
                .filter { row in
                    inView.contains(row.groupIdHex)
                        && conditions.allSatisfy { Self.fakeRow(row, meets: $0) }
                        && (needles.isEmpty || needles.contains { row.title.localizedCaseInsensitiveContains($0) })
                }
                .map(\.groupIdHex)
        }
        /// The conditions the fake answers; any other never matches.
        private static func fakeRow(_ row: ChatListRowFfi, meets condition: ChatListConditionFfi) -> Bool {
            switch condition {
            case .pendingInvite: row.pendingConfirmation
            default: false
            }
        }
        private func fakeChatListIds(view: ChatListViewFfi) -> [String] {
            if let installed = chatListIdsByView[view] { return installed }
            return chatListRows(includeArchived: true)
                .filter { row in
                    let isMember = row.selfMembership == .member
                    switch view {
                    case .chats: return !row.archived && isMember
                    case .unread:
                        return !row.archived && isMember && !row.pendingConfirmation
                            && (row.hasUnread || row.manuallyMarkedUnread)
                    case .archived: return row.archived && isMember
                    case .left: return !isMember
                    }
                }
                .map(\.groupIdHex)
        }
        func chatListWindowSnapshot(subscription: ChatListWindowSubscription) -> ChatListWindowSnapshotFfi? {
            subscription.snapshot()
        }
        func nextChatListWindowSnapshot(subscription: ChatListWindowSubscription) async throws
            -> ChatListWindowSnapshotFfi?
        {
            recordedStateLock.withLock { _chatListWindowNextCallCount += 1 }
            return try await subscription.next()
        }
        func openPresentedChatList(accountRef: String, includeArchived: Bool) async throws
            -> PresentedChatListSubscription
        {
            recordedStateLock.withLock { _chatListSubscriptionCount += 1 }
            if !openPresentedChatListErrors.isEmpty { throw openPresentedChatListErrors.removeFirst() }
            await openPresentedChatListGate.passIfArmed()
            if chatListSubscriptionDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: chatListSubscriptionDelayNanoseconds)
            }
            let snapshot = makePresentedChatListSnapshot(includeArchived: includeArchived, for: accountRef)
            var rawRows = snapshot.rows.map(\.row)
            let legacyUpdates = chatListUpdates.enumerated().map { index, update in
                switch update {
                case .row(_, let row):
                    if let existing = rawRows.firstIndex(where: { $0.groupIdHex == row.groupIdHex }) {
                        rawRows[existing] = row
                    } else {
                        rawRows.append(row)
                    }
                case .removeRow(_, let groupIdHex):
                    rawRows.removeAll { $0.groupIdHex == groupIdHex }
                case .snapshot(_, let rows):
                    rawRows = rows
                }
                return PresentedChatListUpdateFfi(
                    subscriptionGeneration: "fake-presented",
                    sequence: UInt64(index + 1),
                    snapshot: makePresentedChatListSnapshot(rows: rawRows, includeArchived: includeArchived)
                )
            }
            return FakePresentedChatListSubscription(
                initial: PresentedChatListUpdateFfi(
                    subscriptionGeneration: "fake-presented",
                    sequence: 0,
                    snapshot: snapshot
                ),
                updates: presentedChatListUpdates.isEmpty ? legacyUpdates : presentedChatListUpdates,
                endsWhenExhausted: chatListStreamEndsAfterUpdates,
                recordSnapshot: { [weak self] in
                    self?.recordSyncCall("chatListSubscription.snapshot")
                },
                onDeinit: { [weak self] in
                    self?.recordedStateLock.withLock { self?._presentedChatListSubscriptionDeinitCount += 1 }
                }
            )
        }
        func presentedChatListSubscriptionSnapshot(subscription: PresentedChatListSubscription)
            -> PresentedChatListUpdateFfi?
        {
            subscription.snapshot()
        }
        func nextPresentedChatListUpdate(subscription: PresentedChatListSubscription) async throws
            -> PresentedChatListUpdateFfi?
        {
            try await subscription.next()
        }
        func presentedChatList(accountRef: String, includeArchived: Bool) async throws -> PresentedChatListSnapshotFfi {
            recordedStateLock.withLock { _chatListSubscriptionCount += 1 }
            await presentedChatListGate.passIfArmed()
            if chatListSubscriptionDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: chatListSubscriptionDelayNanoseconds)
            }
            if let presentedChatListError { throw presentedChatListError }
            return makePresentedChatListSnapshot(includeArchived: includeArchived, for: accountRef)
        }
        func presentedChatListRow(accountRef: String, groupIdHex: String) async throws -> PresentedChatRowFfi? {
            if let presentedChatListRowError { throw presentedChatListRowError }
            let currentId = reinitSuccessorIds[groupIdHex] ?? groupIdHex
            return makePresentedChatListSnapshot(includeArchived: true, for: accountRef).rows
                .first { $0.row.groupIdHex == currentId }
        }
        private func ownsChats(_ accountRef: String) -> Bool {
            chatsOwnerAccountRef == nil || chatsOwnerAccountRef == accountRef
        }
        private func makePresentedChatListSnapshot(
            includeArchived: Bool, for accountRef: String
        ) -> PresentedChatListSnapshotFfi {
            if let presentedChatListSnapshot {
                if includeArchived { return presentedChatListSnapshot }
                return PresentedChatListSnapshotFfi(
                    rows: presentedChatListSnapshot.rows.filter { !$0.row.archived },
                    presentationVersion: presentedChatListSnapshot.presentationVersion
                )
            }
            return makePresentedChatListSnapshot(
                rows: ownsChats(accountRef) ? chatListRows(includeArchived: includeArchived) : [],
                includeArchived: includeArchived
            )
        }
        /// The list MDK would make of these rows, given the installed groups and profiles.
        func makePresentedChatListSnapshot(
            rows sourceRows: [ChatListRowFfi],
            includeArchived: Bool
        ) -> PresentedChatListSnapshotFfi {
            let rows = sourceRows.filter { includeArchived || !$0.archived }.map { row in
                let preview: SelectedChatPreviewFfi
                if row.pendingConfirmation {
                    preview = .invitation
                } else if row.lastMessage != nil {
                    preview = .message
                } else {
                    preview = .empty
                }
                let peer = groupDetailsById[row.groupIdHex]?.members.first { !$0.isSelf }
                let profile = peer.flatMap { profilesByAccountId[$0.memberIdHex] }
                let isDirect: Bool
                switch row.conversationKind {
                case .direct:
                    isDirect = true
                case .group:
                    isDirect = false
                case .unknown:
                    let groupHasExplicitName =
                        groups.first { $0.groupIdHex == row.groupIdHex }?
                        .name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    isDirect =
                        groupHasExplicitName != true
                        && peer != nil
                        && groupDetailsById[row.groupIdHex]?.members.count == 2
                }
                let isNamed = PeerDisplayText.sanitize(row.groupName) != nil
                let isPresentableDirect = isDirect && row.selfMembership == .member && peer != nil
                let source: PresentationSourceFfi =
                    isPresentableDirect
                    ? (profile == nil ? .peerFallback : .peerProfile)
                    : .group
                let title: String
                let avatarURL: String?
                if isPresentableDirect {
                    title =
                        profile.flatMap { profile in
                            let display = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            let name = profile.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            return display.isEmpty ? (name.isEmpty ? nil : name) : display
                        } ?? peer?.displayName ?? row.title
                    avatarURL = profile?.picture ?? row.avatarUrl
                } else {
                    title = row.title
                    avatarURL = row.avatarUrl
                }
                let presentationTitle: PresentationTextFfi
                if isPresentableDirect || isNamed {
                    presentationTitle = .literal(text: title)
                } else if row.conversationKind == .group || row.conversationKind == .direct {
                    presentationTitle = .unnamedGroup(
                        memberCount: groupDetailsById[row.groupIdHex].map { UInt64($0.members.count) }
                    )
                } else {
                    presentationTitle = .literal(text: title)
                }
                let avatar: SelectedAvatarFfi =
                    avatarURL.map {
                        .remoteImage(url: $0, cacheKey: "avatar-cache-\(row.groupIdHex)")
                    } ?? .placeholder(stableSeed: row.groupIdHex, source: source)
                var presented = PresentedChatRowFfi(
                    draftVersion: nil,
                    preview: preview,
                    actions: ChatListRowActionsFfi(
                        canMarkRead: row.hasUnread,
                        canMarkUnread: !row.hasUnread,
                        canPin: !row.pinned,
                        canUnpin: row.pinned,
                        canMute: !row.muted,
                        canUnmute: row.muted,
                        canArchive: !row.archived,
                        canRestore: row.archived,
                        canStartLeave: row.selfMembership == .member,
                        canDeleteLocal: row.selfMembership != .member
                    ),
                    row: row,
                    presentation: ConversationPresentationFfi(
                        title: presentationTitle,
                        avatar: avatar,
                        titleSource: source,
                        avatarSource: source,
                        peerId: isPresentableDirect ? peer?.memberIdHex : nil,
                        resolution: profile == nil ? .fallback : .cached
                    ),
                    avatarAsset: avatarAssets.first { $0.target == row.groupIdHex }
                )
                presentedChatRowChanges[row.groupIdHex]?(&presented)
                return presented
            }
            return PresentedChatListSnapshotFfi(
                rows: rows,
                presentationVersion: PresentationVersionFfi(
                    accountStoreEpoch: Data(repeating: 1, count: 16), revision: 1)
            )
        }
        /// Pinned rows first in pinned-section order, the way mdk's `list_pin_ordinal` orders the
        /// projection; everything else keeps `groups` order.
        private func chatListRows(includeArchived: Bool) -> [ChatListRowFfi] {
            let rows =
                groups
                .filter { includeArchived || !$0.archived }
                .map { group in
                    var row = chatListRow(for: group)
                    chatListRowChanges[group.groupIdHex]?(&row)
                    return row
                }
            let pinned =
                rows
                .compactMap { row in row.pinnedPosition.map { (position: $0, row: row) } }
                .sorted { $0.position < $1.position }
                .map(\.row)
            return pinned + rows.filter { $0.pinnedPosition == nil }
        }
        func chatList(accountRef: String, includeArchived: Bool) throws -> [ChatListRowFfi] {
            chatListCallCount += 1
            chatListAccountRefs.append(accountRef)
            if let chatListError { throw chatListError }
            guard let installed = chatListRowsByAccountRef[accountRef] else {
                return chatListRows(includeArchived: includeArchived)
            }
            return installed.filter { includeArchived || !$0.archived }
        }
        func subscribeNotifications() async throws -> NotificationsSubscription {
            recordedStateLock.withLock { _notificationSubscriptionCount += 1 }
            if let subscribeNotificationsError {
                throw subscribeNotificationsError
            }
            return FakeNotificationsSubscription(endsImmediately: notificationStreamEndsImmediately)
        }
        func setChatManuallyUnread(accountRef: String, groupIdHex: String, manuallyUnread: Bool) throws
            -> ChatListRowFfi?
        {
            setChatManuallyUnreadCallCount += 1
            lastManuallyUnreadValue = manuallyUnread
            if let setChatManuallyUnreadError { throw setChatManuallyUnreadError }
            return nil
        }
        private func chatNotificationSettingsKey(accountRef: String, groupIdHex: String) -> String {
            "\(accountRef)\u{1F}\(groupIdHex.lowercased())"
        }

        private func accountIdHex(forAccountRef accountRef: String) -> String {
            storedAccounts.first { $0.label == accountRef || $0.accountIdHex == accountRef }?.accountIdHex
                ?? accountRef
        }

        private func currentChatNotificationNowMs() -> Int64 {
            chatNotificationNowMs?() ?? Int64(Date().timeIntervalSince1970 * 1_000)
        }

        func installChatNotificationSettings(
            accountRef: String,
            groupIdHex: String,
            muted: Bool = false,
            mutedUntilMs: Int64? = nil,
            mode: ChatNotificationModeFfi = .all,
            updatedAtMs: Int64 = 0
        ) {
            let key = chatNotificationSettingsKey(accountRef: accountRef, groupIdHex: groupIdHex)
            let record = ChatNotificationSettingsFfi(
                accountRef: accountRef,
                accountIdHex: accountIdHex(forAccountRef: accountRef),
                groupIdHex: groupIdHex,
                muted: muted,
                mutedUntilMs: muted ? mutedUntilMs : nil,
                updatedAtMs: updatedAtMs,
                mode: mode
            )
            recordedStateLock.withLock {
                chatNotificationSettingsByKey[key] = record
            }
        }

        func chatNotificationSettings(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi {
            let hook = recordedStateLock.withLock { () -> (@Sendable (String, String) -> Void)? in
                chatNotificationSettingsCallCount += 1
                return onChatNotificationSettingsRead
            }
            hook?(accountRef, groupIdHex)
            if let chatNotificationSettingsError { throw chatNotificationSettingsError }
            let key = chatNotificationSettingsKey(accountRef: accountRef, groupIdHex: groupIdHex)
            let nowMs = currentChatNotificationNowMs()
            return recordedStateLock.withLock {
                guard var stored = chatNotificationSettingsByKey[key] else {
                    return ChatNotificationSettingsFfi(
                        accountRef: accountRef,
                        accountIdHex: accountIdHex(forAccountRef: accountRef),
                        groupIdHex: groupIdHex,
                        muted: false,
                        mutedUntilMs: nil,
                        updatedAtMs: 0,
                        mode: .all
                    )
                }
                // Mirror MDK timed-mute expiry: once `mutedUntilMs` passes, mute clears while
                // keeping the saved `mode` intact.
                if stored.muted, let untilMs = stored.mutedUntilMs, nowMs >= untilMs {
                    stored = ChatNotificationSettingsFfi(
                        accountRef: stored.accountRef,
                        accountIdHex: stored.accountIdHex,
                        groupIdHex: stored.groupIdHex,
                        muted: false,
                        mutedUntilMs: nil,
                        updatedAtMs: stored.updatedAtMs,
                        mode: stored.mode
                    )
                    chatNotificationSettingsByKey[key] = stored
                }
                return stored
            }
        }

        func setChatMuted(accountRef: String, groupIdHex: String, mutedUntilMs: Int64?) throws
            -> ChatNotificationSettingsFfi
        {
            recordedStateLock.withLock {
                setChatMutedCallCount += 1
                lastMutedUntilMs = mutedUntilMs
            }
            if let setChatMutedError { throw setChatMutedError }
            let key = chatNotificationSettingsKey(accountRef: accountRef, groupIdHex: groupIdHex)
            let nowMs = currentChatNotificationNowMs()
            return recordedStateLock.withLock {
                let existingMode = chatNotificationSettingsByKey[key]?.mode ?? .all
                let updated = ChatNotificationSettingsFfi(
                    accountRef: accountRef,
                    accountIdHex: accountIdHex(forAccountRef: accountRef),
                    groupIdHex: groupIdHex,
                    muted: true,
                    mutedUntilMs: mutedUntilMs,
                    updatedAtMs: nowMs,
                    mode: existingMode
                )
                chatNotificationSettingsByKey[key] = updated
                return updated
            }
        }

        func clearChatMuted(accountRef: String, groupIdHex: String) throws -> ChatNotificationSettingsFfi {
            recordedStateLock.withLock {
                clearChatMutedCallCount += 1
            }
            if let clearChatMutedError { throw clearChatMutedError }
            let key = chatNotificationSettingsKey(accountRef: accountRef, groupIdHex: groupIdHex)
            let nowMs = currentChatNotificationNowMs()
            return recordedStateLock.withLock {
                let existingMode = chatNotificationSettingsByKey[key]?.mode ?? .all
                let updated = ChatNotificationSettingsFfi(
                    accountRef: accountRef,
                    accountIdHex: accountIdHex(forAccountRef: accountRef),
                    groupIdHex: groupIdHex,
                    muted: false,
                    mutedUntilMs: nil,
                    updatedAtMs: nowMs,
                    mode: existingMode
                )
                chatNotificationSettingsByKey[key] = updated
                return updated
            }
        }

        func setChatNotificationMode(accountRef: String, groupIdHex: String, mode: ChatNotificationModeFfi) throws
            -> ChatNotificationSettingsFfi
        {
            recordedStateLock.withLock {
                setChatNotificationModeCallCount += 1
                setChatNotificationModeCalls.append((accountRef, groupIdHex, mode))
            }
            if let setChatNotificationModeError { throw setChatNotificationModeError }
            let key = chatNotificationSettingsKey(accountRef: accountRef, groupIdHex: groupIdHex)
            let nowMs = currentChatNotificationNowMs()
            let updated = recordedStateLock.withLock { () -> ChatNotificationSettingsFfi in
                let existing = chatNotificationSettingsByKey[key]
                var muted = existing?.muted ?? false
                var mutedUntilMs = existing?.mutedUntilMs
                if muted, let untilMs = mutedUntilMs, nowMs >= untilMs {
                    muted = false
                    mutedUntilMs = nil
                }
                let updated = ChatNotificationSettingsFfi(
                    accountRef: accountRef,
                    accountIdHex: accountIdHex(forAccountRef: accountRef),
                    groupIdHex: groupIdHex,
                    muted: muted,
                    mutedUntilMs: mutedUntilMs,
                    updatedAtMs: existing?.updatedAtMs ?? 0,
                    mode: mode
                )
                chatNotificationSettingsByKey[key] = updated
                return updated
            }
            let hook = recordedStateLock.withLock { onSetChatNotificationMode }
            hook?(accountRef, groupIdHex, mode)
            return updated
        }
        func setChatPinned(accountRef: String, groupIdHex: String, pinned: Bool) throws -> ChatPinStateFfi {
            setChatPinnedCalls.append((accountRef, groupIdHex, pinned))
            if let setChatPinnedError { throw setChatPinnedError }
            // Mirrors mdk's `ChatPinError::UnknownGroup` and `ChatPinError::ArchivedChat`.
            guard let group = groups.first(where: { $0.groupIdHex == groupIdHex }) else {
                throw MarmotKitError.UnknownGroup(groupIdHex: groupIdHex)
            }
            if pinned, group.archived {
                throw MarmotKitError.InvalidChatPin(details: "archived chats cannot be pinned")
            }
            // Mirrors mdk: a newly pinned chat enters at the top of the pinned section, and pinning a
            // chat that is already pinned leaves it where it is.
            var order = pinnedGroupIdsByAccountRef[accountRef] ?? []
            if pinned {
                if !order.contains(groupIdHex) { order.insert(groupIdHex, at: 0) }
            } else {
                order.removeAll { $0 == groupIdHex }
            }
            pinnedGroupIdsByAccountRef[accountRef] = order
            return ChatPinStateFfi(orderedGroupIds: order)
        }
        func recordHostPerformance(
            operation: HostPerformanceOperationFfi,
            durationMs: UInt64,
            outcome: HostPerformanceOutcomeFfi
        ) {
            recordedHostPerformance.append((operation, durationMs, outcome))
        }
        func chatListRow(for group: AppGroupRecordFfi) -> ChatListRowFfi {
            let latest = timelinePagesByGroupId[group.groupIdHex]?.messages.last(where: { $0.kind == 9 })
            let pinnedPosition = pinnedGroupIdsByAccountRef.values.lazy
                .compactMap { $0.firstIndex(of: group.groupIdHex) }
                .first
                .map { UInt32($0) }
            let groupHasExplicitName =
                !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let members = groupDetailsById[group.groupIdHex]?.members
            let otherMemberCount = members?.filter { !$0.isSelf }.count ?? 0
            let conversationKind: ChatConversationKindFfi
            if !groupHasExplicitName, let members, members.count == 2, otherMemberCount == 1 {
                conversationKind = .direct
            } else if groupHasExplicitName || members != nil {
                conversationKind = .group
            } else {
                conversationKind = .unknown
            }
            return ChatListRowFfi(
                groupIdHex: group.groupIdHex,
                archived: group.archived,
                pendingConfirmation: group.pendingConfirmation,
                title: group.name.isEmpty ? DisplayText.short(group.groupIdHex) : group.name,
                groupName: group.name,
                avatarUrl: group.avatarUrl,
                avatar: group.imageHashHex.map {
                    ChatListAvatarFfi(
                        imageHashHex: $0,
                        imageKeyHex: "key",
                        imageNonceHex: "nonce",
                        imageUploadKeyHex: "upload-key",
                        mediaType: "image/jpeg"
                    )
                },
                lastMessage: latest.map { message in
                    ChatListMessagePreviewFfi(
                        messageIdHex: message.messageIdHex,
                        sender: message.sender,
                        senderDisplayName: displayName(accountIdHex: message.sender),
                        plaintext: message.plaintext,
                        contentTokens: message.contentTokens,
                        kind: message.kind,
                        timelineAt: message.timelineAt,
                        deleted: message.deleted
                    )
                },
                unreadCount: unreadGroupIds.contains(group.groupIdHex) ? 1 : 0,
                hasUnread: unreadGroupIds.contains(group.groupIdHex),
                unreadMentionCount: 0,
                unreadMention: false,
                firstUnreadMessageIdHex: nil,
                lastReadMessageIdHex: nil,
                lastReadTimelineAt: latest?.timelineAt,
                updatedAt: latest?.timelineAt ?? 0,
                selfMembership: group.selfMembership,
                leaveRequestPending: pendingLeaveGroupIds.contains(group.groupIdHex),
                conversationKind: conversationKind,
                // The shared `groups` are not per account, so any account's pin applies; a row
                // that always said "unpinned" would erase the pin on the next snapshot.
                pinned: pinnedPosition != nil,
                pinnedPosition: pinnedPosition,
                lifecycleState: group.reinitialized ? .reinitialized : (group.disbanded ? .disbanded : .stable),
                disbanding: group.disbanding,
                disbandRequest: group.disbandRequest
            )
        }
    }
#endif
