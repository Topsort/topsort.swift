import Foundation
@testable import Topsort
import XCTest

class EventValidationTests: XCTestCase {
    private let product = Entity(type: .product, id: "p1")
    private let pastTheLimit = Date.now.addingTimeInterval(MAX_FUTURE_OCCURRED_AT + 60)
    private let withinTheLimit = Date.now.addingTimeInterval(MAX_FUTURE_OCCURRED_AT - 60)

    private func impression(placement: Placement? = nil, occurredAt: Date = Date.now, opaqueUserId: String = "u1") -> Event {
        Event(entity: product, occurredAt: occurredAt, opaqueUserId: opaqueUserId, placement: placement)
    }

    func testValidEventsHaveNoFieldErrors() {
        let placement = Placement(path: "/search", position: 1, page: 1, pageSize: 1)
        XCTAssertEqual(impression(placement: placement, occurredAt: withinTheLimit).fieldErrors, [])
        XCTAssertEqual(impression().fieldErrors, [], "placement is optional")
        XCTAssertEqual(RenderEvent(resolvedBidId: "b", occurredAt: Date.now, opaqueUserId: "u1").fieldErrors, [])
        XCTAssertEqual(PurchaseEvent(items: [], occurredAt: Date.now, opaqueUserId: "u1").fieldErrors, [])
        XCTAssertEqual(PageViewEvent(page: Page(type: "home", pageId: "home"), occurredAt: Date.now, opaqueUserId: "u1").fieldErrors, [])
    }

    func testPlacementPositionPageAndPageSizeCountFrom1() {
        let errors = impression(placement: Placement(path: "/search", position: 0, page: 0, pageSize: -1)).fieldErrors
        XCTAssertEqual(errors, [
            "placement.position counts from 1, was 0",
            "placement.page counts from 1, was 0",
            "placement.pageSize counts from 1, was -1",
        ])
    }

    func testEmptyPathAndOpaqueUserIdAreRejected() {
        XCTAssertEqual(impression(placement: Placement(path: ""), opaqueUserId: "").fieldErrors, [
            "opaqueUserId must not be empty",
            "placement.path must not be empty",
        ])
        XCTAssertEqual(PurchaseEvent(items: [], occurredAt: Date.now, opaqueUserId: "").fieldErrors, ["opaqueUserId must not be empty"])
        XCTAssertEqual(
            PageViewEvent(page: Page(type: "home", pageId: "home"), occurredAt: Date.now, opaqueUserId: "").fieldErrors,
            ["opaqueUserId must not be empty"]
        )
    }

    func testOccurredAtMoreThan24HoursAheadIsRejected() {
        XCTAssertEqual(impression(occurredAt: pastTheLimit).fieldErrors.count, 1)
        XCTAssertEqual(RenderEvent(resolvedBidId: "b", occurredAt: pastTheLimit, opaqueUserId: "u1").fieldErrors.count, 1)
        XCTAssertEqual(PurchaseEvent(items: [], occurredAt: pastTheLimit, opaqueUserId: "u1").fieldErrors.count, 1)
    }

    /// The API does not check the time of a page view, so neither does the SDK.
    func testPageViewOccurredAtIsNotChecked() {
        let pageview = PageViewEvent(page: Page(type: "home", pageId: "home"), occurredAt: pastTheLimit, opaqueUserId: "u1")
        XCTAssertEqual(pageview.fieldErrors, [])
    }

    func testAdditionalAttributionRequiresAResolvedBidId() {
        let vendor = Entity(type: .vendor, id: "v1")
        XCTAssertEqual(
            Event(entity: product, occurredAt: Date.now, opaqueUserId: "u1", additionalAttribution: vendor).fieldErrors,
            ["additionalAttribution requires a resolvedBidId"]
        )
        XCTAssertEqual(
            Event(resolvedBidId: "", occurredAt: Date.now, opaqueUserId: "u1", additionalAttribution: vendor).fieldErrors,
            ["additionalAttribution requires a resolvedBidId"]
        )
        XCTAssertEqual(Event(resolvedBidId: "b", occurredAt: Date.now, opaqueUserId: "u1", additionalAttribution: vendor).fieldErrors, [])
    }
}
