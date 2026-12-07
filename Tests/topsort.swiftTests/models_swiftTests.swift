import Foundation
@testable import Topsort
import XCTest

class EventModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Topsort.shared.set(opaqueUserId: "test-user")
    }

    // MARK: - Event encoding

    func testEventWithEntityEncoding() throws {
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let data = try JSONEncoder().encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["opaqueUserId"] as? String, "test-user")
        XCTAssertNotNil(json["entity"])
        XCTAssertNil(json["resolvedBidId"])
        XCTAssertNotNil(json["id"])
        XCTAssertNotNil(json["occurredAt"])
    }

    func testEventWithResolvedBidIdEncoding() throws {
        let event = Event(resolvedBidId: "bid-123", occurredAt: Date.now)
        let data = try JSONEncoder().encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["resolvedBidId"] as? String, "bid-123")
        XCTAssertNil(json["entity"])
    }

    func testEventWithExplicitOpaqueUserId() throws {
        let event = Event(entity: Entity(type: .vendor, id: "v1"), occurredAt: Date.now, opaqueUserId: "custom-user")
        let data = try JSONEncoder().encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["opaqueUserId"] as? String, "custom-user")
    }

    func testEventWithPlacement() throws {
        let placement = Placement(path: "/home", position: 3, page: 1, pageSize: 20, productId: "p1", categoryIds: ["c1", "c2"], searchQuery: "shoes")
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now, placement: placement)
        let data = try JSONEncoder().encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        let placementJson = try XCTUnwrap(json["placement"] as? [String: Any])
        XCTAssertEqual(placementJson["path"] as? String, "/home")
        XCTAssertEqual(placementJson["position"] as? Int, 3)
        XCTAssertEqual(placementJson["page"] as? Int, 1)
        XCTAssertEqual(placementJson["pageSize"] as? Int, 20)
        XCTAssertEqual(placementJson["productId"] as? String, "p1")
        XCTAssertEqual(placementJson["searchQuery"] as? String, "shoes")
    }

    func testEventIdIsUniquePerInstance() {
        let e1 = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let e2 = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        XCTAssertNotEqual(e1.id, e2.id)
    }

    // MARK: - PurchaseEvent encoding

    func testPurchaseEventEncoding() throws {
        let item1 = PurchaseItem(productId: "p1", unitPrice: 9.99, quantity: 2)
        let item2 = PurchaseItem(productId: "p2", unitPrice: 14.50)
        let event = PurchaseEvent(items: [item1, item2], occurredAt: Date.now)

        let data = try JSONEncoder().encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["opaqueUserId"] as? String, "test-user")
        let items = try XCTUnwrap(json["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0]["productId"] as? String, "p1")
        XCTAssertEqual(items[0]["unitPrice"] as? Double, 9.99)
        XCTAssertEqual(items[0]["quantity"] as? Int, 2)
        XCTAssertEqual(items[1]["productId"] as? String, "p2")
        XCTAssertNil(items[1]["quantity"])
    }

    func testPurchaseEventWithExplicitOpaqueUserId() throws {
        let event = PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: 5.0)], occurredAt: Date.now, opaqueUserId: "injected-user")
        let data = try JSONEncoder().encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["opaqueUserId"] as? String, "injected-user")
    }

    // MARK: - PurchaseEvent validation

    private func errors(_ items: [PurchaseItem]) -> [String] {
        PurchaseEvent(items: items, occurredAt: Date.now).invalidItems.flatMap(\.errors)
    }

    private func reported(_ items: [PurchaseItem]) -> [String]? {
        PurchaseEvent(items: items, occurredAt: Date.now).reportable()?.items.map(\.productId)
    }

    func testValidPurchaseIsReportedWhole() {
        XCTAssertEqual(errors([PurchaseItem(productId: "p1", unitPrice: 0.01, quantity: 1)]), [])
        XCTAssertEqual(errors([PurchaseItem(productId: "p1", unitPrice: 9.99)]), [], "quantity defaults to 1 in the API")
        XCTAssertEqual(reported([PurchaseItem(productId: "p1", unitPrice: 9.99), PurchaseItem(productId: "p2", unitPrice: 1)]), ["p1", "p2"])
    }

    func testPurchaseWithNothingLeftIsNotReportable() {
        XCTAssertNil(reported([]))
        XCTAssertNil(reported([PurchaseItem(productId: "p1", unitPrice: 0), PurchaseItem(productId: "p2", unitPrice: 0)]))
        XCTAssertNil(reported([PurchaseItem(productId: "p1", unitPrice: -1)]))
        XCTAssertNil(reported([PurchaseItem(productId: "bad", unitPrice: -1), PurchaseItem(productId: "gift", unitPrice: 0)]))
    }

    func testFreeItemsAreLeftOutSilentlyAndTheRestIsReported() {
        let event = PurchaseEvent(
            items: [PurchaseItem(productId: "paid", unitPrice: 10), PurchaseItem(productId: "gift", unitPrice: 0)],
            occurredAt: Date.now,
            opaqueUserId: "u1",
            id: "order-1"
        )
        XCTAssertTrue(event.invalidItems.isEmpty)
        XCTAssertEqual(event.freeItems.map(\.productId), ["gift"])
        let sent = try? XCTUnwrap(event.reportable())
        XCTAssertEqual(sent?.items.map(\.productId), ["paid"])
        XCTAssertEqual(sent?.id, "order-1")
        XCTAssertEqual(sent?.opaqueUserId, "u1")
        XCTAssertEqual(sent?.occurredAt, event.occurredAt)
    }

    func testInvalidItemsAreLeftOutAndTheRestIsReported() {
        let event = PurchaseEvent(items: [
            PurchaseItem(productId: "ok", unitPrice: 1),
            PurchaseItem(productId: "neg", unitPrice: -1),
            PurchaseItem(productId: "", unitPrice: 2),
            PurchaseItem(productId: "zero-qty", unitPrice: 3, quantity: 0),
            PurchaseItem(productId: "gift", unitPrice: 0),
        ], occurredAt: Date.now)
        XCTAssertEqual(event.invalidItems.map(\.item.productId), ["neg", "", "zero-qty"])
        XCTAssertEqual(event.freeItems.map(\.productId), ["gift"])
        XCTAssertEqual(event.reportable()?.items.map(\.productId), ["ok"])
    }

    func testGiftWithEmptyProductIdIsInvalidNotFree() {
        let event = PurchaseEvent(items: [PurchaseItem(productId: "ok", unitPrice: 1), PurchaseItem(productId: "", unitPrice: 0)], occurredAt: Date.now)
        XCTAssertEqual(event.invalidItems.count, 1)
        XCTAssertTrue(event.freeItems.isEmpty)
    }

    func testItemWithNegativeUnitPriceIsInvalid() {
        XCTAssertEqual(errors([PurchaseItem(productId: "p1", unitPrice: -5)]), ["items[0] (p1): unitPrice must be a finite number not below 0, was -5.0"])
    }

    func testItemWithNonFiniteUnitPriceIsInvalid() {
        XCTAssertEqual(errors([PurchaseItem(productId: "p1", unitPrice: .nan)]).count, 1)
        XCTAssertEqual(errors([PurchaseItem(productId: "p1", unitPrice: .infinity)]).count, 1)
    }

    func testItemWithZeroQuantityIsInvalid() {
        XCTAssertEqual(errors([PurchaseItem(productId: "p1", unitPrice: 1, quantity: 0)]), ["items[0] (p1): quantity must be at least 1, was 0"])
    }

    func testItemWithNegativeQuantityIsInvalid() {
        XCTAssertEqual(errors([PurchaseItem(productId: "p1", unitPrice: 1, quantity: -2)]), ["items[0] (p1): quantity must be at least 1, was -2"])
    }

    func testItemWithEmptyProductIdIsInvalid() {
        XCTAssertEqual(errors([PurchaseItem(productId: "", unitPrice: 1)]), ["items[0] (): productId must not be empty or blank"])
        XCTAssertEqual(errors([PurchaseItem(productId: " \n", unitPrice: 1)]).count, 1)
    }

    func testPurchaseValidationReportsEveryBrokenFieldOfEveryItem() {
        let result = errors([
            PurchaseItem(productId: "ok", unitPrice: 1),
            PurchaseItem(productId: "bad", unitPrice: -1, quantity: 0),
        ])
        XCTAssertEqual(result, [
            "items[1] (bad): quantity must be at least 1, was 0",
            "items[1] (bad): unitPrice must be a finite number not below 0, was -1.0",
        ])
    }

    // MARK: - Entity encoding

    func testEntityProductEncoding() throws {
        let entity = Entity(type: .product, id: "abc")
        let data = try JSONEncoder().encode(entity)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["type"] as? String, "product")
        XCTAssertEqual(json["id"] as? String, "abc")
    }

    func testEntityVendorEncoding() throws {
        let entity = Entity(type: .vendor, id: "v1")
        let data = try JSONEncoder().encode(entity)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["type"] as? String, "vendor")
    }

    // MARK: - Auction model encoding

    func testAuctionEncoding() throws {
        let products = try AuctionProducts(ids: ["p1", "p2"])
        let category = AuctionCategory(id: "c1")
        let geo = AuctionGeoTargeting(location: "US")
        let auction = Auction(type: "banners", slots: 1, slotId: "home", device: "mobile", products: products, category: category, searchQuery: "test", geoTargeting: geo)

        let data = try JSONEncoder().encode(auction)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["type"] as? String, "banners")
        XCTAssertEqual(json["slots"] as? Int, 1)
        XCTAssertEqual(json["slotId"] as? String, "home")
        XCTAssertEqual(json["device"] as? String, "mobile")
        XCTAssertEqual(json["searchQuery"] as? String, "test")
        XCTAssertNotNil(json["products"])
        XCTAssertNotNil(json["category"])
        XCTAssertNotNil(json["geoTargeting"])
    }

    func testAuctionMinimalEncoding() throws {
        let auction = Auction(type: "listings", slots: 3)
        let data = try JSONEncoder().encode(auction)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["type"] as? String, "listings")
        XCTAssertEqual(json["slots"] as? Int, 3)
        XCTAssertNil(json["slotId"])
        XCTAssertNil(json["device"])
    }

    func testAuctionCategoryWithIds() throws {
        let category = AuctionCategory(ids: ["c1", "c2"], disjunctions: [["d1", "d2"], ["d3"]])
        let data = try JSONEncoder().encode(category)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual((json["ids"] as? [String])?.count, 2)
        let disjunctions = try XCTUnwrap(json["disjunctions"] as? [[String]])
        XCTAssertEqual(disjunctions.count, 2)
        XCTAssertEqual(disjunctions[0], ["d1", "d2"])
        XCTAssertEqual(disjunctions[1], ["d3"])
    }

    func testAuctionResponseDecoding() throws {
        let responseJSON = """
        {
            "results": [
                {
                    "resultType": "banners",
                    "winners": [
                        {
                            "rank": 1,
                            "asset": [{"url": "https://cdn.example.com/banner.jpg"}],
                            "type": "product",
                            "id": "p1",
                            "resolvedBidId": "bid-abc"
                        }
                    ],
                    "error": false
                }
            ]
        }
        """
        let data = try XCTUnwrap(responseJSON.data(using: .utf8))
        let response = try JSONDecoder().decode(AuctionResponse.self, from: data)

        XCTAssertEqual(response.results.count, 1)
        XCTAssertEqual(response.results[0].resultType, "banners")
        XCTAssertEqual(response.results[0].winners.count, 1)
        XCTAssertEqual(response.results[0].winners[0].resolvedBidId, "bid-abc")
        XCTAssertEqual(response.results[0].winners[0].asset?.first?.url, "https://cdn.example.com/banner.jpg")
        XCTAssertFalse(response.results[0].error)
    }

    func testAuctionResponseWithNoWinners() throws {
        let responseJSON = """
        {
            "results": [
                {
                    "resultType": "listings",
                    "winners": [],
                    "error": false
                }
            ]
        }
        """
        let data = try XCTUnwrap(responseJSON.data(using: .utf8))
        let response = try JSONDecoder().decode(AuctionResponse.self, from: data)

        XCTAssertTrue(response.results[0].winners.isEmpty)
    }

    // MARK: - Events batch structure

    func testEventsBatchEncoding() throws {
        let impression = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let click = Event(entity: Entity(type: .product, id: "p2"), occurredAt: Date.now)
        let purchase = PurchaseEvent(items: [PurchaseItem(productId: "p3", unitPrice: 5.0)], occurredAt: Date.now)

        let events = Events(impressions: [impression], clicks: [click], purchases: [purchase])
        let data = try JSONEncoder().encode(events)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual((json["impressions"] as? [Any])?.count, 1)
        XCTAssertEqual((json["clicks"] as? [Any])?.count, 1)
        XCTAssertEqual((json["purchases"] as? [Any])?.count, 1)
    }

    // MARK: - TSDateValue

    func testDateEncodesAsISO8601WithFractionalSeconds() throws {
        let event = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let data = try JSONEncoder().encode(event)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let dateString = try XCTUnwrap(json["occurredAt"] as? String)

        // Should contain T separator and fractional seconds
        XCTAssertTrue(dateString.contains("T"))
        XCTAssertTrue(dateString.contains("."))
    }

    func testTSDateValueDecodeFromISO8601() throws {
        let json = """
        {"occurredAt": "2025-01-15T10:30:00.123Z", "opaqueUserId": "u1", "id": "00000000-0000-0000-0000-000000000001", "items": [{"productId": "p1", "unitPrice": 5.0}]}
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let event = try JSONDecoder().decode(PurchaseEvent.self, from: data)
        // Verify it decoded without throwing
        XCTAssertEqual(event.opaqueUserId, "u1")
    }

    func testTSDateValueDecodeInvalidDateThrows() throws {
        let json = """
        {"occurredAt": "not-a-date", "opaqueUserId": "u1", "id": "00000000-0000-0000-0000-000000000001", "items": [{"productId": "p1", "unitPrice": 5.0}]}
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        XCTAssertThrowsError(try JSONDecoder().decode(PurchaseEvent.self, from: data))
    }

    func testTSDateValueRoundTrip() throws {
        let original = PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: 5.0)], occurredAt: Date.now)
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PurchaseEvent.self, from: encoded)
        // Dates should be within 1ms (fractional seconds precision)
        XCTAssertEqual(decoded.occurredAt.timeIntervalSince1970, original.occurredAt.timeIntervalSince1970, accuracy: 0.001)
    }

    // MARK: - Events init variants

    func testEventsInitWithClicksFirst() throws {
        let click = Event(entity: Entity(type: .product, id: "p1"), occurredAt: Date.now)
        let events = Events(clicks: [click])
        let data = try JSONEncoder().encode(events)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((json["clicks"] as? [Any])?.count, 1)
    }

    func testEventsInitWithPurchasesFirst() throws {
        let purchase = PurchaseEvent(items: [PurchaseItem(productId: "p1", unitPrice: 5.0)], occurredAt: Date.now)
        let events = Events(purchases: [purchase])
        let data = try JSONEncoder().encode(events)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((json["purchases"] as? [Any])?.count, 1)
    }

    func testPlacementMinimalInit() throws {
        let placement = Placement(path: "/home")
        let data = try JSONEncoder().encode(placement)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["path"] as? String, "/home")
        XCTAssertNil(json["position"])
        XCTAssertNil(json["page"])
    }
}
