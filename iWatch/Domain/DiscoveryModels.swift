import Foundation

enum DiscoveryCollection: String, CaseIterable, Identifiable, Sendable {
    case trending
    case popular
    case topRated
    case nowPlaying
    case upcoming
    case airingThisWeek

    var id: String { rawValue }

    func title(for kind: MediaKind) -> String {
        switch self {
        case .trending: "Trending"
        case .popular: "Popular"
        case .topRated: "Top Rated"
        case .nowPlaying: "Now Playing"
        case .upcoming: "Upcoming"
        case .airingThisWeek: "Airing This Week"
        }
    }

    static func collections(for kind: MediaKind) -> [DiscoveryCollection] {
        switch kind {
        case .movie: [.trending, .nowPlaying, .upcoming, .popular, .topRated]
        case .show: [.trending, .airingThisWeek, .popular, .topRated]
        case .episode, .person: []
        }
    }
}

struct DiscoveryProvider: Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let logoPath: String?
    let displayPriority: Int
}

enum ProviderOfferType: String, CaseIterable, Identifiable, Sendable {
    case stream
    case rent
    case buy

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var tmdbValue: String {
        switch self {
        case .stream: "flatrate|free|ads"
        case .rent: "rent"
        case .buy: "buy"
        }
    }
}

extension DiscoveryProvider {
    static func featuredFirst(_ providers: [Self], featuredIDs: [Int]) -> [Self] {
        let byID = Dictionary(providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<Int>()
        return (featuredIDs.compactMap { byID[$0] } + providers).filter { seen.insert($0.id).inserted }
    }
}

struct ProviderReleaseWindow: Equatable, Sendable {
    let start: String
    let end: String

    static func last30Days(now: Date = .now, timeZone: TimeZone = .current) -> Self {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return .init(start: formatter.string(from: start), end: formatter.string(from: today))
    }

    func contains(_ date: String) -> Bool {
        MovieCatalogCalendar.dayPrefix(date) == date && start <= date && date <= end
    }
}

/// A discovery rail can show already verified results while some release
/// evidence is unavailable. Never classify unknown dates as released/upcoming.
struct DiscoveryRailResult: Sendable {
    let items: [SearchItem]
    let unresolvedCount: Int
}

struct ProviderDatedItem: Sendable {
    let item: SearchItem
    let date: String
}

struct ProviderDiscoveryPage: Sendable {
    let items: [SearchItem]
    let nextPage: Int?
    let datedItems: [ProviderDatedItem]
}

struct ProviderPagingState {
    private(set) var items: [SearchItem] = []
    private var ids: Set<String> = []
    private var moviePage: Int? = 1
    private var showPage: Int? = 1

    func nextPage(_ kind: MediaKind) -> Int? {
        switch kind {
        case .movie: moviePage
        case .show: showPage
        case .episode, .person: nil
        }
    }

    mutating func merge(movie: ProviderDiscoveryPage?, show: ProviderDiscoveryPage?) {
        if let movie { moviePage = movie.nextPage }
        if let show { showPage = show.nextPage }
        let movies = movie?.items ?? []
        let shows = show?.items ?? []
        for index in 0..<max(movies.count, shows.count) {
            if movies.indices.contains(index) { append(movies[index]) }
            if shows.indices.contains(index) { append(shows[index]) }
        }
    }

    private mutating func append(_ item: SearchItem) {
        if ids.insert(item.mediaID.stableKey).inserted { items.append(item) }
    }
}
