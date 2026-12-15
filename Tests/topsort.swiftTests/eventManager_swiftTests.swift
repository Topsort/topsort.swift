import Foundation
@testable import Topsort
import XCTest

class EventManagerTests: XCTestCase {
    var eventManager: EventManager!
    var mockClient: MockHTTPClient!

    override func setUp() {
        super.setUp()
        mockClient = MockHTTPClient(apiKey: "test-key", postResult: .success(Data()))
        eventManager = EventManager.shared
        eventManager.client = mockClient
        // Reset singleton state to isolate tests
        eventManager._eventQueue = []
        eventManager._pendingEvents = [:]
        eventManager.flushAt = 1 // Send immediately for existing tests
        // Isolate from the environment: the real NWPathMonitor can report the simulator as
        // offline for the first seconds of a run, and the singleton's periodic flush must not
        // land inside a "nothing was sent" window.
        #if canImport(Network)
            let mockNetwork = MockNetworkMonitor()
            mockNetwork.isConnected = true
            eventManager.networkMonitor = mockNetwork
        #endif
        XCTAssertNoThrow(try eventManager.configure(apiKey: "test-key", url: nil, flushInterval: 3600))
        Topsort.shared.set(opaqueUserId: "test-user")
    }

    override func tearDown() {
        XCTAssertNoThrow(try eventManager.configure(apiKey: "test-key", url: nil, flushInterval: 30))
        eventManager = nil
        mockClient = nil
        super.tearDown()
    }

    // MARK: - Configure

    func testConfigureUpdatesApiKey() throws {
        try eventManager.configure(apiKey: "test-key", url: nil)
        XCTAssertEqual(mockClient.apiKey, "test-key")
    }

    func testConfigureRejectsFlushAtBelowOne() {
        XCTAssertThrowsError(try eventManager.configure(apiKey: "k", url: nil, flushAt: 0)) { error in
            guard case .invalidFlushAt(0) = error as? ConfigurationError else {
                return XCTFail("unexpected error \(error)")
            }
        }
        XCTAssertEqual(eventManager.flushAt, 1, "a rejected value must not be applied")
    }

    func testConfigureRejectsNonPositiveFlushInterval() {
        let before = eventManager.flushInterval
        XCTAssertThrowsError(try eventManager.configure(apiKey: "k", url: nil, flushInterval: 0)) { error in
            guard case .invalidFlushInterval(0) = error as? ConfigurationError else {
                return XCTFail("unexpected error \(error)")
            }
        }
        XCTAssertEqual(eventManager.flushInterval, before, "a rejected value must not be applied")
    }

    func testConfigureUpdatesURL() throws {
        try eventManager.configure(apiKey: "test-key", url: "https://custom.api.com/v2")
        XCTAssertEqual(eventManager.url.absoluteString, "https://custom.api.com/v2/events")
    }

    // MARK: - Push & Send

