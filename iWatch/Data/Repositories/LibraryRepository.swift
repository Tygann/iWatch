import Foundation
import SwiftData

// MARK: - Library Repository

@MainActor
final class LibraryRepository {
    private let persistence: Persistence
    private let tmdb: TMDbService
    private let airtimeProvider: (any EpisodeAirtimeProviding)?
    private let resetGate: AppDataResetGate
    private let deviceIdentityStore: any DeviceIdentityStore
    private let accountKeyProvider: @Sendable () -> String?
    private let previewStore: LibraryPreviewStore?
    private var snapshotEpoch = UUID()
    private var lastPreviewScope: LibraryPreviewStore.Scope?
    private let snapshotReader: LibrarySnapshotReader
    private let detailReader: LibrarySnapshotReader
    private let maintenanceReader: LibrarySnapshotReader
    private var cachedMovieSnapshot: (revision: Int, scope: LibraryPreviewStore.Scope?, cachedAt: Date, items: [LibraryMovieItem])?
    private var cachedShowSnapshot: (revision: Int, scope: LibraryPreviewStore.Scope?, cachedAt: Date, snapshot: ShowLibrarySnapshot)?
    private var showSnapshotTask: (revision: Int, scope: LibraryPreviewStore.Scope?, token: UUID, task: Task<ShowLibrarySnapshot, Error>)?
    private var detailRequests: [String: Task<MediaDetails, Error>] = [:]
    private let metadataFreshness: MetadataFreshnessStore
    private var movieReleaseLookupThrottle = MovieReleaseLookupThrottle()
    private let movieCatalogAvailability: SavedMovieCatalogAvailability
    private var refreshedSeasonArtworkKeys: Set<String> = []

    init(
        persistence: Persistence,
        tmdb: TMDbService,
        airtimeProvider: (any EpisodeAirtimeProviding)? = nil,
        resetGate: AppDataResetGate = AppDataResetGate(),
        deviceIdentityStore: any DeviceIdentityStore = KeychainDeviceIdentityStore(),
        accountKeyProvider: @escaping @Sendable () -> String? = { TraktLinkStore.activeAccountKey },
        metadataFreshness: MetadataFreshnessStore? = nil,
        previewStore: LibraryPreviewStore? = nil
    ) {
        self.previewStore = previewStore
        self.persistence = persistence
        self.tmdb = tmdb
        self.airtimeProvider = airtimeProvider
        self.resetGate = resetGate
        self.deviceIdentityStore = deviceIdentityStore
        self.accountKeyProvider = accountKeyProvider
        self.metadataFreshness = metadataFreshness ?? MetadataFreshnessStore()
        let inMemoryOnly = persistence.modelContainer.configurations.first?.isStoredInMemoryOnly == true
        self.movieCatalogAvailability = SavedMovieCatalogAvailability(defaults: inMemoryOnly ? nil : .standard)
        self.snapshotReader = LibrarySnapshotReader(persistence: persistence)
        self.detailReader = LibrarySnapshotReader(persistence: persistence)
        self.maintenanceReader = LibrarySnapshotReader(persistence: persistence)
        self.lastPreviewScope = previewScope()
        #if DEBUG
        if inMemoryOnly, ProcessInfo.processInfo.arguments.contains("UITEST_UNAVAILABLE_SAVED_MOVIES") {
            let now = Date.now
            movieCatalogAvailability.observeMissing(410031, at: now.addingTimeInterval(-1800))
            movieCatalogAvailability.observeMissing(410031, at: now)
            movieCatalogAvailability.observeMissing(410032, at: now)
        }
        #endif
    }

    var onMetadataChanged: (@MainActor () -> Void)?

    func invalidateSnapshots() {
        snapshotEpoch = UUID()
        let scope = previewScope()
        if scope != lastPreviewScope { previewStore?.clear() }
        lastPreviewScope = scope
        cachedMovieSnapshot = nil
        cachedShowSnapshot = nil
        showSnapshotTask?.task.cancel()
        showSnapshotTask = nil
    }

    func expireProviderMetadata() async throws -> Bool {
        try await maintenanceReader.expireProviderMetadata()
    }

    // MARK: Discovery

    #if DEBUG
    private var watchedPosterFixture: [SearchItem]? {
        guard ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
              ProcessInfo.processInfo.arguments.contains("UITEST_WATCHED_POSTERS") else { return nil }
        return [
            .init(id: 101, kind: .movie, title: "Fixture Unwatched Movie", posterPath: "/ui-test-badge-dark.jpg", year: "2024"),
            .init(id: 102, kind: .movie, title: "Fixture Watched Movie", posterPath: "/ui-test-badge-bright.jpg", year: "2022"),
            .init(id: 202, kind: .show, title: "Fixture Partial Show", posterPath: nil, year: "2023")
        ]
    }
    #endif

    func search(query: String) async throws -> [SearchItem] {
        #if DEBUG
        if let watchedPosterFixture { return watchedPosterFixture }
        #endif
        let items = try await tmdb.search(query: query)
        try cacheSearchItems(items)
        return items
    }

    func trending(kind: MediaKind) async throws -> [SearchItem] {
        let items = try await tmdb.trending(kind: kind)
        try cacheSearchItems(items)
        return items
    }

    func mixedTrending() async throws -> [SearchItem] {
        #if DEBUG
        if let watchedPosterFixture { return watchedPosterFixture }
        #endif
        let items = try await tmdb.mixedTrending()
        try cacheSearchItems(items)
        return items
    }

    func discovery(kind: MediaKind, collection: DiscoveryCollection) async throws -> [SearchItem] {
        let items = try await tmdb.discovery(kind: kind, collection: collection)
        try cacheSearchItems(items)
        return items
    }

    func discoveryRail(kind: MediaKind, collection: DiscoveryCollection,
                       regionCode: String = MovieCatalogCalendar.currentRegion,
                       onProgress: @escaping @MainActor ([SearchItem]) -> Void) async throws -> DiscoveryRailResult {
        let result = try await tmdb.discoveryRail(kind: kind, collection: collection, regionCode: regionCode, onProgress: onProgress)
        try Task.checkCancellation()
        try cacheSearchItems(result.items)
        return result
    }

    func watchProviders(kind: MediaKind, regionCode: String) async throws -> [DiscoveryProvider] {
        try await tmdb.watchProviders(kind: kind, regionCode: regionCode)
    }

    func watchProviders(regionCode: String) async throws -> [DiscoveryProvider] {
        #if DEBUG
        if watchedPosterFixture != nil { return [] }
        #endif
        return try await tmdb.watchProviders(regionCode: regionCode)
    }

    func discover(
        kind: MediaKind,
        providerID: Int,
        offerType: ProviderOfferType,
        regionCode: String
    ) async throws -> [SearchItem] {
        let items = try await tmdb.discover(
            kind: kind,
            providerID: providerID,
            offerType: offerType,
            regionCode: regionCode
        )
        try cacheSearchItems(items)
        return items
    }

    func discoverPage(
        kind: MediaKind, providerID: Int, offerType: ProviderOfferType, regionCode: String,
        pageNumber: Int, recent: ProviderReleaseWindow? = nil
    ) async throws -> ProviderDiscoveryPage {
        let result = try await tmdb.discoverPage(kind: kind, providerID: providerID, offerType: offerType,
                                                regionCode: regionCode, pageNumber: pageNumber, recent: recent)
        try Task.checkCancellation()
        try cacheSearchItems(result.items)
        return result
    }

    // MARK: Details

    func cachedBackdropPath(for id: MediaID) async throws -> String? {
        try await detailReader.readMetadata { context in
            self.mediaRecord(for: id, context: context)?.backdropPath
        }
    }

    func mediaDetails(for id: MediaID, forceRefresh: Bool = false) async throws -> MediaDetails {
        if !forceRefresh,
           !(id.kind == .movie && movieCatalogAvailability.isUnavailable(id.tmdbID)),
           let cached = try await detailReader.readMetadata({ context -> (details: MediaDetails, refreshInterval: TimeInterval, needsRegionalDates: Bool)? in
            guard let record = self.mediaRecord(for: id, context: context),
                  self.isMediaRecordComplete(record) else { return nil }
            let movieCalendar = record.kind == .movie ? MovieCatalogReleaseEvidence(stored: record.statusRaw).releaseCalendar : nil
            let upcoming = ((movieCalendar?.releaseDate() ?? record.releaseDate).map { $0 > Date() } ?? false)
                || (id.kind == .movie && MovieReleaseStatus(catalogStatus: MovieCatalogReleaseEvidence(stored: record.statusRaw).providerStatus) == .unreleased)
            let ended = ["ended", "canceled", "cancelled"].contains(record.statusRaw?.lowercased() ?? "")
            let interval: TimeInterval = upcoming ? 6 * 3600 : (id.kind == .show && !ended ? 12 * 3600 : 7 * 86400)
            return (try self.mapMediaRecord(record), interval, record.kind == .movie && movieCalendar == nil)
        }) {
            if cached.needsRegionalDates,
               metadataFreshness.needsRefresh(movieReleaseFreshnessKey(for: id), after: cached.refreshInterval) {
                do { return try await refreshMediaDetails(for: id) }
                catch {
                    if error.isCancelled || movieCatalogAvailability.isUnavailable(id.tmdbID) { throw error }
                    return cached.details
                }
            }
            if metadataFreshness.needsRefresh(id.stableKey, after: cached.refreshInterval) {
                Task { [weak self] in _ = try? await self?.refreshMediaDetails(for: id) }
            }
            return cached.details
        }
        return try await refreshMediaDetails(for: id)
    }

