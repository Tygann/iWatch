import Foundation
import Testing
@testable import iWatch

// MARK: - Discovery Tests

@Suite(.serialized)
struct DiscoveryTests {
    @Test
    func categoryCollectionsMatchMovieAndShowExpectations() {
        #expect(DiscoveryCollection.collections(for: .movie) == [.trending, .nowPlaying, .upcoming, .popular, .topRated])
        #expect(DiscoveryCollection.collections(for: .show) == [.trending, .airingThisWeek, .popular, .topRated])
    }

    @Test
    @MainActor
    func searchUsesFirstPartyProxyAndSendsNoCredentials() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(url.scheme == "https")
            #expect(url.host == "iwatch-api.tylerkeegan.com")
            #expect(url.path == "/tmdb/3/search/multi")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            #expect(components?.queryItems == [
                URLQueryItem(name: "query", value: "München & TV"),
                URLQueryItem(name: "page", value: "2"),
                URLQueryItem(name: "include_adult", value: "false"),
            ])
            let data = Data(#"{"results":[]}"#.utf8)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (response, data)
        }
        defer { MockDiscoveryURLProtocol.handler = nil }

        let items = try await makeDiscoveryService().search(query: "München & TV", page: 2)
        #expect(items.isEmpty)
    }

    @Test
    @MainActor
    func mixedTrendingPreservesCombinedOrderAndExcludesPeople() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            #expect(request.url?.path == "/tmdb/3/trending/all/day")
            let data = #"{"results":[{"media_type":"tv","id":1,"name":"First Show","first_air_date":"2025-01-01"},{"media_type":"person","id":2,"name":"A Person"},{"media_type":"movie","id":3,"title":"Second Movie","release_date":"2026-02-01"}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockDiscoveryURLProtocol.handler = nil }

        let items = try await makeDiscoveryService().mixedTrending()

        #expect(items.map(\.title) == ["First Show", "Second Movie"])
        #expect(items.map(\.kind) == [.show, .movie])
        // TMDB IDs overlap across media types; same-kind duplicates must not.
        let movie = SearchItem(id: 1, kind: .movie, title: "Movie", posterPath: nil, year: nil)
        let show = SearchItem(id: 1, kind: .show, title: "Show", posterPath: nil, year: nil)
        let duplicate = SearchItem(id: 1, kind: .movie, traktID: 100, title: "Movie duplicate", posterPath: nil, year: nil)
        #expect(SearchItem.unique([movie, show, duplicate]) == [movie, show])
    }

    @Test @MainActor
    func slowDiscoveryRowDoesNotBlockFastRowsAndTimesOutWithVerifiedItems() async throws {
        let fixture = SearchItem(id: 1, kind: .movie, title: "Verified fixture", posterPath: nil, year: "2026")
        var fireTimeout: CheckedContinuation<Void, Never>?
        let model = BrowseCategoryModel(kind: .movie, loadCollection: { collection, progress in
            if collection == .nowPlaying {
                progress([fixture])
                try await Task.sleep(for: .seconds(60))
            }
            if collection == .upcoming { throw AppError.unknown("Fixture failure") }
            return .init(items: [fixture], unresolvedCount: 0)
        }, waitForDeadline: { collection in
            if collection == .nowPlaying {
                await withCheckedContinuation { fireTimeout = $0 }
            } else {
                try await Task.sleep(for: .seconds(60))
            }
        })
        model.loadPending()
        for _ in 0..<200 {
            if fireTimeout != nil,
               model.sections.first(where: { $0.collection == .nowPlaying })?.items == [fixture],
               model.sections.filter({ $0.collection != .nowPlaying }).allSatisfy({ !$0.isLoading }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.sections.first { $0.collection == .nowPlaying }?.isLoading == true)
        #expect(model.sections.first { $0.collection == .trending }?.items == [fixture])
        #expect(model.sections.first { $0.collection == .popular }?.isLoading == false)
        let triggerTimeout = try #require(fireTimeout)
        triggerTimeout.resume()
        for _ in 0..<200 where model.sections.contains(where: \.isLoading) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.sections.allSatisfy { !$0.isLoading })
        let trending = try #require(model.sections.first { $0.collection == .trending })
        let nowPlaying = try #require(model.sections.first { $0.collection == .nowPlaying })
        let upcoming = try #require(model.sections.first { $0.collection == .upcoming })
        #expect(trending.items == [fixture] && trending.errorText == nil)
        #expect(nowPlaying.items == [fixture] && nowPlaying.errorText != nil)
        #expect(upcoming.items.isEmpty && upcoming.errorText != nil)
        #expect(model.sections.first { $0.collection == .popular }?.items == [fixture])
        model.cancelOutstandingLoads()
    }

    @Test @MainActor
    func cancellationAndRetryDoNotAllowStaleRowsToOverwriteNewResults() async throws {
        let old = SearchItem(id: 1, kind: .movie, title: "Old fixture", posterPath: nil, year: "2026")
        let new = SearchItem(id: 2, kind: .movie, title: "New fixture", posterPath: nil, year: "2026")
        var attempts = 0
        var resumeOld: CheckedContinuation<Void, Never>?
        let model = BrowseCategoryModel(kind: .movie, loadCollection: { collection, _ in
            if collection == .trending {
                attempts += 1
                if attempts == 1 {
                    await withCheckedContinuation { resumeOld = $0 }
                    return .init(items: [old], unresolvedCount: 0)
                }
            }
            return .init(items: [new], unresolvedCount: 0)
        })
        model.loadPending()
        for _ in 0..<200 where resumeOld == nil { try await Task.sleep(for: .milliseconds(5)) }
        let releaseOld = try #require(resumeOld)
        model.cancelOutstandingLoads()
        model.loadPending()
        for _ in 0..<200 where model.sections.contains(where: \.isLoading) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.sections.allSatisfy { !$0.isLoading })
        releaseOld.resume()
        for _ in 0..<10 { await Task.yield() }
        #expect(model.sections.first { $0.collection == .trending }?.items == [new])
        #expect(attempts == 2)
        model.cancelOutstandingLoads()
    }

    @Test @MainActor
    func discoveryRowRetryPreservesVerifiedItemsAndDoesNotRestartOtherRows() async throws {
        let fixture = SearchItem(id: 1, kind: .movie, title: "Verified fixture", posterPath: nil, year: "2026")
        var counts: [DiscoveryCollection: Int] = [:]
        let model = BrowseCategoryModel(kind: .movie, loadCollection: { collection, _ in
            counts[collection, default: 0] += 1
            return .init(items: [fixture], unresolvedCount: collection == .nowPlaying && counts[collection] == 1 ? 2 : 0)
        })
        model.loadPending()
        for _ in 0..<200 where model.sections.contains(where: \.isLoading) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.sections.first { $0.collection == .nowPlaying }?.errorText != nil)
        model.retry(.nowPlaying)
        model.retry(.nowPlaying)
        for _ in 0..<200 where model.sections.contains(where: \.isLoading) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.sections.first { $0.collection == .nowPlaying }?.items == [fixture])
        #expect(model.sections.first { $0.collection == .nowPlaying }?.errorText == nil)
        #expect(counts[.nowPlaying] == 2)
        #expect(counts[.trending] == 1)
        model.cancelOutstandingLoads()
    }

    @Test @MainActor
    func regionalMovieListsCheckFirstPublicReleaseInsteadOfLaterDates() async throws {
        let today = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!
        let utc = TimeZone(secondsFromGMT: 0)!
        MockDiscoveryURLProtocol.handler = { request in
            let url = try #require(request.url)
            let body: String
            switch url.path {
            case "/tmdb/3/movie/upcoming", "/tmdb/3/movie/now_playing":
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "region", value: "US")])
                body = #"{"results":[{"id":1,"title":"Already released","release_date":"2027-01-01"},{"id":2,"title":"Earlier abroad","release_date":"2026-12-01"},{"id":3,"title":"Today"},{"id":4,"title":"Unknown"},{"id":5,"title":"Cancelled"},{"id":6,"title":"Worldwide fallback"},{"id":1,"title":"Duplicate"}]}"#
            default:
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "append_to_response", value: "release_dates")])
                let id = try #require(Int(url.lastPathComponent))
                let status = id == 5 ? "Canceled" : "Released"
                let global = id == 6 ? "2027-01-02" : ""
                let dates: String
                switch id {
                case 1: dates = #"[{"type":3,"release_date":"2026-12-18"},{"type":4,"release_date":"2027-01-01"}]"#
                case 2: dates = #"[{"type":1,"release_date":"2026-12-01"},{"type":2,"release_date":"2026-12-05","note":"Film Festival"},{"type":3,"release_date":"2026-12-25"}]"#
                case 3: dates = #"[{"type":3,"release_date":"2026-12-24"}]"#
                case 5: dates = #"[{"type":3,"release_date":"2027-01-01"}]"#
                default: dates = "[]"
                }
                body = "{\"id\":\(id),\"title\":\"Fixture\",\"genres\":[],\"status\":\"\(status)\",\"release_date\":\"\(global)\",\"release_dates\":{\"results\":[{\"iso_3166_1\":\"US\",\"release_dates\":\(dates)}]}}"
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        defer { MockDiscoveryURLProtocol.handler = nil }
        let service = makeDiscoveryService()
        let upcoming = try await service.discovery(kind: .movie, collection: .upcoming, regionCode: "us", now: today, timeZone: utc)
        let playing = try await service.discovery(kind: .movie, collection: .nowPlaying, regionCode: "US", now: today, timeZone: utc)
        #expect(upcoming.map(\.id) == [2, 6])
        #expect(playing.map(\.id) == [1, 3])
    }

    @Test @MainActor
    func releaseEvidenceReadFallsBackOnlyForExactLegacyRelayRejection() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!
        let utc = TimeZone(secondsFromGMT: 0)!
        MockDiscoveryURLProtocol.handler = { request in
            let url = try #require(request.url)
            #expect(request.timeoutInterval == 15)
            let body: String
            if url.path == "/tmdb/3/movie/upcoming" {
                body = #"{"results":[{"id":11,"title":"Already released","release_date":"2027-01-01"}]}"#
            } else {
                let append = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
                if append == "release_dates" {
                    return (HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!,
                            Data(#"{"error":"invalid_request"}"#.utf8))
                }
                #expect(append == "credits,videos,watch/providers,release_dates")
                body = #"{"id":11,"title":"Fixture","genres":[],"status":"Released","release_date":"2026-12-20","release_dates":{"results":[{"iso_3166_1":"US","release_dates":[{"type":3,"release_date":"2026-12-20"}]}]}}"#
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        defer { MockDiscoveryURLProtocol.handler = nil }
        let result = try await makeDiscoveryService().discoveryRail(kind: .movie, collection: .upcoming,
                                                                    regionCode: "US", now: now, timeZone: utc)
        #expect(result.items.isEmpty)
        #expect(result.unresolvedCount == 0)
    }

    @Test @MainActor
    func releaseEvidenceAccessFailureDoesNotRetryHeavyDetailOrGuessDates() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            let url = try #require(request.url)
            if url.path == "/tmdb/3/movie/upcoming" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"results":[{"id":11,"title":"Fixture","release_date":"2027-01-01"}]}"#.utf8))
            }
            #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "release_dates")
            return (HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"error":"forbidden"}"#.utf8))
        }
        defer { MockDiscoveryURLProtocol.handler = nil }
        do {
            _ = try await makeDiscoveryService().discoveryRail(kind: .movie, collection: .upcoming, regionCode: "US")
            Issue.record("Unverified release evidence must not become an upcoming title")
        } catch {
            #expect(!error.isCancelled)
        }
    }

    @Test @MainActor
    func discoveryFallbackOnlyForOldRelayAndUsesCanonicalDates() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            let url = try #require(request.url)
            if url.path == "/tmdb/3/movie/upcoming" && url.query != nil {
                return (HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!,
                        Data(#"{"error":"invalid_request"}"#.utf8))
            }
            let body = url.path == "/tmdb/3/movie/upcoming"
                ? #"{"results":[{"id":7,"title":"Out Already","release_date":"2027-01-01"}]}"#
                : #"{"id":7,"title":"Out Already","genres":[],"status":"Released","release_date":"2026-07-31"}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        defer { MockDiscoveryURLProtocol.handler = nil }
        let now = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!
        let items = try await makeDiscoveryService().discovery(kind: .movie, collection: .upcoming,
            regionCode: "US", now: now, timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(items.isEmpty)
    }

    @Test @MainActor
    func regionalRecentMovieDiscoveryExcludesRereleasesAndFutureDates() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            let url = try #require(request.url)
            let body: String
            if url.path == "/tmdb/3/discover/movie" {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                #expect(query.contains(.init(name: "region", value: "GB")))
                #expect(query.contains(.init(name: "release_date.gte", value: "2026-12-01")))
                #expect(query.contains(.init(name: "with_release_type", value: "2|3|4|5|6")))
                body = #"{"results":[{"id":1,"title":"Rerelease"},{"id":2,"title":"First local release"},{"id":3,"title":"Future"}]}"#
            } else {
                let id = try #require(Int(url.lastPathComponent))
                let day = id == 1 ? "2025-01-01" : id == 2 ? "2026-12-02" : "2026-12-25"
                body = "{\"id\":\(id),\"title\":\"Fixture\",\"genres\":[],\"status\":\"Released\",\"release_date\":\"2025-01-01\",\"release_dates\":{\"results\":[{\"iso_3166_1\":\"GB\",\"release_dates\":[{\"type\":3,\"release_date\":\"\(day)\"}]}]}}"
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        defer { MockDiscoveryURLProtocol.handler = nil }
        let result = try await makeDiscoveryService().discoverPage(kind: .movie, providerID: 8,
            offerType: .stream, regionCode: "GB", pageNumber: 1, recent: .init(start: "2026-12-01", end: "2026-12-24"))
        #expect(result.items.map(\.id) == [2])
        #expect(result.datedItems.map(\.date) == ["2026-12-02"])
        #expect(result.nextPage == nil)
    }

    @Test
    @MainActor
    func combinedProviderCatalogDeduplicatesMovieAndShowProviders() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            let results: String
            switch request.url?.path {
            case "/tmdb/3/watch/providers/movie":
                results = #"[{"provider_id":8,"provider_name":"Shared","display_priority":3},{"provider_id":2,"provider_name":"Movies Only","display_priority":2}]"#
            case "/tmdb/3/watch/providers/tv":
                results = #"[{"provider_id":8,"provider_name":"Shared","display_priority":1},{"provider_id":4,"provider_name":"Shows Only","display_priority":4}]"#
            default:
                Issue.record("Unexpected provider path: \(request.url?.path ?? "nil")")
                results = "[]"
            }
            let data = "{\"results\":\(results)}".data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockDiscoveryURLProtocol.handler = nil }

        let providers = try await makeDiscoveryService().watchProviders(regionCode: "US")

        #expect(providers.map(\.id) == [8, 2, 4])
        #expect(providers.first?.displayPriority == 1)
    }

    @Test
    @MainActor
    func providerCatalogUsesRegionAndSortsByDisplayPriority() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            #expect(request.url?.path == "/tmdb/3/watch/providers/movie")
            #expect(request.url?.query?.contains("watch_region=GB") == true)
            let data = #"{"results":[{"provider_id":8,"provider_name":"Later","display_priority":3},{"provider_id":2,"provider_name":"First","logo_path":"/first.jpg","display_priority":1}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockDiscoveryURLProtocol.handler = nil }

        let providers = try await makeDiscoveryService().watchProviders(kind: .movie, regionCode: "gb")

        #expect(providers.map(\.name) == ["First", "Later"])
        #expect(providers.first?.logoPath == "/first.jpg")
    }

    @Test
    @MainActor
    func providerDiscoveryRequestsStreamingOffersInTheSelectedRegion() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = Dictionary(uniqueKeysWithValues: (components?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
            #expect(request.url?.path == "/tmdb/3/discover/tv")
            #expect(query["watch_region"] == "US")
            #expect(query["with_watch_providers"] == "8")
            #expect(query["with_watch_monetization_types"] == "flatrate|free|ads")
            let data = #"{"results":[{"id":42,"name":"Example Show","poster_path":"/show.jpg","first_air_date":"2026-01-01"}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockDiscoveryURLProtocol.handler = nil }

        let items = try await makeDiscoveryService().discover(
            kind: .show,
            providerID: 8,
            offerType: .stream,
            regionCode: "US"
        )

        #expect(items.first?.title == "Example Show")
        #expect(items.first?.year == "2026")
        #expect(items.first?.kind == .show)
    }

    @Test @MainActor
    func featuredProvidersKeepPriorityAndEveryRemainingRegionalProvider() {
        let providers = (1...24).map { DiscoveryProvider(id: $0, name: "Service \($0)", logoPath: nil, displayPriority: $0) }
        let result = DiscoveryProvider.featuredFirst(providers + [providers[7]], featuredIDs: [999, 8, 2, 8])
        #expect(result.map(\.id) == [8, 2] + Array(1...24).filter { $0 != 8 && $0 != 2 })
    }

    @Test @MainActor
    func providerCursorsAdvanceAndDeduplicateIndependentlyWithoutReordering() {
        func item(_ id: Int, _ kind: MediaKind) -> SearchItem {
            SearchItem(id: id, kind: kind, title: "Fixture", posterPath: nil, year: nil)
        }
        var results = ProviderPagingState()
        let movie = item(1, .movie)
        let show = item(1, .show)
        results.merge(movie: .init(items: [movie], nextPage: 2, datedItems: []),
                      show: .init(items: [show], nextPage: 2, datedItems: []))
        let movie2 = item(2, .movie)
        results.merge(movie: .init(items: [movie, movie2], nextPage: nil, datedItems: []), show: nil)
        #expect(results.items == [movie, show, movie2])
        #expect(results.nextPage(.movie) == nil)
        #expect(results.nextPage(.show) == 2)
        let show2 = item(2, .show)
        results.merge(movie: nil, show: .init(items: [show, show2], nextPage: nil, datedItems: []))
        #expect(results.items == [movie, show, movie2, show2])
        #expect(results.nextPage(.show) == nil)
    }

    @Test @MainActor
    func providerPageForwardsScopeOfferAndBoundedCursor() async throws {
        MockDiscoveryURLProtocol.handler = { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(request.url?.path == "/tmdb/3/discover/movie")
            #expect(query.contains(.init(name: "watch_region", value: "GB")))
            #expect(query.contains(.init(name: "with_watch_providers", value: "8")))
            #expect(query.contains(.init(name: "with_watch_monetization_types", value: "rent")))
            #expect(query.contains(.init(name: "page", value: "2")))
            let data = #"{"page":2,"total_pages":4,"results":[{"id":22,"title":"Page Two"}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockDiscoveryURLProtocol.handler = nil }

        let page = try await makeDiscoveryService().discoverPage(kind: .movie, providerID: 8,
                                                                  offerType: .rent, regionCode: "gb", pageNumber: 2)
        #expect(page.items.map(\.title) == ["Page Two"])
        #expect(page.nextPage == 3)
    }

    @Test @MainActor
    func recentProviderRailFiltersDatedResultsAndUsesShowFirstAirBoundaries() async throws {
        let date = Date(timeIntervalSince1970: 1_767_225_600)
        let window = ProviderReleaseWindow.last30Days(now: date, timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(window == .init(start: "2025-12-03", end: "2026-01-01"))
        #expect(!ProviderReleaseWindow(start: "2026-02-01", end: "2026-03-01").contains("2026-02-30"))
        MockDiscoveryURLProtocol.handler = { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(request.url?.path == "/tmdb/3/discover/tv")
            #expect(query.contains(.init(name: "first_air_date.gte", value: "2025-12-03")))
            #expect(query.contains(.init(name: "first_air_date.lte", value: "2026-01-01")))
            #expect(query.contains(.init(name: "sort_by", value: "first_air_date.desc")))
            #expect(query.contains(.init(name: "watch_region", value: "GB")))
            #expect(query.contains(.init(name: "with_watch_providers", value: "8")))
            #expect(!query.contains { $0.name == "page" })
            let data = #"{"page":1,"total_pages":8,"results":[{"id":2,"name":"New Show","first_air_date":"2026-01-01"},{"id":3,"name":"Undated"},{"id":4,"name":"Older","first_air_date":"2025-12-02"},{"id":5,"name":"Future","first_air_date":"2026-01-02"}]}"#.data(using: .utf8)!
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        defer { MockDiscoveryURLProtocol.handler = nil }

        let page = try await makeDiscoveryService().discoverPage(kind: .show, providerID: 8,
                                                                  offerType: .stream, regionCode: "GB",
                                                                  pageNumber: 1, recent: window)
        #expect(page.items.map(\.title) == ["New Show"])
        #expect(page.datedItems.map(\.date) == ["2026-01-01"])
        #expect(page.nextPage == nil)
    }
}

// MARK: - Test Support

private func makeDiscoveryService() -> TMDbService {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockDiscoveryURLProtocol.self]
    return TMDbService(apiClient: APIClient(session: URLSession(configuration: configuration)))
}

private final class MockDiscoveryURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
