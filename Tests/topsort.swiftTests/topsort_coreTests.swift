@testable import Topsort
import XCTest

class TopsortCoreTests: XCTestCase {
    var mockClient: MockHTTPClient!

    override func setUp() {
        super.setUp()
        mockClient = MockHTTPClient(apiKey: "test-key", postResult: .success(Data()))
        EventManager.shared.client = mockClient
        EventManager.shared._eventQueue = []
        EventManager.shared._pendingEvents = [:]
        EventManager.shared.flushAt = 1
        #if canImport(Network)
            let mockNetwork = MockNetworkMonitor()
            mockNetwork.isConnected = true
            EventManager.shared.networkMonitor = mockNetwork
        #endif
        try? Topsort.shared.configure(Configuration(apiKey: "test-key"))
    }

    func testConfigurationPassesDiscardCallbackThrough() {
        var config = Configuration(apiKey: "test-key")
        config.onEventsDiscarded = { _, _ in }
        XCTAssertNoThrow(try Topsort.shared.configure(config))
        XCTAssertNotNil(EventManager.shared.onEventsDiscarded)
    }

    override func tearDown() {
        Topsort.shared.set(opaqueUserId: nil)
        Topsort.shared.isConfigured = true
        AuctionManager.shared.timeoutInterval = 60
        mockClient = nil
        super.tearDown()
    }

    // MARK: - OpaqueUserId

    func testOpaqueUserIdAutoGeneratesUUID() {
        Topsort.shared.set(opaqueUserId: nil)
        let uid = Topsort.shared.opaqueUserId
        XCTAssertFalse(uid.isEmpty)
        XCTAssertNotNil(UUID(uuidString: uid))
    }

    func testOpaqueUserIdPersistsAcrossAccess() {
        Topsort.shared.set(opaqueUserId: "custom-id")
        XCTAssertEqual(Topsort.shared.opaqueUserId, "custom-id")
        XCTAssertEqual(Topsort.shared.opaqueUserId, "custom-id")
    }

    func testSetOpaqueUserIdWithNilGeneratesNew() {
        Topsort.shared.set(opaqueUserId: "old-id")
        Topsort.shared.set(opaqueUserId: nil)
        let uid = Topsort.shared.opaqueUserId
        XCTAssertNotEqual(uid, "old-id")
        XCTAssertNotNil(UUID(uuidString: uid))
    }

    // MARK: - isConfigured guard (tests real Topsort.shared)

    // MARK: - Identity

    private var opaqueUserIdFileExists: Bool {
        FileManager.default.fileExists(atPath: PathHelper.path(for: "com.topsort.analytics.opaque-user-id.plist"))
    }

    func testEphemeralIdentityMintsAPerProcessIdAndWritesNothing() throws {
        Topsort.shared.set(opaqueUserId: "stored-id")
        wait(for: [expectation(for: NSPredicate { _, _ in self.opaqueUserIdFileExists }, evaluatedWith: nil)], timeout: 2)

        var config = Configuration(apiKey: "test-key")
        config.identity = .ephemeral
        try Topsort.shared.configure(config)

        let id = Topsort.shared.opaqueUserId
        XCTAssertNotEqual(id, "stored-id", "the stored id must not carry over")
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(Topsort.shared.opaqueUserId, id, "stable within the process")
        wait(for: [expectation(for: NSPredicate { _, _ in !self.opaqueUserIdFileExists }, evaluatedWith: nil)], timeout: 2)

        Topsort.shared.set(opaqueUserId: "host-id")
        XCTAssertEqual(Topsort.shared.opaqueUserId, "host-id")
        XCTAssertFalse(opaqueUserIdFileExists, "a host id is honoured in memory only")
    }

    func testReconfiguringWhileEphemeralKeepsTheProcessId() throws {
        var config = Configuration(apiKey: "test-key")
        config.identity = .ephemeral
        try Topsort.shared.configure(config)
        let id = Topsort.shared.opaqueUserId
        try Topsort.shared.configure(config)
        XCTAssertEqual(Topsort.shared.opaqueUserId, id, "a token refresh must not split a session")
    }