    private func movieReleaseFreshnessKey(for id: MediaID) -> String {
        "regional-release-v1:" + id.stableKey
    }

    private func refreshMediaDetails(for id: MediaID) async throws -> MediaDetails {
        if let request = detailRequests[id.stableKey] { return try await request.value }
        metadataFreshness.markAttempt(id.stableKey)
        if id.kind == .movie { metadataFreshness.markAttempt(movieReleaseFreshnessKey(for: id)) }
        let request = Task { try await self.fetchMediaDetails(for: id) }
        detailRequests[id.stableKey] = request
        defer { detailRequests[id.stableKey] = nil }
        let details = try await request.value
        metadataFreshness.markFetched(id.stableKey)
        if id.kind == .movie { metadataFreshness.markFetched(movieReleaseFreshnessKey(for: id)) }
        onMetadataChanged?()
        return details
    }

    private func fetchMediaDetails(for id: MediaID) async throws -> MediaDetails {
        switch id.kind {
        case .movie:
            do {
                let mapped = try await fetchCanonicalMovie(for: id)
                try upsertMovie(mapped, requestedID: id)
                movieCatalogAvailability.observeSuccess(id.tmdbID)
                return .movie(merged(mapped, requestedID: id))
            } catch {
                if SavedMovieCatalogAvailability.isCanonicalMissing(error, for: id),
                   await isInWatchlist(id),
                   movieCatalogAvailability.observeMissing(id.tmdbID) {
                    onMetadataChanged?()
                }
                throw error
            }
        case .show:
            let fresh = try await tmdb.showDetails(id: id.tmdbID)
            let mapped = TMDbMappers.show(fresh)
            try upsertShow(mapped, requestedID: id)
            return .show(merged(mapped, requestedID: id))
        case .episode:
            throw AppError.featureNotImplemented("Use episodeDetails(for:) for episodes.")
        case .person:
            throw AppError.featureNotImplemented("People are not part of the v2 foundation.")
        }
    }

    private func fetchCanonicalMovie(for id: MediaID) async throws -> MovieDetails {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_UNAVAILABLE_SAVED_MOVIES"), id.tmdbID == 410031 {
            return MovieDetails(common: MediaCommon(id: id.tmdbID, traktID: id.traktID,
                title: "Recoverable Catalog Fixture", overview: nil, tagline: nil, posterPath: nil, backdropPath: nil,
                rating: nil, ratingCount: nil, genres: [], releaseDate: nil), runtimeMinutes: 100, statusRaw: "Released")
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_UNAVAILABLE_SAVED_MOVIES"), id.tmdbID == 410032 {
            // This numeric ID also exists in the live catalog. Never let live
            // metadata replace the single-miss fixture during the UI test.
            throw AppError.httpStatus(code: 404, message: #"{"error":"not_found"}"#)
        }
        #endif
        let fresh = try await tmdb.movieDetails(id: id.tmdbID)
        guard fresh.id == id.tmdbID else { throw AppError.unknown("Catalog response used a different movie ID.") }
        return TMDbMappers.movie(fresh)
    }

    func recheckKnownSavedMovieCatalog(_ items: [LibraryMovieItem]) async {
        let byID = Dictionary(items.filter(\.isInWatchlist).map { ($0.id, $0.mediaID) }, uniquingKeysWith: { a, _ in a })
        let batch = movieCatalogAvailability.reserveRechecks(savedIDs: Set(byID.keys))
        for id in batch {
            guard !Task.isCancelled, let ref = byID[id] else { break }
            _ = try? await mediaDetails(for: ref, forceRefresh: true)
        }
    }

    func shouldEnrichMovieArtwork(_ id: MediaID) -> Bool {
        !movieCatalogAvailability.hasRecentMissingEvidence(id.tmdbID)
    }

    private func withMovieCatalogAvailability(_ items: [LibraryMovieItem]) -> [LibraryMovieItem] {
        items.map { item in
            var copy = item
            copy.catalogUnavailable = item.isInWatchlist && movieCatalogAvailability.isUnavailable(item.id)
            return copy
        }
    }

    func cachedEpisodePicker(for ref: EpisodeRef) async throws -> EpisodePickerSeed? {
        try await detailReader.readMetadata { context in
            let showID = MediaID(kind: .show, id: ref.showId, traktID: ref.showTraktID)
            guard let record = self.mediaRecord(for: showID, context: context),
                  self.isMediaRecordComplete(record) else { return nil }
            let show = try self.mapMediaRecord(record)
            guard case let .show(details) = show,
                  details.seasons.contains(where: { $0.seasonNumber == ref.season }) else { return nil }
            let rows = self.episodeRecords(forShowID: ref.showId, seasonNumber: ref.season, context: context)
                .map(self.mapEpisodeRecord(_:))
            guard let selected = rows.first(where: { $0.ref.key == ref.key }) else { return nil }
            return EpisodePickerSeed(show: show, episodes: rows, selected: selected)
        }
    }

    func cachedShowTitle(for id: MediaID) async throws -> String? {
        try await detailReader.readMetadata { context in
            self.mediaRecord(for: id, context: context)?.title
        }
    }

