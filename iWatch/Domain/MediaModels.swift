import Foundation

// MARK: - Core Media Details

struct MediaCommon: Equatable, Sendable {
    let id: Int
    let traktID: Int?
    let title: String
    let overview: String?
    let tagline: String?
    let posterPath: String?
    let backdropPath: String?
    let rating: Double?
    let ratingCount: Int?
    let genres: [String]
    let releaseDate: Date?
}

/// Positive community catalog evidence only; a missing value means unknown.
enum MovieCreditScenes: Equatable, Sendable {
    case midCredits, postCredits, both

    var label: String {
        switch self {
        case .midCredits: "Mid-Credits Scene"
        case .postCredits: "Post-Credits Scene"
        case .both: "Mid- and Post-Credits Scenes"
        }
    }

    var metadataValue: String {
        switch self {
        case .midCredits: "Mid"
        case .postCredits: "Post"
        case .both: "Mid & Post"
        }
    }

    static let metadataCaption = "Scenes"
}

struct MediaSupplementaryDetails: Equatable, Sendable {
    struct Credit: Equatable, Identifiable, Sendable {
        let id: Int
        let name: String
        let subtitle: String?
        let profilePath: String?
        let order: Int?
    }

    struct WatchProvider: Equatable, Identifiable, Sendable {
        let id: Int
        let name: String
        let logoPath: String?
    }

    struct WatchAvailability: Equatable, Sendable {
        let link: URL?
        let stream: [WatchProvider]
        let rent: [WatchProvider]
        let buy: [WatchProvider]
    }

    struct Video: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let key: String
        let site: String
        let type: String
        let official: Bool

        var destinationURL: URL? {
            let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"
            guard site.caseInsensitiveCompare("YouTube") == .orderedSame,
                  key.utf8.count == 11, key.allSatisfy(allowed.contains) else { return nil }
            return URL(string: "https://www.youtube.com/watch?v=\(key)")
        }
    }

    let credits: [Credit]
    let watchAvailability: WatchAvailability?
    let certification: String?
    let videos: [Video]
    var collectionID: Int? = nil
    var seriesCounts: SeriesCounts? = nil
    var creditScenes: MovieCreditScenes? = nil

    struct SeriesCounts: Equatable, Sendable {
        let seasons: Int
        let episodes: Int

        init?(seasons: Int?, episodes: Int?) {
            guard let seasons, seasons > 0, let episodes, episodes > 0 else { return nil }
            self.seasons = seasons
            self.episodes = episodes
        }

        var caption: String { episodes == 1 ? "1 Episode" : "\(episodes) Episodes" }
    }

    private var eligibleTrailers: [Video] {
        videos.filter {
            $0.type.caseInsensitiveCompare("Trailer") == .orderedSame && $0.destinationURL != nil
        }
    }

    var trailer: Video? {
        eligibleTrailers.first(where: \.official) ?? eligibleTrailers.first
    }

    var moreTrailers: [Video] {
        var seen = Set<String>()
        let official = eligibleTrailers.filter { $0.official && seen.insert($0.key).inserted }
        return Array(official.dropFirst())
    }
}

struct MovieDetails: Equatable, Sendable {
    let common: MediaCommon
    let runtimeMinutes: Int?
    var statusRaw: String? = nil
    var releaseCalendar: MovieCatalogCalendar? = nil
    var releaseDayVerified: Bool? = nil
}

struct ShowDetails: Equatable, Sendable {
    struct Season: Equatable, Identifiable, Sendable {
        let id: Int
        let traktID: Int?
        let seasonNumber: Int
        let name: String
        let episodeCount: Int?
        let posterPath: String?
    }
    let common: MediaCommon
    let seasons: [Season]
    let totalEpisodes: Int?
    let nextAirDate: Date?
    let status: String?
}

/// Used for both season rows and the full episode page.
/// Season fetch populates the core only; the details fetch fills `extras`.
// MARK: - Episode Details

struct EpisodeDetails: Equatable, Identifiable, Sendable {
    let id: Int                 // TMDb episode id
    let traktID: Int?
    let showId: Int
    let showTraktID: Int?
    let seasonNumber: Int
    let episodeNumber: Int
    let name: String
    let airDate: Date?
    let airedAt: Date?
    let stillPath: String?
    let overview: String?
    var extras: Extras?

