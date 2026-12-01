import Foundation

// MARK: - Wire models

public struct SGDBAuthor: Codable, Sendable, Equatable {
    public var name: String?
    public var steam64: String?
}

public struct SGDBImage: Codable, Sendable, Identifiable, Equatable {
    public var id: Int
    public var url: String
    public var thumb: String?
    public var width: Int?
    public var height: Int?
    public var style: String?
    public var mime: String?
    public var author: SGDBAuthor?

    public init(id: Int, url: String, thumb: String? = nil, width: Int? = nil, height: Int? = nil,
                style: String? = nil, mime: String? = nil, author: SGDBAuthor? = nil) {
        self.id = id
        self.url = url
        self.thumb = thumb
        self.width = width
        self.height = height
        self.style = style
        self.mime = mime
        self.author = author
    }

    /// Small preview used in the picker grid.
    public var previewURL: String { thumb ?? url }
}

public enum SGDBKind: String, Sendable, Codable, CaseIterable {
    case grid
    case hero

    public var label: String {
        switch self {
        case .grid: return "封面"
        case .hero: return "横幅"
        }
    }

    /// API path segment; "hero" would otherwise pluralise to "heros".
    public var endpoint: String {
        switch self {
        case .grid: return "grids"
        case .hero: return "heroes"
        }
    }
}

public enum SGDBError: Error, LocalizedError, Sendable, Equatable {
    case invalidKey
    case notFound
    case rateLimited
    case offline
    case unavailable(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .invalidKey: return "SteamGridDB API Key 无效或已被撤销"
        case .notFound: return "SteamGridDB 没有这张游戏的艺术图"
        case .rateLimited: return "SteamGridDB 限流，请稍后再试"
        case .offline: return "网络不可用，无法获取艺术图"
        case .unavailable(let message): return "SteamGridDB 暂时不可用：\(message)"
        case .decoding(let message): return "SteamGridDB 响应无法解析：\(message)"
        }
    }
}

// MARK: - Rate limiting & cache

/// Keeps at least 300 ms between SGDB requests. The published rate limit is not
/// exact, so the client stays deliberately conservative.
actor SGDBRequestGate {
    static let shared = SGDBRequestGate()
    private var lastRequest: Date?
    private let spacing: TimeInterval = 0.3

    func wait() async {
        if let lastRequest {
            let elapsed = Date().timeIntervalSince(lastRequest)
            if elapsed < spacing {
                try? await Task.sleep(for: .milliseconds(Int((spacing - elapsed) * 1000)))
            }
        }
        lastRequest = Date()
    }
}

/// 24-hour in-memory cache of candidate lists. Selections are persisted on the
/// Game itself, so nothing here needs to survive a restart.
actor SGDBCache {
    static let shared = SGDBCache(ttl: 24 * 3600)
    private var entries: [String: (storedAt: Date, images: [SGDBImage])] = [:]
    private let ttl: TimeInterval

    init(ttl: TimeInterval) {
        self.ttl = ttl
    }

    func images(for key: String) -> [SGDBImage]? {
        guard let entry = entries[key], Date().timeIntervalSince(entry.storedAt) < ttl else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.images
    }

    func store(_ images: [SGDBImage], for key: String) {
        entries[key] = (Date(), images)
    }

    func clear() { entries.removeAll() }
}

// MARK: - Client

/// SteamGridDB v2 artwork client. Only documented endpoints are used, and the
/// API key never leaves the process except in the Authorization header.
public struct SteamGridDBClient: Sendable {
    public static let baseURL = "https://www.steamgriddb.com/api/v2"
    public static let siteURL = "https://steamgriddb.com"

    public let apiKey: String
    private let session: URLSession