    func movieRecommendations(id: Int) async throws -> [MovieCollection.Part] {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_MORE_LIKE_THIS"), id == 101 {
            return [102, 103, 104].map {
                .init(id: $0, title: "Similar Fixture \($0)", posterPath: nil, releaseDay: nil)
            }
        }
        #endif
        return try await tmdb.movieRecommendations(id: id)
    }

    func movieCollection(id: Int) async throws -> MovieCollection {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_MOVIE_COLLECTION"), id == 88 {
            return .init(name: "Fixture Collection", parts: [
                .init(id: 102, title: "UI Test Watched Movie", posterPath: "/ui-test-badge-bright.jpg", releaseDay: "2022-08-12"),
                .init(id: 101, title: "UI Test Movie", posterPath: nil, releaseDay: "2024-03-01"),
                .init(id: 103, title: "Fixture Future Movie", posterPath: "/ui-test-badge-dark.jpg", releaseDay: nil)
            ])
        }
        #endif
        return try await tmdb.movieCollection(id: id)
    }

    func supplementaryDetails(for id: MediaID, regionCode: String) async throws -> MediaSupplementaryDetails {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
           ProcessInfo.processInfo.arguments.contains("UITEST_CREDIT_SCENES"), id.kind == .movie,
           id.tmdbID == 101 || id.tmdbID == 102 {
            // Exercise the real decoder and mapper without depending on live catalog data.
            let payload = id.tmdbID == 101
                ? #"{"keywords":{"keywords":[{"name":"duringcreditsstinger"},{"name":"aftercreditsstinger"}]}}"#
                : #"{"keywords":{"keywords":[]}}"#
            let dto = try JSONDecoder.tmdb.decode(TMDbMediaSupplementaryDTO.self, from: Data(payload.utf8))
            return TMDbMappers.supplementary(dto, kind: .movie, regionCode: regionCode)
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
           ProcessInfo.processInfo.arguments.contains("UITEST_WATCHED_POSTERS") {
            return .init(credits: [], watchAvailability: nil, certification: nil, videos: [])
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_MORE_LIKE_THIS"), id.kind == .movie, id.tmdbID == 101 {
            return .init(credits: [], watchAvailability: nil, certification: nil, videos: [])
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_SINGLE_TRAILER"), id.kind == .movie, id.tmdbID == 101 {
            return .init(credits: [], watchAvailability: nil, certification: nil, videos: [
                .init(id: "single", name: "Fixture Trailer", key: "M7lc1UVf-VE", site: "YouTube",
                      type: "Trailer", official: false)
            ])
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_MULTIPLE_TRAILERS"), id.kind == .movie, id.tmdbID == 101 {
            return .init(credits: [], watchAvailability: nil, certification: nil, videos: [
                .init(id: "primary", name: "Fixture Official Trailer", key: "M7lc1UVf-VE", site: "YouTube",
                      type: "Trailer", official: true),
                .init(id: "alternate", name: "Fixture Alternate Trailer", key: "Alternat_02", site: "YouTube",
                      type: "Trailer", official: true)
            ])
        }
        if ProcessInfo.processInfo.arguments.contains("UITEST_MOVIE_COLLECTION"), id.kind == .movie,
           id.tmdbID == 101 || id.tmdbID == 102 {
            return .init(credits: [], watchAvailability: nil, certification: nil, videos: [], collectionID: 88)
        }
        #endif
        return try await tmdb.supplementaryDetails(for: id, regionCode: regionCode)
    }

    func cachedEpisodes(for showID: MediaID, seasonNumber: Int) async throws -> [EpisodeDetails] {
        try await detailReader.readMetadata { context in
            self.episodeRecords(forShowID: showID.tmdbID, seasonNumber: seasonNumber, context: context)
                .map(self.mapEpisodeRecord(_:))
        }
    }

    func episodes(for showID: MediaID, seasonNumber: Int, forceRefresh: Bool = false,
                  onCached: ([EpisodeDetails]) async throws -> Void = { _ in }) async throws -> [EpisodeDetails] {
        let (cached, expectedEpisodeCount) = try await detailReader.readMetadata { context in
            let episodes = self.episodeRecords(forShowID: showID.tmdbID, seasonNumber: seasonNumber, context: context)
                .map(self.mapEpisodeRecord(_:))
            let expected = self.mediaRecord(for: showID, context: context)
                .flatMap { self.decodeSeasons($0.seasonsData) }
                .flatMap { seasons in
                    seasons.first { $0.seasonNumber == seasonNumber }?.episodeCount
                }
            return (episodes, expected)
        }
        try Task.checkCancellation()
        try await onCached(cached)
        try Task.checkCancellation()
        let seasonKey = "\(showID.tmdbID):\(seasonNumber)"
        let shouldRefresh = EpisodeSeasonCachePolicy.shouldRefresh(
            cachedCount: cached.count,
            expectedEpisodeCount: expectedEpisodeCount,
            hasMissingArtwork: cached.contains { $0.stillPath == nil },
            attemptedArtworkRefresh: refreshedSeasonArtworkKeys.contains(seasonKey)
        )

        if !forceRefresh, !shouldRefresh, !metadataFreshness.needsRefresh("season:\(seasonKey)", after: 12 * 3600) {
            return cached
        }

        let fresh: [EpisodeDetails]
        do { fresh = try await tmdb.seasonEpisodes(showId: showID.tmdbID, seasonNumber: seasonNumber) }
        catch {
            if !forceRefresh, !cached.isEmpty { return cached }
            throw error
        }
        let enriched = await enrichingEpisodesWithAirtimes(fresh, showID: showID, seasonNumber: seasonNumber)
        try Task.checkCancellation()
        try upsertEpisodes(enriched, for: showID)
        refreshedSeasonArtworkKeys.insert(seasonKey)
        metadataFreshness.markFetched("season:\(seasonKey)")

        return try await cachedEpisodes(for: showID, seasonNumber: seasonNumber)
    }

    func episodeDetails(
        for ref: EpisodeRef, forceRefresh: Bool = false, onCached: (EpisodeDetails) -> Void = { _ in }
    ) async throws -> EpisodeDetails {
        if !forceRefresh, let cached = try await cachedEpisodeDetails(for: ref) {
            try Task.checkCancellation()
            onCached(cached)
            if hasRichEpisodeDetails(cached) {
                let resource = "episode:\(ref.showId):\(ref.season):\(ref.episode)"
                if metadataFreshness.needsRefresh(resource, after: 12 * 3600) {
                    metadataFreshness.markAttempt(resource)
                    Task { [weak self] in _ = try? await self?.episodeDetails(for: ref, forceRefresh: true) }
                }
                guard cached.airedAt == nil else { return cached }
                let enriched = await enrichingEpisodeWithAirtime(cached, ref: ref)
                if enriched != cached {
                    try upsertEpisodes(
                        [enriched],
                        for: MediaID(kind: .show, id: ref.showId, traktID: ref.showTraktID)
                    )
                }
                return enriched
            }
        }

        var fresh = try await tmdb.episodeDetails(
            showId: ref.showId,
            seasonNumber: ref.season,
            episodeNumber: ref.episode
        )
        fresh = await enrichingEpisodeWithAirtime(fresh, ref: ref)
        try upsertEpisodes([fresh], for: MediaID(kind: .show, id: ref.showId, traktID: ref.showTraktID))
        metadataFreshness.markFetched("episode:\(ref.showId):\(ref.season):\(ref.episode)")
        onMetadataChanged?()

        guard let cached = try await cachedEpisodeDetails(for: ref) else {
            throw AppError.unknown("Unable to cache episode details.")
        }
        return cached
    }

    private func cachedEpisodeDetails(for ref: EpisodeRef) async throws -> EpisodeDetails? {
        try await detailReader.readMetadata { context in
            self.episodeRecord(for: ref, context: context).map(self.mapEpisodeRecord(_:))
        }
    }

    private func hasRichEpisodeDetails(_ episode: EpisodeDetails) -> Bool {
        guard let extras = episode.extras else { return false }

        return !extras.cast.isEmpty
            || !extras.guestStars.isEmpty
            || !extras.crew.isEmpty
            || !extras.images.isEmpty
            || !extras.videos.isEmpty
            || extras.externalIDs.imdb != nil
            || extras.externalIDs.tvdb != nil
    }

    private func enrichingEpisodesWithAirtimes(
        _ episodes: [EpisodeDetails],
        showID: MediaID,
        seasonNumber: Int
    ) async -> [EpisodeDetails] {
        guard let airtimeProvider, let showTraktID = showID.traktID else { return episodes }
        guard let airtimes = try? await airtimeProvider.seasonAirtimes(
            showTraktID: showTraktID,
            seasonNumber: seasonNumber
        ) else { return episodes }

        let byEpisodeNumber = airtimes.reduce(into: [Int: EpisodeAirtime]()) {
            $0[$1.episodeNumber] = $1
        }
        return episodes.map { episode in
            guard let airtime = byEpisodeNumber[episode.episodeNumber] else { return episode }
            return episode.merging(airtime: airtime, showTraktID: showTraktID)
        }
    }

    private func enrichingEpisodeWithAirtime(_ episode: EpisodeDetails, ref: EpisodeRef) async -> EpisodeDetails {
        guard let airtimeProvider, let traktID = ref.traktID,
              let airtime = try? await airtimeProvider.episodeAirtime(traktID: traktID) else {
            return episode
        }
        return episode.merging(airtime: airtime, showTraktID: ref.showTraktID)
    }

    // MARK: Library Mutations

    func setWatchlist(_ inWatchlist: Bool, for id: MediaID) async throws {
        let deviceID = await deviceIdentityStore.currentDeviceID()
        guard await resetGate.allowsLibraryWork() else {
            throw AppError.unknown("Wait for the library reset to finish before making changes.")
        }
        let context = persistence.makeContext()
        let now = Date()
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)

        let existing = watchlistRecord(for: id, context: context)
        let record = existing ?? WatchlistRecord(
            mediaID: id,
            isInWatchlist: inWatchlist,
            localUpdatedAt: now,
            dirty: true,
            generationID: generationID
        )
        if existing == nil {
            context.insert(record)
        }

        record.traktID = id.traktID ?? record.traktID
        record.isInWatchlist = inWatchlist
        record.localUpdatedAt = now
        record.dirty = true

        let payload = SyncOperationPayload(mediaKind: id.kind,
                                           tmdbID: id.tmdbID,
                                           traktID: id.traktID,
                                           showTMDbID: nil,
                                           showTraktID: nil,
                                           seasonNumber: nil,
                                           episodeNumber: nil,
                                           watchedAt: nil,
                                           historyID: nil)
        try upsertSyncOperation(
            kind: inWatchlist ? .addWatchlist : .removeWatchlist,
            payload: payload,
            dedupeKey: "watchlist:\(id.stableKey)",
            context: context, accountKey: accountKeyProvider() ?? "", deviceID: deviceID
        )

        if inWatchlist, id.kind == .show {
            setShowDisposition(.active, for: id, context: context, now: now)
        }

        try context.save()
    }

    @discardableResult
    func addWatchEvent(for id: MediaID, watchedAt: Date, allowRewatch: Bool = true) async throws -> UUID? {
        try await addWatchEvents(for: [id], watchedAt: watchedAt, allowRewatch: allowRewatch).first
    }

    @discardableResult
    func addWatchEvents(for ids: [MediaID], watchedAt: Date, allowRewatch: Bool = true) async throws -> [UUID] {
        let deviceID = await deviceIdentityStore.currentDeviceID()
        guard await resetGate.allowsLibraryWork() else {
            throw AppError.unknown("Wait for the library reset to finish before making changes.")
        }
        let context = persistence.makeContext()
        let now = Date()
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)

        var insertedEventIDs: [UUID] = []
        for id in ids {
            let episodeMetadata = id.kind == .episode ? episodeRecord(forTMDbID: id.tmdbID, context: context) : nil
            if !allowRewatch {
                // Cached cards can be used before their refresh finishes. Check the
                // current store inside the mutation, after all suspension points.
                let kind = id.kind.rawValue
                let tmdbID = id.tmdbID
                let hasEpisode = episodeMetadata != nil
                let showID = episodeMetadata?.showTMDbID
                let season = episodeMetadata?.seasonNumber
                let episode = episodeMetadata?.episodeNumber
                let existing = try context.fetch(FetchDescriptor<WatchedEventRecord>(predicate: #Predicate {
                    $0.kindRaw == kind && !$0.tombstoned &&
                    ($0.tmdbID == tmdbID || (hasEpisode && $0.showTMDbID == showID &&
                        $0.seasonNumber == season && $0.episodeNumber == episode))
                }))
                if existing.contains(where: {
                    LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID)
                }) { continue }
            }
            let eventKey = WatchedEventRecord.makeEventKey(
                kind: id.kind,
                tmdbID: id.tmdbID,
                traktID: id.traktID,
                watchedAt: watchedAt
            )
            if watchedEventRecord(forEventKey: eventKey, context: context) != nil {
                continue
            }

            let event = WatchedEventRecord(
                kind: id.kind,
                tmdbID: id.tmdbID,
                traktID: id.traktID,
                showTMDbID: episodeMetadata?.showTMDbID,
                showTraktID: episodeMetadata?.showTraktID,
                seasonNumber: episodeMetadata?.seasonNumber,
                episodeNumber: episodeMetadata?.episodeNumber,
                watchedAt: watchedAt,
                dirty: true,
                tombstoned: false,
                createdAt: now,
                updatedAt: now,
                generationID: generationID
            )
            context.insert(event)
            insertedEventIDs.append(event.recordID)

            let payload = SyncOperationPayload(
                mediaKind: id.kind,
                tmdbID: id.tmdbID,
                traktID: id.traktID,
                showTMDbID: episodeMetadata?.showTMDbID,
                showTraktID: episodeMetadata?.showTraktID,
                seasonNumber: episodeMetadata?.seasonNumber,
                episodeNumber: episodeMetadata?.episodeNumber,
                watchedAt: watchedAt,
                historyID: nil
            )
            try upsertSyncOperation(
                kind: .addHistory,
                payload: payload,
                dedupeKey: "history:add:\(eventKey)",
                context: context, accountKey: accountKeyProvider() ?? "", deviceID: deviceID
            )

            let planToWatchID: MediaID? = switch id.kind {
            case .movie:
                id
            case .episode:
                episodeMetadata.map {
                    MediaID(kind: .show, id: $0.showTMDbID, traktID: $0.showTraktID)
                }
            default:
                nil
            }

            if let planToWatchID,
               let watchlist = watchlistRecord(for: planToWatchID, context: context),
               watchlist.isInWatchlist {
                watchlist.isInWatchlist = false
                watchlist.localUpdatedAt = now
                watchlist.dirty = true
                let watchlistPayload = SyncOperationPayload(
                    mediaKind: planToWatchID.kind,
                    tmdbID: planToWatchID.tmdbID,
                    traktID: planToWatchID.traktID,
                    showTMDbID: nil,
                    showTraktID: nil,
                    seasonNumber: nil,
                    episodeNumber: nil,
                    watchedAt: nil,
                    historyID: nil
                )
                try upsertSyncOperation(
                    kind: .removeWatchlist,
                    payload: watchlistPayload,
                    dedupeKey: "watchlist:\(planToWatchID.stableKey)",
                    context: context,
                    accountKey: accountKeyProvider() ?? "", deviceID: deviceID
                )
            }

            if let showID = planToWatchID, showID.kind == .show {
                setShowDisposition(.active, for: showID, context: context, now: now)
            }
        }

        try context.save()
        return insertedEventIDs
    }

    func setShowDisposition(_ disposition: ShowDisposition, for showID: MediaID) async throws {
        guard await resetGate.allowsLibraryWork() else {
            throw AppError.unknown("Wait for the library reset to finish before making changes.")
        }
        let context = persistence.makeContext()
        setShowDisposition(disposition, for: showID, context: context, now: Date())
        try context.save()
    }

    func showDisposition(for showID: MediaID) async -> ShowDisposition {
        let context = persistence.makeContext()
        return showDispositionRecord(for: showID, context: context)?.disposition ?? .active
    }

    // MARK: Library Queries

    func watchEvents(for id: MediaID) async -> [WatchHistoryItem] {
        let context = persistence.makeContext()
        return watchedEventRecords(for: id, context: context)
            .filter { !$0.tombstoned }
            .sorted { $0.watchedAt > $1.watchedAt }
            .map(makeHistoryItem(from:))
    }

    func watchHistory() async -> [WatchHistoryItem] {
        let context = persistence.makeContext()
        return allWatchedEventRecords(context: context)
            .filter { !$0.tombstoned }
            .sorted { $0.watchedAt > $1.watchedAt }
            .map(makeHistoryItem(from:))
    }

    /// Unlike the display reader, a failed store read must not look like an empty replacement snapshot.
    func watchHistoryForSharing() async throws -> [WatchHistoryItem] {
        guard await resetGate.allowsLibraryWork() else { throw CancellationError() }
        let context = persistence.makeContext()
        let generation = LibraryGenerationPolicy.currentGeneration(in: context)
        return try context.fetch(FetchDescriptor<WatchedEventRecord>())
            .filter {
                !$0.tombstoned && LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generation)
            }
            .map(makeHistoryItem(from:))
    }

    private func makeHistoryItem(from event: WatchedEventRecord) -> WatchHistoryItem {
        WatchHistoryItem(
            id: event.recordID,
            mediaID: event.mediaID,
            showID: event.showTMDbID.map { showTMDbID in
                MediaID(kind: .show, id: showTMDbID, traktID: event.showTraktID)
            },
            seasonNumber: event.seasonNumber,
            episodeNumber: event.episodeNumber,
            watchedAt: event.watchedAt
        )
    }

    func removeWatchEvent(eventID: UUID) async throws {
        let deviceID = await deviceIdentityStore.currentDeviceID()
        guard await resetGate.allowsLibraryWork() else {
            throw AppError.unknown("Wait for the library reset to finish before making changes.")
        }
        let context = persistence.makeContext()
        guard let event = watchedEventRecord(forRecordID: eventID, context: context) else { return }

        let account = accountKeyProvider() ?? event.traktHistoryAccountKey
        let historyID = account != nil && (event.traktHistoryAccountKey == nil || event.traktHistoryAccountKey == account)
            ? event.traktHistoryID : nil
        let addKey = "history:add:\(event.eventKey)"
        let outstandingAdds = allSyncOperations(context: context).filter {
            $0.dedupeKey == addKey && $0.accountKey == (account ?? "")
        }
        let mayHaveReachedTrakt = outstandingAdds.contains {
            let payload = try? SyncPayloadCodec.decoder.decode(SyncOperationPayload.self, from: $0.payload)
            return $0.status != .pending || $0.attemptCount > 0 || payload?.historyRequestStartedAt != nil
                || payload?.originDeviceID != deviceID
        }
        if historyID != nil || mayHaveReachedTrakt {
            event.tombstoned = true
            event.dirty = true
            event.updatedAt = Date()

            let payload = SyncOperationPayload(
                mediaKind: event.mediaID.kind,
                tmdbID: event.tmdbID,
                traktID: event.traktID,
                showTMDbID: event.showTMDbID,
                showTraktID: event.showTraktID,
                seasonNumber: event.seasonNumber,
                episodeNumber: event.episodeNumber,
                watchedAt: event.watchedAt,
                historyID: historyID,
                historyAccountKey: historyID == nil ? nil : event.traktHistoryAccountKey
            )
            try upsertSyncOperation(
                kind: .removeHistory,
                payload: payload,
                dedupeKey: "history:remove:\(event.eventKey)",
                context: context, accountKey: account ?? "", deviceID: deviceID
            )
        } else {
            removePendingAddHistory(for: event.eventKey, deviceID: deviceID, context: context)
            if event.traktHistoryID != nil {
                // Keep the local removal across imports from the previous or unknown account.
                event.tombstoned = true
                event.dirty = true
                event.updatedAt = Date()
            } else {
                context.delete(event)
            }
        }

        try context.save()
    }

    func latestWatchEventID(for id: MediaID) async -> UUID? {
        let context = persistence.makeContext()
        if id.kind == .episode, let episode = episodeRecord(forTMDbID: id.tmdbID, context: context) {
            return watchedEventRecords(forShowID: episode.showTMDbID, context: context)
                .filter { $0.seasonNumber == episode.seasonNumber && $0.episodeNumber == episode.episodeNumber && !$0.tombstoned }
                .sorted(by: { $0.watchedAt > $1.watchedAt })
                .first?
                .recordID
        }

        return watchedEventRecords(for: id, context: context)
            .filter { !$0.tombstoned }
            .sorted(by: { $0.watchedAt > $1.watchedAt })
            .first?
            .recordID
    }

    func isInWatchlist(_ id: MediaID) async -> Bool {
        let context = persistence.makeContext()
        return watchlistRecord(for: id, context: context)?.isInWatchlist == true
    }

    func isEpisodeWatched(_ ref: EpisodeRef) async -> Bool {
        let context = persistence.makeContext()
        return watchedEventRecords(forShowID: ref.showId, context: context)
            .contains {
                !$0.tombstoned &&
                $0.seasonNumber == ref.season &&
                $0.episodeNumber == ref.episode
            }
    }

    func previousUnwatchedEpisodes(before episode: EpisodeDetails) async -> [MediaID] {
        let showID = MediaID(kind: .show, id: episode.showId, traktID: episode.showTraktID)
        await enrichEpisodeCatalog(for: showID, throughSeason: episode.seasonNumber)

        let context = persistence.makeContext()
        let watchedKeys = Set(
            watchedEventRecords(forShowID: episode.showId, context: context)
                .filter { !$0.tombstoned }
                .compactMap { event -> String? in
                    guard let season = event.seasonNumber, let number = event.episodeNumber else { return nil }
                    return "ep:\(episode.showId):S\(season):E\(number)"
                }
        )

        return allEpisodeRecords(forShowID: episode.showId, context: context)
            .filter {
                $0.seasonNumber > 0
                    && ($0.seasonNumber, $0.episodeNumber) < (episode.seasonNumber, episode.episodeNumber)
                    && EpisodeAvailability.isReleased(airDate: $0.airDate, airedAt: $0.airedAt)
                    && !watchedKeys.contains($0.episodeKey)
            }
            .sorted {
                ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber)
            }
            .map { MediaID(kind: .episode, id: $0.tmdbID, traktID: $0.traktID) }
    }

    func movieLibraryItems() async throws -> [LibraryMovieItem] {
        try await snapshotReader.movieItems()
    }

    func releaseNotificationSnapshot(referenceDate: Date = .now) async throws -> ReleaseNotificationSnapshot {
        try await snapshotReader.releaseNotificationSnapshot(referenceDate: referenceDate)
    }

    private func previewScope() -> LibraryPreviewStore.Scope? {
        // Read without creating or repairing generation markers. Fail closed on errors.
        guard let markers = try? persistence.makeContext().fetch(FetchDescriptor<LibraryGenerationRecord>()) else {
            return nil
        }
        return .init(
            generation: markers.max(by: { $0.changedAt < $1.changedAt })?.generationID
                ?? LibraryGenerationPolicy.legacyGenerationID,
            accountKey: accountKeyProvider()
        )
    }

    func savedMovieLibraryItems() -> [LibraryMovieItem]? {
        guard let scope = previewScope() else { return nil }
        return previewStore?.movies(scope: scope).map(withMovieCatalogAvailability)
    }

    func savedShowLibrarySnapshot() -> ShowLibrarySnapshot? {
        guard let scope = previewScope(), let items = previewStore?.shows(scope: scope) else { return nil }
        // Date-sensitive sections are rebuilt using today's date, not the save date.
        return ShowLibrarySnapshot(items: items)
    }

    func movieLibraryItems(revision: Int, forceRefresh: Bool = false) async throws -> [LibraryMovieItem] {
        let scope = previewScope()
        if !forceRefresh, let cachedMovieSnapshot, cachedMovieSnapshot.scope == scope, cachedMovieSnapshot.revision == revision, Date().timeIntervalSince(cachedMovieSnapshot.cachedAt) < 60 {
            return withMovieCatalogAvailability(cachedMovieSnapshot.items)
        }
        let epoch = snapshotEpoch
        let items = try await movieLibraryItems()
        try Task.checkCancellation()
        guard snapshotEpoch == epoch, previewScope() == scope else { throw CancellationError() }
        cachedMovieSnapshot = (revision, scope, .now, items)
        if let scope { previewStore?.saveMovies(items, scope: scope) }
        return withMovieCatalogAvailability(items)
    }

    func showLibraryItems() async throws -> [LibraryShowItem] {
        try await snapshotReader.showItems()
    }

    func showLibraryItem(for showID: Int) async throws -> LibraryShowItem? {
        // Keep the quick update independent of any queued full-library read.
        try await LibrarySnapshotReader(persistence: persistence).showItems(for: showID).first
    }

    func showLibrarySnapshot(revision: Int, forceRefresh: Bool = false) async throws -> ShowLibrarySnapshot {
        let scope = previewScope()
        if !forceRefresh, let cachedShowSnapshot, cachedShowSnapshot.scope == scope, cachedShowSnapshot.revision == revision, Date().timeIntervalSince(cachedShowSnapshot.cachedAt) < 60 {
            return cachedShowSnapshot.snapshot
        }

        // A forced refresh bypasses the cache, but can still share a current read.
        // Opening Shows must not cancel the launch prewarm (or another visible reader).
        // Actual library/metadata changes invalidate the in-flight task separately.
        let pending: (revision: Int, scope: LibraryPreviewStore.Scope?, token: UUID, task: Task<ShowLibrarySnapshot, Error>)
        if let existing = showSnapshotTask, existing.revision == revision, existing.scope == scope {
            pending = existing
        } else {
            let snapshotReader = snapshotReader
            let task = Task {
                let items = try await snapshotReader.showItems()
                try Task.checkCancellation()
                return ShowLibrarySnapshot(items: items)
            }
            pending = (revision, scope, UUID(), task)
            showSnapshotTask = pending
        }
        let task = pending.task
        let token = pending.token
        let epoch = snapshotEpoch

        do {
            let snapshot = try await task.value
            guard snapshotEpoch == epoch, previewScope() == scope else { throw CancellationError() }
            if showSnapshotTask?.token == token {
                if let scope { previewStore?.saveShows(snapshot.all, scope: scope) }
                cachedShowSnapshot = (revision, scope, .now, snapshot)
                showSnapshotTask = nil
            }
            // A disappearing tab can cancel its waiter without discarding a valid
            // shared result needed by the launch prewarm or another screen.
            try Task.checkCancellation()
            return snapshot
        } catch {
            if showSnapshotTask?.token == token {
                showSnapshotTask = nil
            }
            // Catalog writes or another refresh can supersede a shared read.
            // A caller that is still on screen should receive the replacement.
            if error.isCancelled, !Task.isCancelled {
                return try await showLibrarySnapshot(revision: revision)
            }
            throw error
        }
    }

    func showProgress(for showID: MediaID) async throws -> ShowProgress {
        try await detailReader.readMetadata { context in
            let episodes = self.allEpisodeRecords(forShowID: showID.tmdbID, context: context)
            let events = self.watchedEventRecords(forShowID: showID.tmdbID, context: context).filter { !$0.tombstoned }
            return self.makeShowProgress(
                for: showID,
                media: self.mediaRecord(for: showID, context: context),
                episodeRows: episodes,
                events: events
            )
        }
    }

    /// Fill in the current season and its nearest neighbors when opened from a cold cache.
    func prepareAdjacentEpisodeCatalog(for ref: EpisodeRef) async {
        let showID = MediaID(kind: .show, id: ref.showId, traktID: ref.showTraktID)
        guard let seasons = try? await detailReader.readMetadata({ context in
            self.mediaRecord(for: showID, context: context).flatMap { self.decodeSeasons($0.seasonsData) }
        }) else { return }

        let regularSeasons = seasons.filter { $0.seasonNumber > 0 }
        let nearbySeasons = [
            regularSeasons.filter { $0.seasonNumber < ref.season }.max { $0.seasonNumber < $1.seasonNumber },
            seasons.first { $0.seasonNumber == ref.season },
            regularSeasons.filter { $0.seasonNumber > ref.season }.min { $0.seasonNumber < $1.seasonNumber }
        ].compactMap { $0 }
        guard let counts = try? await detailReader.episodeCounts(
            for: showID.tmdbID, seasons: nearbySeasons.map(\.seasonNumber)
        ) else { return }
        for season in nearbySeasons {
            guard !Task.isCancelled else { return }
            let cachedCount = counts[season.seasonNumber, default: 0]
            if cachedCount == 0 || season.episodeCount.map({ cachedCount < $0 }) == true {
                _ = try? await episodes(for: showID, seasonNumber: season.seasonNumber)
            }
        }
    }

    /// Neighboring released episodes in season and episode order.
    func adjacentReleasedEpisodes(to ref: EpisodeRef) async throws -> (previous: EpisodeDetails?, next: EpisodeDetails?) {
        try await detailReader.readMetadata { context in
            let released = self.allEpisodeRecords(forShowID: ref.showId, context: context).filter {
                $0.seasonNumber > 0 && EpisodeAvailability.isReleased(airDate: $0.airDate, airedAt: $0.airedAt)
            }
            let position = (ref.season, ref.episode)
            let previous = released.filter { ($0.seasonNumber, $0.episodeNumber) < position }
                .max { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
            let next = released.filter { ($0.seasonNumber, $0.episodeNumber) > position }
                .min { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
            return (previous.map(self.mapEpisodeRecord(_:)), next.map(self.mapEpisodeRecord(_:)))
        }
    }

    private nonisolated func makeShowProgress(for showID: MediaID,
                                  media: MediaRecord?,
                                  episodeRows: [EpisodeRecord],
                                  events: [WatchedEventRecord]) -> ShowProgress {
        let watchedKeys = Set(events.compactMap { event -> String? in
            guard let season = event.seasonNumber, let episode = event.episodeNumber else { return nil }
            return "ep:\(showID.tmdbID):S\(season):E\(episode)"
        })

        let trackableEpisodeRows: [EpisodeRecord] = {
            let regularEpisodes = episodeRows.filter { $0.seasonNumber > 0 }
            return regularEpisodes.isEmpty ? episodeRows : regularEpisodes
        }()
        let trackableKeys = Set(trackableEpisodeRows.map { "ep:\(showID.tmdbID):S\($0.seasonNumber):E\($0.episodeNumber)" })

        let trackedWatchedKeys = Set(events.compactMap { event -> String? in
            guard let season = event.seasonNumber, let episode = event.episodeNumber else { return nil }
            let key = "ep:\(showID.tmdbID):S\(season):E\(episode)"
            return trackableKeys.contains(key) ? key : nil
        })

        let released = trackableEpisodeRows.filter {
            EpisodeAvailability.isReleased(airDate: $0.airDate, airedAt: $0.airedAt)
        }

        let remaining = released.filter { row in
            !trackedWatchedKeys.contains("ep:\(showID.tmdbID):S\(row.seasonNumber):E\(row.episodeNumber)")
        }

        let totalEpisodes = media?.totalEpisodes ?? trackableEpisodeRows.count.nonZero
        let next = remaining.min {
            ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber)
        }.map {
            ShowProgress.NextEpisode(
                tmdbID: $0.tmdbID,
                traktID: $0.traktID,
                season: $0.seasonNumber,
                episode: $0.episodeNumber,
                airDate: $0.airDate,
                airedAt: $0.airedAt,
                stillPath: $0.stillPath,
                name: $0.name
            )
        }
        let nextUpcoming = trackableEpisodeRows
            .filter { !EpisodeAvailability.isReleased(airDate: $0.airDate, airedAt: $0.airedAt) }
            .filter {
                !trackedWatchedKeys.contains(
                    "ep:\(showID.tmdbID):S\($0.seasonNumber):E\($0.episodeNumber)"
                )
            }
            .sorted {
                ($0.airedAt ?? $0.airDate ?? .distantFuture) < ($1.airedAt ?? $1.airDate ?? .distantFuture)
            }
            .first
            .map {
                ShowProgress.NextEpisode(
                    tmdbID: $0.tmdbID,
                    traktID: $0.traktID,
                    season: $0.seasonNumber,
                    episode: $0.episodeNumber,
                    airDate: $0.airDate,
                    airedAt: $0.airedAt,
                    stillPath: $0.stillPath,
                    name: $0.name
                )
            }
        let mostRecentWatchedSeason = events
            .compactMap(\.seasonNumber)
            .filter { $0 > 0 }
            .max()

        return ShowProgress(
            watchedEpisodeKeys: watchedKeys,
            watchedCount: trackedWatchedKeys.count,
            totalEpisodes: totalEpisodes,
            remainingReleased: remaining.count,
            nextEpisode: next,
            nextUpcomingEpisode: nextUpcoming,
            mostRecentWatchedSeason: mostRecentWatchedSeason,
            watchedReleasedCount: released.count - remaining.count,
            hasVerifiedTotal: media?.totalEpisodes.map { $0 > 0 } ?? false
        )
    }

    // MARK: Metadata Enrichment

    func enrichMetadata(for mediaID: MediaID) async throws {
        _ = try await mediaDetails(for: mediaID)
    }

    /// Refresh a small watchlist batch only; no requests are tied to tile rendering.
    func refreshMissingMovieReleaseMetadata(for ids: [MediaID]) async -> Bool {
        let candidates = ids.lazy.filter {
            self.shouldEnrichMovieArtwork($0)
                && self.metadataFreshness.needsRefresh(self.movieReleaseFreshnessKey(for: $0), after: 24 * 3600)
        }
        let batch = Array(candidates.prefix(MovieReleaseLookupThrottle.maximumBatchSize))
        guard !Task.isCancelled, movieReleaseLookupThrottle.reserveBatch(candidateCount: batch.count, at: .now)
        else { return false }
        var refreshed = false
        for id in batch {
            guard !Task.isCancelled else { break }
            do {
                _ = try await mediaDetails(for: id, forceRefresh: true)
                refreshed = true
            } catch {
                if error.isCancelled { break }
            }
        }
        return refreshed
    }

    func enrichShowProgress(for showID: MediaID) async throws {
        _ = try await mediaDetails(for: showID)

        let context = persistence.makeContext()
        guard let media = mediaRecord(for: showID, context: context),
              let seasons = decodeSeasons(media.seasonsData) else {
            return
        }

        let cachedEpisodeCounts = try await snapshotReader.episodeCounts(
            for: showID.tmdbID, seasons: seasons.map(\.seasonNumber)
        )

        for season in seasons
        where season.seasonNumber >= 0
            && (season.episodeCount.map {
                cachedEpisodeCounts[season.seasonNumber, default: 0] < $0
            } ?? true) {
            try Task.checkCancellation()
            _ = try await episodes(for: showID, seasonNumber: season.seasonNumber)
            await Task.yield()
        }
    }

    private func enrichEpisodeCatalog(for showID: MediaID, throughSeason targetSeason: Int) async {
        guard case let .show(show) = try? await mediaDetails(for: showID) else { return }

        let context = persistence.makeContext()
        let cachedEpisodeCounts = Dictionary(
            grouping: allEpisodeRecords(forShowID: showID.tmdbID, context: context),
            by: \.seasonNumber
        )
        .mapValues(\.count)

        for season in show.seasons
        where season.seasonNumber > 0
            && season.seasonNumber <= targetSeason
            && (season.episodeCount.map {
                cachedEpisodeCounts[season.seasonNumber, default: 0] < $0
            } ?? true) {
            guard !Task.isCancelled else { return }
            _ = try? await episodes(for: showID, seasonNumber: season.seasonNumber)
        }
    }

    func enrichUpcomingEpisodeAirtimes(for showID: MediaID) async -> Bool {
        guard let airtimeProvider, let showTraktID = showID.traktID else { return false }

        let context = persistence.makeContext()
        let startOfToday = Calendar.current.startOfDay(for: .now)
        let candidates = allEpisodeRecords(forShowID: showID.tmdbID, context: context).filter {
            $0.airedAt == nil && ($0.airDate.map { $0 >= startOfToday } ?? false)
        }
        guard !candidates.isEmpty else { return false }

        var changed = false
        for seasonNumber in Set(candidates.map(\.seasonNumber)).sorted() {
            guard !Task.isCancelled else { return changed }
            guard let airtimes = try? await airtimeProvider.seasonAirtimes(
                showTraktID: showTraktID,
                seasonNumber: seasonNumber
            ) else { continue }

            let byEpisodeNumber = airtimes.reduce(into: [Int: EpisodeAirtime]()) {
                $0[$1.episodeNumber] = $1
            }
            for record in candidates where record.seasonNumber == seasonNumber {
                guard let airtime = byEpisodeNumber[record.episodeNumber] else { continue }
                record.traktID = airtime.traktID ?? record.traktID
                if record.airedAt != airtime.airedAt {
                    record.airedAt = airtime.airedAt
                    changed = true
                }
            }
        }

        if changed {
            try? context.save()
            cachedShowSnapshot = nil
            showSnapshotTask?.task.cancel()
            showSnapshotTask = nil
        }
        return changed
    }

    // MARK: Persistence Mapping

    private func cacheSearchItems(_ items: [SearchItem]) throws {
        guard !items.isEmpty else { return }
        let context = persistence.makeContext()
        let now = Date()
        try removeExpiredMedia(keys: items.map { $0.mediaID.stableKey }, in: context, now: now)
        for item in items {
            let existing = mediaRecord(for: item.mediaID, context: context)
            if let existing {
                existing.traktID = existing.traktID ?? item.traktID
                existing.title = existing.title.isEmpty ? item.title : existing.title
                existing.posterPath = existing.posterPath ?? item.posterPath
                existing.updatedAt = now
            } else {
                let record = MediaRecord(
                    kind: item.kind,
                    tmdbID: item.id,
                    traktID: item.traktID,
                    title: item.title,
                    posterPath: item.posterPath,
                    updatedAt: now
                )
                context.insert(record)
            }
        }
        try context.save()
    }

    private func removeExpiredMedia(keys: [String], in context: ModelContext, now: Date = .now) throws {
        let cutoff = Persistence.metadataCutoff(at: now)
        let expired = try context.fetch(FetchDescriptor<MediaRecord>(predicate: #Predicate {
            keys.contains($0.mediaKey) && ($0.metadataCachedAt <= cutoff || $0.metadataCachedAt > now)
        }))
        for record in expired { context.delete(record) }
    }

    private func upsertMovie(_ movie: MovieDetails, requestedID: MediaID) throws {
        let context = persistence.makeContext()
        try removeExpiredMedia(keys: [requestedID.stableKey], in: context)
        let status = MovieCatalogReleaseEvidence(
            hasVerifiedDay: movie.common.releaseDate != nil, providerStatus: movie.statusRaw,
            releaseCalendar: movie.releaseCalendar
        ).stored
        let existing = mediaRecord(for: requestedID, context: context)
        if let existing {
            existing.traktID = requestedID.traktID ?? existing.traktID
            existing.title = movie.common.title
            existing.overview = movie.common.overview
            existing.tagline = movie.common.tagline
            existing.posterPath = movie.common.posterPath
            existing.backdropPath = movie.common.backdropPath
            existing.rating = movie.common.rating
            existing.ratingCount = movie.common.ratingCount
            existing.genres = movie.common.genres
            let priorHadDay = MovieCatalogReleaseEvidence.hasUsableDay(date: existing.releaseDate, stored: existing.statusRaw)
            // Keep an imported year for the existing year display/sort, but
            // never turn it into a confirmed day when TMDB gives no date.
            existing.releaseDate = movie.common.releaseDate ?? (priorHadDay ? nil : existing.releaseDate)
            existing.runtimeMinutes = movie.runtimeMinutes
            existing.statusRaw = status
            existing.updatedAt = .now
        } else {
            context.insert(
                MediaRecord(
                    kind: .movie,
                    tmdbID: movie.common.id,
                    traktID: requestedID.traktID ?? movie.common.traktID,
                    title: movie.common.title,
                    overview: movie.common.overview,
                    tagline: movie.common.tagline,
                    posterPath: movie.common.posterPath,
                    backdropPath: movie.common.backdropPath,
                    rating: movie.common.rating,
                    ratingCount: movie.common.ratingCount,
                    genres: movie.common.genres,
                    releaseDate: movie.common.releaseDate,
                    runtimeMinutes: movie.runtimeMinutes,
                    statusRaw: status,
                    updatedAt: .now
                )
            )
        }
        try context.save()
    }

    private func upsertShow(_ show: ShowDetails, requestedID: MediaID) throws {
        let context = persistence.makeContext()
        try removeExpiredMedia(keys: [requestedID.stableKey], in: context)
        let seasonsData = try JSONEncoder().encode(show.seasons.map {
            StoredShowSeason(
                id: $0.id,
                traktID: $0.traktID,
                seasonNumber: $0.seasonNumber,
                name: $0.name,
                episodeCount: $0.episodeCount,
                posterPath: $0.posterPath
            )
        })

        let existing = mediaRecord(for: requestedID, context: context)
        if let existing {
            existing.traktID = requestedID.traktID ?? existing.traktID
            existing.title = show.common.title
            existing.overview = show.common.overview
            existing.tagline = show.common.tagline
            existing.posterPath = show.common.posterPath
            existing.backdropPath = show.common.backdropPath
            existing.rating = show.common.rating
            existing.ratingCount = show.common.ratingCount
            existing.genres = show.common.genres
            existing.releaseDate = show.common.releaseDate
            existing.totalEpisodes = show.totalEpisodes
            existing.nextAirDate = show.nextAirDate
            existing.statusRaw = show.status
            existing.seasonsData = seasonsData
            existing.updatedAt = .now
        } else {
            context.insert(
                MediaRecord(
                    kind: .show,
                    tmdbID: show.common.id,
                    traktID: requestedID.traktID ?? show.common.traktID,
                    title: show.common.title,
                    overview: show.common.overview,
                    tagline: show.common.tagline,
                    posterPath: show.common.posterPath,
                    backdropPath: show.common.backdropPath,
                    rating: show.common.rating,
                    ratingCount: show.common.ratingCount,
                    genres: show.common.genres,
                    releaseDate: show.common.releaseDate,
                    totalEpisodes: show.totalEpisodes,
                    nextAirDate: show.nextAirDate,
                    statusRaw: show.status,
                    seasonsData: seasonsData,
                    updatedAt: .now
                )
            )
        }
        try context.save()
    }

    private func upsertEpisodes(_ episodes: [EpisodeDetails], for showID: MediaID) throws {
        guard !episodes.isEmpty else { return }
        let context = persistence.makeContext()
        let encoder = JSONEncoder()
        let seasonNumbers = Array(Set(episodes.map(\.seasonNumber)))
        let showTMDbID = showID.tmdbID
        let now = Date()
        let cutoff = Persistence.metadataCutoff(at: now)
        let expired = try context.fetch(FetchDescriptor<EpisodeRecord>(predicate: #Predicate {
            $0.showTMDbID == showTMDbID && seasonNumbers.contains($0.seasonNumber) &&
                ($0.metadataCachedAt <= cutoff || $0.metadataCachedAt > now)
        }))
        for episode in expired { context.delete(episode) }
        var existingByKey = Dictionary(
            seasonNumbers.flatMap { episodeRecords(forShowID: showID.tmdbID, seasonNumber: $0, context: context) }.map {
                ("\($0.seasonNumber):\($0.episodeNumber)", $0)
            },
            uniquingKeysWith: { first, _ in first }
        )

        for episode in episodes {
            if let existing = existingByKey["\(episode.seasonNumber):\(episode.episodeNumber)"] {
                existing.traktID = episode.traktID ?? existing.traktID
                existing.showTraktID = showID.traktID ?? existing.showTraktID
                existing.name = episode.name
                existing.airDate = episode.airDate
                existing.airedAt = episode.airedAt ?? existing.airedAt
                existing.stillPath = episode.stillPath ?? existing.stillPath
                existing.overview = episode.overview ?? existing.overview
                existing.extrasData = try episode.extras.map { try encoder.encode($0) } ?? existing.extrasData
                existing.updatedAt = .now
            } else {
                let record = EpisodeRecord(
                    showTMDbID: showID.tmdbID,
                    showTraktID: showID.traktID,
                    tmdbID: episode.id,
                    traktID: episode.traktID,
                    seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber,
                    name: episode.name,
                    airDate: episode.airDate,
                    airedAt: episode.airedAt,
                    stillPath: episode.stillPath,
                    overview: episode.overview,
                    extrasData: try episode.extras.map { try encoder.encode($0) },
                    updatedAt: .now
                )
                context.insert(record)
                existingByKey["\(episode.seasonNumber):\(episode.episodeNumber)"] = record
            }
        }

        try context.save()
        cachedShowSnapshot = nil
        showSnapshotTask?.task.cancel()
        showSnapshotTask = nil
    }

    private func upsertSyncOperation(kind: SyncOperationKind,
                                     payload: SyncOperationPayload,
                                     dedupeKey: String,
                                     context: ModelContext, accountKey: String, deviceID: String) throws {
        var payload = payload
        payload.originDeviceID = deviceID
        payload.mutationAt = Date()
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        if let existing = syncOperation(forDedupeKey: dedupeKey, accountKey: accountKey, deviceID: deviceID, context: context), existing.status == .pending {
            existing.kindRaw = kind.rawValue
            existing.payload = try SyncPayloadCodec.encoder.encode(payload)
            existing.status = .pending
            existing.claimedAt = nil
            existing.claimedByDeviceID = nil
            existing.generationID = generationID
            existing.createdAt = payload.mutationAt ?? Date()
            existing.nextAttemptAt = nil
            existing.attemptCount = 0
            return
        }

        let operation = SyncOperationRecord(
            kind: kind,
            payload: try SyncPayloadCodec.encoder.encode(payload),
            dedupeKey: dedupeKey,
            accountKey: accountKey,
            generationID: generationID
        )
        context.insert(operation)
    }

    private func removePendingAddHistory(for eventKey: String, deviceID: String, context: ModelContext) {
        let key = "history:add:\(eventKey)"
        if let existing = syncOperation(forDedupeKey: key, accountKey: accountKeyProvider() ?? "", deviceID: deviceID, context: context), existing.status == .pending {
            context.delete(existing)
        }
    }

    private func merged(_ details: MovieDetails, requestedID: MediaID) -> MovieDetails {
        let common = MediaCommon(
            id: details.common.id,
            traktID: requestedID.traktID ?? details.common.traktID,
            title: details.common.title,
            overview: details.common.overview,
            tagline: details.common.tagline,
            posterPath: details.common.posterPath,
            backdropPath: details.common.backdropPath,
            rating: details.common.rating,
            ratingCount: details.common.ratingCount,
            genres: details.common.genres,
            releaseDate: details.common.releaseDate
        )
        return MovieDetails(common: common, runtimeMinutes: details.runtimeMinutes, statusRaw: details.statusRaw,
                            releaseCalendar: details.releaseCalendar, releaseDayVerified: details.releaseDayVerified)
    }

    private func merged(_ details: ShowDetails, requestedID: MediaID) -> ShowDetails {
        let common = MediaCommon(
            id: details.common.id,
            traktID: requestedID.traktID ?? details.common.traktID,
            title: details.common.title,
            overview: details.common.overview,
            tagline: details.common.tagline,
            posterPath: details.common.posterPath,
            backdropPath: details.common.backdropPath,
            rating: details.common.rating,
            ratingCount: details.common.ratingCount,
            genres: details.common.genres,
            releaseDate: details.common.releaseDate
        )
        return ShowDetails(
            common: common,
            seasons: details.seasons,
            totalEpisodes: details.totalEpisodes,
            nextAirDate: details.nextAirDate,
            status: details.status
        )
    }

    private nonisolated func isMediaRecordComplete(_ record: MediaRecord) -> Bool {
        guard !record.title.isEmpty, record.posterPath != nil else { return false }

        switch record.kind {
        case .movie:
            // Search results only cache title/poster. Do not present that partial
            // record as a full movie detail, or the detail sheet has only its header.
            return record.overview?.isEmpty == false
                || record.backdropPath != nil
                || record.runtimeMinutes != nil
        case .show:
            return record.overview?.isEmpty == false && record.seasonsData != nil
        default:
            return false
        }
    }

    private nonisolated func mapMediaRecord(_ record: MediaRecord) throws -> MediaDetails {
        let common = MediaCommon(
            id: record.tmdbID,
            traktID: record.traktID,
            title: record.title,
            overview: record.overview,
            tagline: record.tagline,
            posterPath: record.posterPath,
            backdropPath: record.backdropPath,
            rating: record.rating,
            ratingCount: record.ratingCount,
            genres: record.genres,
            releaseDate: record.releaseDate
        )

        switch record.kind {
        case .movie:
            let evidence = MovieCatalogReleaseEvidence(stored: record.statusRaw)
            return .movie(MovieDetails(common: common, runtimeMinutes: record.runtimeMinutes,
                                       statusRaw: evidence.providerStatus, releaseCalendar: evidence.releaseCalendar,
                                       releaseDayVerified: MovieCatalogReleaseEvidence.hasUsableDay(date: record.releaseDate,
                                                                                                  stored: record.statusRaw)))
        case .show:
            let seasons = decodeSeasons(record.seasonsData)?.map {
                ShowDetails.Season(
                    id: $0.id,
                    traktID: $0.traktID,
                    seasonNumber: $0.seasonNumber,
                    name: $0.name,
                    episodeCount: $0.episodeCount,
                    posterPath: $0.posterPath
                )
            } ?? []
            return .show(
                ShowDetails(
                    common: common,
                    seasons: seasons,
                    totalEpisodes: record.totalEpisodes,
                    nextAirDate: record.nextAirDate,
                    status: record.statusRaw
                )
            )
        default:
            throw AppError.featureNotImplemented("Only movie and show detail mapping is supported.")
        }
    }

    private nonisolated func mapEpisodeRecord(_ record: EpisodeRecord) -> EpisodeDetails {
        let decoder = JSONDecoder()
        let extras = record.extrasData.flatMap { try? decoder.decode(EpisodeDetails.Extras.self, from: $0) }
        return EpisodeDetails(
            id: record.tmdbID,
            traktID: record.traktID,
            showId: record.showTMDbID,
            showTraktID: record.showTraktID,
            seasonNumber: record.seasonNumber,
            episodeNumber: record.episodeNumber,
            name: record.name,
            airDate: record.airDate,
            airedAt: record.airedAt,
            stillPath: record.stillPath,
            overview: record.overview,
            extras: extras
        )
    }

    private func mapShowStatus(_ record: MediaRecord?) -> ShowStatusSnapshot {
        let ended = ShowStatusSnapshot.isEnded(catalogStatus: record?.statusRaw)
        if ended { return .init(bucket: .ended, nextAirDate: nil) }
        let nextAirDate = record?.nextAirDate

        let bucket: ShowStatusSnapshot.Bucket = {
            if let nextAirDate,
               Calendar.current.startOfDay(for: nextAirDate) >= Calendar.current.startOfDay(for: Date()) {
                return .airing
            }
            return .returning
        }()

        return ShowStatusSnapshot(bucket: bucket, nextAirDate: nextAirDate)
    }

    private nonisolated func decodeSeasons(_ data: Data?) -> [StoredShowSeason]? {
        guard let data else { return nil }
        return try? JSONDecoder().decode([StoredShowSeason].self, from: data)
    }

    // MARK: Record Queries

    private nonisolated func mediaRecord(for id: MediaID, context: ModelContext) -> MediaRecord? {
        let mediaKey = id.stableKey
        let now = Date()
        let cutoff = Persistence.metadataCutoff(at: now)
        var descriptor = FetchDescriptor<MediaRecord>(
            predicate: #Predicate { $0.mediaKey == mediaKey && $0.metadataCachedAt > cutoff && $0.metadataCachedAt <= now }
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private nonisolated func episodeRecord(for ref: EpisodeRef, context: ModelContext) -> EpisodeRecord? {
        let showID = ref.showId
        let seasonNumber = ref.season
        let episodeNumber = ref.episode
        let now = Date()
        let cutoff = Persistence.metadataCutoff(at: now)
        var descriptor = FetchDescriptor<EpisodeRecord>(
            predicate: #Predicate {
                $0.showTMDbID == showID &&
                    $0.seasonNumber == seasonNumber &&
                    $0.episodeNumber == episodeNumber && $0.metadataCachedAt > cutoff && $0.metadataCachedAt <= now
            }
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private nonisolated func episodeRecord(forTMDbID tmdbID: Int, context: ModelContext) -> EpisodeRecord? {
        let now = Date()
        let cutoff = Persistence.metadataCutoff(at: now)
        var descriptor = FetchDescriptor<EpisodeRecord>(
            predicate: #Predicate { $0.tmdbID == tmdbID && $0.metadataCachedAt > cutoff && $0.metadataCachedAt <= now }
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func watchlistRecord(for id: MediaID, context: ModelContext) -> WatchlistRecord? {
        let kind = id.kind.rawValue
        let tmdbID = id.tmdbID
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        let descriptor = FetchDescriptor<WatchlistRecord>(
            predicate: #Predicate { $0.kindRaw == kind && $0.tmdbID == tmdbID }
        )
        return (try? context.fetch(descriptor))?.filter {
            LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID)
        }.max { WatchlistRecord.prefersMembership($1, over: $0) }
    }

    private func showDispositionRecord(for id: MediaID, context: ModelContext) -> ShowDispositionRecord? {
        let mediaKey = id.stableKey
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        let descriptor = FetchDescriptor<ShowDispositionRecord>(
            predicate: #Predicate { $0.mediaKey == mediaKey }
        )
        return (try? context.fetch(descriptor))?.first {
            LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID)
        }
    }

    private func setShowDisposition(
        _ disposition: ShowDisposition,
        for showID: MediaID,
        context: ModelContext,
        now: Date
    ) {
        let record = showDispositionRecord(for: showID, context: context)
            ?? ShowDispositionRecord(
                showID: showID,
                disposition: disposition,
                updatedAt: now,
                generationID: LibraryGenerationPolicy.currentGeneration(in: context)
            )
        if record.modelContext == nil { context.insert(record) }
        record.traktID = showID.traktID ?? record.traktID
        record.disposition = disposition
        record.updatedAt = now
    }

    private func watchedEventRecord(forRecordID recordID: UUID, context: ModelContext) -> WatchedEventRecord? {
        allWatchedEventRecords(context: context).first { $0.recordID == recordID }
    }

    private func watchedEventRecord(forEventKey key: String, context: ModelContext) -> WatchedEventRecord? {
        allWatchedEventRecords(context: context).first { $0.eventKey == key }
    }

    private func syncOperation(forDedupeKey key: String, accountKey: String, deviceID: String, context: ModelContext) -> SyncOperationRecord? {
        allSyncOperations(context: context).first {
            $0.dedupeKey == key && $0.accountKey == accountKey && $0.status == .pending
                && (try? SyncPayloadCodec.decoder.decode(SyncOperationPayload.self, from: $0.payload).originDeviceID) == deviceID
        }
    }

    private func allMediaRecords(context: ModelContext) -> [MediaRecord] {
        (try? context.fetch(FetchDescriptor<MediaRecord>())) ?? []
    }

    private nonisolated func allEpisodeRecords(context: ModelContext) -> [EpisodeRecord] {
        (try? context.fetch(FetchDescriptor<EpisodeRecord>())) ?? []
    }

    private nonisolated func allEpisodeRecords(forShowID showID: Int, context: ModelContext) -> [EpisodeRecord] {
        let now = Date()
        let cutoff = Persistence.metadataCutoff(at: now)
        return (try? context.fetch(FetchDescriptor<EpisodeRecord>(
            predicate: #Predicate { $0.showTMDbID == showID && $0.metadataCachedAt > cutoff && $0.metadataCachedAt <= now },
            sortBy: [
                SortDescriptor(\.seasonNumber),
                SortDescriptor(\.episodeNumber)
            ]
        ))) ?? []
    }

    private nonisolated func episodeRecords(forShowID showID: Int, seasonNumber: Int, context: ModelContext) -> [EpisodeRecord] {
        let now = Date()
        let cutoff = Persistence.metadataCutoff(at: now)
        return (try? context.fetch(FetchDescriptor<EpisodeRecord>(
            predicate: #Predicate {
                $0.showTMDbID == showID && $0.metadataCachedAt > cutoff && $0.metadataCachedAt <= now && $0.seasonNumber == seasonNumber
            },
            sortBy: [SortDescriptor(\.episodeNumber)]
        ))) ?? []
    }

    private func allWatchlistRecords(context: ModelContext) -> [WatchlistRecord] {
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        return ((try? context.fetch(FetchDescriptor<WatchlistRecord>())) ?? [])
            .filter { LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID) }
    }

    private func allWatchedEventRecords(context: ModelContext) -> [WatchedEventRecord] {
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        return ((try? context.fetch(FetchDescriptor<WatchedEventRecord>())) ?? [])
            .filter { LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID) }
    }

    private func allShowDispositionRecords(context: ModelContext) -> [ShowDispositionRecord] {
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        return ((try? context.fetch(FetchDescriptor<ShowDispositionRecord>())) ?? [])
            .filter { LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID) }
    }

    private nonisolated func watchedEventRecords(for id: MediaID, context: ModelContext) -> [WatchedEventRecord] {
        let tmdbID = id.tmdbID
        let kindRaw = id.kind.rawValue
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        return ((try? context.fetch(FetchDescriptor<WatchedEventRecord>(
            predicate: #Predicate { $0.tmdbID == tmdbID && $0.kindRaw == kindRaw }
        ))) ?? [])
        .filter { LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID) }
    }

    private nonisolated func watchedEventRecords(forShowID showID: Int, context: ModelContext) -> [WatchedEventRecord] {
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        return ((try? context.fetch(FetchDescriptor<WatchedEventRecord>(
            predicate: #Predicate { $0.showTMDbID == showID }
        ))) ?? [])
        .filter { LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID) }
    }

    private func allSyncOperations(context: ModelContext) -> [SyncOperationRecord] {
        let generationID = LibraryGenerationPolicy.currentGeneration(in: context)
        return ((try? context.fetch(FetchDescriptor<SyncOperationRecord>())) ?? [])
            .filter { LibraryGenerationPolicy.belongsToCurrentGeneration($0.generationID, current: generationID) }
    }
}

// MARK: - Cache Policies

nonisolated enum EpisodeSeasonCachePolicy {
    static func shouldRefresh(
        cachedCount: Int,
        expectedEpisodeCount: Int?,
        hasMissingArtwork: Bool,
        attemptedArtworkRefresh: Bool
    ) -> Bool {
        guard cachedCount > 0 else { return true }
        if let expectedEpisodeCount, cachedCount < expectedEpisodeCount {
            return true
        }
        return hasMissingArtwork && !attemptedArtworkRefresh
    }
}

private extension Int {
    nonisolated var nonZero: Int? { self == 0 ? nil : self }
}