    nonisolated struct Extras: Equatable, Sendable, Codable {
        nonisolated struct Credit: Identifiable, Hashable, Sendable, Codable {
            let id: Int
            let name: String
            let role: String?      // character (cast/guest)
            let job: String?       // crew job (Director, Writer, etc.)
            let profilePath: String?
            let order: Int?          // NEW: TMDb “cast order” for sorting (optional)
        }
        nonisolated struct CreditCard: Identifiable, Equatable, Sendable {
            let id: Int
            let name: String
            var profilePath: String?
            var roles: [String]

            var subtitle: String? { roles.isEmpty ? nil : roles.joined(separator: " · ") }
        }

        var creditCards: [CreditCard] {
            let orderedCast = cast.sorted { ($0.order ?? .max) < ($1.order ?? .max) }
            return Self.creditCards(orderedCredits: orderedCast + guestStars + directors + writers,
                                    additionalCrew: crew)
        }

        static func creditCards(orderedCredits: [Credit], additionalCrew: [Credit]) -> [CreditCard] {
            var cards: [CreditCard] = []
            var positions: [Int: Int] = [:]
            for credit in orderedCredits {
                if positions[credit.id] == nil {
                    positions[credit.id] = cards.count
                    cards.append(.init(id: credit.id, name: credit.name,
                                       profilePath: credit.profilePath, roles: []))
                }
            }

            for credit in orderedCredits + additionalCrew {
                guard let index = positions[credit.id] else { continue }
                if cards[index].profilePath == nil { cards[index].profilePath = credit.profilePath }
                for label in [credit.role, credit.job].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                where !label.isEmpty && !cards[index].roles.contains(label) {
                    cards[index].roles.append(label)
                }
            }
            return cards
        }

        nonisolated struct ExternalIDs: Equatable, Sendable, Codable {
            let imdb: String?
            let tvdb: Int?
            let facebook: String?
            let instagram: String?
            let twitter: String?
        }
        nonisolated struct Video: Identifiable, Equatable, Sendable, Codable {
            let id: String
            let key: String   // YouTube key
            let name: String
            let site: String
            let type: String
        }

        // Core “details-only” fields
        let seasonNumber: Int
        let runtime: Int?
        let voteAverage: Double?
        let voteCount: Int?
        let productionCode: String?

        // Appended blocks
        let cast: [Credit]
        let directors: [Credit]
        let writers: [Credit]
        let guestStars: [Credit]
        let crew: [Credit]           // full crew if you want to show more
        let images: [String]         // still file paths
        let videos: [Video]
        let externalIDs: ExternalIDs
    }

    var ref: EpisodeRef {
        EpisodeRef(
            showId: showId,
            showTraktID: showTraktID,
            season: seasonNumber,
            episode: episodeNumber,
            tmdbID: id,
            traktID: traktID
        )
    }

    var mediaID: MediaID {
        MediaID(kind: .episode, id: id, traktID: traktID)
    }
}

struct EpisodeWatchConfirmation: Identifiable, Equatable, Sendable {
    let target: EpisodeDetails
    let previousEpisodes: [MediaID]

    var id: EpisodeRef { target.ref }
    var episodeLabel: String { "S\(target.seasonNumber) E\(target.episodeNumber)" }
    var totalCount: Int { previousEpisodes.count + 1 }
}

// MARK: - Person Details

struct PersonDetails: Equatable, Sendable {
    enum RoleFilter: String, CaseIterable, Identifiable, Sendable {
        case all = "All Roles"
        case acting = "Acting"
        case directing = "Directing"
        case writing = "Writing"

        var id: Self { self }
    }

    struct Credit: Equatable, Identifiable, Sendable {
        let media: SearchItem
        let role: String?
        let departments: [String]
        let popularity: Double
        let rolesByFilter: [RoleFilter: [String]]

        var id: MediaID { media.mediaID }

        func matches(_ filter: RoleFilter) -> Bool {
            filter == .all || rolesByFilter[filter] != nil
        }

        func subtitle(for filter: RoleFilter) -> String? {
            if filter == .all { return role ?? departments.first }
            return rolesByFilter[filter]?.joined(separator: " • ")
        }
    }

    struct ExternalIDs: Equatable, Sendable {
        let imdb: String?
        let facebook: String?
        let instagram: String?
        let tiktok: String?
        let twitter: String?
        let youtube: String?
    }

