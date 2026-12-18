import Foundation
import Testing
@testable import iWatch

struct YouTubeTrailerPlaybackTests {
    @Test
    func requestsTheOfficialEmbedWithAppIdentityAndAutoplay() throws {
        let playback = try #require(YouTubeTrailerPlayback(video: video(), bundleID: "com.tyler.iWatch"))
        let url = try #require(playback.embedRequest.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { pair in
            pair.value.map { (pair.name, $0) }
        })
        #expect(components.scheme == "https")
        #expect(components.host == "www.youtube.com")
        #expect(components.path == "/embed/M7lc1UVf-VE")
        #expect(query["autoplay"] == "1")
        #expect(query["playsinline"] == "1")
        #expect(query["origin"] == "https://com.tyler.iwatch")
        #expect(playback.embedRequest.value(forHTTPHeaderField: "Referer") == "https://com.tyler.iwatch")
        #expect(playback.watchURL.absoluteString == "https://www.youtube.com/watch?v=M7lc1UVf-VE")
    }

    @Test
    func refusesNonYouTubeAndMalformedVideoIdentifiers() {
        #expect(YouTubeTrailerPlayback(video: video(site: "Vimeo")) == nil)
        #expect(YouTubeTrailerPlayback(video: video(key: "../redirect")) == nil)
        #expect(YouTubeTrailerPlayback(video: video(key: "short")) == nil)
    }

    private func video(site: String = "YouTube", key: String = "M7lc1UVf-VE") -> MediaSupplementaryDetails.Video {
        .init(id: "trailer-fixture", name: "Official Trailer", key: key, site: site, type: "Trailer", official: true)
    }
}
