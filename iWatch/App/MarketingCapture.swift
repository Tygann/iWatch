#if DEBUG
import Foundation
import SwiftData

// Compiled out of Release. The capture runner always uses a disposable simulator.
nonisolated enum MarketingCapture {
    static var enabled: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("UITEST_MODE") && arguments.contains("UITEST_MARKETING_CAPTURE")
    }

    static var publicMovieScene: Bool {
        enabled && ProcessInfo.processInfo.arguments.contains("UITEST_MARKETING_PUBLIC_MOVIE")
    }

    static var fullMatrix: Bool {
        enabled && ProcessInfo.processInfo.arguments.contains("UITEST_MARKETING_FULL_MATRIX")
    }

    static func matrixResource(_ name: String) -> URL? {
        let directory = "MarketingCaptureMatrixArt"
        return Bundle.main.url(forResource: name, withExtension: nil, subdirectory: directory)
            ?? Bundle.main.url(forResource: name, withExtension: nil)
    }

    static func offlineSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MarketingCaptureURLProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
}

// Every request made by the injected catalog and artwork sessions terminates
// here, including unexpected URLs. Only our exact dummy art filenames resolve.
nonisolated final class MarketingCaptureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let paths: Set<String> = ["distant-signal", "distant-signal-wide", "night-orchard",
        "a-quiet-orbit", "glass-coast", "north-of-evening", "paper-sky", "after-the-rain",
        "after-the-rain-wide", "the-long-way-home", "the-long-way-home-wide"]

    // Cache lookups are local. The allowlisted public JPEG bytes are only staged
    // in the ephemeral test workspace, never checked into a branch or fetched on device.
    private static let publicMovieArt = [
        "gajva2L0rPYkEWjzgFlBXCAVBE5.jpg": "public-capture-br2049-poster",
        "gNdLJU9TxrpGx4dkZidjys3fyy0.jpg": "public-capture-br2049-backdrop",
    ]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if MarketingCapture.fullMatrix {
            serveMatrixFixture(url)
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        if MarketingCapture.publicMovieScene,
           url.host == "image.tmdb.org",
           let localName = Self.publicMovieArt[url.lastPathComponent],
           let localFile = Bundle.main.url(forResource: localName, withExtension: "jpg", subdirectory: "MarketingCaptureArt")
               ?? Bundle.main.url(forResource: localName, withExtension: "jpg"),
           let bytes = try? Data(contentsOf: localFile),
           let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Type": "image/jpeg"]) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let data: Data? = if url.host == "image.tmdb.org", Self.paths.contains(name),
                           let file = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "MarketingCaptureArt")
                               ?? Bundle.main.url(forResource: name, withExtension: "png") {
            try? Data(contentsOf: file)
        } else {
            nil
        }
        guard let data, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                           headerFields: ["Content-Type": "image/png"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    private func serveMatrixFixture(_ url: URL) {
        let fileName: String
        let mime: String
        if url.host == "image.tmdb.org" {
            fileName = url.lastPathComponent
            mime = url.pathExtension == "png" ? "image/png" : "image/jpeg"
        } else if url.host == "iwatch-api.tylerkeegan.com", url.path.hasPrefix("/tmdb/3/") {
            fileName = "marketapi-" + String(url.path.dropFirst(8)).replacingOccurrences(of: "/", with: "-") + ".json"
            mime = "application/json"
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let file = MarketingCapture.matrixResource(fileName), file.lastPathComponent == fileName,
              let data = try? Data(contentsOf: file),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": mime]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
extension MarketingCapture {
    static func seed(_ persistence: Persistence) {
        let context = persistence.makeContext()
        let now = Date()
        if fullMatrix {
            seedMatrix(persistence)
            return
        }
        if publicMovieScene {
            // Public catalog item 335984. The Watchlist state belongs solely to
            // the disposable in-memory scenario, not an iWatch account.
            let id = 335984
            let release = DateFormatters.tmdbYMD.date(from: "2017-10-04")
            context.insert(MediaRecord(kind: .movie, tmdbID: id, title: "Blade Runner 2049",
                overview: "A blade runner’s investigation leads him to a former officer who has been missing for decades.",
                posterPath: "/gajva2L0rPYkEWjzgFlBXCAVBE5.jpg", backdropPath: "/gNdLJU9TxrpGx4dkZidjys3fyy0.jpg",
                genres: ["Science Fiction", "Drama"],
                releaseDate: release, runtimeMinutes: 164,
                statusRaw: MovieCatalogReleaseEvidence(hasVerifiedDay: true, providerStatus: "Released",
                    releaseCalendar: .init(catalogDay: "2017-10-04", publicDaysByRegion: [:])).stored))
            context.insert(WatchlistRecord(mediaID: .init(kind: .movie, id: id), isInWatchlist: true,
                                           listedAt: now, localUpdatedAt: now, dirty: false))
            try! context.save()
            return
        }
        let calendar = Calendar.current
        let released = calendar.date(from: DateComponents(year: 2025, month: 10, day: 14))!
        let films: [(String, String)] = [
            ("Distant Signal", "distant-signal"), ("Night Orchard", "night-orchard"),
            ("A Quiet Orbit", "a-quiet-orbit"), ("Glass Coast", "glass-coast"),
            ("North of Evening", "north-of-evening"), ("Paper Sky", "paper-sky")
        ]
        for (index, (title, art)) in films.enumerated() {
            let id = 81_001 + index
            let ref = MediaID(kind: .movie, id: id)
            context.insert(MediaRecord(kind: .movie, tmdbID: id, title: title,
                overview: index == 0 ?
                    "At a remote listening station, an engineer hears a broadcast that shouldn’t exist and takes one last trip into the desert to find its source." : nil,
                tagline: index == 0 ? "Not every echo comes from the past." : nil,
                posterPath: "/\(art).png", backdropPath: index == 0 ? "/distant-signal-wide.png" : nil,
                rating: index == 0 ? 8.4 : nil, ratingCount: index == 0 ? 1240 : nil,
                genres: index == 0 ? ["Mystery", "Science Fiction"] : [],
                releaseDate: released, runtimeMinutes: index == 0 ? 118 : nil,
                statusRaw: MovieCatalogReleaseEvidence(hasVerifiedDay: true, providerStatus: "Released",
                    releaseCalendar: .init(catalogDay: "2025-10-14", publicDaysByRegion: [:])).stored))
            let added = now.addingTimeInterval(-Double(index + 1) * 86_400)
            context.insert(WatchlistRecord(mediaID: ref, isInWatchlist: true, listedAt: added,
                                           localUpdatedAt: added, dirty: false))
        }

        let series = [("After the Rain", "after-the-rain", "Low Tide"),
                      ("The Long Way Home", "the-long-way-home", "The Night Road")]
        for (index, (title, art, nextTitle)) in series.enumerated() {
            let show = 81_100 + index
            let next = calendar.date(byAdding: .day, value: 4 + index * 2, to: now)!
            let previous = calendar.date(byAdding: .day, value: -4 - index, to: now)!
            let seasons = [StoredShowSeason(id: show + 30, traktID: nil, seasonNumber: 1,
                                             name: "Season 1", episodeCount: 3, posterPath: "/\(art).png")]
            context.insert(MediaRecord(kind: .show, tmdbID: show, title: title,
                overview: "A new story unfolds across a landscape shaped by memory.",
                posterPath: "/\(art).png", backdropPath: "/\(art)-wide.png", releaseDate: released,
                totalEpisodes: 3, nextAirDate: next, statusRaw: "Returning Series",
                seasonsData: try! JSONEncoder().encode(seasons)))
            let ref = MediaID(kind: .show, id: show)
            context.insert(WatchlistRecord(mediaID: ref, isInWatchlist: true, listedAt: previous,
                                           localUpdatedAt: previous, dirty: false))
            for episode in 1...3 {
                let id = 81_500 + index * 10 + episode
                context.insert(EpisodeRecord(showTMDbID: show, tmdbID: id,
                    seasonNumber: 1, episodeNumber: episode,
                    name: episode == 1 ? "Pilot" : (episode == 2 ? nextTitle : "A New Chapter"),
                    airDate: episode == 3 ? next : previous,
                    stillPath: "/\(art)-wide.png", overview: "The story continues."))
                if episode == 1 {
                    context.insert(WatchedEventRecord(kind: .episode, tmdbID: id,
                        showTMDbID: show, seasonNumber: 1, episodeNumber: episode, watchedAt: previous))
                }
            }
        }
        try! context.save()
    }

    private static func seedMatrix(_ persistence: Persistence) {
        let context = persistence.makeContext()
        let now = Date()
        let severance = ProcessInfo.processInfo.arguments.contains("UITEST_MARKETING_SEVERANCE")
        guard let url = matrixResource(severance ? "marketseed-severance.json" : "marketseed.json") else {
            preconditionFailure("Missing private iWatch marketing matrix fixture")
        }
        let seed = try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        func date(_ raw: Any?) -> Date? {
            guard let raw = raw as? String else { return nil }
            return DateFormatters.tmdbYMD.date(from: raw)
        }
        for (i, item) in (seed["movies"] as! [[String: Any]]).enumerated() {
            let id = item["id"] as! Int
            let day = item["release_date"] as? String
            context.insert(MediaRecord(kind: .movie, tmdbID: id, title: item["title"] as! String,
                overview: item["overview"] as? String, tagline: item["tagline"] as? String,
                posterPath: item["poster_path"] as? String, backdropPath: item["backdrop_path"] as? String,
                rating: item["vote_average"] as? Double, ratingCount: item["vote_count"] as? Int,
                genres: (item["genres"] as? [[String: String]] ?? []).compactMap { $0["name"] },
                releaseDate: date(day), runtimeMinutes: item["runtime"] as? Int,
                statusRaw: MovieCatalogReleaseEvidence(hasVerifiedDay: day?.isEmpty == false,
                    providerStatus: item["status"] as? String,
                    releaseCalendar: .init(catalogDay: day, publicDaysByRegion: [:])).stored))
            let added = now.addingTimeInterval(-Double(i + 1) * 86_400)
            context.insert(WatchlistRecord(mediaID: .init(kind: .movie, id: id), isInWatchlist: true,
                                           listedAt: added, localUpdatedAt: added, dirty: false))
        }
        let seasonsByShow = seed["episodes"] as! [String: [[String: Any]]]
        for (i, item) in (seed["shows"] as! [[String: Any]]).enumerated() {
            let id = item["id"] as! Int
            let season = id == 196322 ? 2 : 1
            let seasons = (item["seasons"] as? [[String: Any]] ?? [])
                .filter { seasonData in
                    let n = seasonData["season_number"] as? Int
                    return severance ? (n == 1 || n == 2) : n == season
                }
                .map { StoredShowSeason(id: $0["id"] as! Int, traktID: nil, seasonNumber: $0["season_number"] as! Int,
                    name: $0["name"] as? String ?? "Season \(season)", episodeCount: $0["episode_count"] as? Int,
                    posterPath: $0["poster_path"] as? String) }
            let episodes = seasonsByShow[String(id)] ?? []
            context.insert(MediaRecord(kind: .show, tmdbID: id, title: item["name"] as! String,
                overview: item["overview"] as? String, posterPath: item["poster_path"] as? String,
                backdropPath: item["backdrop_path"] as? String,
                releaseDate: date(item["first_air_date"]), totalEpisodes: item["number_of_episodes"] as? Int,
                nextAirDate: date((item["next_episode_to_air"] as? [String: Any])?["air_date"]),
                statusRaw: item["status"] as? String, seasonsData: try! JSONEncoder().encode(seasons)))
            let added = now.addingTimeInterval(-Double(i + 1) * 86_400)
            context.insert(WatchlistRecord(mediaID: .init(kind: .show, id: id), isInWatchlist: true,
                                           listedAt: added, localUpdatedAt: added, dirty: false))
            for episode in episodes {
                let epID = episode["id"] as! Int
                let number = episode["episode_number"] as! Int
                let season = severance ? (episode["season_number"] as! Int) : season
                context.insert(EpisodeRecord(showTMDbID: id, tmdbID: epID, seasonNumber: season, episodeNumber: number,
                    name: episode["name"] as! String, airDate: date(episode["air_date"]),
                    stillPath: episode["still_path"] as? String, overview: episode["overview"] as? String))
                if severance ? (season == 1 || (season == 2 && number <= 2)) : number <= (id == 196322 ? 6 : 1) {
                    context.insert(WatchedEventRecord(kind: .episode, tmdbID: epID, showTMDbID: id,
                        seasonNumber: season, episodeNumber: number, watchedAt: added))
                }
            }
        }
        try! context.save()
    }
}
#endif