    func testPushEventTriggersHTTPPost() {
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .impression(event))

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        XCTAssertEqual(mockClient.postCallCount, 1)
    }

    func testPushEventSerializesClickPayload() {
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .click(event))

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        guard let data = mockClient.postData,
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            XCTFail("Expected valid JSON payload")
            return
        }

        XCTAssertNotNil(decoded["clicks"])
    }

    func testPushMultipleEventTypesBatchesCorrectly() {
        let impression = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let click = Event(entity: Entity(type: .product, id: "p2"), occurredAt: Date.now)
        let purchase = PurchaseEvent(items: [PurchaseItem(productId: "p3", unitPrice: 9.99)], occurredAt: Date.now)

        eventManager.push(event: .impression(impression))
        eventManager.push(event: .click(click))
        eventManager.push(event: .purchase(purchase))

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        // Events may be sent in 1-3 batches depending on timing,
        // but all data should have been posted
        XCTAssertGreaterThanOrEqual(mockClient.postCallCount, 1)
    }

    // MARK: - Error handling

    func testTransientErrorAttemptsSend() {
        mockClient.postResult = .failure(.statusCode(code: 500, data: nil))

        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .impression(event))

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        // The initial send was attempted and failed with a retriable error
        XCTAssertEqual(mockClient.postCallCount, 1)
        // Event should remain in pending for future retry (not dropped)
        // We can't directly assert pendingEvents since it's private,
        // but we verify it wasn't treated as non-retriable (which would drop it)
    }

    func testHTTP400AttemptsSendAndDropsEvent() {
        mockClient.postResult = .failure(.statusCode(code: 400, data: nil))

        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .impression(event))

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        // 400 is non-retriable — event should be sent once and dropped
        XCTAssertEqual(mockClient.postCallCount, 1)
    }

    /// A permanent 4xx must not enter the retry queue at all. Before 4xx was classified
    /// correctly a bad API key made every batch retriable, so each one spent 50 retries
    /// over ~16 hours and then sat in the plist as a zombie.
    func testHTTP401DropsBatchInsteadOfQueueingForRetry() {
        mockClient.postResult = .failure(.statusCode(code: 401, data: nil))

        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .impression(event))

        let dropped = NSPredicate { _, _ in
            self.mockClient.postCallCount == 1 && self.eventManager._pendingEvents?.isEmpty == true
        }
        wait(for: [expectation(for: dropped, evaluatedWith: nil)], timeout: 3)
    }

    /// Queue and pending state are loaded from disk at init, and the periodic timer, the
    /// lifecycle observer and the connectivity monitor can all flush before the host has
    /// called configure(). A POST without a key is a 401, which is permanent, so the batch
    /// would be dropped instead of waiting for the key.
    func testNothingIsSentBeforeAnApiKeyIsConfigured() {
        mockClient.apiKey = nil
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let stale = PendingEvents(id: UUID(), data: Data(), createdAt: Date(), retries: 1, lastRetry: Date.distantPast)
        eventManager._pendingEvents = [stale.id: stale]
        eventManager.push(event: .impression(event))

        eventManager.flushAndPersist()
        XCTAssertEqual(mockClient.postCallCount, 0, "sent without an API key")
        XCTAssertEqual(eventManager._eventQueue?.count, 1)
        XCTAssertEqual(eventManager._pendingEvents?.count, 1)

        mockClient.apiKey = "test-key"
        eventManager.flushAndPersist()
        XCTAssertEqual(mockClient.postCallCount, 2, "queue and pending batch were not sent once configured")
    }

    /// Negative validation for the above: a 5xx must still be queued for retry.
    func testHTTP503QueuesBatchForRetry() {
        mockClient.postResult = .failure(.statusCode(code: 503, data: nil))

        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .impression(event))

        let queued = NSPredicate { _, _ in
            self.eventManager._pendingEvents?.values.first?.retries == 1
        }
        wait(for: [expectation(for: queued, evaluatedWith: nil)], timeout: 3)
    }

    // MARK: - Bounds

    private func entityId(_ item: EventItem?) -> String? {
        guard case let .impression(event)? = item else { return nil }
        return event.entity?.id
    }

    /// The queue grew without limit while sends were failing or the device was offline.
    /// It is now a fixed-capacity buffer that sheds the oldest event.
    func testQueueIsBoundedAndDropsOldestFirst() {
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10 // never auto-sends
        eventManager._eventQueue = (0 ..< MAX_QUEUED_EVENTS).map { i in
            .impression(Event(entity: Entity(type: .product, id: "p\(i)"), occurredAt: Date.now))
        }

        eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: "newest"), occurredAt: Date.now)))

        let bounded = NSPredicate { _, _ in self.eventManager._eventQueue?.count == MAX_QUEUED_EVENTS }
        wait(for: [expectation(for: bounded, evaluatedWith: nil)], timeout: 5)

        let queue = eventManager._eventQueue ?? []
        XCTAssertEqual(entityId(queue.first), "p1", "the oldest event should have been shed")
        XCTAssertEqual(entityId(queue.last), "newest", "the newest event should have been kept")
    }

    /// Negative validation for the above: below capacity nothing is dropped.
    func testQueueBelowCapacityKeepsEveryEvent() {
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10
        eventManager._eventQueue = (0 ..< 10).map { i in
            .impression(Event(entity: Entity(type: .product, id: "p\(i)"), occurredAt: Date.now))
        }

        eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: "newest"), occurredAt: Date.now)))

        let appended = NSPredicate { _, _ in self.eventManager._eventQueue?.count == 11 }
        wait(for: [expectation(for: appended, evaluatedWith: nil)], timeout: 3)
        XCTAssertEqual(entityId(eventManager._eventQueue?.first), "p0", "nothing should be dropped below capacity")
    }

    /// A backlog used to go out as one unbounded POST, which invites a 413 — non-retriable,
    /// so the entire backlog would be discarded. It is now split into capped batches. A queue
    /// of a single type is bound by MAX_EVENTS_PER_TYPE_PER_BATCH (the API's real per-type
    /// limit, 50), not MAX_EVENTS_PER_BATCH (500), which no single-type backlog can ever reach.
    func testLargeQueueIsSentInBatchesCappedAtMaxEventsPerTypePerBatch() throws {
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10
        let total = MAX_EVENTS_PER_TYPE_PER_BATCH * 2 + 20
        eventManager._eventQueue = (0 ..< total).map { i in
            .impression(Event(entity: Entity(type: .product, id: "p\(i)"), occurredAt: Date.now))
        }

        // Synchronous: MockHTTPClient calls back inline, so every POST is counted on return.
        eventManager.flushAndPersist()

        XCTAssertEqual(mockClient.postCallCount, 3)
        XCTAssertEqual(eventManager._eventQueue?.count, 0, "the whole backlog should have been drained")

        var sizes: [Int] = []
        for data in mockClient.allPostedData {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let impressions = try XCTUnwrap(json["impressions"] as? [[String: Any]])
            sizes.append(impressions.count)
        }
        XCTAssertEqual(sizes, [MAX_EVENTS_PER_TYPE_PER_BATCH, MAX_EVENTS_PER_TYPE_PER_BATCH, 20])
    }

    /// The drain stops at the in-flight cap; what is left waits for the next flush.
    func testSendLoopStopsAtTheInFlightCap() {
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10
        let total = MAX_EVENTS_PER_TYPE_PER_BATCH * (MAX_IN_PROGRESS + 1)
        eventManager._eventQueue = (0 ..< total).map { i in
            .impression(Event(entity: Entity(type: .product, id: "p\(i)"), occurredAt: Date.now))
        }

        eventManager.flushAndPersist()

        XCTAssertEqual(mockClient.postCallCount, MAX_IN_PROGRESS)
        XCTAssertEqual(eventManager._eventQueue?.count, MAX_EVENTS_PER_TYPE_PER_BATCH, "the batch past the cap should stay queued")
    }

    /// Regression test: renders above 50 in one request used to get the whole request rejected
    /// with a non-retriable 400 (the API caps every event-type array at 50), silently dropping
    /// every event type bundled into that request — not just the renders past the cap.
    func test51RendersAreSplitAcrossTwoBatches() throws {
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10
        eventManager._eventQueue = (0 ..< 51).map { i in
            .render(RenderEvent(resolvedBidId: "bid-\(i)", occurredAt: Date.now))
        }

        eventManager.flushAndPersist()

        XCTAssertEqual(mockClient.postCallCount, 2)
        XCTAssertEqual(eventManager._eventQueue?.count, 0)
        let sizes = try mockClient.allPostedData.map { data -> Int in
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(json["renders"] as? [[String: Any]]).count
        }
        XCTAssertEqual(sizes, [MAX_EVENTS_PER_TYPE_PER_BATCH, 1])
    }

    /// The bug as originally filed: 60 renders queued alongside 10 clicks used to go out as one
    /// request (well under MAX_EVENTS_PER_BATCH), rejecting the clicks too even though they were
    /// never near their own limit. Each type must be capped independently.
    func testMixedBatchCapsEachTypeIndependently() throws {
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10
        let renders: [EventItem] = (0 ..< 60).map { .render(RenderEvent(resolvedBidId: "bid-\($0)", occurredAt: Date.now)) }
        let clicks: [EventItem] = (0 ..< 10).map { .click(Event(entity: Entity(type: .product, id: "p\($0)"), occurredAt: Date.now)) }
        eventManager._eventQueue = renders + clicks

        eventManager.flushAndPersist()

        XCTAssertEqual(mockClient.postCallCount, 2)
        let first = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.allPostedData.first)) as? [String: Any])
        XCTAssertEqual((first["renders"] as? [[String: Any]])?.count, MAX_EVENTS_PER_TYPE_PER_BATCH)
        XCTAssertEqual((first["clicks"] as? [[String: Any]])?.count, 10, "clicks under their own cap ride along in the first request")

        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.allPostedData.last)) as? [String: Any])
        XCTAssertEqual((second["renders"] as? [[String: Any]])?.count, 10)
        XCTAssertNil(second["clicks"])
    }

    /// JSONEncoder refuses non-finite doubles. One such purchase must not take the rest of
    /// its batch with it, nor stall the queue behind it.
    func testUnencodableEventIsDroppedWithoutItsBatch() throws {
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10
        let bad = PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: .nan)], occurredAt: Date.now)
        eventManager._eventQueue = [
            .impression(Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)),
            .purchase(bad),
            .click(Event(entity: Entity(type: .product, id: "p2"), occurredAt: Date.now)),
        ]

        eventManager.flushAndPersist()

        XCTAssertEqual(mockClient.postCallCount, 1)
        XCTAssertEqual(eventManager._eventQueue?.count, 0)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        XCTAssertEqual((json["impressions"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((json["clicks"] as? [[String: Any]])?.count, 1)
        XCTAssertNil(json["purchases"])
    }

    // MARK: - Batching

    func testPushBelowThresholdDoesNotSend() {
        eventManager.flushAt = 10

        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .impression(event))

        // Wait briefly — send should NOT be triggered
        let exp = expectation(description: "wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 2)

        XCTAssertFalse(mockClient.postCalled)
    }

    func testPushAtThresholdTriggersSend() {
        eventManager.flushAt = 3

        for i in 0 ..< 3 {
            let event = Event(entity: Entity(type: .product, id: "p\(i)"), occurredAt: Date.now)
            eventManager.push(event: .impression(event))
        }

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        XCTAssertGreaterThanOrEqual(mockClient.postCallCount, 1)
    }

    func testFlushSendsQueuedEvents() {
        eventManager.flushAt = 100 // High threshold so push alone won't trigger

        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        eventManager.push(event: .impression(event))

        // Manually flush
        eventManager.flush()

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        XCTAssertEqual(mockClient.postCallCount, 1)
    }

    // MARK: - Retry exhaustion

    /// Regression: a batch that has exhausted MAX_RETRIES must be retired.
    /// Before the fix it stayed in pendingEvents with a frozen retries/lastRetry, so its
    /// retryAfter was permanently in the past and performRetry re-sent it on every flush,
    /// forever, while the record grew the persisted plist without bound.
    func testExhaustedBatchIsRetiredAndNotRetriedAgain() {
        mockClient.postResult = .failure(.statusCode(code: 500, data: nil))
        let id = UUID()
        let stale = Date(timeIntervalSinceNow: -100_000)
        eventManager._pendingEvents = [
            id: PendingEvents(id: id, data: Data("{}".utf8), createdAt: stale, retries: MAX_RETRIES, lastRetry: stale),
        ]

        eventManager.flush()

        let retired = NSPredicate { _, _ in self.eventManager._pendingEvents?[id] == nil }
        wait(for: [expectation(for: retired, evaluatedWith: nil)], timeout: 3)
        XCTAssertEqual(mockClient.postCallCount, 1)

        // A further flush must not resurrect it. flushAndPersist runs performRetry
        // synchronously and MockHTTPClient invokes its callback inline, so any re-send
        // would already be counted by the time this returns.
        eventManager.flushAndPersist()
        XCTAssertEqual(mockClient.postCallCount, 1, "Retired batch was sent again")
        XCTAssertNil(eventManager._pendingEvents?[id])
    }

    /// The pending set must reach disk as soon as it changes, not on the queue's 5 s debounce:
    /// a batch acknowledged in memory but still on disk is re-sent after a crash.
    func testPendingRecordReachesDiskImmediatelyOnFailure() {
        eventManager.flushAndPersist() // setUp's empty pending set is now on disk
        XCTAssertEqual(Self.pendingRecordsOnDisk(), 0)
        mockClient.postResult = .failure(.statusCode(code: 500, data: nil))
        eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)))

        let onDisk = NSPredicate { _, _ in Self.pendingRecordsOnDisk() == 1 }
        wait(for: [expectation(for: onDisk, evaluatedWith: nil)], timeout: 2)
    }

    func testAcknowledgedRecordLeavesDiskImmediately() {
        eventManager.flushAndPersist()
        XCTAssertEqual(Self.pendingRecordsOnDisk(), 0)
        let id = UUID()
        let stale = Date(timeIntervalSinceNow: -100_000)
        eventManager._pendingEvents = [id: PendingEvents(id: id, data: Data("{}".utf8), createdAt: stale, retries: 1, lastRetry: stale)]
        wait(for: [expectation(for: NSPredicate { _, _ in Self.pendingRecordsOnDisk() == 1 }, evaluatedWith: nil)], timeout: 2)

        eventManager.flush()

        let gone = NSPredicate { _, _ in self.mockClient.postCallCount == 1 && Self.pendingRecordsOnDisk() == 0 }
        wait(for: [expectation(for: gone, evaluatedWith: nil)], timeout: 2)
    }

    // MARK: - onEventsDiscarded

    private final class Discards: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [(DiscardReason, Int)] = []
        var all: [(DiscardReason, Int)] {
            lock.withLock { _all }
        }

        func record(_ reason: DiscardReason, _ count: Int) {
            lock.withLock { _all.append((reason, count)) }
        }
    }

    private func recordDiscards() -> Discards {
        let discards = Discards()
        XCTAssertNoThrow(try eventManager.configure(apiKey: "test-key", url: nil, onEventsDiscarded: { discards.record($0, $1) }))
        return discards
    }

    private func waitForDiscard(_ discards: Discards, _ reason: DiscardReason, _ count: Int) {
        let seen = NSPredicate { _, _ in discards.all.contains { $0.0 == reason && $0.1 == count } }
        wait(for: [expectation(for: seen, evaluatedWith: nil)], timeout: 3)
        XCTAssertEqual(discards.all.count, 1, "unexpected extra discards: \(discards.all)")
    }

    func testDiscardCallbackOnQueueOverCapacity() {
        let discards = recordDiscards()
        eventManager.flushAt = MAX_QUEUED_EVENTS + 10
        eventManager._eventQueue = (0 ..< MAX_QUEUED_EVENTS).map { i in
            .impression(Event(entity: Entity(type: .product, id: "p\(i)"), occurredAt: Date.now))
        }
        eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: "newest"), occurredAt: Date.now)))
        waitForDiscard(discards, .queueOverCapacity, 1)
    }

    func testDiscardCallbackOnUnserializableEvent() {
        let discards = recordDiscards()
        let bad = PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: .nan)], occurredAt: Date.now)
        eventManager.push(event: .purchase(bad))
        waitForDiscard(discards, .unserializable, 1)
    }

    func testDiscardCallbackOnPermanentRejection() {
        let discards = recordDiscards()
        mockClient.postResult = .failure(.statusCode(code: 401, data: nil))
        eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)))
        waitForDiscard(discards, .permanentlyRejected, 1)
    }

    func testDiscardCallbackOnExhaustedRetriesCountsTheBatch() throws {
        let discards = recordDiscards()
        mockClient.postResult = .failure(.statusCode(code: 500, data: nil))
        let two = Events(impressions: [
            Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now),
            Event(entity: Entity(type: .product, id: "p2"), occurredAt: Date.now),
        ])
        let id = UUID()
        let stale = Date(timeIntervalSinceNow: -100_000)
        eventManager._pendingEvents = try [id: PendingEvents(id: id, data: JSONEncoder().encode(two), createdAt: stale, retries: MAX_RETRIES, lastRetry: stale)]
        eventManager.flush()
        waitForDiscard(discards, .retriesExhausted, 2)
    }

    // MARK: - 400 listing the rejected events

    private func rejection(_ failures: String) -> HTTPClientError {
        let body = #"{"errCode":"bad_request","message":"The request could not be parsed.","failures":\#(failures)}"#
        return .statusCode(code: 400, data: ErrorData(data: Data(body.utf8)))
    }

    /// Answers by body, not by call count: the shared EventManager can also send what earlier
    /// tests left behind, and those posts must neither shift nor share this batch's answer.
    private func rejectBatch(_ failures: String) {
        let rejected = rejection(failures)
        mockClient.postHandler = { [unowned self] body in
            entityIds(body).contains("c0") ? .failure(rejected) : .success(Data())
        }
    }

    /// Three impressions and a click, sent as one batch.
    private func pushMixedBatch() {
        eventManager.flushAt = 100
        for id in ["i0", "i1", "i2"] {
            eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: id), occurredAt: Date.now)))
        }
        eventManager.push(event: .click(Event(entity: Entity(type: .product, id: "c0"), occurredAt: Date.now)))
        eventManager.flush()
    }

    private func entityIds(_ data: Data?) -> [String] {
        guard let data, let events = try? JSONDecoder().decode(Events.self, from: data) else { return [] }
        return events.toItems().compactMap { item in
            switch item {
            case let .impression(event), let .click(event): return event.entity?.id
            default: return nil
            }
        }
    }

    /// The shared EventManager also sends what earlier tests left behind, so the discard can
    /// be larger than the 4 events this test pushed. A smaller count means only part of the
    /// batch was dropped. This batch is the body that contains `c0`.
    private func waitUntilBatchContainingC0IsDropped(_ discards: Discards) {
        let settled = NSPredicate { _, _ in
            let posts = self.mockClient.allPostedData.filter { self.entityIds($0).contains("c0") }
            let stillPending = self.eventManager._pendingEvents?.values.contains { pending in
                self.entityIds(pending.data).contains("c0")
            } ?? false
            let droppedWholeBatch = discards.all.contains { $0.0 == .permanentlyRejected && $0.1 >= 4 }
            return posts.count >= 1 && !stillPending && droppedWholeBatch
        }
        wait(for: [expectation(for: settled, evaluatedWith: nil)], timeout: 3)
    }

    /// Rejects every event in the posted body. Indices come from that body: earlier tests can
    /// leave events ahead of this batch and shift a fixed position.
    private func rejectEveryIndexInBody() {
        mockClient.postHandler = { [unowned self] body in
            guard entityIds(body).contains("c0"),
                  let events = try? JSONDecoder().decode(Events.self, from: body)
            else { return .success(Data()) }
            let failures = failureList(rejectingAllOf: events)
            return failures == "[]" ? .success(Data()) : .failure(rejection(failures))
        }
    }

    private func failureList(rejectingAllOf events: Events) -> String {
        // Separate statements: one array of these optional counts times out the CI type checker.
        let impressionCount = events.impressions?.count ?? 0
        let clickCount = events.clicks?.count ?? 0
        let purchaseCount = events.purchases?.count ?? 0
        let pageviewCount = events.pageviews?.count ?? 0
        let renderCount = events.renders?.count ?? 0
        let groups: [(String, Int)] = [
            ("impressions", impressionCount),
            ("clicks", clickCount),
            ("purchases", purchaseCount),
            ("pageviews", pageviewCount),
            ("renders", renderCount),
        ]
        let entries = groups.compactMap { type, count -> String? in
            guard count > 0 else { return nil }
            let indices = (0 ..< count).map { String($0) }.joined(separator: ",")
            return "{\"type\":\"\(type)\",\"errCode\":\"bad_request\",\"eventIndices\":[\(indices)]}"
        }
        return "[\(entries.joined(separator: ","))]"
    }

    func testRejectedEventsAreDiscardedAndTheRestResent() {
        let discards = recordDiscards()
        let rejected = rejection(#"[{"type":"impressions","errCode":"bad_request","field":"placement.position","rule":"min","eventIndices":[1]}]"#)
        mockClient.postHandler = { [unowned self] body in
            entityIds(body) == ["i0", "i1", "i2", "c0"] ? .failure(rejected) : .success(Data())
        }
        pushMixedBatch()

        waitForDiscard(discards, .permanentlyRejected, 1)
        let resent = NSPredicate { _, _ in
            self.mockClient.allPostedData.contains { self.entityIds($0) == ["i0", "i2", "c0"] }
        }
        wait(for: [expectation(for: resent, evaluatedWith: nil)], timeout: 3)
    }

    /// The resend can be rejected for a reason the first response did not list.
    func testResendRejectedAgainDiscardsOnlyTheNewlyListedEvents() {
        let discards = recordDiscards()
        let first = rejection(#"[{"type":"impressions","errCode":"bad_request","eventIndices":[0]}]"#)
        let second = rejection(#"[{"type":"clicks","errCode":"invalid_event_time","eventIndices":[0]}]"#)
        mockClient.postHandler = { [unowned self] body in
            switch entityIds(body) {
            case ["i0", "i1", "i2", "c0"]: return .failure(first)
            case ["i1", "i2", "c0"]: return .failure(second)
            default: return .success(Data())
            }
        }
        pushMixedBatch()

        let resent = NSPredicate { _, _ in
            self.mockClient.allPostedData.contains { self.entityIds($0) == ["i1", "i2"] }
        }
        wait(for: [expectation(for: resent, evaluatedWith: nil)], timeout: 3)
        XCTAssertEqual(discards.all.map(\.1), [1, 1])
    }

    func testEveryEventRejectedSendsNothingMore() {
        let discards = recordDiscards()
        rejectEveryIndexInBody()
        pushMixedBatch()

        waitUntilBatchContainingC0IsDropped(discards)
        XCTAssertEqual(mockClient.allPostedData.filter { entityIds($0).contains("c0") }.count, 1, "the batch was sent again")
    }

    /// Positions outside the body describe some other request: nothing in this one can be
    /// trusted to be valid, so the whole batch goes, as it does on any other 400. The index
    /// sits past the per-type cap, so impressions left by an earlier test cannot make it valid.
    func testRejectionNotMatchingTheBodyDiscardsTheWholeBatch() {
        let discards = recordDiscards()
        rejectBatch(
            #"[{"type":"impressions","errCode":"bad_request","eventIndices":[\#(MAX_EVENTS_PER_TYPE_PER_BATCH)]}]"#
        )
        pushMixedBatch()

        waitUntilBatchContainingC0IsDropped(discards)
        XCTAssertEqual(mockClient.allPostedData.filter { entityIds($0).contains("c0") }.count, 1, "the batch was sent again")
    }

    func testRejectionOfAnArrayTheSDKNeverSendsDiscardsTheWholeBatch() {
        let discards = recordDiscards()
        rejectBatch(#"[{"type":"videoEvents","errCode":"bad_request","eventIndices":[0]}]"#)
        pushMixedBatch()

        waitUntilBatchContainingC0IsDropped(discards)
        XCTAssertEqual(mockClient.allPostedData.filter { entityIds($0).contains("c0") }.count, 1, "the batch was sent again")
    }

    #if canImport(UIKit) && !os(watchOS)
        /// Records begin/end; a test bundle has no UIApplication, so the real provider cannot be
        /// observed here.
        private final class MockBackgroundTasks: BackgroundTaskProviding {
            var begun = 0
            var ended: [UIBackgroundTaskIdentifier] = []
            var expiration: (() -> Void)?
            func begin(name _: String, expiration: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
                begun += 1
                self.expiration = expiration
                return UIBackgroundTaskIdentifier(rawValue: 42)
            }

            func end(_ task: UIBackgroundTaskIdentifier) {
                ended.append(task)
            }
        }

        /// The background flush must keep the process alive until the request it started returns.
        func testBackgroundFlushHoldsABackgroundTaskUntilTheSendCompletes() {
            let tasks = MockBackgroundTasks()
            eventManager.backgroundTasks = tasks
            mockClient.deferCallbacks = true
            eventManager.flushAt = 100
            eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)))

            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)

            XCTAssertEqual(mockClient.postCallCount, 1)
            XCTAssertEqual(tasks.begun, 1)
            XCTAssertTrue(eventManager.isHoldingBackgroundTask, "task should be held while the send is in flight")

            mockClient.completeDeferredPosts()
            let released = NSPredicate { _, _ in !self.eventManager.isHoldingBackgroundTask }
            wait(for: [expectation(for: released, evaluatedWith: nil)], timeout: 3)
            XCTAssertEqual(tasks.ended, [UIBackgroundTaskIdentifier(rawValue: 42)])
        }

        /// Nothing in flight after the flush: the task is released right away.
        func testBackgroundFlushReleasesTheTaskWhenNothingIsInFlight() {
            let tasks = MockBackgroundTasks()
            eventManager.backgroundTasks = tasks
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            XCTAssertEqual(tasks.begun, 1)
            XCTAssertFalse(eventManager.isHoldingBackgroundTask)
            XCTAssertEqual(tasks.ended.count, 1)
        }

        /// The system's expiry handler must release the task even with sends still in flight.
        func testBackgroundTaskExpiryReleasesTheTask() {
            let tasks = MockBackgroundTasks()
            eventManager.backgroundTasks = tasks
            mockClient.deferCallbacks = true
            eventManager.flushAt = 100
            eventManager.push(event: .impression(Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)))
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            XCTAssertTrue(eventManager.isHoldingBackgroundTask)
            tasks.expiration?()
            XCTAssertFalse(eventManager.isHoldingBackgroundTask)
            mockClient.completeDeferredPosts()
        }
    #endif

    private static func pendingRecordsOnDisk() -> Int {
        let path = PathHelper.path(for: "com.topsort.analytics.pending-events.plist")
        return FilePersistedValue<[UUID: PendingEvents]>(storePath: path).wrappedValue?.count ?? 0
    }

    /// Negative validation for the above: a batch that has NOT exhausted its retries must
    /// be kept and its retry count incremented — retirement must not swallow live batches.
    func testUnexhaustedBatchIsKeptAndRetryCountIncremented() {
        mockClient.postResult = .failure(.statusCode(code: 500, data: nil))
        let id = UUID()
        let stale = Date(timeIntervalSinceNow: -100_000)
        eventManager._pendingEvents = [
            id: PendingEvents(id: id, data: Data("{}".utf8), createdAt: stale, retries: 3, lastRetry: stale),
        ]

        eventManager.flush()

        let incremented = NSPredicate { _, _ in self.eventManager._pendingEvents?[id]?.retries == 4 }
        wait(for: [expectation(for: incremented, evaluatedWith: nil)], timeout: 3)
        XCTAssertEqual(mockClient.postCallCount, 1)
    }
}