    let id: Int
    let name: String
    let biography: String?
    let profilePath: String?
    let knownForDepartment: String?
    let birthday: Date?
    let deathday: Date?
    let placeOfBirth: String?
    let homepage: URL?
    let externalIDs: ExternalIDs
    let knownFor: [Credit]
    let credits: [Credit]
}

// MARK: - Show Progress

struct ShowStatusSnapshot: Codable, Equatable, Sendable {
    enum Bucket: String, Codable, Equatable, Sendable {
        case airing
        case returning
        case ended
    }

    let bucket: Bucket
    let nextAirDate: Date?

    static func isEnded(catalogStatus: String?) -> Bool {
        let status = (catalogStatus ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["ended", "canceled", "cancelled"].contains(status)
    }
}

struct ShowProgress: Codable, Equatable, Sendable {
    struct NextEpisode: Codable, Equatable, Sendable {
        let tmdbID: Int
        let traktID: Int?
        let season: Int
        let episode: Int
        let airDate: Date?
        let airedAt: Date?
        let stillPath: String?
        let name: String?

        nonisolated init(
            tmdbID: Int,
            traktID: Int?,
            season: Int,
            episode: Int,
            airDate: Date?,
            airedAt: Date?,
            stillPath: String? = nil,
            name: String? = nil
        ) {
            self.tmdbID = tmdbID
            self.traktID = traktID
            self.season = season
            self.episode = episode
            self.airDate = airDate
            self.airedAt = airedAt
            self.stillPath = stillPath
            self.name = name
        }
    }

    let watchedEpisodeKeys: Set<String>
    let watchedCount: Int
    let totalEpisodes: Int?
    let remainingReleased: Int
    let nextEpisode: NextEpisode?
    let nextUpcomingEpisode: NextEpisode?
    let mostRecentWatchedSeason: Int?

    var watchedReleasedCount: Int? = nil
    // Older snapshots omit this optional evidence. Fresh readers distinguish
    // a known provider total from the number of locally cached episodes.
    var hasVerifiedTotal: Bool? = nil

    var isComplete: Bool {
        hasVerifiedTotal != false && remainingReleased == 0
            && (totalEpisodes.map { $0 > 0 && watchedCount >= $0 } ?? false)
    }
}

// MARK: - Library State

enum ShowDisposition: String, Codable, Equatable, Sendable {
    case active
    case stopped
}

enum MovieLifecycle: Equatable, Sendable {
    case available
    case watchlisted
    case watched(playCount: Int, lastWatchedAt: Date)
}

enum ShowLifecycle: Equatable, Sendable {
    case available
    case watchlisted
    case watching
    case caughtUp
    case completed
    case stopped

    static func resolve(disposition: ShowDisposition, isInWatchlist: Bool,
                        ended: Bool, progress: ShowProgress?) -> Self {
        if disposition == .stopped { return .stopped }
        guard let progress, progress.watchedCount > 0 else {
            return isInWatchlist ? .watchlisted : .available
        }
        if ended && progress.isComplete { return .completed }
        return progress.remainingReleased == 0 ? .caughtUp : .watching
    }
}

// MARK: - Library Items

struct WatchHistoryItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let mediaID: MediaID
    let showID: MediaID?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let watchedAt: Date
}

nonisolated enum MovieReleaseStatus: String, Codable, Sendable {
    case released, unreleased, cancelled

    init?(catalogStatus: String?) {
        switch catalogStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "released": self = .released
        case "planned", "in production", "post production", "post-production": self = .unreleased
        case "canceled", "cancelled": self = .cancelled
        default: return nil
        }
    }
}

/// A TMDB movie schedule is a civil day, not a time zone instant.
nonisolated struct MovieCatalogCalendar: Codable, Equatable, Sendable {
    let catalogDay: String?
    let publicDaysByRegion: [String: String]

    static var currentRegion: String { Locale.current.region?.identifier ?? "US" }

    static func dayPrefix(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let day = String(raw.prefix(10))
        guard date(for: day, timeZone: TimeZone(secondsFromGMT: 0)!) != nil else { return nil }
        return day
    }

    private static func date(for day: String, timeZone: TimeZone) -> Date? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy({ (48...57).contains($0) }) }),
              let year = Int(parts[0]), year > 0, let month = Int(parts[1]), let number = Int(parts[2])
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: number, hour: 12))
        else { return nil }
        let checked = calendar.dateComponents([.year, .month, .day], from: date)
        return checked.year == year && checked.month == month && checked.day == number ? date : nil
    }

    func releaseDay(regionCode: String = Self.currentRegion) -> String? {
        Self.dayPrefix(publicDaysByRegion[regionCode.uppercased()]) ?? Self.dayPrefix(catalogDay)
    }

    func releaseDate(regionCode: String = Self.currentRegion, timeZone: TimeZone = .current) -> Date? {
        releaseDay(regionCode: regionCode).flatMap { Self.date(for: $0, timeZone: timeZone) }
    }
}

