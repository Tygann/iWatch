import Foundation

final class TMDbService {
    private static let movieAppend = "credits,videos,watch/providers,release_dates"
    private let api: APIClient
    private struct DiscoveryMovieEvidence: Sendable {
        let calendar: MovieCatalogCalendar
        let status: MovieReleaseStatus?

        func confirmedDay(region: String, today: String) -> String? {
            guard status != .cancelled, let day = calendar.releaseDay(regionCode: region) else { return nil }
            // A stale past scheduled date on an explicitly unreleased film is
            // not reliable evidence that it is now in cinemas.
            guard day > today || status != .unreleased else { return nil }
            return day
        }
    }

    private var discoveryMovieCache: [Int: (value: DiscoveryMovieEvidence, expires: Date)] = [:]
    private static let discoveryLookupLimit = 20
    private static let discoveryLookupBatch = 4
    private static let discoveryRequestTimeout: TimeInterval = 15
    private let base = URL(string: "https://iwatch-api.tylerkeegan.com/tmdb/3")!

    init(apiClient: APIClient) {
        self.api = apiClient
    }

    // MARK: - Routes
    private func route(_ path: String, query: [URLQueryItem] = [], timeout: TimeInterval? = nil) -> APIRoute {
        APIRoute(baseURL: base, path: path, query: query, timeoutInterval: timeout)
    }

    // MARK: - Movie
    func movieDetails(id: Int) async throws -> TMDbMovieDetailsDTO {
        // The existing detail and supplementary paths can share this exact request.
        let dto = try await api.fetch(route("/movie/\(id)", query: [.init(name: "append_to_response", value: Self.movieAppend)]),
                                     as: TMDbMovieDetailsDTO.self)
        if dto.id == id { rememberDiscoveryEvidence(dto, id: id) }
        return dto
    }

    @discardableResult
    private func rememberDiscoveryEvidence(_ dto: TMDbMovieDetailsDTO, id: Int) -> DiscoveryMovieEvidence {
        let value = DiscoveryMovieEvidence(calendar: TMDbMappers.movieCalendar(dto),
                                           status: MovieReleaseStatus(catalogStatus: dto.status))
        if discoveryMovieCache.count >= 128,
           let oldest = discoveryMovieCache.min(by: { $0.value.expires < $1.value.expires })?.key {
            discoveryMovieCache.removeValue(forKey: oldest)
        }
        discoveryMovieCache[id] = (value, Date.now.addingTimeInterval(600))
        return value
    }

    private func movieDiscoveryEvidence(id: Int) async throws -> DiscoveryMovieEvidence {
        if let cached = discoveryMovieCache[id], cached.expires > .now { return cached.value }
        let path = "/movie/\(id)"
        let dto: TMDbMovieDetailsDTO
        do {
            // The release calendar and status are sufficient: no credits,
            // trailers, provider lists or community keywords needed here.
            dto = try await api.fetch(route(path, query: [.init(name: "append_to_response", value: "release_dates")],
                                            timeout: Self.discoveryRequestTimeout), as: TMDbMovieDetailsDTO.self)
        } catch let error as AppError {
            // Older relay releases reject the new exact read shape. Do not
            // broaden requests or retry transient/network/authorization errors.
            guard case let .httpStatus(code, message) = error, code == 400,
                  message == #"{"error":"invalid_request"}"# else { throw error }
            try Task.checkCancellation()
            dto = try await api.fetch(route(path, query: [.init(name: "append_to_response", value: Self.movieAppend)],
                                            timeout: Self.discoveryRequestTimeout), as: TMDbMovieDetailsDTO.self)
        }
        guard dto.id == id else { throw AppError.unknown("Catalog response used a different movie ID.") }
        return rememberDiscoveryEvidence(dto, id: id)
    }

    private struct VerifiedMovieDates {
        let dated: [ProviderDatedItem]
        let unresolvedCount: Int
    }

