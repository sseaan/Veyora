import Foundation

/// Steam serves two artworks for the same app: a wide `library_hero` for
/// backdrops and a portrait `library_600x900` for shelves. Storing one URL and
/// deriving the other keeps the record schema simple while letting cards show
/// the full poster instead of a cropped slice of the hero art.
public enum ArtworkURL {
    static let cdn = "https://cdn.cloudflare.steamstatic.com/steam/apps"

    /// The portrait poster used by library cards and detail thumbnails.
    public static func portrait(from url: String?) -> String? {
        guard let url, !url.isEmpty else { return nil }
        guard let appID = steamAppID(url) else { return url }
        return "\(cdn)/\(appID)/library_600x900.jpg"
    }

    /// The wide hero art used behind the detail header.
    public static func hero(from url: String?) -> String? {
        guard let url, !url.isEmpty else { return nil }
        guard let appID = steamAppID(url) else { return url }
        return "\(cdn)/\(appID)/library_hero.jpg"
    }

    /// Extracts the app id from any Steam artwork or store URL.
    public static func steamAppID(_ url: String) -> String? {
        for marker in ["/steam/apps/", "/images/apps/"] {
            guard let range = url.range(of: marker) else { continue }
            let rest = url[range.upperBound...]
            let digits = rest.prefix { $0.isNumber }
            if !digits.isEmpty { return String(digits) }
        }
        return nil
    }
}

public extension Game {
    /// A user-selected cover wins over the artwork supplied by the importer.
    var portraitCoverURL: String? {
        if let coverArtURL, !coverArtURL.isEmpty { return coverArtURL }
        return ArtworkURL.portrait(from: coverURL)
    }

    var heroCoverURL: String? {
        if let heroArtURL, !heroArtURL.isEmpty { return heroArtURL }
        return ArtworkURL.hero(from: coverURL)
    }
}