/// Versioned movie-only metadata encoded in the existing optional status slot.
/// Show records still retain their plain provider status.
nonisolated struct MovieCatalogReleaseEvidence: Codable, Equatable {
    private static let prefix = "movie-release-v1:"
    let hasVerifiedDay: Bool
    let providerStatus: String?
    let releaseCalendar: MovieCatalogCalendar?

    init(hasVerifiedDay: Bool, providerStatus: String?, releaseCalendar: MovieCatalogCalendar? = nil) {
        self.hasVerifiedDay = hasVerifiedDay
        self.providerStatus = providerStatus
        self.releaseCalendar = releaseCalendar
    }

    init(stored: String?) {
        if let stored, stored.hasPrefix(Self.prefix) {
            let body = Data(stored.dropFirst(Self.prefix.count).utf8)
            self = (try? JSONDecoder().decode(Self.self, from: body))
                ?? Self(hasVerifiedDay: false, providerStatus: nil)
        } else {
            // Dates already in an older store may come from a Trakt year.
            self.init(hasVerifiedDay: false, providerStatus: stored)
        }
    }

    var stored: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return Self.prefix + String(decoding: data, as: UTF8.self)
    }

    /// Recover day precision for legacy Gregorian catalog rows without rewriting the store.
    /// The legacy Trakt year writer used local New Year midnight; it can appear on
    /// December 31 or January 1 after crossing time zones. Never infer precision for
    /// those ambiguous instants, or override an explicit versioned "no day" record.
    static func hasUsableDay(
        date: Date?, stored: String?, importCalendar: Calendar = .current
    ) -> Bool {
        guard let date else { return false }
        if stored?.hasPrefix(prefix) == true {
            return Self(stored: stored).hasVerifiedDay
        }
        guard [.gregorian, .iso8601].contains(importCalendar.identifier) else { return false }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = utc.dateComponents([.month, .day], from: date)
        return !((parts.month == 12 && parts.day == 31) || (parts.month == 1 && parts.day == 1))
    }

    /// Library, detail and reminders use the same regional civil day. A
    /// legacy year is not a confirmed date.
    func verifiedDate(cachedDate: Date?, stored: String?) -> Date? {
        releaseCalendar?.releaseDate()
            ?? (Self.hasUsableDay(date: cachedDate, stored: stored) ? cachedDate : nil)
    }

    static func preservingDay(_ cached: Date?, fromTraktYear year: Int?, calendar: Calendar = .current) -> Date? {
        cached ?? year.flatMap { calendar.date(from: DateComponents(year: $0)) }
    }

    static func preferredMetadata(
        first: (date: Date?, status: String?), second: (date: Date?, status: String?)
    ) -> (date: Date?, status: String?) {
        let firstVerified = hasUsableDay(date: first.date, stored: first.status)
        let secondVerified = hasUsableDay(date: second.date, stored: second.status)
        if firstVerified && secondVerified {
            return (first.date ?? .distantPast) >= (second.date ?? .distantPast) ? first : second
        }
        if firstVerified { return first }
        if secondVerified { return second }
        return (max(first.date ?? .distantPast, second.date ?? .distantPast) == .distantPast
                ? nil : max(first.date ?? .distantPast, second.date ?? .distantPast), first.status ?? second.status)
    }
}

