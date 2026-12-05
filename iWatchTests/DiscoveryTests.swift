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
