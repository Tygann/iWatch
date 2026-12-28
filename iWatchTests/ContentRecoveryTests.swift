import Foundation
import Testing
@testable import iWatch

@Suite @MainActor
struct ContentRecoveryTests {
    @Test
    func latestMovieReportTracksCompletedLookupsIndependentlyOfEachScreen() async throws {
        let container = AppContainer.preview()
        let session = container.session
        #expect(session.latestMovieCatalogReport == nil)
        let first = MediaDetailScreenModel(ref: MediaID(kind: .movie, id: 101, traktID: 1001),
            contentRepository: container.contentRepository, libraryRepository: container.libraryRepository,
            session: session)
        await first.load()
        let success = try #require(session.latestMovieCatalogReport)
        #expect(success.contains("TMDB movie ID: 101"))
        #expect(success.contains("Trakt movie ID: 1001"))
        #expect(success.contains("Lookup: OK"))

        let second = MediaDetailScreenModel(ref: MediaID(kind: .movie, id: 102),
            contentRepository: container.contentRepository, libraryRepository: container.libraryRepository,
            session: session)
        second.recordCatalogOutcome(.notFound)
        let failure = try #require(session.latestMovieCatalogReport)
        #expect(failure.contains("TMDB movie ID: 102"))
        #expect(failure.contains("Lookup: HTTP 404"))
        #expect(!failure.contains("Trakt movie ID"))
        let show = MediaDetailScreenModel(ref: MediaID(kind: .show, id: 202),
            contentRepository: container.contentRepository, libraryRepository: container.libraryRepository,
            session: session)
        await show.load()
        #expect(session.latestMovieCatalogReport == failure)
        first.recordCatalogOutcome(.offline)
        #expect(session.latestMovieCatalogReport?.contains("Network unavailable") == true)
        #expect(second.movieCatalogReport == failure)
    }

    @Test
    func posterWatchedStateUsesLocalHistoryAndRefreshesAfterAddAndRemove() async throws {
        let container = AppContainer.preview()
        let repository = container.contentRepository
        let watched = MediaID(kind: .movie, id: 102)
        let unwatched = MediaID(kind: .movie, id: 101)
        let partialShow = MediaID(kind: .show, id: 202)
        await repository.refreshPosterWatchState(revision: 0)
        #expect(repository.posterWatchState.label(for: watched, revision: 0) == "Watched")
        #expect(repository.posterWatchState.label(for: unwatched, revision: 0) == nil)
        #expect(repository.posterWatchState.label(for: .init(kind: .show, id: 102), revision: 0) == nil)
        #expect(repository.posterWatchState.label(for: partialShow, revision: 0) == nil)

        let eventID = try #require(try await container.libraryRepository.addWatchEvent(for: unwatched, watchedAt: .now))
        container.session.markLibraryUpdated()
        let addedRevision = container.session.libraryRevision
        // A new revision must not display the previous snapshot.
        #expect(repository.posterWatchState.label(for: watched, revision: addedRevision) == nil)
        await repository.refreshPosterWatchState(revision: addedRevision)
        #expect(repository.posterWatchState.label(for: unwatched, revision: addedRevision) == "Watched")
        try await container.libraryRepository.removeWatchEvent(eventID: eventID)
        container.session.markLibraryUpdated()
        let removedRevision = container.session.libraryRevision
        await repository.refreshPosterWatchState(revision: removedRevision)
        #expect(repository.posterWatchState.label(for: unwatched, revision: removedRevision) == nil)
        #expect(repository.posterWatchState.label(for: watched, revision: removedRevision) == "Watched")
    }