    /// Verify first public release with bounded, lightweight lookups. Publish
    /// verified results in catalog order as batches finish, while retaining
    /// explicit uncertainty rather than showing guessed dates.
    private func verifiedMovieDates(
        _ items: [TMDbTrendingItemDTO], region: String, today: String,
        onProgress: (@MainActor ([ProviderDatedItem]) -> Void)? = nil
    ) async throws -> VerifiedMovieDates {
        var seen = Set<Int>()
        let candidates = Array(items.filter { $0.id > 0 && seen.insert($0.id).inserted }.prefix(Self.discoveryLookupLimit))
        var evidence: [Int: DiscoveryMovieEvidence] = [:]
        func snapshot() -> VerifiedMovieDates {
            var unresolved = 0
            let dated = candidates.compactMap { item -> ProviderDatedItem? in
                guard let value = evidence[item.id] else { unresolved += 1; return nil }
                if value.status == .cancelled { return nil }
                guard let day = value.confirmedDay(region: region, today: today) else {
                    unresolved += 1
                    return nil
                }
                return ProviderDatedItem(item: TMDbMappers.trendingItem(item, kind: .movie), date: day)
            }
            return .init(dated: dated, unresolvedCount: unresolved)
        }
        for start in stride(from: 0, to: candidates.count, by: Self.discoveryLookupBatch) {
            try Task.checkCancellation()
            let ids = candidates[start..<min(start + Self.discoveryLookupBatch, candidates.count)].map(\.id)
            try await withThrowingTaskGroup(of: (Int, DiscoveryMovieEvidence?).self) { group in
                for id in ids {
                    group.addTask { [self] in
                        do { return (id, try await movieDiscoveryEvidence(id: id)) }
                        catch let error as AppError {
                            if case .rateLimited = error { throw error }
                            if error.isCancelled { throw error }
                            return (id, nil)
                        } catch {
                            if error.isCancelled { throw error }
                            return (id, nil)
                        }
                    }
                }
                for try await (id, value) in group {
                    try Task.checkCancellation()
                    evidence[id] = value
                }
            }
            onProgress?(snapshot().dated)
        }
        if !candidates.isEmpty, evidence.isEmpty { throw AppError.unknown("Unable to verify movie releases.") }
        return snapshot()
    }

    private func normalizedRegion(_ region: String) -> String {
        let code = region.uppercased()
        return code.utf8.count == 2 && code.utf8.allSatisfy { (65...90).contains($0) } ? code : "US"
    }