nonisolated enum MovieReleaseTiming: Equatable {
    case datedUpcoming(Date)
    case yearOnlyUpcoming(Int)
    case undatedUpcoming
    case released
    case unknown

    init(date: Date?, status: MovieReleaseStatus?, now: Date, calendar: Calendar, yearHint: Int? = nil) {
        if status == .cancelled {
            self = .unknown
        } else if let date, calendar.startOfDay(for: date) >= calendar.startOfDay(for: now) {
            self = .datedUpcoming(date)
        } else if status == .released {
            self = .released
        } else if let yearHint,
                  status == .unreleased || yearHint > calendar.component(.year, from: now) {
            self = .yearOnlyUpcoming(yearHint)
        } else if status == .unreleased {
            self = .undatedUpcoming
        } else if date != nil {
            self = .released
        } else {
            self = .unknown
        }
    }

    func label(now: Date, calendar: Calendar, yearHint: Int? = nil) -> String? {
        switch self {
        case let .datedUpcoming(date):
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
            if days == 0 { return "Today" }
            if days == 1 { return "In 1 day" }
            if days < 7 { return "In \(days) days" }
            var format = Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
            if calendar.isDate(date, equalTo: now, toGranularity: .year) {
                format = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
            }
            return date.formatted(format)
        case let .yearOnlyUpcoming(year): return String(year)
        case .undatedUpcoming: return "TBA"
        case .unknown: return yearHint.map(String.init) ?? "TBA"
        case .released: return nil
        }
    }
}

/// Reloads caused by the metadata fetch itself must share the same budget.
nonisolated struct MovieReleaseLookupThrottle {
    static let maximumBatchSize = 6
    private var lastBatchAt: Date?

    mutating func reserveBatch(candidateCount: Int, at now: Date) -> Bool {
        guard candidateCount > 0 else { return false }
        if let lastBatchAt, (0..<600).contains(now.timeIntervalSince(lastBatchAt)) { return false }
        lastBatchAt = now
        return true
    }
}

nonisolated struct MovieWatchlistReleaseGroups {
    var comingUp: [LibraryMovieItem] = []
    var toWatch: [LibraryMovieItem] = []
    var unknown: [LibraryMovieItem] = []

    init(items: [LibraryMovieItem], now: Date, calendar: Calendar) {
        var dated: [(LibraryMovieItem, Date)] = []
        var yearOnly: [LibraryMovieItem] = []
        var undated: [LibraryMovieItem] = []
        for item in items where !item.isCatalogUnavailable {
            switch MovieReleaseTiming(date: item.verifiedReleaseDate, status: item.releaseStatus, now: now,
                                      calendar: calendar, yearHint: item.releaseYearHint(in: calendar)) {
            case let .datedUpcoming(date): dated.append((item, date))
            case .yearOnlyUpcoming: yearOnly.append(item)
            case .undatedUpcoming: undated.append(item)
            case .released: toWatch.append(item)
            case .unknown: unknown.append(item)
            }
        }
        comingUp = dated.enumerated().sorted {
            let first = calendar.startOfDay(for: $0.element.1)
            let second = calendar.startOfDay(for: $1.element.1)
            return first == second ? $0.offset < $1.offset : first < second
        }.map { $0.element.0 } + yearOnly + undated
    }
}

struct LibraryMovieItem: Codable, Identifiable, Equatable, Sendable {
    let mediaID: MediaID
    let title: String
    let posterPath: String?
    let releaseDate: Date?
    let listedAt: Date?
    let isInWatchlist: Bool
    let playCount: Int
    let lastWatchedAt: Date?
    var catalogUnavailable: Bool? = nil
    var releaseStatus: MovieReleaseStatus? = nil
    var releaseDayVerified: Bool? = nil
    var releaseCalendar: MovieCatalogCalendar? = nil

    var verifiedReleaseDate: Date? {
        releaseCalendar?.releaseDate() ?? (releaseDayVerified == true ? releaseDate : nil)
    }

    func releaseYearHint(in calendar: Calendar) -> Int? {
        guard verifiedReleaseDate == nil, let releaseDate else { return nil }
        return calendar.component(.year, from: releaseDate)
    }

    var isCatalogUnavailable: Bool { catalogUnavailable == true }
    var id: Int { mediaID.id }

    var isWatched: Bool { playCount > 0 }

    var lifecycle: MovieLifecycle {
        if isInWatchlist { return .watchlisted }
        if let lastWatchedAt, playCount > 0 {
            return .watched(playCount: playCount, lastWatchedAt: lastWatchedAt)
        }
        return .available
    }
}

struct LibraryShowItem: Codable, Identifiable, Equatable, Sendable {
    let mediaID: MediaID
    let title: String
    let posterPath: String?
    let status: ShowStatusSnapshot
    let progress: ShowProgress
    let isInWatchlist: Bool
    let disposition: ShowDisposition
    let listedAt: Date?
    let lastWatchedAt: Date?
    let needsProgressEnrichment: Bool