    func testReturningToPersistedIdentityMintsAndStoresANewId() throws {
        var ephemeral = Configuration(apiKey: "test-key")
        ephemeral.identity = .ephemeral
        try Topsort.shared.configure(ephemeral)
        let ephemeralId = Topsort.shared.opaqueUserId

        try Topsort.shared.configure(Configuration(apiKey: "test-key"))
        let persisted = Topsort.shared.opaqueUserId
        XCTAssertNotEqual(persisted, ephemeralId)
        XCTAssertEqual(Topsort.shared.opaqueUserId, persisted)
        wait(for: [expectation(for: NSPredicate { _, _ in self.opaqueUserIdFileExists }, evaluatedWith: nil)], timeout: 2)
    }

    func testTrackDropsEventsWhenNotConfigured() {
        // Temporarily set Topsort.shared to unconfigured
        Topsort.shared.isConfigured = false

        Topsort.shared.set(opaqueUserId: "test-user")
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        Topsort.shared.track(impression: event)
        Topsort.shared.track(click: event)

        let purchase = PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: 5.0)], occurredAt: Date.now)
        Topsort.shared.track(purchase: purchase)

        // Wait briefly for any async dispatch
        let exp = expectation(description: "wait")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 2)

        // Events should have been dropped — mock client should NOT be called
        XCTAssertFalse(mockClient.postCalled, "Events should be dropped when not configured")
    }

    func testExecuteAuctionsThrowsWhenNotConfigured() async {
        Topsort.shared.isConfigured = false

        do {
            _ = try await Topsort.shared.executeAuctions(auctions: [Auction(type: "listings", slots: 1)])
            XCTFail("Should have thrown .notConfigured")
        } catch {
            if case .notConfigured = error {} else {
                XCTFail("Expected .notConfigured, got \(error)")
            }
        }
    }

    // MARK: - Auction identity

    private func runAuctions(_ auctions: [Auction]) async throws -> [String?] {
        let auctionClient = MockHTTPClient(
            apiKey: "test-key",
            postResult: .success(Data(#"{"results":[{"resultType":"listings","winners":[],"error":false}]}"#.utf8))
        )
        let previousClient = AuctionManager.shared.client
        AuctionManager.shared.client = auctionClient
        defer { AuctionManager.shared.client = previousClient }

        _ = try await Topsort.shared.executeAuctions(auctions: auctions)

        let body = try XCTUnwrap(auctionClient.postData)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let sent = try XCTUnwrap(json["auctions"] as? [[String: Any]])
        return sent.map { $0["opaqueUserId"] as? String }
    }

    func testExecuteAuctionsFillsMissingOpaqueUserIdWithEventIdentity() async throws {
        Topsort.shared.set(opaqueUserId: "shared-user")

        let sent = try await runAuctions([Auction(type: "listings", slots: 2)])

        let event = Event(resolvedBidId: "bid", occurredAt: Date.now)
        XCTAssertEqual(sent, [event.opaqueUserId])
        XCTAssertEqual(sent, ["shared-user"])
    }

    func testExecuteAuctionsKeepsExplicitOpaqueUserId() async throws {
        Topsort.shared.set(opaqueUserId: "shared-user")

        let sent = try await runAuctions([
            Auction(type: "listings", slots: 1, opaqueUserId: "explicit-user"),
            Auction(type: "listings", slots: 1),
        ])

        XCTAssertEqual(sent, ["explicit-user", "shared-user"])
    }

    func testExecuteAuctionsFollowsIdentityChange() async throws {
        Topsort.shared.set(opaqueUserId: "before-login")
        let before = try await runAuctions([Auction(type: "listings", slots: 1)])

        Topsort.shared.set(opaqueUserId: "after-login")
        let after = try await runAuctions([Auction(type: "listings", slots: 1)])

        XCTAssertEqual(before, ["before-login"])
        XCTAssertEqual(after, ["after-login"])
        XCTAssertEqual(Event(resolvedBidId: "bid", occurredAt: Date.now).opaqueUserId, "after-login")
    }

    func testExecuteAuctionsFillsEmptyOpaqueUserId() async throws {
        Topsort.shared.set(opaqueUserId: "shared-user")

        let sent = try await runAuctions([Auction(type: "listings", slots: 1, opaqueUserId: "")])

        XCTAssertEqual(sent, ["shared-user"])
    }

    // MARK: - Configure

    func testConfigureSetsIsConfigured() {
        XCTAssertTrue(Topsort.shared.isConfigured)
    }

    func testConfigureWithCustomTimeout() throws {
        var config = Configuration(apiKey: "key")
        config.auctionsTimeout = 15
        try Topsort.shared.configure(config)
        XCTAssertEqual(AuctionManager.shared.timeoutInterval, 15)
    }

    func testConfigureWithValidURL() {
        var config = Configuration(apiKey: "key")
        config.url = "https://custom.api.com"
        XCTAssertNoThrow(try Topsort.shared.configure(config))
    }

    // MARK: - Track events after configure (integration)

    func testTrackImpressionReachesEventManager() {
        Topsort.shared.set(opaqueUserId: "test-user")
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        Topsort.shared.track(impression: event)
        Topsort.shared.flush()

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        XCTAssertTrue(mockClient.postCalled)
    }

    func testTrackClickReachesEventManager() {
        Topsort.shared.set(opaqueUserId: "test-user")
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        Topsort.shared.track(click: event)
        Topsort.shared.flush()

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        XCTAssertTrue(mockClient.postCalled)
    }

    func testTrackPurchaseReachesEventManager() {
        Topsort.shared.set(opaqueUserId: "test-user")
        let purchase = PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: 9.99)], occurredAt: Date.now)
        Topsort.shared.track(purchase: purchase)
        Topsort.shared.flush()

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        XCTAssertTrue(mockClient.postCalled)
    }

    func testTrackInvalidPurchaseIsDiscardedAndOtherEventsStillSent() throws {
        let discards = DiscardRecorder()
        var config = Configuration(apiKey: "test-key")
        config.onEventsDiscarded = { discards.record($0, $1) }
        try Topsort.shared.configure(config)
        EventManager.shared.flushAt = 100
        Topsort.shared.set(opaqueUserId: "test-user")

        Topsort.shared.track(purchase: PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: 0)], occurredAt: Date.now))
        Topsort.shared.track(click: Event(entity: Entity(type: .product, id: "p2"), occurredAt: Date.now))
        Topsort.shared.flush()

        wait(for: [expectation(for: NSPredicate { _, _ in self.mockClient.postCalled }, evaluatedWith: nil)], timeout: 3)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        XCTAssertTrue((json["purchases"] as? [Any])?.isEmpty ?? true)
        XCTAssertEqual((json["clicks"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(discards.all.count, 1)
        XCTAssertEqual(discards.all.first?.0, .invalidEvent)
        XCTAssertEqual(discards.all.first?.1, 1)
    }

    func testTrackPurchaseLeavesOutFreeItemsAndSendsTheRest() throws {
        let discards = DiscardRecorder()
        var config = Configuration(apiKey: "test-key")
        config.onEventsDiscarded = { discards.record($0, $1) }
        try Topsort.shared.configure(config)
        EventManager.shared.flushAt = 100
        Topsort.shared.set(opaqueUserId: "test-user")

        Topsort.shared.track(purchase: PurchaseEvent(
            items: [PurchaseItem(productId: "paid", unitPrice: 10), PurchaseItem(productId: "gift", unitPrice: 0)],
            occurredAt: Date.now
        ))
        Topsort.shared.flush()

        wait(for: [expectation(for: NSPredicate { _, _ in self.mockClient.postCalled }, evaluatedWith: nil)], timeout: 3)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        let purchases = try XCTUnwrap(json["purchases"] as? [[String: Any]])
        XCTAssertEqual(purchases.count, 1)
        let items = try XCTUnwrap(purchases.first?["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["productId"] as? String }, ["paid"])
        XCTAssertTrue(discards.all.isEmpty)
    }

    func testTrackPurchaseLeavesOutInvalidItemsReportsThemAndSendsTheRest() throws {
        let discards = DiscardRecorder()
        var config = Configuration(apiKey: "test-key")
        config.onEventsDiscarded = { discards.record($0, $1) }
        try Topsort.shared.configure(config)
        EventManager.shared.flushAt = 100
        Topsort.shared.set(opaqueUserId: "test-user")

        Topsort.shared.track(purchase: PurchaseEvent(
            items: [
                PurchaseItem(productId: "paid", unitPrice: 10),
                PurchaseItem(productId: "neg", unitPrice: -1),
                PurchaseItem(productId: "", unitPrice: 5),
                PurchaseItem(productId: "gift", unitPrice: 0),
            ],
            occurredAt: Date.now
        ))
        Topsort.shared.flush()

        wait(for: [expectation(for: NSPredicate { _, _ in self.mockClient.postCalled }, evaluatedWith: nil)], timeout: 3)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        let purchases = try XCTUnwrap(json["purchases"] as? [[String: Any]])
        XCTAssertEqual(purchases.count, 1)
        let items = try XCTUnwrap(purchases.first?["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["productId"] as? String }, ["paid"])
        XCTAssertEqual(discards.all.count, 1)
        XCTAssertEqual(discards.all.first?.0, .invalidItem)
        XCTAssertEqual(discards.all.first?.1, 2)
    }

    func testTrackPurchaseWithOnlyInvalidItemsAndGiftsIsAnInvalidEvent() throws {
        let discards = DiscardRecorder()
        var config = Configuration(apiKey: "test-key")
        config.onEventsDiscarded = { discards.record($0, $1) }
        try Topsort.shared.configure(config)
        EventManager.shared.flushAt = 100
        Topsort.shared.set(opaqueUserId: "test-user")

        Topsort.shared.track(purchase: PurchaseEvent(
            items: [PurchaseItem(productId: "neg", unitPrice: -1), PurchaseItem(productId: "gift", unitPrice: 0)],
            occurredAt: Date.now
        ))
        Topsort.shared.track(click: Event(entity: Entity(type: .product, id: "p2"), occurredAt: Date.now))
        Topsort.shared.flush()

        wait(for: [expectation(for: NSPredicate { _, _ in self.mockClient.postCalled }, evaluatedWith: nil)], timeout: 3)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        XCTAssertTrue((json["purchases"] as? [Any])?.isEmpty ?? true)
        XCTAssertEqual(discards.all.map(\.0), [.invalidEvent])
        XCTAssertEqual(discards.all.first?.1, 1)
    }

    func testTrackPageviewReachesEventManager() throws {
        Topsort.shared.set(opaqueUserId: "test-user")
        Topsort.shared.track(pageview: PageViewEvent(page: Page(type: "category", pageId: "shoes"), occurredAt: Date.now))
        Topsort.shared.flush()

        wait(for: [expectation(for: NSPredicate { _, _ in self.mockClient.postCalled }, evaluatedWith: nil)], timeout: 3)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        let pageviews = try XCTUnwrap(json["pageviews"] as? [[String: Any]])
        XCTAssertEqual((pageviews.first?["page"] as? [String: Any])?["pageId"] as? String, "shoes")
    }

    // MARK: - Fields the API rejects

    func testTrackInvalidEventsAreDiscardedAndOtherEventsStillSent() throws {
        let discards = DiscardRecorder()
        var config = Configuration(apiKey: "test-key")
        config.onEventsDiscarded = { discards.record($0, $1) }
        try Topsort.shared.configure(config)
        EventManager.shared.flushAt = 100
        Topsort.shared.set(opaqueUserId: "test-user")
        let product = Entity(type: .product, id: "p1")
        Topsort.shared.track(impression: Event(entity: product, occurredAt: Date.now, placement: Placement(path: "/search", position: 0)))
        Topsort.shared.track(click: Event(entity: product, occurredAt: Date.now, additionalAttribution: Entity(type: .vendor, id: "v1")))
        Topsort.shared.track(render: RenderEvent(resolvedBidId: "bid", occurredAt: Date.now, placement: Placement(path: "")))
        Topsort.shared.track(purchase: PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: 1)], occurredAt: Date.now, opaqueUserId: ""))
        Topsort.shared.track(pageview: PageViewEvent(page: Page(type: "home", pageId: "home"), occurredAt: Date.now, opaqueUserId: ""))
        Topsort.shared.track(click: Event(entity: product, occurredAt: Date.now, placement: Placement(path: "/search", position: 1)))
        Topsort.shared.flush()

        wait(for: [expectation(for: NSPredicate { _, _ in self.mockClient.postCalled }, evaluatedWith: nil)], timeout: 3)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["clicks"])
        XCTAssertEqual((json["clicks"] as? [[String: Any]])?.count, 1)
        let invalid = NSPredicate { _, _ in discards.all.count == 5 }
        wait(for: [expectation(for: invalid, evaluatedWith: nil)], timeout: 3)
        XCTAssertTrue(discards.all.allSatisfy { $0.0 == .invalidEvent && $0.1 == 1 })
    }

    /// An impression dropped as invalid was never reported, so its bid must not count as reported.
    func testInvalidImpressionDoesNotMarkItsBidReported() throws {
        Topsort.shared.set(opaqueUserId: "test-user")
        let bid = "bid-\(UUID().uuidString)"
        Topsort.shared.track(impression: Event(resolvedBidId: bid, occurredAt: Date.now, placement: Placement(path: "")))
        Topsort.shared.track(impression: Event(resolvedBidId: bid, occurredAt: Date.now, placement: Placement(path: "/home")))
        Topsort.shared.flush()

        wait(for: [expectation(for: NSPredicate { _, _ in self.mockClient.postCalled }, evaluatedWith: nil)], timeout: 3)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(mockClient.postData)) as? [String: Any])
        let impressions = try XCTUnwrap(json["impressions"] as? [[String: Any]])
        XCTAssertEqual((impressions.first?["placement"] as? [String: Any])?["path"] as? String, "/home")
    }

    // MARK: - Deprecated overload

    func testDeprecatedConfigureStillWorks() throws {
        Topsort.shared.isConfigured = false
        try Topsort.shared.configure(apiKey: "deprecated-key", auctionsTimeout: 25)
        XCTAssertTrue(Topsort.shared.isConfigured)
        XCTAssertEqual(AuctionManager.shared.timeoutInterval, 25)
    }

    // MARK: - Flush delegation

    func testFlushDelegatesToEventManager() {
        Topsort.shared.set(opaqueUserId: "test-user")
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)

        // Push without triggering auto-send (flushAt = 1 from setUp, so it will send)
        // Instead, verify flush() itself works by checking mock is called
        EventManager.shared._eventQueue = []
        mockClient = MockHTTPClient(apiKey: "test-key", postResult: .success(Data()))
        EventManager.shared.client = mockClient
        EventManager.shared.push(event: .impression(event))

        // Explicit flush
        Topsort.shared.flush()

        let predicate = NSPredicate { _, _ in self.mockClient.postCalled }
        let exp = expectation(for: predicate, evaluatedWith: nil)
        wait(for: [exp], timeout: 3)

        XCTAssertTrue(mockClient.postCalled)
    }
}

private final class DiscardRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _all: [(DiscardReason, Int)] = []
    var all: [(DiscardReason, Int)] {
        lock.withLock { _all }
    }

    func record(_ reason: DiscardReason, _ count: Int) {
        lock.withLock { _all.append((reason, count)) }
    }
}