    private func discoveryPage(path: String, query: [URLQueryItem], legacyQuery: [URLQueryItem]? = nil) async throws -> TMDbTrendingPageDTO {
        do { return try await api.fetch(route(path, query: query, timeout: Self.discoveryRequestTimeout), as: TMDbTrendingPageDTO.self) }
        catch let error as AppError {
            // Older deployed relay versions reject the newer regional shape.
            // Keep old clients/server compatible without weakening our filtering.
            if case let .httpStatus(code, message) = error, code == 400,
               message == #"{"error":"invalid_request"}"#, let legacyQuery {
                try Task.checkCancellation()
                return try await api.fetch(route(path, query: legacyQuery, timeout: Self.discoveryRequestTimeout), as: TMDbTrendingPageDTO.self)
            }
            throw error
        }
    }

    func movieCollection(id: Int) async throws -> MovieCollection {
        let dto = try await api.fetch(route("/collection/\(id)"), as: TMDbMovieCollectionDTO.self)
        guard dto.id == id else { throw AppError.unknown("Catalog response used a different collection ID.") }
        return TMDbMappers.movieCollection(dto)
    }

    func movieRecommendations(id: Int) async throws -> [MovieCollection.Part] {
        let dto = try await api.fetch(route("/movie/\(id)/recommendations"), as: TMDbMovieRecommendationsDTO.self)
        return TMDbMappers.movieRecommendations(dto, excluding: id)
    }

    // MARK: - TV
    func showDetails(id: Int) async throws -> TMDbShowDetailsDTO {
        try await api.fetch(route("/tv/\(id)"), as: TMDbShowDetailsDTO.self)
    }

    func supplementaryDetails(for id: MediaID, regionCode: String) async throws -> MediaSupplementaryDetails {
        let path: String
        let append: String
        switch id.kind {
        case .movie:
            path = "/movie/\(id.tmdbID)"
            append = Self.movieAppend
        case .show:
            path = "/tv/\(id.tmdbID)"
            append = "credits,videos,watch/providers,content_ratings"
        default:
            throw AppError.featureNotImplemented("Supplementary details are only available for movies and shows.")
        }

        let dto = try await api.fetch(
            route(path, query: [.init(name: "append_to_response", value: append)]),
            as: TMDbMediaSupplementaryDTO.self
        )
        return TMDbMappers.supplementary(dto, kind: id.kind, regionCode: regionCode)
    }

    /// Raw season payload (you can keep this if needed elsewhere)
    func seasonDetails(showId: Int, seasonNumber: Int) async throws -> Data {
        try await api.data(route("/tv/\(showId)/season/\(seasonNumber)"))
    }

    /// Domain-friendly: mapped episodes for a season
    func seasonEpisodes(showId: Int, seasonNumber: Int) async throws -> [EpisodeDetails] {
        let data = try await seasonDetails(showId: showId, seasonNumber: seasonNumber)
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        dec.dateDecodingStrategy = .formatted(DateFormatters.tmdbYMD)
        let dto = try dec.decode(TMDbSeasonDetailsDTO.self, from: data)
        return dto.episodes.map { TMDbMappers.episode($0, showId: showId) }
    }

    /// Episodes
    func episodeDetails(showId: Int, seasonNumber: Int, episodeNumber: Int) async throws -> EpisodeDetails {
        let append = URLQueryItem(name: "append_to_response", value: "credits,images,videos,external_ids")
        let data = try await api.data(
            route("/tv/\(showId)/season/\(seasonNumber)/episode/\(episodeNumber)", query: [append])
        )

        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        dec.dateDecodingStrategy = .formatted(DateFormatters.tmdbYMD)

        let dto = try dec.decode(TMDbEpisodeDTO.self, from: data)
        return TMDbMappers.episode(dto, showId: showId)
    }

    // MARK: - Person (with combined credits)
    func personDetails(id: Int) async throws -> TMDbPersonDetailsDTO {
        let append = URLQueryItem(name: "append_to_response", value: "combined_credits,external_ids")
        return try await api.fetch(route("/person/\(id)", query: [append]), as: TMDbPersonDetailsDTO.self)
    }

    func search(query: String, page: Int = 1) async throws -> [SearchItem] {
        let q: [URLQueryItem] = [
            .init(name: "query", value: query),
            .init(name: "page", value: String(page)),
            .init(name: "include_adult", value: "false")
        ]
        let pageDTO = try await api.fetch(route("/search/multi", query: q), as: TMDbMultiSearchPageDTO.self)
        return SearchItem.unique(pageDTO.results.compactMap(TMDbMappers.searchItem(_:)))
    }

    func trending(kind: MediaKind, timeWindow: String = "day") async throws -> [SearchItem] {
        let pageDTO: TMDbTrendingPageDTO
        switch kind {
        case .movie:
            pageDTO = try await api.fetch(route("/trending/movie/\(timeWindow)"), as: TMDbTrendingPageDTO.self)
        case .show:
            pageDTO = try await api.fetch(route("/trending/tv/\(timeWindow)"), as: TMDbTrendingPageDTO.self)
        case .episode:
            return []
        case .person:
            return []
        }
        return pageDTO.results.map { TMDbMappers.trendingItem($0, kind: kind) }
    }

    func mixedTrending(timeWindow: String = "day") async throws -> [SearchItem] {
        let page = try await api.fetch(
            route("/trending/all/\(timeWindow)"),
            as: TMDbTrendingPageDTO.self
        )
        return SearchItem.unique(page.results.compactMap(TMDbMappers.mixedTrendingItem(_:)))
    }

    func discovery(kind: MediaKind, collection: DiscoveryCollection,
                   regionCode: String = MovieCatalogCalendar.currentRegion, now: Date = .now,
                   timeZone: TimeZone = .current) async throws -> [SearchItem] {
        try await discoveryRail(kind: kind, collection: collection, regionCode: regionCode,
                                now: now, timeZone: timeZone).items
    }

    func discoveryRail(kind: MediaKind, collection: DiscoveryCollection,
                       regionCode: String = MovieCatalogCalendar.currentRegion, now: Date = .now,
                       timeZone: TimeZone = .current,
                       onProgress: (@MainActor ([SearchItem]) -> Void)? = nil) async throws -> DiscoveryRailResult {
        let path: String
        switch (kind, collection) {
        case (.movie, .trending): path = "/trending/movie/day"
        case (.show, .trending): path = "/trending/tv/day"
        case (.movie, .popular): path = "/movie/popular"
        case (.movie, .topRated): path = "/movie/top_rated"
        case (.movie, .nowPlaying): path = "/movie/now_playing"
        case (.movie, .upcoming): path = "/movie/upcoming"
        case (.show, .popular): path = "/tv/popular"
        case (.show, .topRated): path = "/tv/top_rated"
        case (.show, .airingThisWeek): path = "/tv/on_the_air"
        default: return .init(items: [], unresolvedCount: 0)
        }

        if kind == .movie, collection == .upcoming || collection == .nowPlaying {
            let region = normalizedRegion(regionCode)
            let page = try await discoveryPage(path: path, query: [.init(name: "region", value: region)], legacyQuery: [])
            let today = ProviderReleaseWindow.last30Days(now: now, timeZone: timeZone).end
            func matching(_ dated: [ProviderDatedItem]) -> [SearchItem] {
                dated.filter { collection == .upcoming ? $0.date > today : $0.date <= today }.map(\.item)
            }
            let result = try await verifiedMovieDates(page.results, region: region, today: today) { verified in
                onProgress?(matching(verified))
            }
            return .init(items: matching(result.dated), unresolvedCount: result.unresolvedCount)
        }
        let page = try await api.fetch(route(path, timeout: Self.discoveryRequestTimeout), as: TMDbTrendingPageDTO.self)
        return .init(items: page.results.map { TMDbMappers.trendingItem($0, kind: kind) }, unresolvedCount: 0)
    }

    func watchProviders(kind: MediaKind, regionCode: String) async throws -> [DiscoveryProvider] {
        let mediaPath = kind == .movie ? "movie" : "tv"
        let page = try await api.fetch(
            route("/watch/providers/\(mediaPath)", query: [
                .init(name: "watch_region", value: regionCode.uppercased())
            ]),
            as: TMDbWatchProviderPageDTO.self
        )
        return page.results
            .map {
                DiscoveryProvider(
                    id: $0.providerId,
                    name: $0.providerName,
                    logoPath: $0.logoPath,
                    displayPriority: $0.displayPriority ?? .max
                )
            }
            .sorted {
                if $0.displayPriority == $1.displayPriority { return $0.name < $1.name }
                return $0.displayPriority < $1.displayPriority
            }
    }

    func watchProviders(regionCode: String) async throws -> [DiscoveryProvider] {
        async let movieProviders = watchProviders(kind: .movie, regionCode: regionCode)
        async let showProviders = watchProviders(kind: .show, regionCode: regionCode)

        let (movies, shows) = try await (movieProviders, showProviders)
        let combined = movies + shows
        return Dictionary(grouping: combined, by: \.id)
            .compactMap { _, providers in
                providers.min {
                    if $0.displayPriority == $1.displayPriority { return $0.name < $1.name }
                    return $0.displayPriority < $1.displayPriority
                }
            }
            .sorted {
                if $0.displayPriority == $1.displayPriority { return $0.name < $1.name }
                return $0.displayPriority < $1.displayPriority
            }
    }

    func discover(
        kind: MediaKind, providerID: Int, offerType: ProviderOfferType, regionCode: String
    ) async throws -> [SearchItem] {
        try await discoverPage(kind: kind, providerID: providerID, offerType: offerType,
                               regionCode: regionCode, pageNumber: 1).items
    }

    func discoverPage(
        kind: MediaKind, providerID: Int, offerType: ProviderOfferType, regionCode: String,
        pageNumber: Int, recent: ProviderReleaseWindow? = nil
    ) async throws -> ProviderDiscoveryPage {
        let isMovie = kind == .movie
        let mediaPath = isMovie ? "movie" : "tv"
        let dateKey = isMovie ? "primary_release_date" : "first_air_date"
        var query: [URLQueryItem] = [
            .init(name: "include_adult", value: "false"),
            .init(name: "sort_by", value: recent == nil ? "popularity.desc" : "\(dateKey).desc"),
            .init(name: "watch_region", value: regionCode.uppercased()),
            .init(name: "with_watch_monetization_types", value: offerType.tmdbValue),
            .init(name: "with_watch_providers", value: String(providerID))
        ]
        if let recent {
            query += [
                .init(name: "\(dateKey).gte", value: recent.start),
                .init(name: "\(dateKey).lte", value: recent.end)
            ]
        } else if pageNumber > 1 {
            query.append(.init(name: "page", value: String(pageNumber)))
        }
        if isMovie, let recent {
            let region = normalizedRegion(regionCode)
            let regionalQuery = query.filter { !$0.name.hasPrefix("primary_release_date.") && $0.name != "watch_region" } + [
                .init(name: "watch_region", value: region),
                .init(name: "region", value: region),
                .init(name: "with_release_type", value: "2|3|4|5|6"),
                .init(name: "release_date.gte", value: recent.start),
                .init(name: "release_date.lte", value: recent.end)
            ]
            let page = try await discoveryPage(path: "/discover/movie", query: regionalQuery, legacyQuery: query)
            let dated = try await verifiedMovieDates(page.results, region: region, today: recent.end).dated
                .filter { recent.contains($0.date) }
            return .init(items: dated.map(\.item), nextPage: nil, datedItems: dated)
        }
        let page = try await api.fetch(route("/discover/\(mediaPath)", query: query), as: TMDbTrendingPageDTO.self)
        let dated = page.results.compactMap { result -> ProviderDatedItem? in
            guard let date = isMovie ? result.releaseDate : result.firstAirDate,
                  recent?.contains(date) == true else { return nil }
            return ProviderDatedItem(item: TMDbMappers.trendingItem(result, kind: kind), date: date)
        }
        let nextPage = recent == nil && page.page == pageNumber && !page.results.isEmpty &&
            pageNumber < min(page.totalPages ?? 0, 500) ? pageNumber + 1 : nil
        return ProviderDiscoveryPage(
            items: recent == nil ? page.results.map { TMDbMappers.trendingItem($0, kind: kind) } : dated.map(\.item),
            nextPage: nextPage, datedItems: dated)
    }
}

typealias TMDbClient = TMDbService
