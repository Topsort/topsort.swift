import Foundation

/// The API rejects an `occurredAt` further ahead than this.
let MAX_FUTURE_OCCURRED_AT: TimeInterval = 24 * 60 * 60

/// Rules the events API enforces with a 400, one message per broken field. A 400 fails every event
/// in the request, so these are checked when an event is tracked, where only it is lost.
private func sharedFieldErrors(opaqueUserId: String, occurredAt: Date? = nil, placement: Placement? = nil) -> [String] {
    var errors: [String] = []
    if opaqueUserId.isEmpty {
        errors.append("opaqueUserId must not be empty")
    }
    if let occurredAt, occurredAt.timeIntervalSinceNow > MAX_FUTURE_OCCURRED_AT {
        errors.append("occurredAt must be at most 24 hours in the future, was \(occurredAt)")
    }
    if let placement {
        if placement.path.isEmpty {
            errors.append("placement.path must not be empty")
        }
        for (name, value) in [("position", placement.position), ("page", placement.page), ("pageSize", placement.pageSize)] {
            if let value, value < 1 {
                errors.append("placement.\(name) counts from 1, was \(value)")
            }
        }
    }
    return errors
}

extension Event {
    var fieldErrors: [String] {
        var errors = sharedFieldErrors(opaqueUserId: opaqueUserId, occurredAt: occurredAt, placement: placement)
        if additionalAttribution != nil, resolvedBidId?.isEmpty ?? true {
            errors.append("additionalAttribution requires a resolvedBidId")
        }
        return errors
    }
}

extension RenderEvent {
    var fieldErrors: [String] {
        sharedFieldErrors(opaqueUserId: opaqueUserId, occurredAt: occurredAt, placement: placement)
    }
}

extension PurchaseEvent {
    var fieldErrors: [String] {
        sharedFieldErrors(opaqueUserId: opaqueUserId, occurredAt: occurredAt)
    }
}

extension PageViewEvent {
    /// The API does not check `occurredAt` on page views.
    var fieldErrors: [String] {
        sharedFieldErrors(opaqueUserId: opaqueUserId)
    }
}
