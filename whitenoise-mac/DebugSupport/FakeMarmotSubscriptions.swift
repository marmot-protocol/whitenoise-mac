// coverage:ignore-file
//  Test support compiled into DEBUG app builds alongside `FakeMarmotRuntime`, which needs it.
//  See that file for why it lives in the app target. Ignored by coverage: it is a test double.

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated final class FakePresentedChatListSubscription: PresentedChatListSubscription, @unchecked Sendable {
        private let initial: PresentedChatListUpdateFfi?
        private var updates: [PresentedChatListUpdateFfi]
        private let endsWhenExhausted: Bool
        private let recordSnapshot: @Sendable () -> Void
        private let onDeinit: @Sendable () -> Void

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            initial = nil
            updates = []
            endsWhenExhausted = false
            recordSnapshot = {}
            onDeinit = {}
            super.init(unsafeFromRawPointer: pointer)
        }

        init(
            initial: PresentedChatListUpdateFfi,
            updates: [PresentedChatListUpdateFfi] = [],
            endsWhenExhausted: Bool = false,
            recordSnapshot: @escaping @Sendable () -> Void = {},
            onDeinit: @escaping @Sendable () -> Void = {}
        ) {
            self.initial = initial
            self.updates = updates
            self.endsWhenExhausted = endsWhenExhausted
            self.recordSnapshot = recordSnapshot
            self.onDeinit = onDeinit
            super.init(noPointer: NoPointer())
        }

        deinit {
            onDeinit()
        }

        override func snapshot() -> PresentedChatListUpdateFfi? {
            recordSnapshot()
            return initial
        }

        override func next() async throws -> PresentedChatListUpdateFfi? {
            guard !updates.isEmpty else {
                if endsWhenExhausted { return nil }
                return await awaitSubscriptionCancellation()
            }
            return updates.removeFirst()
        }
    }

    nonisolated final class FakeChatListWindowSubscription: ChatListWindowSubscription, @unchecked Sendable {
        /// One anchor or page command, with the sequence it was sent against.
        enum Command: Equatable {
            case anchor(String, sequence: UInt64)
            case page(ChatListPageDirectionFfi, sequence: UInt64)
        }

        private let lock = NSLock()
        private var current: ChatListWindowSnapshotFfi?
        private var updates: [ChatListWindowSnapshotFfi]
        private var pages: [ChatListWindowSnapshotFfi]
        private var pageErrors: [Error]
        private var nextErrors: [Error]
        private var recordedCommands: [Command] = []
        private let advancesSequence: Bool
        private let endsWhenExhausted: Bool
        private let nextGate: AsyncFfiGate?
        private let anchorGate: AsyncFfiGate?
        private let pageGate: AsyncFfiGate?
        private let onAnchorCancelled: @Sendable () -> Void

        /// Every anchor and page command, in the order they reached the window.
        var commands: [Command] { lock.withLock { recordedCommands } }

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            current = nil
            updates = []
            pages = []
            pageErrors = []
            nextErrors = []
            advancesSequence = false
            endsWhenExhausted = false
            nextGate = nil
            anchorGate = nil
            pageGate = nil
            onAnchorCancelled = {}
            super.init(unsafeFromRawPointer: pointer)
        }

        /// `pageErrors` and `nextErrors` are thrown first, one per call. With `advancesSequence`, an
        /// anchor or unscripted page answers with the next sequence, as MDK installs a new snapshot
        /// for every accepted command. With `endsWhenExhausted`, `next()` ends instead of waiting.
        init(
            initial: ChatListWindowSnapshotFfi?,
            updates: [ChatListWindowSnapshotFfi] = [],
            pages: [ChatListWindowSnapshotFfi] = [],
            pageErrors: [Error] = [],
            nextErrors: [Error] = [],
            advancesSequence: Bool = false,
            endsWhenExhausted: Bool = false,
            nextGate: AsyncFfiGate? = nil,
            anchorGate: AsyncFfiGate? = nil,
            pageGate: AsyncFfiGate? = nil,
            onAnchorCancelled: @escaping @Sendable () -> Void = {}
        ) {
            current = initial
            self.updates = updates
            self.pages = pages
            self.pageErrors = pageErrors
            self.nextErrors = nextErrors
            self.advancesSequence = advancesSequence
            self.endsWhenExhausted = endsWhenExhausted
            self.nextGate = nextGate
            self.anchorGate = anchorGate
            self.pageGate = pageGate
            self.onAnchorCancelled = onAnchorCancelled
            super.init(noPointer: NoPointer())
        }

        override func snapshot() -> ChatListWindowSnapshotFfi? {
            current
        }

        override func next() async throws -> ChatListWindowSnapshotFfi? {
            if let nextGate {
                await nextGate.passIfArmed()
            }
            if !nextErrors.isEmpty { throw nextErrors.removeFirst() }
            guard !updates.isEmpty else {
                if endsWhenExhausted { return nil }
                return await awaitSubscriptionCancellation()
            }
            let next = updates.removeFirst()
            current = next
            return next
        }

        override func page(sequence: UInt64, direction: ChatListPageDirectionFfi, count: UInt32) async throws
            -> ChatListWindowSnapshotFfi
        {
            lock.withLock { recordedCommands.append(.page(direction, sequence: sequence)) }
            if let pageGate {
                await pageGate.passIfArmed()
            }
            if !pageErrors.isEmpty { throw pageErrors.removeFirst() }
            guard var current else { throw FakeMarmotRuntimeError.unused }
            guard !pages.isEmpty else {
                guard advancesSequence else { return current }
                current.sequence += 1
                self.current = current
                return current
            }
            let next = pages.removeFirst()
            self.current = next
            return next
        }

        override func returnToTop(sequence: UInt64) async throws -> ChatListWindowSnapshotFfi {
            guard let current else { throw FakeMarmotRuntimeError.unused }
            return current
        }

        override func setVisibleAnchor(sequence: UInt64, groupIdHex: String) async throws -> ChatListWindowSnapshotFfi {
            lock.withLock { recordedCommands.append(.anchor(groupIdHex, sequence: sequence)) }
            if let anchorGate {
                await anchorGate.passIfArmed()
                if Task.isCancelled {
                    onAnchorCancelled()
                    throw CancellationError()
                }
            }
            guard var current else { throw FakeMarmotRuntimeError.unused }
            guard advancesSequence else { return current }
            let index = current.rows.firstIndex { $0.row.groupIdHex == groupIdHex } ?? 0
            current.sequence += 1
            current.anchor = .retained(groupIdHex: groupIdHex, index: UInt32(index))
            self.current = current
            return current
        }
    }

    nonisolated final class FakeAccountAttentionSubscription: AccountAttentionSubscription, @unchecked Sendable {
        private let initial: AccountAttentionSnapshotFfi?
        private var updates: [AccountAttentionSnapshotFfi]

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            initial = nil
            updates = []
            super.init(unsafeFromRawPointer: pointer)
        }

        init(initial: AccountAttentionSnapshotFfi, updates: [AccountAttentionSnapshotFfi] = []) {
            self.initial = initial
            self.updates = updates
            super.init(noPointer: NoPointer())
        }

        override func snapshot() -> AccountAttentionSnapshotFfi? {
            initial
        }

        override func next() async throws -> AccountAttentionSnapshotFfi? {
            guard !updates.isEmpty else { return await awaitSubscriptionCancellation() }
            return updates.removeFirst()
        }
    }

    /// Fans test-pushed runtime events out to every live `FakeEventsSubscription`, like the core's
    /// broadcast firehose. An event emitted before anyone subscribes is dropped, as it would be there.
    nonisolated final class FakeEventHub: @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [UUID: AsyncStream<MarmotEventFfi>.Continuation] = [:]

        var subscriberCount: Int {
            lock.withLock { continuations.count }
        }

        func subscribe() -> FakeEventsSubscription {
            let id = UUID()
            let (stream, continuation) = AsyncStream<MarmotEventFfi>.makeStream()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                _ = self.lock.withLock { self.continuations.removeValue(forKey: id) }
            }
            lock.withLock { continuations[id] = continuation }
            return FakeEventsSubscription(stream: stream)
        }

        func emit(_ event: MarmotEventFfi) {
            let targets = lock.withLock { Array(continuations.values) }
            for continuation in targets {
                continuation.yield(event)
            }
        }
    }

    nonisolated final class FakeEventsSubscription: EventsSubscription, @unchecked Sendable {
        private var iterator: AsyncStream<MarmotEventFfi>.AsyncIterator?

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            iterator = nil
            super.init(unsafeFromRawPointer: pointer)
        }

        init(stream: AsyncStream<MarmotEventFfi>) {
            iterator = stream.makeAsyncIterator()
            super.init(noPointer: NoPointer())
        }

        override func next() async -> MarmotEventFfi? {
            await iterator?.next()
        }
    }

    nonisolated final class FakeConversationWindowSubscription: ConversationWindowSubscription, @unchecked Sendable {
        private var current: ConversationWindowSnapshotFfi?
        private var updates: [ConversationWindowSnapshotFfi]
        private var pushedIterator: AsyncStream<ConversationWindowSnapshotFfi>.AsyncIterator?
        private var pushedContinuation: AsyncStream<ConversationWindowSnapshotFfi>.Continuation?
        private let updateDelayNanoseconds: UInt64
        private(set) var cancelled = false
        /// Window commands in call order (`anchor:<id>`, `page:older`, `page:newer`, `latest`), so a
        /// test can assert that a visible anchor was reported before a page.
        private(set) var commands: [String] = []
        /// Fails this many `page` calls with `ConversationWindowStale` before answering.
        var stalePagesRemaining = 0
        /// Fails this many `returnToLatest` calls with `ConversationWindowStale` before answering.
        var staleReturnsRemaining = 0
        /// Fails this many `jumpToMessage` calls with `ConversationWindowStale` before answering.
        var staleJumpsRemaining = 0
        private(set) var jumpCount = 0
        /// Every `jumpToMessage` fails with this (after any stale replies) when set.
        var jumpError: Error?
        /// Holds the first `jumpToMessage` while armed, so a test can look at the model mid-jump.
        let jumpGate = AsyncFfiGate()
        /// What `jumpToMessage` answers with, and makes current; the current snapshot when nil.
        var jumpSnapshot: ConversationWindowSnapshotFfi?
        /// What `returnToLatest` answers with, and makes current; the current snapshot when nil.
        var latestSnapshot: ConversationWindowSnapshotFfi?
        /// Runs before a stale `page` reply is thrown, for a command racing that page.
        var beforeStalePage: (@MainActor () async -> Void)?
        /// Mirrors MDK's stream-echo behaviour when `true`, yielding accepted command results to `next()`.
        var echoesCommandsOnStream = false
        /// Runs after echoing a `page` result on the stream and before returning the command reply,
        /// letting tests deterministically reproduce stream-before-reply ordering.
        var beforePageReply: (@Sendable (ConversationPageDirectionFfi, ConversationWindowSnapshotFfi) async -> Void)?
        /// Answers each page, anchor and return by its entry in `commands`, in place of the replies above.
        var answers: ((String) throws -> ConversationWindowSnapshotFfi)?

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            current = nil
            updates = []
            pushedIterator = nil
            pushedContinuation = nil
            updateDelayNanoseconds = 0
            super.init(unsafeFromRawPointer: pointer)
        }

        /// `initial` is nil for a window that closed before its first snapshot was read.
        init(
            initial: ConversationWindowSnapshotFfi?,
            updates: [ConversationWindowSnapshotFfi] = [],
            updateDelayNanoseconds: UInt64 = 0
        ) {
            current = initial
            self.updates = updates
            let (stream, continuation) = AsyncStream.makeStream(of: ConversationWindowSnapshotFfi.self)
            pushedIterator = stream.makeAsyncIterator()
            pushedContinuation = continuation
            self.updateDelayNanoseconds = updateDelayNanoseconds
            super.init(noPointer: NoPointer())
        }

        /// Delivers a snapshot on the subscription stream (`next()`), letting tests reproduce
        /// stream-before-reply ordering while a window command is held on a gate.
        func push(_ snapshot: ConversationWindowSnapshotFfi) {
            pushedContinuation?.yield(snapshot)
        }

        /// Ends the stream as MarmotKit does when it replaces the worker behind the window: `next()`
        /// returns nil, and only another open continues.
        func close() {
            pushedContinuation?.finish()
        }

        override func cancel() async {
            cancelled = true
            pushedContinuation?.finish()
        }

        override func snapshot() -> ConversationWindowSnapshotFfi? {
            current
        }

        override func next() async throws -> ConversationWindowSnapshotFfi? {
            if !updates.isEmpty {
                if updateDelayNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: updateDelayNanoseconds)
                }
                guard !Task.isCancelled, !cancelled else { throw CancellationError() }
                let next = updates.removeFirst()
                current = next
                return next
            }
            guard let next = await pushedIterator?.next() else {
                guard !Task.isCancelled, !cancelled else { throw CancellationError() }
                return nil
            }
            guard !Task.isCancelled, !cancelled else { throw CancellationError() }
            current = next
            return next
        }

        override func jumpToMessage(
            revision: ConversationWindowRevisionFfi,
            messageIdHex: String,
            timeoutMs: UInt32
        ) async throws -> ConversationWindowSnapshotFfi {
            jumpCount += 1
            await jumpGate.passIfArmed()
            if staleJumpsRemaining > 0 {
                staleJumpsRemaining -= 1
                throw MarmotKitError.ConversationWindowStale
            }
            if let jumpError { throw jumpError }
            if let jumpSnapshot { current = jumpSnapshot }
            guard let current else { throw FakeMarmotRuntimeError.unused }
            if echoesCommandsOnStream { pushedContinuation?.yield(current) }
            return current
        }

        override func page(
            revision: ConversationWindowRevisionFfi,
            direction: ConversationPageDirectionFfi,
            count: UInt32,
            timeoutMs: UInt32
        ) async throws -> ConversationWindowSnapshotFfi {
            commands.append(direction == .newer ? "page:newer" : "page:older")
            if stalePagesRemaining > 0 {
                stalePagesRemaining -= 1
                if let beforeStalePage { await beforeStalePage() }
                throw MarmotKitError.ConversationWindowStale
            }
            if let answers {
                let next = try answers(direction == .newer ? "page:newer" : "page:older")
                current = next
                if echoesCommandsOnStream { pushedContinuation?.yield(next) }
                if let beforePageReply { await beforePageReply(direction, next) }
                return next
            }
            guard let current else { throw FakeMarmotRuntimeError.unused }
            if echoesCommandsOnStream { pushedContinuation?.yield(current) }
            return current
        }

        override func returnToLatest(
            revision: ConversationWindowRevisionFfi,
            timeoutMs: UInt32
        ) async throws -> ConversationWindowSnapshotFfi {
            commands.append("latest")
            if staleReturnsRemaining > 0 {
                staleReturnsRemaining -= 1
                throw MarmotKitError.ConversationWindowStale
            }
            if let answers {
                let next = try answers("latest")
                current = next
                if echoesCommandsOnStream { pushedContinuation?.yield(next) }
                return next
            }
            if let latestSnapshot { current = latestSnapshot }
            guard let current else { throw FakeMarmotRuntimeError.unused }
            if echoesCommandsOnStream { pushedContinuation?.yield(current) }
            return current
        }

        override func setVisibleAnchor(
            revision: ConversationWindowRevisionFfi,
            messageIdHex: String,
            timeoutMs: UInt32
        ) async throws -> ConversationWindowSnapshotFfi {
            commands.append("anchor:\(messageIdHex)")
            if let answers {
                let next = try answers("anchor:\(messageIdHex)")
                current = next
                if echoesCommandsOnStream { pushedContinuation?.yield(next) }
                return next
            }
            guard let current else { throw FakeMarmotRuntimeError.unused }
            if echoesCommandsOnStream { pushedContinuation?.yield(current) }
            return current
        }
    }

    nonisolated final class FakeAttachmentTransferSubscription: AttachmentTransferSubscription, @unchecked Sendable {
        private let lock = NSLock()
        private var snapshots: [AttachmentTransferSnapshotFfi]
        private let updateDelayNanoseconds: UInt64
        private(set) var cancelled = false

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            snapshots = []
            updateDelayNanoseconds = 0
            super.init(unsafeFromRawPointer: pointer)
        }

        init(snapshots: [AttachmentTransferSnapshotFfi], updateDelayNanoseconds: UInt64 = 0) {
            self.snapshots = snapshots
            self.updateDelayNanoseconds = updateDelayNanoseconds
            super.init(noPointer: NoPointer())
        }

        override func cancel() {
            lock.withLock { cancelled = true }
        }

        override func next() async throws -> AttachmentTransferSnapshotFfi? {
            if updateDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: updateDelayNanoseconds)
            }
            try Task.checkCancellation()
            return lock.withLock { () -> AttachmentTransferSnapshotFfi? in
                guard !cancelled, !snapshots.isEmpty else { return nil }
                return snapshots.removeFirst()
            }
        }
    }

    nonisolated final class FakeBlockListSubscription: BlockListSubscription, @unchecked Sendable {
        private var current: BlockListSnapshotFfi?
        private var updates: [BlockListSnapshotFfi]
        /// Ends the stream after `updates`, as MarmotKit does when it replaces the worker behind it.
        private let endsAfterUpdates: Bool

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            current = nil
            updates = []
            endsAfterUpdates = false
            super.init(unsafeFromRawPointer: pointer)
        }

        init(initial: BlockListSnapshotFfi, updates: [BlockListSnapshotFfi], endsAfterUpdates: Bool = false) {
            current = initial
            self.updates = updates
            self.endsAfterUpdates = endsAfterUpdates
            super.init(noPointer: NoPointer())
        }

        override func snapshot() -> BlockListSnapshotFfi? { current }

        override func next() async -> BlockListSnapshotFfi? {
            guard !updates.isEmpty else {
                return endsAfterUpdates ? nil : await awaitSubscriptionCancellation()
            }
            let replacement = updates.removeFirst()
            current = replacement
            return replacement
        }
    }

    nonisolated final class FakeOnboardingSubscription: OnboardingSubscription, @unchecked Sendable {
        private var current: OnboardingSnapshotFfi
        private var updates: [OnboardingSnapshotFfi]
        /// Snapshots `deliver` sends once `updates` has run out, the way MarmotKit reports a command's
        /// progress while it is still running.
        private let live = AsyncStream.makeStream(of: OnboardingSnapshotFfi.self)

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            current = OnboardingSnapshotFfi(
                accountIdHex: "",
                recoveryEpoch: nil,
                revision: 0,
                ready: false,
                steps: [],
                proposal: nil,
                singleDeviceNotice: nil,
                cancellationPending: false
            )
            updates = []
            super.init(unsafeFromRawPointer: pointer)
        }

        init(initial: OnboardingSnapshotFfi, updates: [OnboardingSnapshotFfi]) {
            current = initial
            self.updates = updates
            super.init(noPointer: NoPointer())
        }

        /// Sends `snapshot` to whoever is waiting on `next()`, now or on its next call.
        func deliver(_ snapshot: OnboardingSnapshotFfi) {
            live.continuation.yield(snapshot)
        }

        override func snapshot() -> OnboardingSnapshotFfi { current }

        override func next() async -> OnboardingSnapshotFfi? {
            let replacement: OnboardingSnapshotFfi
            if !updates.isEmpty {
                replacement = updates.removeFirst()
            } else {
                // Ends with nil once the observing task is cancelled, like `awaitSubscriptionCancellation`.
                var iterator = live.stream.makeAsyncIterator()
                guard let delivered = await iterator.next() else { return nil }
                replacement = delivered
            }
            current = replacement
            return replacement
        }
    }

    nonisolated final class FakeNotificationsSubscription: NotificationsSubscription, @unchecked Sendable {
        private let endsImmediately: Bool

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            self.endsImmediately = true
            super.init(unsafeFromRawPointer: pointer)
        }

        init(endsImmediately: Bool = false) {
            self.endsImmediately = endsImmediately
            super.init(noPointer: NoPointer())
        }

        override func next() async -> NotificationUpdateFfi? {
            if endsImmediately { return nil }
            return await awaitSubscriptionCancellation()
        }

        override func nextEvent() async -> NotificationSubscriptionEventFfi? {
            if endsImmediately { return nil }
            return await awaitSubscriptionCancellation()
        }
    }

    /// Replays a scripted web-of-trust search. Unlike the runtime subscriptions there is no
    /// `snapshot()` — a search has no initial state, only results as each radius resolves.
    ///
    /// Once the script is exhausted this suspends until cancelled rather than returning `nil`, so a
    /// test can distinguish "the search ended" from "the host stopped asking". `recordNextUpdate`
    /// counts every call, which is how the release-without-draining contract becomes assertable.
    nonisolated final class FakeUserSearchSubscription: UserSearchSubscription, @unchecked Sendable {
        private var updates: [UserSearchUpdateFfi]
        private var nextUpdateIndex = 0
        private let updateDelayNanoseconds: UInt64
        private let updateGates: [Int: AsyncFfiGate]
        private let recordNextUpdate: () -> Void
        private let onDeinit: (@Sendable () -> Void)?

        required init(unsafeFromRawPointer pointer: UnsafeMutableRawPointer) {
            self.updates = []
            self.updateDelayNanoseconds = 0
            self.updateGates = [:]
            self.recordNextUpdate = {}
            self.onDeinit = nil
            super.init(unsafeFromRawPointer: pointer)
        }

        init(
            updates: [UserSearchUpdateFfi],
            updateDelayNanoseconds: UInt64 = 0,
            updateGates: [Int: AsyncFfiGate] = [:],
            recordNextUpdate: @escaping () -> Void = {},
            onDeinit: (@Sendable () -> Void)? = nil
        ) {
            self.updates = updates
            self.updateDelayNanoseconds = updateDelayNanoseconds
            self.updateGates = updateGates
            self.recordNextUpdate = recordNextUpdate
            self.onDeinit = onDeinit
            super.init(noPointer: NoPointer())
        }

        deinit {
            onDeinit?()
        }

        override func nextUpdate() async -> UserSearchUpdateFfi? {
            let callIndex = nextUpdateIndex
            nextUpdateIndex += 1
            recordNextUpdate()
            guard !updates.isEmpty else {
                return await awaitSubscriptionCancellation()
            }
            if let gate = updateGates[callIndex] {
                await gate.passIfArmed()
            }
            if updateDelayNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: updateDelayNanoseconds)
                } catch {
                    return nil
                }
            }
            return updates.removeFirst()
        }
    }
#endif