    @Test
    func posterCompletionDoesNotTreatPartialCaughtUpStoppedOrUnknownSeriesAsCompleted() {
        func show(_ id: Int, status: ShowStatusSnapshot.Bucket, count: Int,
                  total: Int?, remaining: Int, disposition: ShowDisposition = .active,
                  incompleteCatalog: Bool = false) -> LibraryShowItem {
            .init(mediaID: .init(kind: .show, id: id), title: "Fixture", posterPath: nil,
                  status: .init(bucket: status, nextAirDate: nil),
                  progress: .init(watchedEpisodeKeys: [], watchedCount: count, totalEpisodes: total,
                                  remainingReleased: remaining, nextEpisode: nil, nextUpcomingEpisode: nil,
                                  mostRecentWatchedSeason: nil),
                  isInWatchlist: false, disposition: disposition, listedAt: nil, lastWatchedAt: nil,
                  needsProgressEnrichment: incompleteCatalog)
        }
        let snapshot = PosterWatchSnapshot(movies: [], shows: [
            show(1, status: .ended, count: 2, total: 2, remaining: 0),
            show(2, status: .ended, count: 1, total: 2, remaining: 1),
            show(3, status: .returning, count: 2, total: 2, remaining: 0),
            show(4, status: .ended, count: 2, total: 2, remaining: 0, disposition: .stopped),
            show(5, status: .ended, count: 2, total: nil, remaining: 0),
            show(6, status: .ended, count: 2, total: 2, remaining: 0, incompleteCatalog: true)
        ])
        #expect(snapshot.label(for: .init(kind: .show, id: 1)) == "Completed")
        for id in 2...6 { #expect(snapshot.label(for: .init(kind: .show, id: id)) == nil) }
        #expect(snapshot.label(for: .init(kind: .movie, id: 1)) == nil)
    }

    @Test
    func posterWatchStateCoalescesReadersAndRejectsOutdatedRevision() async {
        let state = PosterWatchState()
        let calls = TestValue(0)
        let older = TestValue<CheckedContinuation<PosterWatchSnapshot, Never>?>(nil)
        let first = Task { await state.refresh(revision: 0) {
            calls.value += 1
            return await withCheckedContinuation { older.value = $0 }
        } }
        while older.value == nil { await Task.yield() }
        let second = Task { await state.refresh(revision: 0) {
            calls.value += 1
            return .empty
        } }
        await Task.yield()
        await state.refresh(revision: 1) {
            calls.value += 1
            return .init(watchedMovieIDs: [102], completedShowIDs: [])
        }
        older.value?.resume(returning: .init(watchedMovieIDs: [101], completedShowIDs: []))
        await first.value
        await second.value
        #expect(calls.value == 2)
        #expect(state.label(for: .init(kind: .movie, id: 102), revision: 1) == "Watched")
        #expect(state.label(for: .init(kind: .movie, id: 101), revision: 1) == nil)
        #expect(state.label(for: .init(kind: .movie, id: 101), revision: 0) == nil)
    }

    @Test
    func failuresDoNotExposeProviderBodies() {
        let error = AppError.httpStatus(code: 503, message: "private-token-and-response")
        #expect(!UserFacingError.message(for: error).contains("private"))
        #expect(UserFacingError.message(for: URLError(.notConnectedToInternet)).contains("connection"))
        #expect(UserFacingError.message(for: AppError.rateLimited(retryAfter: 30)).contains("Wait"))
    }

    @Test(arguments: [MediaKind.movie, MediaKind.show])
    func mediaDetailJoinsRatingPrewarmAfterTileDisappears(kind: MediaKind) async throws {
        let container = AppContainer.preview()
        let media = MediaID(kind: kind, id: 101, traktID: nil)
        let rated = MediaSupplementaryDetails(credits: [], watchAvailability: nil, certification: "PG", videos: [])
        let providerCalls = TestValue(0)
        let pending = TestValue<CheckedContinuation<MediaSupplementaryDetails, Never>?>(nil)
        let repository = ContentRepository(library: container.libraryRepository, loadSupplementary: { _, _ in
            providerCalls.value += 1
            guard providerCalls.value == 1 else { return rated }
            return await withCheckedContinuation { pending.value = $0 }
        })

        let warm = Task { await repository.warmSupplementaryDetails(for: media, regionCode: "US") }
        while pending.value == nil { await Task.yield() }
        warm.cancel()
        let finishProvider = Task { @MainActor in
            pending.value?.resume(returning: rated)
            pending.value = nil
        }
        let details = try await repository.supplementaryDetails(for: media, regionCode: "us")
        await finishProvider.value
        await warm.value

        #expect(details.certification == "PG")
        #expect(providerCalls.value == 1)
        #expect(repository.cachedSupplementaryDetails(for: media, regionCode: "US") == rated)
    }

    @Test(arguments: [MediaKind.movie, MediaKind.show])
    func tapStartsRatingAndDetailReusesTheRequest(kind: MediaKind) async throws {
        let container = AppContainer.preview()
        let media = MediaID(kind: kind, id: 101, traktID: nil)
        let rated = MediaSupplementaryDetails(credits: [], watchAvailability: nil, certification: "PG", videos: [])
        let starts = TestValue(0)
        let pending = TestValue<CheckedContinuation<MediaSupplementaryDetails, Never>?>(nil)
        let repository = ContentRepository(library: container.libraryRepository, loadSupplementary: { _, _ in
            starts.value += 1
            guard starts.value == 1 else { return rated }
            return await withCheckedContinuation { pending.value = $0 }
        })

        repository.startSupplementaryDetails(for: media, regionCode: "US")
        while pending.value == nil { await Task.yield() }
        #expect(repository.cachedSupplementaryDetails(for: media, regionCode: "US") == nil)
        repository.startSupplementaryDetails(for: media, regionCode: "us")
        let finish = Task { @MainActor in pending.value?.resume(returning: rated) }
        let details = try await repository.supplementaryDetails(for: media, regionCode: "US")
        await finish.value

        #expect(starts.value == 1)
        #expect(details == rated)
        #expect(repository.cachedSupplementaryDetails(for: media, regionCode: "US") == rated)
    }

    @Test
    func movieReloadFailureKeepsExistingLibraryAndCanRecover() async throws {
        let container = AppContainer.preview()
        let seeded = try await container.libraryRepository.movieLibraryItems()
        #expect(!seeded.isEmpty)
        let fails = TestValue(false)
        let model = MoviesScreenModel(repository: container.libraryRepository, session: container.session,
            loadItems: { _, _ in
                if fails.value { throw URLError(.notConnectedToInternet) }
                return seeded
            })
        await model.load(revision: 0)
        fails.value = true
        await model.load(revision: 1)
        #expect(model.items == seeded)
        #expect(model.errorText != nil)
        fails.value = false
        await model.load(revision: 1)
        #expect(model.errorText == nil)
    }

    @Test
    func showReloadFailureAndCancellationKeepExistingSnapshot() async throws {
        let container = AppContainer.preview()
        let seeded = try await container.libraryRepository.showLibrarySnapshot(revision: 0)
        #expect(!seeded.all.isEmpty)
        let failure = TestValue<Error?>(nil)
        let model = ShowsScreenModel(repository: container.libraryRepository, session: container.session,
            loadSnapshot: { _, _ in
                if let error = failure.value { throw error }
                return seeded
            })
        await model.load(revision: 0)
        failure.value = CancellationError()
        await model.load(revision: 1)
        #expect(model.snapshot == seeded)
        #expect(model.errorText == nil)
        failure.value = URLError(.timedOut)
        await model.load(revision: 1)
        #expect(model.snapshot == seeded)
        #expect(model.errorText != nil)
    }

    @Test
    func olderShowLoadCannotReplaceNewerLibrary() async throws {
        let container = AppContainer.preview()
        let seeded = try await container.libraryRepository.showLibrarySnapshot(revision: 0)
        let pending = TestValue<CheckedContinuation<ShowLibrarySnapshot, Never>?>(nil)
        let model = ShowsScreenModel(repository: container.libraryRepository, session: container.session,
            loadSnapshot: { revision, _ in
                if revision == 0 {
                    return await withCheckedContinuation { pending.value = $0 }
                }
                return seeded
            })
        let older = Task { await model.load(revision: 0) }
        while pending.value == nil { await Task.yield() }
        await model.load(revision: 1)
        #expect(model.snapshot == seeded)
        pending.value?.resume(returning: .empty)
        await older.value
        #expect(model.snapshot == seeded)
        #expect(!model.isLoading)
    }

    @Test
    func olderMovieLoadCannotReplaceNewerLibrary() async throws {
        let container = AppContainer.preview()
        let seeded = try await container.libraryRepository.movieLibraryItems()
        let pending = TestValue<CheckedContinuation<[LibraryMovieItem], Never>?>(nil)
        let model = MoviesScreenModel(repository: container.libraryRepository, session: container.session,
            loadItems: { revision, _ in
                if revision == 0 {
                    return await withCheckedContinuation { pending.value = $0 }
                }
                return seeded
            })
        let older = Task { await model.load(revision: 0) }
        while pending.value == nil { await Task.yield() }
        await model.load(revision: 1)
        pending.value?.resume(returning: [])
        await older.value
        #expect(model.items == seeded)
        #expect(!model.isLoading)
    }

    @Test
    func uncachedSeasonFailureCanRecoverAndEmptySeasonFinishes() async throws {
        let container = AppContainer.preview()
        let show = MediaID(kind: .show, id: 202, traktID: 2002)
        let failing = TestValue(true)
        let model = MediaDetailScreenModel(ref: show, contentRepository: container.contentRepository,
            libraryRepository: container.libraryRepository, session: container.session,
            loadEpisodes: { _, _, _, onCached in
                try await onCached([])
                if failing.value { throw URLError(.notConnectedToInternet) }
                return []
            })
        model.loadState = .loaded(try await container.contentRepository.details(for: show))

        await model.loadSeason(1)
        #expect(model.seasonErrors[1] != nil)
        #expect(model.loadingSeasons.isEmpty)
        failing.value = false
        await model.loadSeason(1)
        #expect(model.seasonErrors[1] == nil)
        #expect(model.episodesBySeason[1] == [])
    }

    @Test(arguments: [false, true])
    func cachedSeasonAppearsBeforeRefreshCompletes(fails: Bool) async throws {
        let container = AppContainer.preview()
        let showID = MediaID(kind: .show, id: 202, traktID: 2002)
        let cached = try await container.contentRepository.cachedEpisodes(for: showID, seasonNumber: 1)
        #expect(!cached.isEmpty)
        let pending = TestValue<CheckedContinuation<[EpisodeDetails], Error>?>(nil)
        let model = MediaDetailScreenModel(ref: showID, contentRepository: container.contentRepository,
            libraryRepository: container.libraryRepository, session: container.session,
            loadEpisodes: { _, _, _, onCached in
                try await onCached(cached)
                return try await withCheckedThrowingContinuation { pending.value = $0 }
            })
        model.loadState = .loaded(try await container.contentRepository.details(for: showID))
        let refresh = Task { await model.loadSeason(1) }
        while pending.value == nil { await Task.yield() }
        #expect(model.loadingSeasons.contains(1))
        #expect(model.episodesBySeason[1] == cached)
        if fails { pending.value?.resume(throwing: URLError(.notConnectedToInternet)) }
        else { pending.value?.resume(returning: Array(cached.prefix(1))) }
        await refresh.value
        #expect(model.episodesBySeason[1] == (fails ? cached : Array(cached.prefix(1))))
        #expect((model.operationError != nil) == fails)
        #expect(model.loadingSeasons.isEmpty)
    }

    @Test
    func browseRailsLoadIndependentlyRetainSuccessfulScopeAndRetryEmptyOrFailedResults() async throws {
        let container = AppContainer.preview()
        let item = SearchItem(id: 1, kind: .movie, title: "Trending fixture", posterPath: nil, year: nil)
        let provider = DiscoveryProvider(id: 8, name: "Fixture Service", logoPath: nil, displayPriority: 1)
        let calls = TestValue(0)
        let providerCalls = TestValue(0)
        let pending = TestValue<CheckedContinuation<[DiscoveryProvider], Error>?>(nil)
        let failTrending = TestValue(false)
        let model = SearchScreenModel(repository: container.libraryRepository, regionCode: "US",
            loadTrending: {
                calls.value += 1
                if failTrending.value { throw URLError(.notConnectedToInternet) }
                return [item]
            }, loadProviders: { region in
                #expect(region == "US")
                providerCalls.value += 1
                if providerCalls.value == 1 {
                    return try await withCheckedThrowingContinuation { pending.value = $0 }
                }
                return [provider]
            })
        let load = Task { await model.bootstrap() }
        for _ in 0..<200 where pending.value == nil || model.trending.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.trending == [item])
        #expect(model.providersStatus.isLoading)
        await model.loadServices()
        #expect(providerCalls.value == 1)
        let continuation = try #require(pending.value)
        continuation.resume(throwing: URLError(.notConnectedToInternet))
        await load.value
        #expect(model.providersStatus.errorText != nil)
        #expect(!model.providersStatus.isLoading)
        await model.loadServices()
        #expect(model.providers == [provider])
        failTrending.value = true
        await model.loadTrending(force: true)
        #expect(model.trending == [item])
        #expect(model.trendingStatus.errorText != nil)
        #expect(calls.value == 2)
        #expect(providerCalls.value == 2)
    }

