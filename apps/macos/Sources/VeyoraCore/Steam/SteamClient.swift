import Foundation

// MARK: - Errors

/// Steam Web API failures. The API key never appears in a message.
public enum SteamError: Error, LocalizedError, Sendable, Equatable {
    case invalidSteamID
    case invalidKeyFormat
    case invalidKey
    case privateProfile
    case unknownUser
    case emptyLibrary
    case rateLimited
    case offline
    case unavailable(String)
    case decoding(String)
    case detailsUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidSteamID: return "SteamID 必须是 17 位数字"
        case .invalidKeyFormat: return "Steam API Key 必须是 32 位十六进制字符"
        case .invalidKey: return "API Key 无效或已撤销"
        case .privateProfile: return "无法读取游戏库：Steam 资料可能为私有"
        case .unknownUser: return "找不到这个 SteamID，或资料不可见"
        case .emptyLibrary: return "这个账号没有可导入的游戏"
        case .rateLimited: return "Steam 限流，请稍后再试"
        case .offline: return "网络不可用，请检查连接"
        case .unavailable(let message): return "Steam 暂时不可用：\(message)"
        case .decoding(let message): return "Steam 响应无法解析：\(message)"
        case .detailsUnavailable: return "Steam 没有提供该游戏的商店信息"
        }
    }

    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .offline, .unavailable, .detailsUnavailable: return true
        default: return false
        }
    }
}

// MARK: - Wire models

public struct SteamProfile: Codable, Sendable, Equatable {
    public var steamID: String
    public var personaName: String
    public var avatarURL: String?
    public var profileURL: String?

    public init(steamID: String, personaName: String, avatarURL: String? = nil, profileURL: String? = nil) {
        self.steamID = steamID
        self.personaName = personaName
        self.avatarURL = avatarURL
        self.profileURL = profileURL
    }

    private enum CodingKeys: String, CodingKey {
        case steamID = "steamid"
        case personaName = "personaname"
        case avatarURL = "avatarfull"
        case profileURL = "profileurl"
    }
}

public struct SteamOwnedGame: Codable, Sendable, Equatable {
    public var appID: Int
    public var name: String?
    public var playtimeForever: Int
    public var playtimeTwoWeeks: Int?
    public var rtimeLastPlayed: Int64?
    public var iconURL: String?

    public init(
        appID: Int,
        name: String? = nil,
        playtimeForever: Int = 0,
        playtimeTwoWeeks: Int? = nil,
        rtimeLastPlayed: Int64? = nil,
        iconURL: String? = nil
    ) {
        self.appID = appID
        self.name = name
        self.playtimeForever = playtimeForever
        self.playtimeTwoWeeks = playtimeTwoWeeks
        self.rtimeLastPlayed = rtimeLastPlayed
        self.iconURL = iconURL
    }

    private enum CodingKeys: String, CodingKey {
        case appID = "appid"
        case name
        case playtimeForever = "playtime_forever"
        case playtimeTwoWeeks = "playtime_2weeks"
        case rtimeLastPlayed = "rtime_last_played"
        case iconURL = "img_icon_url"
    }
}

public struct SteamGenre: Codable, Sendable, Equatable {
    public var id: String
    public var description: String
}

public struct SteamReleaseDate: Codable, Sendable, Equatable {
    public var comingSoon: Bool
    public var date: String

    private enum CodingKeys: String, CodingKey {
        case comingSoon = "coming_soon"
        case date
    }
}

public struct SteamAppDetails: Codable, Sendable, Equatable {
    public var type: String?
    public var name: String?
    public var headerImage: String?
    public var genres: [SteamGenre]?
    public var releaseDate: SteamReleaseDate?

    private enum CodingKeys: String, CodingKey {
        case type
        case name
        case headerImage = "header_image"
        case genres
        case releaseDate = "release_date"
    }

    public init(
        type: String? = nil,
        name: String? = nil,
        headerImage: String? = nil,
        genres: [SteamGenre]? = nil,
        releaseDate: SteamReleaseDate? = nil
    ) {
        self.type = type
        self.name = name
        self.headerImage = headerImage
        self.genres = genres
        self.releaseDate = releaseDate
    }
}

// MARK: - Client

/// Thin Steam Web API client. Credentials are passed per call and never logged.
public struct SteamClient: Sendable {
    public let apiKey: String
    private let session: URLSession

