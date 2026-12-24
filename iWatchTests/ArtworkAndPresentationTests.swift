import Foundation
import Testing
import UIKit
@testable import iWatch

// MARK: - Artwork and Presentation Tests

@Suite(.serialized)
struct ArtworkAndPresentationTests {
    @Test
    func movieCollectionsFilterInvalidMoviesAndUseFactualDateLabels() throws {
        let data = Data("""
        {"id":726871,"name":"Dune Collection","parts":[
          {"id":8,"title":"Future","release_date":"2099-10-20","media_type":"movie"},
          {"id":5,"title":"Current","release_date":"2021-10-20"},
          {"id":3,"title":"  First  ","release_date":"1984-12-14"},
          {"id":3,"title":"Duplicate","release_date":null},
          {"id":4,"title":"Unknown","release_date":"2025-02-31"},
          {"id":1,"title":"Unrelated","media_type":"tv"},
          {"id":2,"title":"Adult","adult":true},
          {"id":0,"title":"Invalid ID"},
          {"id":9,"title":" "}
        ]}
        """.utf8)
        let dto = try JSONDecoder.tmdb.decode(TMDbMovieCollectionDTO.self, from: data)
        let result = TMDbMappers.movieCollection(dto)
        let movies = result.otherMovies(excluding: 5)
        #expect(result.name == "Dune Collection")
        #expect(result.actionableFilmCount(for: 5) == 4)
        #expect(result.actionableFilmCount(for: 99) == nil)
        #expect(MovieCollection(name: "Only self", parts: result.parts.filter { $0.id == 5 })
            .actionableFilmCount(for: 5) == nil)
        #expect(movies.map(\.id) == [3, 8, 4])
        #expect(movies.map { $0.releaseLabel(today: "2026-12-19") } == ["1984", "Upcoming · 2099", "TBA"])
        #expect(movies.first?.title == "First")
    }

    @Test
    func movieRecommendationsKeepRelevantArtworkOrderAndHideWeakRows() throws {
        let fixture = """
        {"results":[
          {"id":1,"title":"Current","poster_path":"/current.jpg"},
          {"id":8,"title":"First","poster_path":"/first.jpg"},
          {"id":9,"title":"No art","poster_path":"  "},
          {"id":10,"title":"Hidden adult","poster_path":"/adult.jpg","adult":true},
          {"id":8,"title":"Duplicate","poster_path":"/duplicate.jpg"},
          {"id":4,"title":"Second","poster_path":"/second.jpg"},
          {"id":6,"title":"Invalid type","poster_path":"/show.jpg","media_type":"tv"},
          {"id":3,"title":"Third","poster_path":"/third.jpg"}
        ]}
        """
        let dto = try JSONDecoder.tmdb.decode(TMDbMovieRecommendationsDTO.self, from: Data(fixture.utf8))
        #expect(TMDbMappers.movieRecommendations(dto, excluding: 1).map(\.id) == [8, 4, 3])
        #expect(TMDbMappers.movieRecommendations(.init(results: Array(dto.results.dropLast())), excluding: 1).isEmpty)
        let long = TMDbMovieRecommendationsDTO(results: (10 ... 40).map {
            .init(id: $0, title: "Movie \($0)", posterPath: "/fixture.jpg",
                  releaseDate: nil, mediaType: nil, adult: false)
        })
        #expect(TMDbMappers.movieRecommendations(long, excluding: 11).map(\.id)
            == [10] + Array(12 ... 22))
    }

    @Test
    func supplementaryMetadataKeepsCanonicalSeriesCountsAndMovieCollectionSeparate() throws {
        let dto = try JSONDecoder.tmdb.decode(TMDbMediaSupplementaryDTO.self, from: Data("""
        {"number_of_seasons":3,"number_of_episodes":24,"belongs_to_collection":{"id":726871}}
        """.utf8))
        let show = TMDbMappers.supplementary(dto, kind: .show, regionCode: "US")
        let movie = TMDbMappers.supplementary(dto, kind: .movie, regionCode: "US")
        #expect(show.seriesCounts?.seasons == 3)
        #expect(show.seriesCounts?.caption == "24 Episodes")
        #expect(show.collectionID == nil)
        #expect(movie.seriesCounts == nil)
        #expect(movie.collectionID == 726871)

        let missing = try JSONDecoder.tmdb.decode(TMDbMediaSupplementaryDTO.self, from: Data("""
        {"number_of_seasons":0,"number_of_episodes":100,"seasons":[{"season_number":0}]}
        """.utf8))
        #expect(TMDbMappers.supplementary(missing, kind: .show, regionCode: "US").seriesCounts == nil)
        #expect(MediaSupplementaryDetails.SeriesCounts(seasons: 1, episodes: nil) == nil)
        #expect(MediaSupplementaryDetails.SeriesCounts(seasons: 1, episodes: 1)?.caption == "1 Episode")
    }

    @Test
    func episodePickerHandsOffAtTheGlassEdges() {
        func phase(_ offset: CGFloat, intro: CGFloat = 180) -> EpisodePickerPinning {
            EpisodePickerPinning.resolve(
                offset: offset, introEnd: intro, postersEnd: 410, showHeight: 60, seasonHeight: 44
            )
        }

        #expect(phase(400, intro: 0) == .expanded)
        #expect(phase(-12) == .expanded)
        #expect(phase(119) == .expanded)
        #expect(phase(120) == .show)
        #expect(phase(305) == .show)
        #expect(phase(306) == .showAndSeason)
        #expect(EpisodePickerPinning.episodeStartAnchor(viewportHeight: 520, chromeHeight: 104) == 0.2)
        #expect(EpisodePickerPinning.episodeStartAnchor(viewportHeight: 0, chromeHeight: 104) == 0)
    }

    @Test
    func compactDetailRailArtworkExpandsToBothPhysicalEdges() {
        let viewport = CGSize(width: 320, height: 220)
        let trailingRail = DetailHorizontalInsets(leading: 4, trailing: 58)
        #expect(trailingRail.artworkFrame(viewport: viewport, isRightToLeft: false)
                == CGRect(x: -4, y: 0, width: 382, height: 220))
        #expect(trailingRail.artworkFrame(viewport: viewport, isRightToLeft: true)
                == CGRect(x: -58, y: 0, width: 382, height: 220))

        let trailingFrame = trailingRail.artworkFrame(viewport: viewport, isRightToLeft: false)
        // Center the zoom between the physical edges, not within the asymmetric viewport.
        #expect(trailingFrame.midX == 187)

        let leadingRail = DetailHorizontalInsets(leading: 58, trailing: 4)
        #expect(leadingRail.artworkFrame(viewport: viewport, isRightToLeft: false)
                == CGRect(x: -58, y: 0, width: 382, height: 220))
    }

    @Test
    @MainActor
    func wideDetailUsesAdaptiveFortyFivePercent() throws {
        let wide = try #require(DetailPanelWidths(availableWidth: 1032))
        #expect(wide.header == 464 && wide.details == 568)

        let smaller = try #require(DetailPanelWidths(availableWidth: 800))
        let minimum = try #require(DetailPanelWidths(availableWidth: 720))
        #expect(smaller.header == 360 && smaller.details == 440)
        #expect(minimum.header == 336 && minimum.details == 384)
        #expect(DetailPanelWidths(availableWidth: 719) == nil)
    }

    @Test
    @MainActor
    func wideEpisodeCarouselUsesTheRailWithoutAddingItsTrailingInsetTwice() {
        let rail = DetailRailLayout.wideEpisode(trailingRailInset: 72, contentInset: 20)
        #expect(rail.peekWidth(detailInset: 20) == 92)
        #expect(rail.leadingGutter == 20)
        #expect(rail.trailingGutter == 0)

        let noRail = DetailRailLayout.wideEpisode(trailingRailInset: 0, contentInset: 20)
        #expect(noRail.peekWidth(detailInset: 20) == 0)
        #expect(noRail.leadingGutter == 20)
        #expect(noRail.trailingGutter == 20)
    }

    @Test
    @MainActor
    func episodePortraitBannerKeepsSixteenByNineStillAndAnchorsTallerArtworkAtTheTop() {
        #expect(EpisodeTopToolbarBannerLayout(windowWidth: 375).height == 220)
        let portrait = EpisodeTopToolbarBannerLayout(windowWidth: 640)
        #expect(portrait.height == 360)
        let target = CGSize(width: 640, height: portrait.height)
        let widescreen = CGSize(width: 1_280, height: 720)
        let tallerArtwork = CGSize(width: 1_280, height: 960)
        #expect(EpisodeTopToolbarBannerLayout.topCropOffset(
            imageSize: widescreen, targetSize: target, progress: 1
        ) == 0)
        #expect(EpisodeTopToolbarBannerLayout.topCropOffset(
            imageSize: tallerArtwork, targetSize: target, progress: 0
        ) == 0)
        #expect(EpisodeTopToolbarBannerLayout.topCropOffset(
            imageSize: tallerArtwork, targetSize: target, progress: 0.5
        ) == 30)
        #expect(EpisodeTopToolbarBannerLayout.topCropOffset(
            imageSize: tallerArtwork, targetSize: target, progress: 1
        ) == 60)
    }

    @Test
    @MainActor
    func episodeBannerFlightRetainsTopEdgeInShortFullBleedFrames() {
        let folded = DetailHorizontalInsets(leading: 19, trailing: 69).artworkFrame(
            viewport: CGSize(width: 378, height: 220), isRightToLeft: false
        )
        let wide = WideEpisodeBannerLayout(paneWidth: 480, topInset: 24, trailingRailInset: 84)
        let still = CGSize(width: 640, height: 360)
        let placements: [(frame: CGRect, expectedOffset: CGFloat)] = [
            (folded, 21.0625), (wide.artworkFrame, 11.625),
            (wide.stretchingArtwork(by: 16), 3.625), (wide.stretchingArtwork(by: 40), 0)
        ]
        for (frame, expectedOffset) in placements {
            let actualOffset = EpisodeTopToolbarBannerLayout.topCropOffset(
                imageSize: still, targetSize: frame.size, progress: 1
            )
            #expect(abs(actualOffset - expectedOffset) < CGFloat(0.000001))
            #expect(EpisodeTopToolbarBannerLayout.topCropOffset(
                imageSize: still, targetSize: frame.size, progress: 0
            ) == 0)
        }
    }

    @Test
    @MainActor
    func wideEpisodeBannerPaintsTheSafeAreasWithoutMovingTheDetailContent() {
        let standard = WideEpisodeBannerLayout(paneWidth: 480, topInset: 0, trailingRailInset: 0)
        let duo = WideEpisodeBannerLayout(paneWidth: 480, topInset: 24, trailingRailInset: 84)
        #expect(standard.paneSize == CGSize(width: 480, height: 270))
        #expect(duo.paneSize == standard.paneSize)
        #expect(duo.artworkFrame == CGRect(x: 0, y: -24, width: 564, height: 294))
        #expect(duo.artworkFrame.maxY == duo.paneSize.height)
        #expect(standard.artworkFrame == CGRect(origin: .zero, size: standard.paneSize))
    }

    @Test
    @MainActor
    func wideEpisodeBannerStretchesOnlyOnPullAndKeepsItsHorizontalEdges() {
        let layout = WideEpisodeBannerLayout(paneWidth: 480, topInset: 24, trailingRailInset: 84)
        #expect(WideEpisodeBannerLayout.pullDistance(scrollOffset: -24, topInset: 24) == 0)
        #expect(WideEpisodeBannerLayout.pullDistance(scrollOffset: 60, topInset: 24) == 0)
        let pull = WideEpisodeBannerLayout.pullDistance(scrollOffset: -64, topInset: 24)
        #expect(pull == 40)
        let artwork = layout.stretchingArtwork(by: pull)
        #expect(artwork.minY == layout.artworkFrame.minY - pull)
        #expect(artwork.minX == layout.artworkFrame.minX)
        #expect(artwork.maxX == layout.artworkFrame.maxX)
        #expect(artwork.maxY == layout.artworkFrame.maxY)
    }

    @Test
    func catalogReportIncludesOnlyTheTappedMovieAndSafeLookupOutcome() {
        let saved = MediaID(kind: .movie, id: 42, traktID: 17)
        let errorResult = MovieCatalogLookupOutcome(
            error: AppError.httpStatus(code: 404, message: "private-response-token")
        )
        let savedReport = MovieCatalogDiagnostic.report(
            ref: saved, origin: .savedLibrary, outcome: errorResult, version: "1.1.1", build: "149"
        )
        #expect(errorResult == .notFound)
        #expect(savedReport.contains("TMDB movie ID: 42"))
        #expect(savedReport.contains("Trakt movie ID: 17"))
        #expect(savedReport.contains("HTTP 404"))
        #expect(!savedReport.contains("private-response-token"))
        let browseReport = MovieCatalogDiagnostic.report(
            ref: MediaID(kind: .movie, id: 99), origin: .browse, outcome: .success(runtime: 1),
            version: "1.1.1", build: "149"
        )
        #expect(browseReport.contains("TMDB movie ID: 99"))
        #expect(browseReport.contains("runtime 1 min"))
        #expect(!browseReport.contains("Trakt movie ID:"))
        #expect(MovieCatalogLookupOutcome(error: URLError(.notConnectedToInternet)) == .offline)
        #expect(MovieCatalogLookupOutcome(error: AppError.decoding(URLError(.badServerResponse))) == .decoding)
    }

    @Test
    func watchlistReleaseClassifiesCatalogDatesAndStructuredStatuses() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 23)))
        let today = calendar.startOfDay(for: now)
        let future = try #require(calendar.date(byAdding: .day, value: 3, to: today))
        let farther = try #require(calendar.date(byAdding: .day, value: 19, to: today))
        let past = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        func timing(_ date: Date?, _ status: MovieReleaseStatus? = nil) -> MovieReleaseTiming {
            MovieReleaseTiming(date: date, status: status, now: now, calendar: calendar)
        }
        #expect(timing(today) == .datedUpcoming(today))
        #expect(timing(today).label(now: now, calendar: calendar) == "Today")
        #expect(timing(future).label(now: now, calendar: calendar) == "In 3 days")
        #expect(timing(past) == .released)
        #expect(timing(nil, .released) == .released)
        #expect(timing(nil, .unreleased) == .undatedUpcoming)
        #expect(timing(past, .unreleased) == .undatedUpcoming)
        #expect(timing(nil) == .unknown)
        #expect(timing(future, .cancelled) == .unknown)
        #expect(MovieReleaseStatus(catalogStatus: " Post Production ") == .unreleased)
        #expect(MovieReleaseStatus(catalogStatus: "Rumored") == nil)

        func item(_ id: Int, _ date: Date?, _ status: MovieReleaseStatus? = nil) -> LibraryMovieItem {
            LibraryMovieItem(mediaID: MediaID(kind: .movie, id: id), title: "Fixture \(id)",
                posterPath: nil, releaseDate: date, listedAt: nil, isInWatchlist: true,
                playCount: 0, lastWatchedAt: nil, releaseStatus: status, releaseDayVerified: date != nil)
        }
        var unavailable = item(7, future)
        unavailable.catalogUnavailable = true
        let groups = MovieWatchlistReleaseGroups(
            items: [item(1, farther), item(2, nil, .unreleased), item(3, nil), item(4, past), item(5, future), item(6, past), unavailable],
            now: now, calendar: calendar
        )
        #expect(groups.comingUp.map(\.id) == [5, 1, 2])
        #expect(groups.toWatch.map(\.id) == [4, 6])
        #expect(groups.unknown.map(\.id) == [3])
        #expect(Set((groups.comingUp + groups.toWatch + groups.unknown).map(\.id)).count == 6)
    }

    @Test
    func publicMovieDatesPreferTheCurrentRegionWithoutTreatingPremieresAsPublic() throws {
        let data = Data(#"""
        {"id":900,"title":"Synthetic regional release","genres":[],"release_date":"2027-12-15",
         "release_dates":{"results":[
            {"iso_3166_1":"US","release_dates":[
                {"type":1,"release_date":"2027-12-10T00:00:00.000Z","certification":"PG"},
                {"type":2,"release_date":"2027-12-13T00:00:00Z","note":"Example Film Festival"},
                {"type":3,"release_date":"2027-12-14T00:00:00Z","note":"Red-carpet event"},
                {"type":3,"release_date":"2027-12-18T00:00:00.000Z"},
                {"type":4,"release_date":"2028-01-22T00:00:00Z"}]},
            {"iso_3166_1":"GB","release_dates":[{"type":2,"release_date":"2027-12-17T00:00:00Z"},
                {"type":3,"release_date":"2027-12-19T00:00:00Z"}]},
            {"iso_3166_1":"CA","release_dates":[{"type":1,"release_date":"2027-12-11T00:00:00Z"}]},
            {"iso_3166_1":"NZ","release_dates":[{"type":4,"release_date":"2028-02-31T00:00:00Z"},
                {"type":4,"release_date":"2028-03-01T00:00:00Z"}]}
         ]}}
        """#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let movie = TMDbMappers.movie(try decoder.decode(TMDbMovieDetailsDTO.self, from: data))
        let dates = try #require(movie.releaseCalendar)
        #expect(dates.publicDaysByRegion == ["US": "2027-12-18", "GB": "2027-12-17", "NZ": "2028-03-01"])
        #expect(dates.catalogDay == "2027-12-15")
        for zone in ["America/Los_Angeles", "Pacific/Kiritimati"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let us = try #require(dates.releaseDate(regionCode: "us", timeZone: calendar.timeZone))
            let uk = try #require(dates.releaseDate(regionCode: "GB", timeZone: calendar.timeZone))
            let ca = try #require(dates.releaseDate(regionCode: "CA", timeZone: calendar.timeZone))
            #expect(calendar.component(.day, from: us) == 18)
            #expect(calendar.component(.day, from: uk) == 17)
            #expect(calendar.component(.day, from: ca) == 15)
        }
        let encoded = MovieCatalogReleaseEvidence(hasVerifiedDay: true, providerStatus: nil, releaseCalendar: dates).stored
        #expect(MovieCatalogReleaseEvidence(stored: encoded).releaseCalendar == dates)
        let old = #"movie-release-v1:{"hasVerifiedDay":true,"providerStatus":"Released"}"#
        #expect(MovieCatalogReleaseEvidence(stored: old).hasVerifiedDay)
        #expect(MovieCatalogReleaseEvidence(stored: old).releaseCalendar == nil)
        #expect(MovieCatalogCalendar.dayPrefix("2027") == nil)
    }

    @Test
    func movieSnapshotAndDetailsResolveRegionalDayFromTheSameStoredCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let schedule = MovieCatalogCalendar(catalogDay: "2035-12-15",
                                           publicDaysByRegion: [MovieCatalogCalendar.currentRegion: "2035-12-18"])
        let common = MediaCommon(id: 901, traktID: nil, title: "Regional fixture", overview: nil, tagline: nil,
                                 posterPath: nil, backdropPath: nil, rating: nil, ratingCount: nil,
                                 genres: [], releaseDate: nil)
        let details = MediaDetails.movie(MovieDetails(common: common, runtimeMinutes: nil, releaseCalendar: schedule))
        let item = LibraryMovieItem(mediaID: MediaID(kind: .movie, id: 901), title: "Regional fixture",
                                    posterPath: nil, releaseDate: nil, listedAt: nil, isInWatchlist: true,
                                    playCount: 0, lastWatchedAt: nil, releaseCalendar: schedule)
        let resolved = try #require(details.releaseDate)
        #expect(item.verifiedReleaseDate == resolved)
        #expect(calendar.component(.day, from: resolved) == 18)
        let now = try #require(calendar.date(from: DateComponents(year: 2035, month: 12, day: 16)))
        #expect(MovieWatchlistReleaseGroups(items: [item], now: now, calendar: calendar).comingUp.map(\.id) == [901])
        let imported = try #require(calendar.date(from: DateComponents(year: 2035)))
        let yearOnly = MediaCommon(id: 902, traktID: nil, title: "Year only", overview: nil, tagline: nil,
                                   posterPath: nil, backdropPath: nil, rating: nil, ratingCount: nil,
                                   genres: [], releaseDate: imported)
        #expect(!MediaDetails.movie(MovieDetails(common: yearOnly, runtimeMinutes: nil,
                                                  releaseDayVerified: false)).displaysReleaseDay)
    }

    @Test
    func movieDetailsReadsCatalogStatusWithoutUsingArtworkOrDatesAsEvidence() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = Data(#"{"id":9103,"title":"Fixture","genres":[],"status":"In Production","release_date":""}"#.utf8)
        let details = TMDbMappers.movie(try decoder.decode(TMDbMovieDetailsDTO.self, from: payload))
        #expect(details.common.releaseDate == nil)
        #expect(details.common.posterPath == nil)
        #expect(MovieReleaseStatus(catalogStatus: details.statusRaw) == .unreleased)
    }

    @Test
    func verifiedNewYearsDaySurvivesYearOnlySyncAndLegacyDatesAreUnconfirmed() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        let jan1 = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        let importDate = MovieCatalogReleaseEvidence.preservingDay(nil, fromTraktYear: 2027, calendar: calendar)
        #expect(importDate == jan1)
        let evidence = MovieCatalogReleaseEvidence(hasVerifiedDay: true, providerStatus: "Planned")
        #expect(MovieCatalogReleaseEvidence(stored: evidence.stored) == evidence)
        #expect(!MovieCatalogReleaseEvidence(stored: nil).hasVerifiedDay)
        #expect(MovieCatalogReleaseEvidence(stored: "Planned").providerStatus == "Planned")
        #expect(MovieCatalogReleaseEvidence.preservingDay(jan1, fromTraktYear: 2028, calendar: calendar) == jan1)
        let laterYear = MovieCatalogReleaseEvidence.preservingDay(nil, fromTraktYear: 2028, calendar: calendar)
        let merged = MovieCatalogReleaseEvidence.preferredMetadata(first: (laterYear, nil), second: (jan1, evidence.stored))
        #expect(merged.date == jan1)
        #expect(MovieCatalogReleaseEvidence(stored: merged.status).hasVerifiedDay)
        let legacy = LibraryMovieItem(mediaID: MediaID(kind: .movie, id: 1), title: "Year Only",
                                     posterPath: nil, releaseDate: importDate, listedAt: nil, isInWatchlist: true,
                                     playCount: 0, lastWatchedAt: nil)
        #expect(legacy.releaseDate == jan1)
        #expect(legacy.verifiedReleaseDate == nil)
        #expect(MovieReleaseTiming(date: jan1, status: .unreleased, now: jan1, calendar: calendar).label(now: jan1, calendar: calendar) == "Today")
    }

    @Test
    func movieReleaseLookupBlocksRevisionsTriggeredByItsOwnMetadataUpdates() {
        var throttle = MovieReleaseLookupThrottle()
        let start = Date(timeIntervalSinceReferenceDate: 42_000)
        #expect(MovieReleaseLookupThrottle.maximumBatchSize == 6)
        let reservedEmptyBatch = throttle.reserveBatch(candidateCount: 0, at: start)
        #expect(!reservedEmptyBatch)
        let reservedInitialBatch = throttle.reserveBatch(candidateCount: 6, at: start)
        #expect(reservedInitialBatch)
        for callbackSecond in [0, 1, 10, 60, 599] {
            let reservedCallbackBatch = throttle.reserveBatch(candidateCount: 6, at: start.addingTimeInterval(Double(callbackSecond)))
            #expect(!reservedCallbackBatch)
        }
        let reservedAfterCooldown = throttle.reserveBatch(candidateCount: 1, at: start.addingTimeInterval(600))
        #expect(reservedAfterCooldown)
        let reservedDuringSecondCooldown = throttle.reserveBatch(candidateCount: 6, at: start.addingTimeInterval(601))
        #expect(!reservedDuringSecondCooldown)
    }

    @MainActor
    @Test
    func savedCatalogMovieNeedsTwoCanonicalMissingResponsesAndRecoversOnSameID() {
        let movie = MediaID(kind: .movie, id: 42)
        let valid = AppError.httpStatus(code: 404, message: #"{"error":"not_found"}"#)
        #expect(SavedMovieCatalogAvailability.isCanonicalMissing(valid, for: movie))
        #expect(!SavedMovieCatalogAvailability.isCanonicalMissing(valid, for: MediaID(kind: .show, id: 42)))
        for error in [AppError.httpStatus(code: 404, message: "<html>not found</html>"),
                      AppError.httpStatus(code: 403, message: #"{"error":"not_found"}"#),
                      AppError.httpStatus(code: 429, message: nil),
                      AppError.decoding(URLError(.badServerResponse)),
                      AppError.network("timeout")] {
            #expect(!SavedMovieCatalogAvailability.isCanonicalMissing(error, for: movie))
        }

        let store = SavedMovieCatalogAvailability(defaults: nil)
        let start = Date(timeIntervalSinceReferenceDate: 5000)
        #expect(!store.observeMissing(42, at: start))
        #expect(!store.isUnavailable(42))
        #expect(!store.observeMissing(42, at: start.addingTimeInterval(10)))
        #expect(!store.isUnavailable(42))
        #expect(store.observeMissing(42, at: start.addingTimeInterval(901)))
        #expect(store.isUnavailable(42))
        #expect(!store.observeSuccess(11, at: start.addingTimeInterval(902)))
        #expect(store.isUnavailable(42))
        #expect(store.observeSuccess(42, at: start.addingTimeInterval(902)))
        #expect(!store.isUnavailable(42))
        #expect(!store.observeMissing(42, at: start.addingTimeInterval(1000)))
    }

    @MainActor
    @Test
    func scheduledCatalogRechecksUseOnlyKnownSavedIDsAndRespectBatchAndPerIDBackoff() {
        let store = SavedMovieCatalogAvailability(defaults: nil)
        let start = Date(timeIntervalSinceReferenceDate: 5000)
        for id in 1...6 { store.observeMissing(id, at: start.addingTimeInterval(Double(id))) }
        let due = start.addingTimeInterval(1900)
        let reserved = store.reserveRechecks(savedIDs: [1, 2, 3, 4, 50], at: due)
        #expect(reserved == [1, 2, 3])
        #expect(store.reserveRechecks(savedIDs: [1, 2, 3, 4], at: due.addingTimeInterval(60)).isEmpty)
        #expect(store.observeMissing(1, at: due.addingTimeInterval(10)))
        #expect(store.isUnavailable(1))
        #expect(!store.reserveRechecks(savedIDs: [1, 4, 50], at: due.addingTimeInterval(1850)).contains(1))
        #expect(store.reserveRechecks(savedIDs: [1], at: due.addingTimeInterval(86420)) == [1])
    }

    @Test
    func transitionLabRespectsSystemAvailabilityAndAvoidsDoubleArtwork() {
        #expect(ArtworkNavigationStyle.zoom.resolved(reduceMotion: false, hasSource: true, crossFadeSupported: true) == .zoom)
        #expect(ArtworkNavigationStyle.zoom.resolved(reduceMotion: false, hasSource: false, crossFadeSupported: true) == .automatic)
        #expect(ArtworkNavigationStyle.crossFade.resolved(reduceMotion: false, hasSource: true, crossFadeSupported: false) == .automatic)
        #expect(ArtworkNavigationStyle.crossFade.resolved(reduceMotion: false, hasSource: false, crossFadeSupported: true) == .crossFade)
        for style in ArtworkNavigationStyle.allCases {
            #expect(style.resolved(reduceMotion: true, hasSource: true, crossFadeSupported: true) == .automatic)
            #expect(!style.allowsArtworkSlide(reduceMotion: true))
            #expect(style.allowsArtworkSlide(reduceMotion: false) == (style == .automatic))
        }
    }

    // MARK: Artwork Loading

    @Test
    func artworkLoaderDownsamplesAndReusesDecodedImage() async throws {
        let sourceData = try #require(makeTestImage(size: CGSize(width: 600, height: 900)).pngData())
        let url = try #require(URL(string: "https://example.com/poster.png"))
        MockArtworkURLProtocol.responseData = sourceData
        MockArtworkURLProtocol.requestCount = 0
        defer { MockArtworkURLProtocol.responseData = nil }

        let loader = ArtworkLoader(
            diskCapacity: 0,
            protocolClasses: [MockArtworkURLProtocol.self],
            decodedImages: ArtworkMemoryCache(memoryCapacity: 4 * 1_024 * 1_024)
        )
        let first = await loader.image(
            for: url,
            targetSize: CGSize(width: 100, height: 150),
            displayScale: 2
        )
        let second = await loader.image(
            for: url,
            targetSize: CGSize(width: 100, height: 150),
            displayScale: 2
        )

        #expect(first?.cgImage?.width == 200)
        #expect(first?.cgImage?.height == 300)
        #expect(second != nil)
        #expect(MockArtworkURLProtocol.requestCount == 1)
    }

    @Test
    func artworkLoaderDeduplicatesConcurrentRequestsAndClearEvictsMemory() async throws {
        let sourceData = try #require(makeTestImage(size: CGSize(width: 200, height: 300)).jpegData(compressionQuality: 0.8))
        let url = try #require(URL(string: "https://example.com/shared.jpg"))
        MockArtworkURLProtocol.responseData = sourceData
        MockArtworkURLProtocol.requestCount = 0
        MockArtworkURLProtocol.delay = 0.05
        defer {
            MockArtworkURLProtocol.responseData = nil
            MockArtworkURLProtocol.delay = 0
        }

        let loader = ArtworkLoader(
            diskCapacity: 0,
            protocolClasses: [MockArtworkURLProtocol.self],
            decodedImages: ArtworkMemoryCache(memoryCapacity: 4 * 1_024 * 1_024)
        )
        async let first = loader.image(for: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2)
        async let second = loader.image(for: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2)
        #expect(await first != nil)
        #expect(await second != nil)
        #expect(MockArtworkURLProtocol.requestCount == 1)

        await loader.clear()
        #expect(await loader.image(for: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2) != nil)
        #expect(MockArtworkURLProtocol.requestCount == 2)
    }

    @Test
    func artworkOlderThanThirtyDaysIsFetchedAgain() async throws {
        let sourceData = try #require(makeTestImage(size: CGSize(width: 100, height: 100)).pngData())
        let url = try #require(URL(string: "https://example.com/expired.png"))
        MockArtworkURLProtocol.responseData = sourceData
        MockArtworkURLProtocol.requestCount = 0
        defer { MockArtworkURLProtocol.responseData = nil }
        let clock = ArtworkTestClock()
        let loader = ArtworkLoader(diskCapacity: 0,
            protocolClasses: [MockArtworkURLProtocol.self],
            decodedImages: ArtworkMemoryCache(), currentDate: { clock.date })
        #expect(await loader.image(for: url, targetSize: CGSize(width: 50, height: 50), displayScale: 1) != nil)
        clock.advance(days: 31)
        #expect(await loader.image(for: url, targetSize: CGSize(width: 50, height: 50), displayScale: 1) != nil)
        #expect(MockArtworkURLProtocol.requestCount == 2)
    }

    // MARK: Library Presentation

    @Test
    func showSnapshotPrecomputesSectionsAndOrdering() {
        let today = Date(timeIntervalSince1970: 1_000_000)
        let tomorrow = today.addingTimeInterval(86_400)
        let later = tomorrow.addingTimeInterval(86_400)
        let items = [
            makeShow(id: 1, bucket: .airing, nextAirDate: later, nextEpisodeAirDate: today, watchedCount: 1),
            makeShow(id: 2, bucket: .returning, nextAirDate: tomorrow, nextEpisodeAirDate: later, watchedCount: 1),
            makeShow(id: 3, bucket: .ended, nextAirDate: nil, nextEpisodeAirDate: nil, watchedCount: 10, remainingReleased: 0, totalEpisodes: 10),
            makeShow(id: 4, bucket: .returning, nextAirDate: nil, nextEpisodeAirDate: nil, watchedCount: 4, remainingReleased: 0),
            makeShow(id: 5, bucket: .ended, nextAirDate: nil, nextEpisodeAirDate: today, watchedCount: 0)
        ]

        let snapshot = ShowLibrarySnapshot(items: items, referenceDate: today)

        #expect(snapshot.all.count == 5)
        #expect(snapshot.continueWatching.map(\.id) == [2, 1])
        #expect(snapshot.comingUp.map(\.id) == [2, 1])
        #expect(snapshot.watchlist.map(\.id) == [5])
        #expect(snapshot.caughtUp.map(\.id) == [4])
        #expect(snapshot.completed.map(\.id) == [3])
    }

    @Test
    func upcomingEpisodeCountdownUsesExactAirtimeAndPreservesDateOnlyToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        let now = try #require(calendar.date(from: .init(year: 2026, month: 12, day: 24, hour: 12)))
        let today = calendar.startOfDay(for: now)
        let earlier = now.addingTimeInterval(-3600)
        let later = now.addingTimeInterval(3600)
        #expect(EpisodeAvailability.nextScheduledDay(catalogDay: today,
            episodes: [(1, today, earlier)], now: now, calendar: calendar) == nil)
        #expect(EpisodeAvailability.nextScheduledDay(catalogDay: today,
            episodes: [(1, today, earlier), (1, today, later)], now: now, calendar: calendar) == later)
        #expect(EpisodeAvailability.nextScheduledDay(catalogDay: today,
            episodes: [(1, today, nil)], now: now, calendar: calendar) == today)
        #expect(EpisodeAvailability.nextScheduledDay(catalogDay: nil,
            episodes: [(0, today, later)], now: now, calendar: calendar) == nil)
        #expect(EpisodeAvailability.nextScheduledDay(catalogDay: today,
            episodes: [], now: now, calendar: calendar) == today)
    }

    @Test
    func endedAndCancelledSeriesShareLifecycleRulesAndAreNotUpcoming() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let tomorrow = now.addingTimeInterval(86_400)
        let finished = makeShow(id: 21, bucket: .ended, nextAirDate: tomorrow,
            nextEpisodeAirDate: nil, watchedCount: 2, remainingReleased: 0, totalEpisodes: 2)
        let partial = makeShow(id: 22, bucket: .ended, nextAirDate: tomorrow,
            nextEpisodeAirDate: now, watchedCount: 1, remainingReleased: 1, totalEpisodes: 2)
        #expect(ShowStatusSnapshot.isEnded(catalogStatus: "Ended"))
        #expect(ShowStatusSnapshot.isEnded(catalogStatus: "Cancelled"))
        #expect(ShowStatusSnapshot.isEnded(catalogStatus: "Canceled"))
        #expect(!ShowStatusSnapshot.isEnded(catalogStatus: "Returning Series"))
        #expect(ShowLifecycle.resolve(disposition: .active, isInWatchlist: false,
                                     ended: true, progress: finished.progress) == .completed)
        #expect(ShowLifecycle.resolve(disposition: .active, isInWatchlist: false,
                                     ended: true, progress: partial.progress) == .watching)
        var inferred = finished.progress
        inferred.hasVerifiedTotal = false
        #expect(ShowLifecycle.resolve(disposition: .active, isInWatchlist: false,
                                     ended: true, progress: inferred) == .caughtUp)
        let snapshot = ShowLibrarySnapshot(items: [finished, partial], referenceDate: now)
        #expect(snapshot.comingUp.isEmpty)
        #expect(snapshot.completed.map(\.id) == [21])
        #expect(snapshot.continueWatching.map(\.id) == [22])
    }

    @Test
    func showSnapshotUsesPurposeDrivenOrdering() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let items = [
            makeShow(id: 10, bucket: .returning, nextAirDate: nil, nextEpisodeAirDate: now, lastWatchedAt: now),
            makeShow(id: 11, bucket: .returning, nextAirDate: nil, nextEpisodeAirDate: now, lastWatchedAt: now.addingTimeInterval(10)),
            makeShow(id: 12, bucket: .returning, nextAirDate: nil, nextEpisodeAirDate: nil, watchedCount: 0, listedAt: now),
            makeShow(id: 13, bucket: .returning, nextAirDate: nil, nextEpisodeAirDate: nil, watchedCount: 0, listedAt: now.addingTimeInterval(10)),
            makeShow(id: 14, bucket: .ended, nextAirDate: nil, nextEpisodeAirDate: nil, watchedCount: 10, remainingReleased: 0, totalEpisodes: 10, lastWatchedAt: now),
            makeShow(id: 15, bucket: .ended, nextAirDate: nil, nextEpisodeAirDate: nil, watchedCount: 10, remainingReleased: 0, totalEpisodes: 10, lastWatchedAt: now.addingTimeInterval(10)),
            makeShow(id: 16, bucket: .returning, nextAirDate: now.addingTimeInterval(200), nextEpisodeAirDate: nil, watchedCount: 2, remainingReleased: 0),
            makeShow(id: 17, bucket: .returning, nextAirDate: now.addingTimeInterval(100), nextEpisodeAirDate: nil, watchedCount: 2, remainingReleased: 0)
        ]

        let snapshot = ShowLibrarySnapshot(items: items, referenceDate: now)

        #expect(snapshot.continueWatching.map(\.id) == [11, 10])
        #expect(snapshot.watchlist.map(\.id) == [13, 12])
        #expect(snapshot.completed.map(\.id) == [15, 14])
        #expect(snapshot.caughtUp.map(\.id) == [17, 16])
    }

    @Test
    func movieSortingUsesSectionSpecificRecentActivity() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        let items = [
            makeMovie(id: 1, title: "First", listedAt: newer, lastWatchedAt: older),
            makeMovie(id: 2, title: "Second", listedAt: older, lastWatchedAt: newer)
        ]

        let watchlist = MovieLibrarySorter.sort(
            items,
            by: .recentActivity,
            direction: .descending,
            section: .watchlist
        )
        let watched = MovieLibrarySorter.sort(
            items,
            by: .recentActivity,
            direction: .descending,
            section: .watched
        )

        #expect(watchlist.map(\.id) == [1, 2])
        #expect(watched.map(\.id) == [2, 1])
    }

    @Test
    func movieSortingSupportsBothTitleDirections() {
        let items = [
            makeMovie(id: 1, title: "Zulu"),
            makeMovie(id: 2, title: "Alpha")
        ]

        let ascending = MovieLibrarySorter.sort(
            items,
            by: .title,
            direction: .ascending,
            section: .watchlist
        )
        let descending = MovieLibrarySorter.sort(
            items,
            by: .title,
            direction: .descending,
            section: .watchlist
        )

        #expect(ascending.map(\.title) == ["Alpha", "Zulu"])
        #expect(descending.map(\.title) == ["Zulu", "Alpha"])
    }

    @Test
    func movieReleaseDateSortingKeepsUnknownDatesLast() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        let items = [
            makeMovie(id: 1, title: "Unknown", releaseDate: nil),
            makeMovie(id: 2, title: "Older", releaseDate: older),
            makeMovie(id: 3, title: "Newer", releaseDate: newer)
        ]

        let ascending = MovieLibrarySorter.sort(
            items,
            by: .releaseDate,
            direction: .ascending,
            section: .watchlist
        )
        let descending = MovieLibrarySorter.sort(
            items,
            by: .releaseDate,
            direction: .descending,
            section: .watchlist
        )

        #expect(ascending.map(\.title) == ["Older", "Newer", "Unknown"])
        #expect(descending.map(\.title) == ["Newer", "Older", "Unknown"])
    }

    @Test
    func showStatusUsesConciseDisplayNames() {
        #expect(makeShowDetails(status: "Returning Series").showStatusDisplayName == "Returning")
        #expect(makeShowDetails(status: "Cancelled").showStatusDisplayName == "Canceled")
        #expect(makeShowDetails(status: "Ended").showStatusDisplayName == "Ended")
        #expect(makeShowDetails(status: "In Production").showStatusDisplayName == "In Production")
        #expect(makeShowDetails(status: "Custom Status").showStatusDisplayName == "Custom Status")
        #expect(makeShowDetails(status: "   ").showStatusDisplayName == nil)
    }

    // MARK: Detail Mapping

    @Test
    @MainActor
    func supplementaryDetailsMapRegionalProvidersCreditsTrailerAndCertification() throws {
        let json = #"""
        {
          "credits": {
            "cast": [
              { "id": 1, "name": "Lead", "character": "Hero", "order": 0 },
              { "id": 2, "name": "Second", "character": "Friend", "order": 1 }
            ],
            "crew": [
              { "id": 3, "name": "Director", "job": "Director" }
            ]
          },
          "videos": { "results": [
            { "id": "trailer", "name": "Official Trailer", "key": "M7lc1UVf-VE", "site": "YouTube", "type": "Trailer", "official": true }
          ] },
          "watch/providers": { "results": {
            "US": {
              "link": "https://www.themoviedb.org/watch",
              "flatrate": [
                { "provider_id": 8, "provider_name": "Netflix", "logo_path": "/netflix.jpg", "display_priority": 1 }
              ],
              "rent": [
                { "provider_id": 2, "provider_name": "Apple TV", "logo_path": "/apple.jpg", "display_priority": 2 }
              ]
            }
          } },
          "release_dates": { "results": [
            { "iso_3166_1": "US", "release_dates": [
              { "certification": "PG-13", "type": 3 }
            ] }
          ] }
        }
        """#

        let dto = try JSONDecoder.tmdb.decode(
            TMDbMediaSupplementaryDTO.self,
            from: try #require(json.data(using: .utf8))
        )
        let details = TMDbMappers.supplementary(dto, kind: .movie, regionCode: "US")

        #expect(details.credits.map(\.name) == ["Lead", "Second", "Director"])
        #expect(details.watchAvailability?.stream.map(\.name) == ["Netflix"])
        #expect(details.watchAvailability?.rent.map(\.name) == ["Apple TV"])
        #expect(details.certification == "PG-13")
        #expect(details.trailer?.destinationURL?.absoluteString == "https://www.youtube.com/watch?v=M7lc1UVf-VE")
    }

    @Test
    @MainActor
    func movieCreditScenesUseOnlyExplicitMovieKeywordsAndNeverInferAbsence() throws {
        let cases: [(String, MovieCreditScenes?)] = [
            (#"{"keywords":[{"id":1,"name":"duringcreditsstinger"}]}"#, .midCredits),
            (#"{"keywords":[{"id":2,"name":"aftercreditsstinger"}]}"#, .postCredits),
            (#"{"keywords":[{"id":1,"name":"duringcreditsstinger"},{"id":2,"name":"AFTERCREDITSSTINGER"},{"id":2,"name":"aftercreditsstinger"}]}"#, .both),
            (#"{"keywords":[{"id":3,"name":"credits"},{"id":4,"name":"no aftercreditsstinger"}]}"#, nil),
            (#"{"keywords":[]}"#, nil),
            ("null", nil),
            ("{}", nil),
            (#""unreadable""#, nil),
            (#"{"keywords":[{"id":1}]}"#, nil)
        ]
        for (keywords, expected) in cases {
            let json = "{\"keywords\":" + keywords + ",\"number_of_seasons\":2,\"number_of_episodes\":12}"
            let dto = try JSONDecoder.tmdb.decode(TMDbMediaSupplementaryDTO.self, from: Data(json.utf8))
            #expect(TMDbMappers.supplementary(dto, kind: .movie, regionCode: "US").creditScenes == expected)
            let show = TMDbMappers.supplementary(dto, kind: .show, regionCode: "US")
            #expect(show.creditScenes == nil)
            #expect(show.seriesCounts?.episodes == 12)
        }
        let legacy = try JSONDecoder.tmdb.decode(TMDbMediaSupplementaryDTO.self, from: Data("{}".utf8))
        #expect(TMDbMappers.supplementary(legacy, kind: .movie, regionCode: "US").creditScenes == nil)
        #expect(MovieCreditScenes.midCredits.label == "Mid-Credits Scene")
        #expect(MovieCreditScenes.postCredits.label == "Post-Credits Scene")
        #expect(MovieCreditScenes.both.label == "Mid- and Post-Credits Scenes")
        #expect(MovieCreditScenes.midCredits.metadataValue == "Mid")
        #expect(MovieCreditScenes.postCredits.metadataValue == "Post")
        #expect(MovieCreditScenes.both.metadataValue == "Mid & Post")
        #expect(MovieCreditScenes.metadataCaption == "Scenes")

    }

    @Test @MainActor
    func watchedPosterSymbolUsesAdaptiveSemanticGreenAndNeutralAccessibleFallback() throws {
        #expect(!PosterBadgeAppearance.usesOpaqueBackground(reduceTransparency: false, increasedContrast: false))
        #expect(PosterBadgeAppearance.usesOpaqueBackground(reduceTransparency: true, increasedContrast: false))
        #expect(PosterBadgeAppearance.usesOpaqueBackground(reduceTransparency: false, increasedContrast: true))
        func luminance(_ color: UIColor) throws -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            try #require(color.getRed(&r, green: &g, blue: &b, alpha: &a))
            func linear(_ component: CGFloat) -> Double {
                let value = Double(component)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let green = PosterBadgeAppearance.watchedSymbolColor(for: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            try #require(green.getRed(&r, green: &g, blue: &b, alpha: &a))
            #expect(g > r && g > b, "The glyph, not the glass, must be semantic green")
            let foreground = try luminance(green)
            let background = try luminance(UIColor.systemBackground.resolvedColor(with: traits))
            #expect((max(foreground, background) + 0.05) / (min(foreground, background) + 0.05) >= 3,
                    "The small glyph must contrast against the opaque neutral fallback")
            // Check both extremes of the neutral backstop over artwork. The
            // renderer may blend in linear light or encoded color space; the
            // visual test separately verifies actual glass-composited pixels.
            let opacity = PosterBadgeAppearance.watchedBackingOpacity
            let surface = UIColor.systemBackground.resolvedColor(with: traits)
            var sr: CGFloat = 0, sg: CGFloat = 0, sb: CGFloat = 0, sa: CGFloat = 0
            try #require(surface.getRed(&sr, green: &sg, blue: &sb, alpha: &sa))
            for artwork in [0.0, 1.0] {
                let linearBlend = background * opacity + artwork * (1 - opacity)
                let blend = CGFloat(opacity)
                let underlying = CGFloat(artwork)
                let encodedBlend = UIColor(red: sr * blend + underlying * (1 - blend),
                                           green: sg * blend + underlying * (1 - blend),
                                           blue: sb * blend + underlying * (1 - blend), alpha: 1)
                for blended in [linearBlend, try luminance(encodedBlend)] {
                    #expect((max(foreground, blended) + 0.05) / (min(foreground, blended) + 0.05) >= 3,
                            "The neutral backstop must preserve glyph contrast over extreme artwork")
                }
            }
        }
    }

    @Test
    @MainActor
    func supplementaryShowDetailsPreferCreatorAndRegionalContentRating() throws {
        let json = #"""
        {
          "created_by": [{ "id": 4, "name": "Creator" }],
          "credits": { "cast": [], "crew": [] },
          "content_ratings": { "results": [
            { "iso_3166_1": "US", "rating": "TV-MA" },
            { "iso_3166_1": "GB", "rating": "18" }
          ] }
        }
        """#

        let dto = try JSONDecoder.tmdb.decode(
            TMDbMediaSupplementaryDTO.self,
            from: try #require(json.data(using: .utf8))
        )
        let details = TMDbMappers.supplementary(dto, kind: .show, regionCode: "GB")

        #expect(details.credits.first?.name == "Creator")
        #expect(details.credits.first?.subtitle == "Creator")
        #expect(details.certification == "18")
    }

    @Test
    @MainActor
    func personDetailsMapRankedDeduplicatedKnownForTitles() throws {
        let json = #"""
        {
          "id": 31,
          "name": "Example Person",
          "biography": "A biography.",
          "profile_path": "/person.jpg",
          "known_for_department": "Acting",
          "birthday": "1980-03-04",
          "place_of_birth": "Chicago, Illinois",
          "homepage": "https://example.com",
          "combined_credits": { "cast": [
            { "media_type": "movie", "id": 1, "title": "Lower Movie", "poster_path": "/lower.jpg", "release_date": "2022-04-01", "popularity": 2, "character": "Lead" },
            { "media_type": "tv", "id": 2, "name": "Popular Show", "poster_path": "/show.jpg", "first_air_date": "2024-09-10", "popularity": 10, "character": "Hero" },
            { "media_type": "tv", "id": 2, "name": "Popular Show", "popularity": 8, "character": "Hero" },
            { "media_type": "person", "id": 3, "name": "Ignored", "popularity": 20 }
          ], "crew": [
            { "media_type": "movie", "id": 1, "title": "Lower Movie", "release_date": "2022-04-01", "popularity": 2, "job": "Producer", "department": "Production" },
            { "media_type": "movie", "id": 4, "title": "Directed Movie", "release_date": "2025-01-01", "popularity": 5, "job": "Director", "department": "Directing" },
            { "media_type": "movie", "id": 4, "title": "Directed Movie", "job": "Screenplay", "department": "Writing" }
          ] },
          "external_ids": {
            "imdb_id": "nm123",
            "instagram_id": "example"
          }
        }
        """#

        let dto = try JSONDecoder.tmdb.decode(
            TMDbPersonDetailsDTO.self,
            from: try #require(json.data(using: .utf8))
        )
        let details = TMDbMappers.person(dto)

        #expect(details.name == "Example Person")
        #expect(details.knownFor.map(\.media.title) == ["Popular Show", "Directed Movie", "Lower Movie"])
        #expect(details.knownFor.map(\.media.kind) == [.show, .movie, .movie])
        #expect(details.credits.map(\.media.year) == ["2025", "2024", "2022"])
        #expect(details.credits.last?.role == "Lead • Producer")
        let directed = try #require(details.credits.first)
        #expect(directed.id.id == 4)
        #expect(directed.subtitle(for: .all) == "Director • Screenplay")
        #expect(directed.subtitle(for: .directing) == "Director")
        #expect(directed.subtitle(for: .writing) == "Screenplay")
        #expect(!directed.matches(.acting))
        #expect(details.credits.filter { $0.matches(.acting) }.map(\.media.title) == ["Popular Show", "Lower Movie"])
        #expect(details.credits.last?.departments == ["Acting", "Production"])
        #expect(details.credits.last?.media.posterPath == "/lower.jpg")
        #expect(details.knownForDepartment == "Acting")
        #expect(details.birthday == DateFormatters.tmdbYMD.date(from: "1980-03-04"))
        #expect(details.placeOfBirth == "Chicago, Illinois")
        #expect(details.homepage?.absoluteString == "https://example.com")
        #expect(details.externalIDs.imdb == "nm123")
        #expect(details.externalIDs.instagram == "example")
    }

    @Test
    func episodeCreditCardsKeepFirstOrderAndDistinctRoles() {
        typealias Credit = EpisodeDetails.Extras.Credit
        let actor = Credit(id: 7, name: "Actor", role: "Lead", job: nil, profilePath: nil, order: 1)
        let guest = Credit(id: 8, name: "Guest", role: "Visitor", job: nil, profilePath: nil, order: nil)
        let director = Credit(id: 7, name: "Actor", role: nil, job: "Director", profilePath: "/portrait.jpg", order: nil)
        let writer = Credit(id: 7, name: "Actor", role: nil, job: "Writer", profilePath: nil, order: nil)
        let otherCrew = Credit(id: 9, name: "Crew", role: nil, job: "Producer", profilePath: nil, order: nil)
        let cards = EpisodeDetails.Extras.creditCards(
            orderedCredits: [actor, guest, director, writer, writer],
            additionalCrew: [director, otherCrew]
        )

        #expect(cards.map(\.id) == [7, 8])
        #expect(cards.first?.subtitle == "Lead · Director · Writer")
        #expect(cards.first?.profilePath == "/portrait.jpg")
        #expect(cards.last?.subtitle == "Visitor")
    }

    // MARK: Artwork Configuration

    @Test
    func artworkKindsUseTMDbSizesAppropriateForTheirContent() throws {
        let path = "/sample.jpg"
        let still = try #require(ImageURLBuilder.make(path, size: .episodeStill))
        let profile = try #require(ImageURLBuilder.make(path, size: .profile))

        #expect(still.path.contains("/w300/"))
        #expect(profile.path.contains("/h632/"))
    }

    @Test
    func decodedMemoryCacheSupportsSynchronousReuseAndClear() {
        let cache = ArtworkMemoryCache(memoryCapacity: 1_024 * 1_024)
        let image = makeTestImage(size: CGSize(width: 20, height: 20))

        cache.insert(image, forKey: "poster")
        #expect(cache.image(forKey: "poster") != nil)

        cache.clear()
        #expect(cache.image(forKey: "poster") == nil)
    }

    @Test
    func progressEnrichmentOnlyRunsForIncompleteSeasonCaches() {
        let seasons = [
            StoredShowSeason(
                id: 1,
                traktID: nil,
                seasonNumber: 1,
                name: "Season 1",
                episodeCount: 10,
                posterPath: nil
            )
        ]

        #expect(LibraryProgressEnrichmentPolicy.needsEnrichment(
            seasons: seasons,
            cachedEpisodeCounts: [1: 4]
        ))
        #expect(!LibraryProgressEnrichmentPolicy.needsEnrichment(
            seasons: seasons,
            cachedEpisodeCounts: [1: 10]
        ))
    }

    @Test
    func partialOrArtworkIncompleteSeasonCachesRefreshOnce() {
        #expect(EpisodeSeasonCachePolicy.shouldRefresh(
            cachedCount: 3,
            expectedEpisodeCount: 7,
            hasMissingArtwork: false,
            attemptedArtworkRefresh: false
        ))
        #expect(EpisodeSeasonCachePolicy.shouldRefresh(
            cachedCount: 10,
            expectedEpisodeCount: 10,
            hasMissingArtwork: true,
            attemptedArtworkRefresh: false
        ))
        #expect(!EpisodeSeasonCachePolicy.shouldRefresh(
            cachedCount: 10,
            expectedEpisodeCount: 10,
            hasMissingArtwork: true,
            attemptedArtworkRefresh: true
        ))
        #expect(!EpisodeSeasonCachePolicy.shouldRefresh(
            cachedCount: 10,
            expectedEpisodeCount: 10,
            hasMissingArtwork: false,
            attemptedArtworkRefresh: false
        ))
    }
}

// MARK: - Test Support

private final class MockArtworkURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responseData: Data?
    nonisolated(unsafe) static var requestCount = 0
    nonisolated(unsafe) static var delay: TimeInterval = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCount += 1
        if Self.delay > 0 { Thread.sleep(forTimeInterval: Self.delay) }
        guard let data = Self.responseData,
              let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "image/jpeg"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func makeTestImage(size: CGSize) -> UIImage {
    UIGraphicsImageRenderer(size: size).image { context in
        UIColor.systemBlue.setFill()
        context.fill(CGRect(origin: .zero, size: size))
    }
}

private func makeShow(
    id: Int,
    bucket: ShowStatusSnapshot.Bucket,
    nextAirDate: Date?,
    nextEpisodeAirDate: Date?,
    watchedCount: Int = 1,
    remainingReleased: Int? = nil,
    totalEpisodes: Int = 10,
    listedAt: Date? = nil,
    lastWatchedAt: Date? = nil
) -> LibraryShowItem {
    LibraryShowItem(
        mediaID: MediaID(kind: .show, id: id),
        title: "Show \(id)",
        posterPath: "/\(id).jpg",
        status: ShowStatusSnapshot(bucket: bucket, nextAirDate: nextAirDate),
        progress: ShowProgress(
            watchedEpisodeKeys: [],
            watchedCount: watchedCount,
            totalEpisodes: totalEpisodes,
            remainingReleased: remainingReleased ?? (nextEpisodeAirDate == nil ? 0 : 1),
            nextEpisode: nextEpisodeAirDate.map {
                ShowProgress.NextEpisode(
                    tmdbID: id * 100,
                    traktID: nil,
                    season: 1,
                    episode: 2,
                    airDate: $0,
                    airedAt: nil
                )
            },
            nextUpcomingEpisode: nil,
            mostRecentWatchedSeason: watchedCount > 0 ? 1 : nil
        ),
        isInWatchlist: watchedCount == 0,
        disposition: .active,
        listedAt: listedAt ?? Date(timeIntervalSince1970: TimeInterval(id)),
        lastWatchedAt: lastWatchedAt ?? Date(timeIntervalSince1970: TimeInterval(id)),
        needsProgressEnrichment: false
    )
}

private func makeMovie(
    id: Int,
    title: String,
    releaseDate: Date? = nil,
    listedAt: Date? = nil,
    lastWatchedAt: Date? = nil
) -> LibraryMovieItem {
    LibraryMovieItem(
        mediaID: MediaID(kind: .movie, id: id),
        title: title,
        posterPath: "/\(id).jpg",
        releaseDate: releaseDate,
        listedAt: listedAt,
        isInWatchlist: true,
        playCount: lastWatchedAt == nil ? 0 : 1,
        lastWatchedAt: lastWatchedAt
    )
}

private func makeShowDetails(status: String?) -> MediaDetails {
    .show(
        ShowDetails(
            common: MediaCommon(
                id: 1,
                traktID: nil,
                title: "Show",
                overview: nil,
                tagline: nil,
                posterPath: nil,
                backdropPath: nil,
                rating: nil,
                ratingCount: nil,
                genres: [],
                releaseDate: nil
            ),
            seasons: [],
            totalEpisodes: nil,
            nextAirDate: nil,
            status: status
        )
    )
}

private nonisolated final class ArtworkTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date()
    var date: Date { lock.withLock { value } }
    func advance(days: Double) { lock.withLock { value.addTimeInterval(days * 86400) } }
}