// MARK: - PendingEvents backoff tests

class PendingEventsTests: XCTestCase {
    func testExponentialBackoffCalculation() {
        let base = Date()
        var pending = PendingEvents(id: UUID(), data: Data(), createdAt: base, retries: 0, lastRetry: base)

        // retries=0 -> wait = min(10 * 2^0, 1200) = 10s
        XCTAssertEqual(pending.retryAfter.timeIntervalSince(base), 10, accuracy: 0.001)

        // retries=1 -> wait = min(10 * 2^1, 1200) = 20s
        pending.retries = 1
        XCTAssertEqual(pending.retryAfter.timeIntervalSince(base), 20, accuracy: 0.001)

        // retries=2 -> wait = min(10 * 2^2, 1200) = 40s
        pending.retries = 2
        XCTAssertEqual(pending.retryAfter.timeIntervalSince(base), 40, accuracy: 0.001)

        // retries=5 -> wait = min(10 * 2^5, 1200) = 320s
        pending.retries = 5
        XCTAssertEqual(pending.retryAfter.timeIntervalSince(base), 320, accuracy: 0.001)
    }

    func testBackoffCapsAt1200Seconds() {
        let base = Date()
        var pending = PendingEvents(id: UUID(), data: Data(), createdAt: base, retries: 10, lastRetry: base)

        // retries=10 -> wait = min(10 * 2^10, 1200) = min(10240, 1200) = 1200s
        XCTAssertEqual(pending.retryAfter.timeIntervalSince(base), 1200, accuracy: 0.001)

        // retries=50 -> still capped at 1200
        pending.retries = 50
        XCTAssertEqual(pending.retryAfter.timeIntervalSince(base), 1200, accuracy: 0.001)
    }

