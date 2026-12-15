import Foundation

public protocol TopsortProtocol {
    var opaqueUserId: String { get }
    var isConfigured: Bool { get }
    func set(opaqueUserId: String?)
    func configure(_ configuration: Configuration) throws
    func track(impression event: Event)
    func track(click event: Event)
    func track(purchase event: PurchaseEvent)
    func track(pageview event: PageViewEvent)
    func track(render event: RenderEvent)
    func flush()
    func executeAuctions(auctions: [Auction]) async throws(AuctionError) -> AuctionResponse
}

/// Default implementation for backward compatibility with existing conformers.
public extension TopsortProtocol {
    func track(pageview _: PageViewEvent) {}
    func track(render _: RenderEvent) {}
}

public class Topsort: TopsortProtocol {
    public static let shared = Topsort()
    public internal(set) var isConfigured = false
    @FilePersistedValue(storePath: PathHelper.path(for: OPAQUE_USER_ID_FILE_NAME))
    private var _opaqueUserId: String?
    // Read from Event initializers on any thread, written by configure and set(opaqueUserId:).
    private let identityLock = NSLock()
    private var identity: Identity = .persisted
    private var ephemeralOpaqueUserId: String?
    public var opaqueUserId: String {
        identityLock.withLock {
            switch identity {
            case .ephemeral:
                if let id = ephemeralOpaqueUserId {
                    return id
                }
                let id = Self.newOpaqueUserId()
                ephemeralOpaqueUserId = id
                return id
            case .persisted:
                if let oui = _opaqueUserId {
                    return oui
                } else {
                    let oui = Self.newOpaqueUserId()
                    _opaqueUserId = oui
                    return oui
                }
            }
        }
    }

    /// Promoted impressions and renders already reported; see `ReportedBids`.
    let reportedImpressionBids = ReportedBids()
    let reportedRenderBids = ReportedBids()

    private init() {}
    /// Under `.ephemeral` the id is held in memory only; `nil` mints a new one either way.
    public func set(opaqueUserId: String?) {
        identityLock.withLock {
            switch identity {
            case .ephemeral: ephemeralOpaqueUserId = opaqueUserId ?? Self.newOpaqueUserId()
            case .persisted: _opaqueUserId = opaqueUserId ?? Self.newOpaqueUserId()
            }
        }
    }

    public func configure(_ configuration: Configuration) throws(ConfigurationError) {
        try EventManager.shared.configure(
            apiKey: configuration.apiKey,
            url: configuration.url,
            flushAt: configuration.flushAt,
            flushInterval: configuration.flushInterval,
            onEventsDiscarded: configuration.onEventsDiscarded
        )
        Logger.logLevel = configuration.logLevel
        identityLock.withLock {
            // Entering ephemeral forgets the stored id (the file is removed asynchronously) and
            // any id set before this call. A reconfigure that is already ephemeral keeps the
            // process's id, so an impression and its click stay linked across a token refresh.
            if configuration.identity == .ephemeral, identity != .ephemeral {
                _opaqueUserId = nil
                ephemeralOpaqueUserId = nil
            }
            identity = configuration.identity
        }
        try AuctionManager.shared.configure(apiKey: configuration.apiKey, url: configuration.url)
        if let timeout = configuration.auctionsTimeout {
            AuctionManager.shared.timeoutInterval = timeout
        }
        isConfigured = true
    }

    @available(*, deprecated, message: "Use configure(_:) with a Configuration struct")
    public func configure(apiKey: String, url: String? = nil, auctionsTimeout: TimeInterval? = nil) throws {
        var config = Configuration(apiKey: apiKey)
        config.url = url
        config.auctionsTimeout = auctionsTimeout
        try configure(config)
    }

    public func track(impression event: Event) {
        guard isConfigured else {
            Logger.warning("track(impression:) called before configure(). Event dropped.")
            return
        }
        if dropInvalid("Impression \(event.id)", event.fieldErrors) {
            return
        }
        // Organic impressions carry no bid and legitimately repeat as a product reappears.
        if let bidId = event.resolvedBidId, !reportedImpressionBids.markReported(bidId, for: event.opaqueUserId) {
            logRepeat("Dropping a repeat impression for resolvedBidId \(bidId). A resolved bid earns one impression; report it once, when the ad is shown, not every time its view appears.", in: reportedImpressionBids)
            return
        }
        EventManager.shared.push(event: .impression(event))
    }