    @Test
    func servicesRefreshRetainsSameRegionResultsAndRejectsDuplicateRequest() async throws {
        let container = AppContainer.preview()
        let provider = DiscoveryProvider(id: 8, name: "Fixture", logoPath: nil, displayPriority: 1)
        let pending = TestValue<CheckedContinuation<[DiscoveryProvider], any Error>?>(nil)
        let calls = TestValue(0)
        let model = ProviderBrowseModel(repository: container.libraryRepository, regionCode: "US",
            loadProviders: { region in
                #expect(region == "US")
                calls.value += 1
                if calls.value == 2 { return try await withCheckedThrowingContinuation { pending.value = $0 } }
                return [provider]
            })
        #expect(!model.hasResolved)
        await model.load()
        #expect(model.providers == [provider])
        let refresh = Task { await model.load() }
        for _ in 0..<200 where pending.value == nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(model.isLoading)
        #expect(model.providers == [provider])
        await model.load()
        #expect(calls.value == 2)
        let continuation = try #require(pending.value)
        continuation.resume(throwing: URLError(.notConnectedToInternet))
        await refresh.value
        #expect(model.providers == [provider])
        #expect(model.errorText != nil)
        await model.load()
        #expect(model.errorText == nil)
        #expect(!model.isLoading)
    }