    public init(apiKey: String, session: URLSession = SteamGridDBClient.makeSession()) {
        self.apiKey = apiKey
        self.session = session
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    public static func isValidKey(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Candidate artwork for one Steam app, cached for 24 hours.
    public func images(steamAppID: String, kind: SGDBKind, forceRefresh: Bool = false) async throws -> [SGDBImage] {
        let key = "\(steamAppID)|\(kind.rawValue)"
        if !forceRefresh, let cached = await SGDBCache.shared.images(for: key) {
            return cached
        }
        try await SGDBRequestGate.shared.wait()
        guard let sgdbID = try await gameID(steamAppID: steamAppID) else {
            await SGDBCache.shared.store([], for: key)
            return []
        }

        var query: [String: String] = [
            "types": "static",
            "mimes": "image/png,image/jpeg",
            "nsfw": "false",
        ]
        switch kind {
        case .grid:
            query["dimensions"] = "600x900"
            query["styles"] = "alternate,white_logo,no_logo"
        case .hero:
            break
        }
        try await SGDBRequestGate.shared.wait()
        let images: [SGDBImage]
        do {
            images = try await request(path: "/\(kind.endpoint)/game/\(sgdbID)", query: query)
        } catch SGDBError.notFound {
            images = []
        }
        await SGDBCache.shared.store(images, for: key)
        return images
    }

    /// Resolves the SGDB game id for a Steam app id.
    func gameID(steamAppID: String) async throws -> Int? {
        struct Payload: Decodable { let id: Int }
        do {
            let payload: Payload = try await request(path: "/games/steam/\(steamAppID)")
            return payload.id
        } catch SGDBError.notFound {
            // Unknown app: the picker simply shows nothing.
            return nil
        }
    }

    public static func attribution(for image: SGDBImage) -> String {
        if let name = image.author?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "SteamGridDB · \(name)"
        }
        return "SteamGridDB"
    }

    public static func sourceURL(for image: SGDBImage, kind: SGDBKind) -> String {
        "\(siteURL)/\(kind == .grid ? "grid" : "hero")/\(image.id)"
    }

    // MARK: Transport

    private struct Envelope<T: Decodable>: Decodable {
        let success: Bool
        let data: T?
    }

    private func request<T: Decodable>(path: String, query: [String: String] = [:]) async throws -> T {
        var components = URLComponents(string: Self.baseURL + path)
        if !query.isEmpty {
            components?.queryItems = query
                .map { URLQueryItem(name: $0.key, value: $0.value) }
                .sorted { $0.name < $1.name }
        }
        guard let url = components?.url else {
            throw SGDBError.unavailable("请求地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut
            || error.code == .networkConnectionLost
            || error.code == .cannotConnectToHost
            || error.code == .cannotFindHost
            || error.code == .notConnectedToInternet
            || error.code == .dnsLookupFailed {
            throw SGDBError.offline
        }
        guard let http = response as? HTTPURLResponse else {
            throw SGDBError.decoding("缺少 HTTP 响应")
        }
        switch http.statusCode {
        case 200..<300:
            break
        case 401, 403:
            throw SGDBError.invalidKey
        case 404:
            throw SGDBError.notFound
        case 429:
            throw SGDBError.rateLimited
        default:
            throw SGDBError.unavailable("HTTP \(http.statusCode)")
        }

        let envelope: Envelope<T>
        do {
            envelope = try JSONDecoder().decode(Envelope<T>.self, from: data)
        } catch {
            throw SGDBError.decoding(error.localizedDescription)
        }
        guard envelope.success else {
            // `{"success":false,"errors":[...]}` means "nothing matched".
            throw SGDBError.notFound
        }
        guard let payload = envelope.data else {
            throw SGDBError.decoding("缺少 data")
        }
        return payload
    }
}

// MARK: - Applying a selection

@MainActor
public final class ArtworkService {
    private let store: VeyoraStore

    public init(store: VeyoraStore) {
        self.store = store
    }

    /// Writes the user's choice into the synced artwork fields.
    public func apply(gameID: String, kind: SGDBKind, image: SGDBImage) throws {
        let attribution = SteamGridDBClient.attribution(for: image)
        let source = SteamGridDBClient.sourceURL(for: image, kind: kind)
        _ = try store.updateGame(id: gameID) { game in
            switch kind {
            case .grid: game.coverArtURL = image.url
            case .hero: game.heroArtURL = image.url
            }
            game.artworkAttribution = attribution
            game.artworkSourceURL = source
        }
    }

    /// Clears all four artwork fields, restoring Steam's own artwork.
    public func reset(gameID: String) throws {
        _ = try store.updateGame(id: gameID) { game in
            game.coverArtURL = nil
            game.heroArtURL = nil
            game.artworkAttribution = nil
            game.artworkSourceURL = nil
        }
    }
}
