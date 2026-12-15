import Foundation

/// Rules the events API enforces with a 400, one message per broken field. A 400 fails every event
/// in the request, so these are checked when an event is tracked, where only it is lost.
///
/// The API's limit on a future `occurredAt` is left to the API: it measures against its own clock,
/// and a device clock running slow would make a valid timestamp look like the future here.
private func sharedFieldErrors(opaqueUserId: String, placement: Placement? = nil) -> [String] {
    var errors: [String] = []
    if opaqueUserId.isEmpty {
        errors.append("opaqueUserId must not be empty")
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
        var errors = sharedFieldErrors(opaqueUserId: opaqueUserId, placement: placement)
        if additionalAttribution != nil, resolvedBidId?.isEmpty ?? true {
            errors.append("additionalAttribution requires a resolvedBidId")
        }
        return errors
    }
}

extension RenderEvent {
    var fieldErrors: [String] {
        sharedFieldErrors(opaqueUserId: opaqueUserId, placement: placement)
    }
}

extension PurchaseEvent {
    var fieldErrors: [String] {
        sharedFieldErrors(opaqueUserId: opaqueUserId)
    }
}

extension PageViewEvent {
    var fieldErrors: [String] {
        sharedFieldErrors(opaqueUserId: opaqueUserId)
    }
}