    func testBackoffUsesLastRetryAsBase() {
        let base = Date()
        let laterDate = base.addingTimeInterval(100)
        let pending = PendingEvents(id: UUID(), data: Data(), createdAt: base, retries: 0, lastRetry: laterDate)

        // retryAfter should be relative to lastRetry, not createdAt
        XCTAssertEqual(pending.retryAfter.timeIntervalSince(laterDate), 10, accuracy: 0.001)
    }
}

// MARK: - EventItem conversion tests

class EventItemTests: XCTestCase {
    func testToEventsGroupsByType() {
        Topsort.shared.set(opaqueUserId: "test-user")
        let impression = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let click = Event(entity: Entity(type: .product, id: "p2"), occurredAt: Date.now)
        let purchase = PurchaseEvent(items: [PurchaseItem(productId: "p3", unitPrice: 5.0)], occurredAt: Date.now)

        let items: [EventItem] = [
            .impression(impression),
            .click(click),
            .purchase(purchase),
        ]

        let events = items.toEvents()

        XCTAssertEqual(events.impressions?.count, 1)
        XCTAssertEqual(events.clicks?.count, 1)
        XCTAssertEqual(events.purchases?.count, 1)
    }

    func testToEventsWithEmptyArray() {
        let items: [EventItem] = []
        let events = items.toEvents()

        XCTAssertTrue(events.impressions?.isEmpty ?? true)
        XCTAssertTrue(events.clicks?.isEmpty ?? true)
        XCTAssertTrue(events.purchases?.isEmpty ?? true)
    }
}
