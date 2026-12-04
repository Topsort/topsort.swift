/*
 Topsort Events API models based on our public API: https://docs.topsort.com/reference/reportevents-2
 */

import Foundation

public enum EntityType: String, Codable {
    case product
    case vendor
}

public struct Placement: Codable {
    /**
     URL path of the page triggering the event.

     For mobile apps, use the deep link for the current view, if available.
     Otherwise, encode the view from which the event occurred in your app as a path-like string (e.g. /root/categories/:categoryId).
     */
    let path: String

    /**
     For components with multiple items (i.e. search results, similar products, etc), this should indicate the index of a given item within that list.
     */
    let position: Int?

    /**
     For paginated pages, this should indicate which page number triggered the event.
     */
    let page: Int?

    /**
     For paginated pages this should indicate how many items are in each result page.
     */
    let pageSize: Int?

    /**
     The ID of the product associated to the page in which this event occurred, if applicable. This ID must match the ID
     provided through the catalog service.
     */
    let productId: String?

    /**
     An array of IDs of the categories associated to the page in which this event occurred, if applicable. These IDs must
     match the IDs provided through the catalog service.
     */
    let categoryIds: [String]?

    /**
     The search string provided by the user in the page where this event occurred, if applicable. This search string must
     match the searchQuery field that was provided in the auction request (if provided).
     */
    let searchQuery: String?

    public init(path: String, position: Int? = nil, page: Int? = nil, pageSize: Int? = nil, productId: String? = nil, categoryIds: [String]? = nil, searchQuery: String? = nil) {
        self.path = path
        self.position = position
        self.page = page
        self.pageSize = pageSize
        self.productId = productId
        self.categoryIds = categoryIds
        self.searchQuery = searchQuery
    }
}

public struct Entity: Codable {
    let type: EntityType
    let id: String

    public init(type: EntityType, id: String) {
        self.type = type
        self.id = id
    }
}

/// Page context for pageview events and auction requests.
/// Valid page types: "home", "category", "PDP", "search", "cart", "other".
public struct Page: Codable {
    /// The type of page (e.g. "category", "product", "search", "home", "cart").
    public let type: String
    /// An identifier for the page (required by the API).
    public let pageId: String
    /// A single value (e.g. category name, search query) or an array of values
    /// (e.g. product IDs for cart pages). The API accepts either format under the `value` key.
    public let value: PageValue?

    public init(type: String, pageId: String, value: String? = nil) {
        self.type = type
        self.pageId = pageId
        self.value = value.map { .string($0) }
    }

    public init(type: String, pageId: String, values: [String]) {
        self.type = type
        self.pageId = pageId
        value = .array(values)
    }
}

/// A page value that can be either a single string or an array of strings.
public enum PageValue: Codable {
    case string(String)
    case array([String])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([String].self) {
            self = .array(arr)
        } else {
            throw DecodingError.typeMismatch(PageValue.self, .init(codingPath: decoder.codingPath, debugDescription: "Expected String or [String]"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(s): try container.encode(s)
        case let .array(arr): try container.encode(arr)
        }
    }

    /// Convenience: get the string value (nil if array).
    public var stringValue: String? {
        if case let .string(s) = self {
            return s
        }
        return nil
    }

    /// Convenience: get the array value (nil if string).
    public var arrayValue: [String]? {
        if case let .array(arr) = self {
            return arr
        }
        return nil
    }
}

public struct Event: Codable {
    /**
     The entity associated with the promotable over which the interaction occurred.
     It will be ignored if resolvedBidId is not blank.
     */
    let entity: Entity?

    /**
     RFC3339 formatted timestamp including UTC offset.
     */
    @TSDateValue
    var occurredAt: Date

    /**
     The opaque user ID allows correlating user activity, such as Impressions, Clicks and Purchases, whether or not they
     are actually logged in. It must be long lived (at least a year) so that Topsort can attribute purchases.
     */
    let opaqueUserId: String

    /**
     The marketplace's unique ID for the impression. This field ensures the event reporting is idempotent in case there is
     a network issue and the request is retried.
     */
    let id: String

    /**
     If the impression is over an ad promotion, this is the `resolvedBidId` field received from the /auctions request.
     */
    let resolvedBidId: String?

    let placement: Placement?

    /// Page context for the event.
    let page: Page?

    /// Device type: "desktop" or "mobile".
    let deviceType: String?

    /// Channel: "onsite", "offsite", or "instore".
    let channel: String?

    /// Additional entity for halo attribution. Requires resolvedBidId to be set.
    let additionalAttribution: Entity?

    /// Click type: "product", "like", or "add-to-cart". Only applicable for click events.
    let clickType: String?

