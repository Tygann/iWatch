import Foundation

/// The extension reads only these bounded display records, never the library or account store.
nonisolated struct LibraryWidgetSnapshot: Codable, Equatable, Sendable {
    static let appGroup = "group.com.tyler.iWatch"
    static let fileName = "library-widgets-v1.json"
    static let continueKind = "iWatchContinueWatching"
    static let comingUpKind = "iWatchComingUp"
    static let limit = 3
    static let empty = Self(continuing: [], upcoming: [])

    let continuing: [Row]
    let upcoming: [Row]

    struct Row: Codable, Equatable, Identifiable, Sendable {
        let title: String
        let subtitle: String?
        let route: Route
        let releaseDate: Date?
        var artworkKey: String? = nil
        var poster: Data? = nil

        var id: Route { route }
    }

    enum Route: Hashable, Codable, Sendable {
        case shows
        case show(id: Int, traktID: Int?)
        case episode(showID: Int, showTraktID: Int?, season: Int, number: Int, tmdbID: Int?, traktID: Int?)

        private static let scheme = "iwatch-widget"

        var url: URL {
            var parts = URLComponents()
            parts.scheme = Self.scheme
            parts.host = "library"
            var fields: [(String, Int?)] = []
            switch self {
            case .shows:
                parts.path = "/shows"
            case let .show(id, traktID):
                parts.path = "/show"
                fields = [("show", id), ("showTrakt", traktID)]
            case let .episode(showID, showTraktID, season, number, tmdbID, traktID):
                parts.path = "/episode"
                fields = [("show", showID), ("showTrakt", showTraktID), ("season", season),
                          ("episode", number), ("tmdb", tmdbID), ("trakt", traktID)]
            }
            if !fields.isEmpty {
                parts.queryItems = fields.compactMap { name, value in
                    value.map { URLQueryItem(name: name, value: String($0)) }
                }
            }
            return parts.url!
        }

        init?(url: URL) {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  parts.scheme == Self.scheme, parts.host == "library",
                  parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil else { return nil }
            var fields: [String: Int] = [:]
            for item in parts.queryItems ?? [] {
                guard let value = item.value.flatMap(Int.init),
                      fields.updateValue(value, forKey: item.name) == nil else { return nil }
            }
            if parts.path == "/shows", fields.isEmpty {
                self = .shows
                return
            }
            guard let show = fields["show"], show > 0 || (fields["showTrakt"] ?? 0) > 0,
                  fields["showTrakt"].map({ $0 > 0 }) ?? true else { return nil }
            switch parts.path {
            case "/show":
                guard Set(fields.keys).isSubset(of: ["show", "showTrakt"]) else { return nil }
                self = .show(id: show, traktID: fields["showTrakt"])
            case "/episode":
                guard Set(fields.keys).isSubset(of: ["show", "showTrakt", "season", "episode", "tmdb", "trakt"]),
                      let season = fields["season"], season >= 0,
                      let number = fields["episode"], number > 0,
                      fields["tmdb"].map({ $0 > 0 }) ?? true,
                      fields["trakt"].map({ $0 > 0 }) ?? true else { return nil }
                self = .episode(showID: show, showTraktID: fields["showTrakt"], season: season,
                                number: number, tmdbID: fields["tmdb"], traktID: fields["trakt"])
            default:
                return nil
            }
        }
    }

    static func read(from directory: URL) -> Self? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              data.count <= 800_000 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func write(to directory: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= 800_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: directory.appendingPathComponent(Self.fileName), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
