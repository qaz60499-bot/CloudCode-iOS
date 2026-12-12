import Foundation

public enum SiriRequestHandoffError: Error, Equatable, LocalizedError {
    case invalidRequest
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidRequest: return "请提供非空且不超过 4,000 个字符的任务内容。"
        case .encodingFailed: return "Cloud Code 无法暂存这条 Siri 请求，请重试。"
        }
    }
}

public enum SiriRequestHandoffConsumption: Equatable, Sendable {
    case ignored
    case invalidOrMissingTicket
    case expired
    case request(String)
}

public struct SiriRequestHandoff: Codable, Equatable, Sendable {
    public static let maximumRequestCharacters = 4_000
    public static let lifetime: TimeInterval = 120

    public let token: UUID
    public let request: String
    public let issuedAt: Date

    public init?(request: String, issuedAt: Date = Date(), token: UUID = UUID()) {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maximumRequestCharacters else { return nil }
        self.token = token
        self.request = trimmed
        self.issuedAt = issuedAt
    }

    public func isFresh(at date: Date) -> Bool {
        let age = date.timeIntervalSince(issuedAt)
        return age >= -5 && age <= Self.lifetime
    }
}

/// A one-shot, short-lived bridge from an App Intent to the foreground app.
/// The request stays in the shared app-group defaults; the URL contains only a random token.
public struct SiriRequestHandoffStore {
    private static let defaultsKey = "siri.request.handoff.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func stage(_ request: String, at date: Date = Date()) throws -> URL {
        guard let handoff = SiriRequestHandoff(request: request, issuedAt: date) else {
            throw SiriRequestHandoffError.invalidRequest
        }
        guard let url = Self.url(for: handoff.token) else {
            throw SiriRequestHandoffError.invalidRequest
        }
        guard let data = try? JSONEncoder().encode(handoff) else {
            throw SiriRequestHandoffError.encodingFailed
        }

        defaults.set(data, forKey: Self.defaultsKey)
        defaults.synchronize()
        return url
    }

    /// Consumes a handoff only when the URL token matches the staged ticket.
    /// Invalid URLs and guessed tokens leave a legitimate pending request untouched.
    public func consume(from url: URL, at date: Date = Date()) -> String? {
        guard case .request(let request) = consumeResult(from: url, at: date) else { return nil }
        return request
    }

    public func consumeResult(from url: URL, at date: Date = Date()) -> SiriRequestHandoffConsumption {
        guard Self.isHandoffRoute(url) else { return .ignored }
        guard let token = Self.token(from: url),
              let data = defaults.data(forKey: Self.defaultsKey),
              let handoff = try? JSONDecoder().decode(SiriRequestHandoff.self, from: data),
              handoff.token == token else {
            return .invalidOrMissingTicket
        }
        return consume(handoff, at: date)
    }

    /// Consumes the staged handoff when the app was opened directly by an App Shortcut.
    /// Returns nil when no request is pending so the app can briefly poll during activation.
    public func consumePendingResult(at date: Date = Date()) -> SiriRequestHandoffConsumption? {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return nil }
        guard let handoff = try? JSONDecoder().decode(SiriRequestHandoff.self, from: data) else {
            defaults.removeObject(forKey: Self.defaultsKey)
            defaults.synchronize()
            return .invalidOrMissingTicket
        }
        return consume(handoff, at: date)
    }

    private func consume(_ handoff: SiriRequestHandoff, at date: Date) -> SiriRequestHandoffConsumption {
        defaults.removeObject(forKey: Self.defaultsKey)
        defaults.synchronize()
        guard handoff.isFresh(at: date) else { return .expired }
        return .request(handoff.request)
    }

    private static func isHandoffRoute(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return components.scheme?.lowercased() == "cloudcode"
            && components.host?.lowercased() == "siri"
            && components.path == "/request"
    }

    private static func url(for token: UUID) -> URL? {
        var components = URLComponents()
        components.scheme = "cloudcode"
        components.host = "siri"
        components.path = "/request"
        components.queryItems = [URLQueryItem(name: "token", value: token.uuidString)]
        return components.url
    }

    private static func token(from url: URL) -> UUID? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "cloudcode",
              components.host?.lowercased() == "siri",
              components.path == "/request",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              let items = components.queryItems,
              items.count == 1,
              items[0].name == "token",
              let value = items[0].value else {
            return nil
        }
        return UUID(uuidString: value)
    }
}