    public init(
        entity: Entity,
        occurredAt: Date,
        opaqueUserId: String = Topsort.shared.opaqueUserId,
        placement: Placement? = nil,
        page: Page? = nil,
        deviceType: String? = nil,
        channel: String? = nil,
        additionalAttribution: Entity? = nil,
        clickType: String? = nil,
        id: String = UUID().uuidString
    ) {
        self.entity = entity
        self.occurredAt = occurredAt
        self.opaqueUserId = opaqueUserId
        resolvedBidId = nil
        self.placement = placement
        self.page = page
        self.deviceType = deviceType
        self.channel = channel
        self.additionalAttribution = additionalAttribution
        self.clickType = clickType
        self.id = id
    }

    public init(
        resolvedBidId: String,
        occurredAt: Date,
        opaqueUserId: String = Topsort.shared.opaqueUserId,
        placement: Placement? = nil,
        page: Page? = nil,
        deviceType: String? = nil,
        channel: String? = nil,
        additionalAttribution: Entity? = nil,
        clickType: String? = nil,
        id: String = UUID().uuidString
    ) {
        entity = nil
        self.occurredAt = occurredAt
        self.opaqueUserId = opaqueUserId
        self.resolvedBidId = resolvedBidId
        self.placement = placement
        self.page = page
        self.deviceType = deviceType
        self.channel = channel
        self.additionalAttribution = additionalAttribution
        self.clickType = clickType
        self.id = id
    }
}

/// A render means an ad was inserted into the page (IAB "rendered"), reported separately from
/// when it becomes visible (an impression). Renders are sponsored-only, so `resolvedBidId` is required.
public struct RenderEvent: Codable {
    /**
     The `resolvedBidId` field received from the `/auctions` request.
     */
    let resolvedBidId: String

    /**
     RFC3339 formatted timestamp including UTC offset.
     */
    @TSDateValue
    var occurredAt: Date

    /**
     The opaque user ID allows correlating user activity, such as Renders, Impressions, Clicks and Purchases, whether or not they
     are actually logged in. It must be long lived (at least a year) so that Topsort can attribute purchases.
     */
    let opaqueUserId: String

    /**
     The marketplace's unique ID for the render. This field ensures the event reporting is idempotent in case there is
     a network issue and the request is retried.
     */
    let id: String

    let placement: Placement?

    /// Page context for the event.
    let page: Page?

    /// Device type: "desktop" or "mobile".
    let deviceType: String?

    /// Channel: "onsite", "offsite", or "instore".
    let channel: String?

    public init(
        resolvedBidId: String,
        occurredAt: Date,
        opaqueUserId: String = Topsort.shared.opaqueUserId,
        placement: Placement? = nil,
        page: Page? = nil,
        deviceType: String? = nil,
        channel: String? = nil,
        id: String = UUID().uuidString
    ) {
        self.resolvedBidId = resolvedBidId
        self.occurredAt = occurredAt
        self.opaqueUserId = opaqueUserId
        self.placement = placement
        self.page = page
        self.deviceType = deviceType
        self.channel = channel
        self.id = id
    }
}

public struct PurchaseItem: Codable {
    /// The marketplace ID of the product being purchased.
    let productId: String

    /// Count of products purchased, at least 1 when set (the API defaults it to 1).
    /// An item below 1 is left out of the report.
    let quantity: Int?

    /// The price of a single item in the marketplace currency. The API requires it to be greater
    /// than 0. An item at exactly 0 (a gift) is left out of the report silently; an item below 0
    /// or not finite is left out and reported as `DiscardReason.invalidItem`.
    let unitPrice: Double

    /// The vendor ID for halo attribution.
    let vendorId: String?

    public init(productId: String, unitPrice: Double, quantity: Int? = nil, vendorId: String? = nil) {
        self.productId = productId
        self.quantity = quantity
        self.unitPrice = unitPrice
        self.vendorId = vendorId
    }

    /// Every rule the events API enforces on an item with a 400, one message per broken field.
    /// A price of exactly 0 (a gift) passes here; it is left out of the report without a message.
    var validationErrors: [String] {
        var errors: [String] = []
        if productId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("productId must not be empty or blank")
        }
        if let quantity, quantity < 1 {
            errors.append("quantity must be at least 1, was \(quantity)")
        }
        if !(unitPrice.isFinite && unitPrice >= 0) {
            errors.append("unitPrice must be a finite number not below 0, was \(unitPrice)")
        }
        return errors
    }
}

public struct PurchaseEvent: Codable {
    /**
     RFC3339 formatted timestamp, including UTC offset, of the instant in which the order was placed.
     */
    @TSDateValue
    var occurredAt: Date

    /**
     The opaque user ID allows correlating user activity.
     */
    let opaqueUserId: String

    let items: [PurchaseItem]

    /**
     The marketplace unique ID for the order. Ensures idempotent event reporting.
     */
    let id: String

    /// Device type: "desktop" or "mobile".
    let deviceType: String?

    /// Channel: "onsite", "offsite", or "instore".
    let channel: String?

