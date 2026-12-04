import Foundation

public enum LogLevel: Int, Comparable {
    case none = 0
    case error = 1
    case warning = 2
    case debug = 3

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Why queued events were thrown away without being delivered.
///
/// New reasons may be added in minor releases; keep a `default` branch when switching on this.
public enum DiscardReason: Sendable {
    /// Evicted to keep the queue under its capacity bound.
    case queueOverCapacity
    /// The API rejected the batch with a 4xx; retrying the same body would be rejected again.
    case permanentlyRejected
    /// The batch failed on every one of its retries.
    case retriesExhausted
    /// The event cannot be serialized, so nothing can ever send it.
    case unserializable
    /// Rejected when tracked, before it was queued, because the API would reject it with a 4xx:
    /// for example a purchase whose items all have a `unitPrice` of 0. The log names the field.
    case invalidEvent
    /// Items left out of a purchase that was still reported, because the API would reject the
    /// whole purchase for any one of them: an empty or blank `productId`, a `quantity` below 1, or a
    /// `unitPrice` below 0 or not finite. The count is items, not events. The log names the field.
    /// Items at a `unitPrice` of exactly 0 (gifts) are left out without being reported.
    case invalidItem
}

/// What happens to the user id the SDK mints when the host has not supplied one.
public enum Identity: Sendable {
    /// The minted id is written to disk and reused across launches, so the device keeps one
    /// identity (the default). A persistent device-scoped pseudonymous id is personal data
    /// under most privacy regimes.
    case persisted
    /// The minted id lives only for this process: the id itself is never written, and any id
    /// stored by an earlier launch is removed on `configure` (the file deletion is asynchronous).
    /// Queued events that carry the id are still persisted until they are sent. Call
    /// `set(opaqueUserId:)` after `configure`, not before — entering this mode clears it. For a
    /// signed-out user or withdrawn consent; events are delivered and billed, they will not
    /// audience-match.
    case ephemeral
}

public struct Configuration {
    public let apiKey: String
    public var url: String?
    public var auctionsTimeout: TimeInterval?
    public var flushAt: Int = 30
    public var flushInterval: TimeInterval = 30
    public var logLevel: LogLevel = .warning
    public var identity: Identity = .persisted
    /// Called when the SDK discards events it will never deliver, with the reason and how many.
    /// Every discard is data the marketplace will not see, so a host that wants to know about
    /// loss — a metric, a breadcrumb — sets this. Runs on the SDK's serial queue, ahead of the
    /// work it was doing: keep it quick, capture nothing that must not outlive the process, and
    /// do not call `configure` from it (`track` and `flush` are fine).
    public var onEventsDiscarded: (@Sendable (DiscardReason, Int) -> Void)?

    public init(apiKey: String) {
        self.apiKey = apiKey
    }
}
