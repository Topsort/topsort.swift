import Foundation

public enum ConfigurationError: LocalizedError {
    case invalidURL(String)
    case invalidFlushAt(Int)
    case invalidFlushInterval(TimeInterval)
    case notConfigured

    public var errorDescription: String? {
        switch self {
        case let .invalidURL(url):
            return "Invalid Topsort API URL: \(url)"
        case let .invalidFlushAt(value):
            return "flushAt must be at least 1, got \(value)"
        case let .invalidFlushInterval(value):
            return "flushInterval must be greater than 0, got \(value)"
        case .notConfigured:
            return "Topsort SDK is not configured. Call Topsort.shared.configure(apiKey:) before use."
        }
    }
}

public enum ValidationError: LocalizedError {
    case qualityScoreCountMismatch(idsCount: Int, scoresCount: Int)

    public var errorDescription: String? {
        switch self {
        case let .qualityScoreCountMismatch(idsCount, scoresCount):
            return "Quality scores count (\(scoresCount)) must match product IDs count (\(idsCount))"
        }
    }
}

public struct TopsortError: Error, Decodable {
    /// Only `errCode` is required by the API.
    public let message: String?
    public let errCode: TopsortErrorCode
    /// Sent by `/v2/events` on a 400 that can be tied to events: every rejected event, by reason.
    let failures: [EventFailure]?

    private enum CodingKeys: String, CodingKey {
        case message, errCode, failures
    }

    /// `failures` is decoded on its own: a shape this SDK does not know must cost only the
    /// failures, never the `errCode` and `message` every caller relies on.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        errCode = try container.decode(TopsortErrorCode.self, forKey: .errCode)
        failures = try? container.decodeIfPresent([EventFailure].self, forKey: .failures)
    }
}

/// One reason `/v2/events` rejected events, with the position of each event it applies to.
struct EventFailure: Decodable {
    /// The request array holding the events, such as `impressions`.
    let type: String
    let errCode: String
    let field: String?
    let rule: String?
    /// Positions within the `type` array, counting from 0.
    let eventIndices: [Int]
}

public enum TopsortErrorCode: Decodable {
    /// The API sends the code as a string (`"invalid_api_key"`); the synthesized decoder would
    /// expect an object keyed by case name and never match a real response.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TopsortErrorCode(rawValue: raw) ?? .unknownError(code: raw)
    }

    case badRequest
    case emptyRequest
    case internalServerError
    case invalidApiKey
    case resolvedBidIdNotFound
    case invalidEventType
    case unknownError(code: String)

    public init?(rawValue: String) {
        switch rawValue {
        case "bad_request":
            self = .badRequest
        case "empty_request":
            self = .emptyRequest
        case "internal_server_error":
            self = .internalServerError
        case "invalid_api_key":
            self = .invalidApiKey
        case "resolved_bid_id_not_found":
            self = .resolvedBidIdNotFound
        case "invalid_event_type":
            self = .invalidEventType
        default:
            self = .unknownError(code: rawValue)
        }
    }
}