    public func track(click event: Event) {
        guard isConfigured else {
            Logger.warning("track(click:) called before configure(). Event dropped.")
            return
        }
        if dropInvalid("Click \(event.id)", event.fieldErrors) {
            return
        }
        EventManager.shared.push(event: .click(event))
    }

    public func track(purchase event: PurchaseEvent) {
        guard isConfigured else {
            Logger.warning("track(purchase:) called before configure(). Event dropped.")
            return
        }
        if dropInvalid("Purchase \(event.id)", event.fieldErrors) {
            return
        }
        // The API rejects the whole purchase for one bad item, and a 4xx is never retried, so
        // sending it would lose the purchase, and its batch when the 400 does not list it. Lose
        // only the item, here, where the log can say why.
        let invalid = event.invalidItems
        let errors = invalid.flatMap(\.errors)
        guard let reported = event.reportable() else {
            let reason = event.items.isEmpty ? "items must not be empty"
                : errors.isEmpty ? "total price is zero: every item has unitPrice 0"
                : errors.joined(separator: "; ")
            Logger.error("Purchase \(event.id) not reported: \(reason)")
            EventManager.shared.discardInvalid()
            return
        }
        let free = event.freeItems
        if !free.isEmpty {
            Logger.debug("Purchase \(event.id): left out \(free.count) item(s) with unitPrice 0: \(free.map(\.productId).joined(separator: ", "))")
        }
        EventManager.shared.push(event: .purchase(reported))
        if !invalid.isEmpty {
            Logger.error("Purchase \(event.id): left out \(invalid.count) invalid item(s): \(errors.joined(separator: "; "))")
            EventManager.shared.discardInvalid(invalid.count, reason: .invalidItem)
        }
    }

    public func track(pageview event: PageViewEvent) {
        guard isConfigured else {
            Logger.warning("track(pageview:) called before configure(). Event dropped.")
            return
        }
        if dropInvalid("Page view \(event.id)", event.fieldErrors) {
            return
        }
        EventManager.shared.push(event: .pageview(event))
    }

    public func track(render event: RenderEvent) {
        guard isConfigured else {
            Logger.warning("track(render:) called before configure(). Event dropped.")
            return
        }
        if dropInvalid("Render \(event.id)", event.fieldErrors) {
            return
        }
        if !reportedRenderBids.markReported(event.resolvedBidId, for: event.opaqueUserId) {
            logRepeat("Dropping a repeat render for resolvedBidId \(event.resolvedBidId). A resolved bid earns one render; report it once, when the ad enters the view, not every time its view appears.", in: reportedRenderBids)
            return
        }
        EventManager.shared.push(event: .render(event))
    }

    /// Called by `EventManager` with the events it gave up on. The API never accepted their
    /// impressions and renders, so the next report of each bid for its user must be sent, not dropped.
    func forgetReports(in items: [EventItem]) {
        for item in items {
            switch item {
            case let .impression(event):
                if let bidId = event.resolvedBidId {
                    reportedImpressionBids.unmark(bidId, for: event.opaqueUserId)
                }
            case let .render(event):
                reportedRenderBids.unmark(event.resolvedBidId, for: event.opaqueUserId)
            case .click, .purchase, .pageview:
                break
            }
        }
    }

    private func logRepeat(_ message: @autoclosure () -> String, in bids: ReportedBids) {
        if bids.isFirstRepeat() {
            Logger.warning("\(message()) Further repeats are logged at debug level.")
        } else {
            Logger.debug(message())
        }
    }

    /// The API fails the whole batch on one invalid event, so one sent anyway would cost every
    /// event it travels with. True when the event is dropped here instead, where the log can say why.
    private func dropInvalid(_ event: String, _ errors: [String]) -> Bool {
        guard !errors.isEmpty else { return false }
        Logger.error("\(event) not reported: \(errors.joined(separator: "; "))")
        EventManager.shared.discardInvalid()
        return true
    }

    public func flush() {
        EventManager.shared.flush()
    }

    private static func newOpaqueUserId() -> String {
        UUID().uuidString
    }

    public func executeAuctions(auctions: [Auction]) async throws(AuctionError) -> AuctionResponse {
        guard isConfigured else {
            throw .notConfigured
        }
        // Auctions without a user get the identity events use, so both sides of an ad share it.
        return try await AuctionManager.shared.executeAuctions(auctions: auctions, defaultOpaqueUserId: { self.opaqueUserId })
    }
}
