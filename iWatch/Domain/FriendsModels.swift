import Foundation

nonisolated struct FriendCard: Decodable, Equatable, Identifiable, Sendable {
    let id: UUID
    let handle: String
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case id, handle
        case displayName = "display_name"
    }
}

nonisolated struct FriendConnection: Decodable, Equatable, Identifiable, Sendable {
    enum Direction: String, Decodable, Sendable {
        case incoming, outgoing, friend
    }

    let id: UUID
    let personID: UUID
    let handle: String
    let displayName: String
    let direction: Direction

    enum CodingKeys: String, CodingKey {
        case id, handle, direction
        case personID = "person_id"
        case displayName = "display_name"
    }
}

nonisolated struct FriendInvite: Decodable, Equatable, Sendable {
    static let host = "tylerkeegan.com"
    static let path = "/iwatch/friends/invite/"
    let token: String

    var url: URL? {
        guard Self.validToken(token) else { return nil }
        return URL(string: "https://\(Self.host)\(Self.path)\(token)")
    }

    static func token(from value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if validToken(trimmed.lowercased()) { return trimmed.lowercased() }
        return URL(string: trimmed).flatMap(token(from:))
    }

    static func token(from url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        let prefix: String
        if parts.scheme?.lowercased() == "https", parts.host?.lowercased() == Self.host {
            prefix = path
        } else if parts.scheme?.lowercased() == "iwatch-friends", parts.host?.lowercased() == "invite" {
            prefix = "/"
        } else {
            return nil
        }
        guard parts.percentEncodedPath.hasPrefix(prefix) else { return nil }
        let token = String(parts.percentEncodedPath.dropFirst(prefix.count))
        return validToken(token) ? token : nil
    }

    private static func validToken(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

nonisolated struct FriendCardLink: Decodable, Equatable, Sendable {
    static let path = "/iwatch/friends/card/"
    let token: String

    var url: URL? {
        guard Self.valid(token) else { return nil }
        return URL(string: "https://\(FriendInvite.host)\(Self.path)\(token)")
    }

    static func token(from url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        let prefix: String
        if parts.scheme?.lowercased() == "https", parts.host?.lowercased() == FriendInvite.host {
            prefix = path
        } else if parts.scheme?.lowercased() == "iwatch-friends", parts.host?.lowercased() == "card" {
            prefix = "/"
        } else {
            return nil
        }
        guard parts.percentEncodedPath.hasPrefix(prefix) else { return nil }
        let token = String(parts.percentEncodedPath.dropFirst(prefix.count))
        return valid(token) ? token : nil
    }

    private static func valid(_ token: String) -> Bool {
        token.utf8.count == 32 && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

nonisolated enum FriendHandle {
    static func normalized(_ input: String) -> String? { normalized(input, minimum: 3) }

    static func normalizedPrefix(_ input: String) -> String? { normalized(input, minimum: 2) }

    private static func normalized(_ input: String, minimum: Int) -> String? {
        var handle = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if handle.hasPrefix("@") { handle.removeFirst() }
        let alphanumeric: (UInt8) -> Bool = {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
        let bytes = handle.utf8
        guard (minimum...24).contains(bytes.count), let first = bytes.first, alphanumeric(first),
              bytes.allSatisfy({ alphanumeric($0) || $0 == 95 }) else { return nil }
        return handle.lowercased()
    }
}

nonisolated struct FriendWatch: Codable, Equatable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case movie, episode }

    let kind: Kind
    let tmdbID: Int
    let season: Int
    let episode: Int
    let watchedAt: Date

    enum CodingKeys: String, CodingKey {
        case kind = "media_kind"
        case tmdbID = "tmdb_id"
        case season, episode
        case watchedAt = "watched_at"
    }

    var id: Self { self }
    var catalogID: MediaID { MediaID(kind: kind == .movie ? .movie : .show, id: tmdbID) }

    static func snapshot(_ history: [WatchHistoryItem], limit: Int = 100) -> [Self] {
        let ordered = history.sorted {
            if $0.watchedAt != $1.watchedAt { return $0.watchedAt > $1.watchedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        guard limit > 0 else { return [] }
        var result: [Self] = []
        var seen = Set<Self>()
        for event in ordered {
            guard let item = Self(event), seen.insert(item).inserted else { continue }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(Kind.self, forKey: .kind)
        tmdbID = try values.decode(Int.self, forKey: .tmdbID)
        season = try values.decode(Int.self, forKey: .season)
        episode = try values.decode(Int.self, forKey: .episode)
        let timestamp = try values.decode(String.self, forKey: .watchedAt)
        guard let parsed = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
                ?? (try? Date.ISO8601FormatStyle().parse(timestamp)) else {
            throw DecodingError.dataCorruptedError(forKey: .watchedAt, in: values,
                                                   debugDescription: "Invalid watch timestamp")
        }
        watchedAt = parsed
    }

    private init?(_ event: WatchHistoryItem) {
        let tmdbID: Int
        switch event.mediaID.kind {
        case .movie:
            tmdbID = event.mediaID.tmdbID
            kind = .movie
            season = 0
            episode = 0
        case .episode:
            guard let show = event.showID, let season = event.seasonNumber, let episode = event.episodeNumber,
                  season >= 0, episode > 0 else { return nil }
            tmdbID = show.tmdbID
            kind = .episode
            self.season = season
            self.episode = episode
        case .show, .person:
            return nil
        }
        guard tmdbID > 0 else { return nil }
        self.tmdbID = tmdbID
        self.watchedAt = event.watchedAt
    }
}