    public init(
        items: [PurchaseItem],
        occurredAt: Date,
        opaqueUserId: String = Topsort.shared.opaqueUserId,
        deviceType: String? = nil,
        channel: String? = nil,
        id: String = UUID().uuidString
    ) {
        self.items = items
        self.occurredAt = occurredAt
        self.opaqueUserId = opaqueUserId
        self.deviceType = deviceType
        self.channel = channel
        self.id = id
    }

    /// The items the events API would reject with a 400, each with one message per broken field.
    /// A single such item fails the whole purchase server-side, and a 4xx drops the whole batch it
    /// travels in, so they are left out of the report.
    var invalidItems: [(item: PurchaseItem, errors: [String])] {
        items.enumerated().compactMap { index, item in
            let errors = item.validationErrors.map { "items[\(index)] (\(item.productId)): \($0)" }
            return errors.isEmpty ? nil : (item, errors)
        }
    }

    /// Valid items priced at exactly 0, such as gifts. The API rejects them, so they are left out of
    /// the report instead of failing the purchase they came with.
    var freeItems: [PurchaseItem] {
        items.filter { $0.unitPrice == 0 && $0.validationErrors.isEmpty }
    }

    /// The purchase as it can be reported, without its `invalidItems` and `freeItems`, or nil when
    /// no item is left, since the API rejects a purchase with no item priced above 0.
    func reportable() -> PurchaseEvent? {
        let kept = items.filter { $0.unitPrice > 0 && $0.validationErrors.isEmpty }
        guard !kept.isEmpty else { return nil }
        return PurchaseEvent(
            items: kept,
            occurredAt: occurredAt,
            opaqueUserId: opaqueUserId,
            deviceType: deviceType,
            channel: channel,
            id: id
        )
    }
}

/// A page view event for tracking navigation.
public struct PageViewEvent: Codable {
    @TSDateValue
    var occurredAt: Date
    let opaqueUserId: String
    /// The marketplace's unique ID for the page view; the API dedups on it.
    let id: String
    let page: Page

    /// Device type: "desktop" or "mobile".
    let deviceType: String?

    /// Channel: "onsite", "offsite", or "instore".
    let channel: String?

    public init(
        page: Page,
        occurredAt: Date,
        opaqueUserId: String = Topsort.shared.opaqueUserId,
        deviceType: String? = nil,
        channel: String? = nil,
        id: String = UUID().uuidString
    ) {
        self.page = page
        self.occurredAt = occurredAt
        self.opaqueUserId = opaqueUserId
        self.deviceType = deviceType
        self.channel = channel
        self.id = id
    }
}

struct Events: Codable {
    let impressions: [Event]?
    let clicks: [Event]?
    let purchases: [PurchaseEvent]?
    let pageviews: [PageViewEvent]?
    let renders: [RenderEvent]?

    init(impressions: [Event]? = nil, clicks: [Event]? = nil, purchases: [PurchaseEvent]? = nil, pageviews: [PageViewEvent]? = nil, renders: [RenderEvent]? = nil) {
        self.impressions = impressions
        self.clicks = clicks
        self.purchases = purchases
        self.pageviews = pageviews
        self.renders = renders
    }

    init(impressions: [Event], clicks: [Event]? = nil, purchases: [PurchaseEvent]? = nil, pageviews: [PageViewEvent]? = nil, renders: [RenderEvent]? = nil) {
        self.impressions = impressions
        self.clicks = clicks
        self.purchases = purchases
        self.pageviews = pageviews
        self.renders = renders
    }

    init(clicks: [Event], impressions: [Event]? = nil, purchases: [PurchaseEvent]? = nil, pageviews: [PageViewEvent]? = nil, renders: [RenderEvent]? = nil) {
        self.impressions = impressions
        self.clicks = clicks
        self.purchases = purchases
        self.pageviews = pageviews
        self.renders = renders
    }

    init(purchases: [PurchaseEvent], impressions: [Event]? = nil, clicks: [Event]? = nil, pageviews: [PageViewEvent]? = nil, renders: [RenderEvent]? = nil) {
        self.impressions = impressions
        self.clicks = clicks
        self.purchases = purchases
        self.pageviews = pageviews
        self.renders = renders
    }

    init(pageviews: [PageViewEvent], impressions: [Event]? = nil, clicks: [Event]? = nil, purchases: [PurchaseEvent]? = nil, renders: [RenderEvent]? = nil) {
        self.impressions = impressions
        self.clicks = clicks
        self.purchases = purchases
        self.pageviews = pageviews
        self.renders = renders
    }

    init(renders: [RenderEvent], impressions: [Event]? = nil, clicks: [Event]? = nil, purchases: [PurchaseEvent]? = nil, pageviews: [PageViewEvent]? = nil) {
        self.impressions = impressions
        self.clicks = clicks
        self.purchases = purchases
        self.pageviews = pageviews
        self.renders = renders
    }
}