    @Test
    func confirmedEmptyRailDoesNotReloadUntilExplicitRefreshAndSearchDebounceIsLoading() async {
        let container = AppContainer.preview()
        let count = TestValue(0)
        let model = SearchScreenModel(repository: container.libraryRepository, regionCode: "US",
            search: { _ in [] }, loadTrending: { count.value += 1; return [] },
            loadProviders: { _ in [] })
        await model.bootstrap()
        await model.bootstrap()
        #expect(count.value == 1)
        #expect(model.trendingStatus.hasResolved)
        #expect(!model.trendingStatus.isLoading)
        model.updateQuery("New Title")
        #expect(model.isSearching)
        #expect(model.results.isEmpty)
        model.updateQuery("")
        #expect(!model.isSearching)
    }

    @Test
    func searchIgnoresLateResponsesForAnotherQuery() async throws {
        let container = AppContainer.preview()
        let model = SearchScreenModel(repository: container.libraryRepository, regionCode: "US", search: { query in
            if query == "old" { try await Task.sleep(for: .milliseconds(50)) }
            return [SearchItem(id: query == "old" ? 1 : 2, kind: .movie, title: query, posterPath: nil, year: nil)]
        })
        model.query = "old"
        let old = Task { await model.performSearch() }
        await Task.yield()
        model.query = "new"
        await model.performSearch()
        await old.value
        #expect(model.results.first?.title == "new")
    }

    @Test
    func failedSearchRetryKeepsOnlyResultsForThatQuery() async throws {
        let container = AppContainer.preview()
        let fails = TestValue(false)
        let item = SearchItem(id: 1, kind: .movie, title: "Movie", posterPath: nil, year: nil)
        let model = SearchScreenModel(repository: container.libraryRepository, regionCode: "US", search: { _ in
            if fails.value { throw URLError(.timedOut) }
            return [item]
        })
        model.query = "movie"
        await model.performSearch()
        fails.value = true
        await model.performSearch()
        #expect(model.results == [item])
        #expect(model.errorText != nil)
        model.query = "different"
        await model.performSearch()
        #expect(model.results.isEmpty)
    }
}

@MainActor
final class TestValue<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
