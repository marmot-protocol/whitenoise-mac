import MarmotKit

/// MarmotKit's events, for one `for await` loop. It ends when the task running it is cancelled or
/// the runtime closes.
///
/// It is subscribed from the moment `MarmotRuntime.events()` returns: make it before a first read,
/// and a change between the two still arrives.
nonisolated struct RuntimeEvents: AsyncSequence, Sendable {
    fileprivate let runtime: any MarmotRuntime
    fileprivate let subscription: EventsSubscription

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(events: self)
    }

    nonisolated struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate let events: RuntimeEvents

        func next() async -> MarmotEventFfi? {
            guard !Task.isCancelled else { return nil }
            return try? await events.runtime.nextEvent(subscription: events.subscription)
        }
    }
}

nonisolated extension MarmotRuntime {
    func events() -> RuntimeEvents {
        RuntimeEvents(runtime: self, subscription: subscribeEvents())
    }
}