    var id: Int { mediaID.id }

    var lifecycle: ShowLifecycle {
        ShowLifecycle.resolve(disposition: disposition, isInWatchlist: isInWatchlist,
                              ended: status.bucket == .ended, progress: progress)
    }
}

struct ShowLibrarySnapshot: Equatable, Sendable {
    let all: [LibraryShowItem]
    let continueWatching: [LibraryShowItem]
    let comingUp: [LibraryShowItem]
    let watchlist: [LibraryShowItem]
    let caughtUp: [LibraryShowItem]
    let completed: [LibraryShowItem]

    static let empty = ShowLibrarySnapshot(items: [])

    init(items: [LibraryShowItem], referenceDate: Date = .now, calendar: Calendar = .current) {
        all = items
        continueWatching = items
            .filter { $0.lifecycle == .watching }
            .sorted {
                ($0.lastWatchedAt ?? .distantPast) > ($1.lastWatchedAt ?? .distantPast)
            }
        let startOfToday = calendar.startOfDay(for: referenceDate)
        comingUp = items
            .filter {
                guard $0.disposition == .active, $0.status.bucket != .ended else { return false }
                guard let nextAirDate = $0.status.nextAirDate else { return false }
                return calendar.startOfDay(for: nextAirDate) >= startOfToday
            }
            .sorted {
                ($0.status.nextAirDate ?? .distantFuture) <
                    ($1.status.nextAirDate ?? .distantFuture)
            }
        watchlist = items
            .filter { $0.lifecycle == .watchlisted }
            .sorted { ($0.listedAt ?? .distantPast) > ($1.listedAt ?? .distantPast) }
        completed = items
            .filter { $0.lifecycle == .completed }
            .sorted { ($0.lastWatchedAt ?? .distantPast) > ($1.lastWatchedAt ?? .distantPast) }
        let completedIDs = Set(completed.map(\.id))
        caughtUp = items
            .filter {
                $0.lifecycle == .caughtUp &&
                    !completedIDs.contains($0.id)
            }
            .sorted {
                let lhsAirDate = $0.status.nextAirDate ?? .distantFuture
                let rhsAirDate = $1.status.nextAirDate ?? .distantFuture
                if lhsAirDate != rhsAirDate { return lhsAirDate < rhsAirDate }
                return ($0.lastWatchedAt ?? .distantPast) > ($1.lastWatchedAt ?? .distantPast)
            }
    }
}

// Counts describe the current local library, not confirmed cloud uploads.
struct LibraryCounts: Equatable, Sendable {
    let watchlistMovies: Int
    let watchlistShows: Int
    let watchedPlays: Int
    let showsInProgress: Int

    var watchlistDescription: String {
        guard watchlistMovies + watchlistShows > 0 else { return "No items yet" }
        return "\(watchlistMovies.formatted()) \(watchlistMovies == 1 ? "movie" : "movies") · \(watchlistShows.formatted()) \(watchlistShows == 1 ? "show" : "shows")"
    }
    var historyDescription: String {
        watchedPlays == 0 ? "No watched plays yet" : "\(watchedPlays.formatted()) \(watchedPlays == 1 ? "play" : "plays")"
    }
    var progressDescription: String {
        showsInProgress == 0 ? "No shows in progress" : "\(showsInProgress.formatted()) \(showsInProgress == 1 ? "show" : "shows") in progress"
    }
}

struct MovieCollection: Equatable, Sendable {
    struct Part: Equatable, Identifiable, Sendable {
        let id: Int
        let title: String
        let posterPath: String?
        let releaseDay: String?

        var mediaID: MediaID { MediaID(kind: .movie, id: id) }

        func releaseLabel(today: String) -> String {
            guard let releaseDay else { return "TBA" }
            if releaseDay > today { return "Upcoming · " + String(releaseDay.prefix(4)) }
            return String(releaseDay.prefix(4))
        }
    }

    let name: String
    let parts: [Part]

    func actionableFilmCount(for movieID: Int) -> Int? {
        guard parts.count > 1, parts.contains(where: { $0.id == movieID }) else { return nil }
        return parts.count
    }

    func otherMovies(excluding movieID: Int) -> [Part] {
        parts.filter { $0.id != movieID }
    }
}