    public init(apiKey: String, session: URLSession = SteamClient.makeSession()) {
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

    public static func isValidSteamID(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 17 else { return false }
        return trimmed.allSatisfy { $0.isNumber }
    }

    public static func isValidAPIKey(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 32 else { return false }
        return trimmed.allSatisfy { $0.isHexDigit }
    }

    public static func validate(steamID: String, apiKey: String) throws {
        guard isValidSteamID(steamID) else { throw SteamError.invalidSteamID }
        guard isValidAPIKey(apiKey) else { throw SteamError.invalidKeyFormat }
    }

    // MARK: Requests

    public func profile(steamID: String) async throws -> SteamProfile {
        try Self.validate(steamID: steamID, apiKey: apiKey)
        let data = try await get(
            host: "https://api.steampowered.com",
            path: "/ISteamUser/GetPlayerSummaries/v2/",
            query: ["key": apiKey, "steamids": steamID, "format": "json"]
        )
        struct Envelope: Decodable {
            struct Response: Decodable { let players: [SteamProfile]? }
            let response: Response
        }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw SteamError.decoding(error.localizedDescription)
        }
        guard let player = envelope.response.players?.first else {
            throw SteamError.unknownUser
        }
        return player
    }

    public func ownedGames(steamID: String) async throws -> [SteamOwnedGame] {
        try Self.validate(steamID: steamID, apiKey: apiKey)
        let data = try await get(
            host: "https://api.steampowered.com",
            path: "/IPlayerService/GetOwnedGames/v1/",
            query: [
                "key": apiKey,
                "steamid": steamID,
                "include_appinfo": "1",
                "include_played_free_games": "1",
                "format": "json",
            ]
        )
        struct Envelope: Decodable {
            struct Response: Decodable {
                let gameCount: Int?
                let games: [SteamOwnedGame]?

                private enum CodingKeys: String, CodingKey {
                    case gameCount = "game_count"
                    case games
                }
            }
            let response: Response
        }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw SteamError.decoding(error.localizedDescription)
        }
        // Private profiles return `{}`: no game_count at all.
        guard envelope.response.gameCount != nil else {
            throw SteamError.privateProfile
        }
        return envelope.response.games ?? []
    }

    /// Store metadata. Returns nil when Steam has no store entry for the app.
    public func appDetails(appID: String, language: String = "english") async throws -> SteamAppDetails? {
        guard let appID = appID.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else {
            throw SteamError.detailsUnavailable
        }
        let data = try await get(
            host: "https://store.steampowered.com",
            path: "/api/appdetails",
            query: ["appids": appID, "l": language, "filters": "basic,genres,release_date"]
        )
        struct Entry: Decodable {
            let success: Bool
            let data: SteamAppDetails?
        }
        let decoded: [String: Entry]
        do {
            decoded = try JSONDecoder().decode([String: Entry].self, from: data)
        } catch {
            throw SteamError.decoding(error.localizedDescription)
        }
        guard let entry = decoded[appID], entry.success, let details = entry.data else {
            return nil
        }
        return details
    }

    // MARK: Transport

    private func get(host: String, path: String, query: [String: String]) async throws -> Data {
        var components = URLComponents(string: host + path)
        components?.queryItems = query
            .map { URLQueryItem(name: $0.key, value: $0.value) }
            .sorted { $0.name < $1.name }
        guard let url = components?.url else {
            throw SteamError.unavailable("请求地址无效")
        }

        var attempt = 0
        while true {
            attempt += 1
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError {
                if Self.isRetryable(error) && attempt < 3 {
                    try await Task.sleep(for: .milliseconds(600 * attempt))
                    continue
                }
                throw SteamError.offline
            }
            guard let http = response as? HTTPURLResponse else {
                throw SteamError.decoding("缺少 HTTP 响应")
            }
            switch http.statusCode {
            case 200..<300:
                return data
            case 401, 403:
                throw SteamError.invalidKey
            case 429:
                if attempt < 3 {
                    try await Task.sleep(for: .milliseconds(1200 * attempt))
                    continue
                }
                throw SteamError.rateLimited
            case 400:
                // GetOwnedGames answers 400 for a malformed SteamID.
                throw SteamError.invalidSteamID
            default:
                if http.statusCode >= 500 && attempt < 3 {
                    try await Task.sleep(for: .milliseconds(600 * attempt))
                    continue
                }
                throw SteamError.unavailable("HTTP \(http.statusCode)")
            }
        }
    }

    private static func isRetryable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
             .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
