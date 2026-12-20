import Foundation

final class TMDbService {
    private static let movieAppend = "credits,videos,watch/providers,release_dates"
    private let api: APIClient
    private let base = URL(string: "https://iwatch-api.tylerkeegan.com/tmdb/3")!

    init(apiClient: APIClient) {
        self.api = apiClient
    }

    // MARK: - Routes
    private func route(_ path: String, query: [URLQueryItem] = []) -> APIRoute {
        APIRoute(baseURL: base, path: path, query: query)
    }

    // MARK: - Movie
    func movieDetails(id: Int) async throws -> TMDbMovieDetailsDTO {
        // The existing detail and supplementary paths can share this exact request.
        try await api.fetch(route("/movie/\(id)", query: [.init(name: "append_to_response", value: Self.movieAppend)]),
                            as: TMDbMovieDetailsDTO.self)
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
        return pageDTO.results.compactMap(TMDbMappers.searchItem(_:))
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
        return page.results.compactMap(TMDbMappers.mixedTrendingItem(_:))
    }

    func discovery(kind: MediaKind, collection: DiscoveryCollection) async throws -> [SearchItem] {
        if collection == .trending {
            return try await trending(kind: kind)
        }

        let path: String
        switch (kind, collection) {
        case (.movie, .popular): path = "/movie/popular"
        case (.movie, .topRated): path = "/movie/top_rated"
        case (.movie, .nowPlaying): path = "/movie/now_playing"
        case (.movie, .upcoming): path = "/movie/upcoming"
        case (.show, .popular): path = "/tv/popular"
        case (.show, .topRated): path = "/tv/top_rated"
        case (.show, .airingThisWeek): path = "/tv/on_the_air"
        default: return []
        }

        let page = try await api.fetch(route(path), as: TMDbTrendingPageDTO.self)
        return page.results.map { TMDbMappers.trendingItem($0, kind: kind) }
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
