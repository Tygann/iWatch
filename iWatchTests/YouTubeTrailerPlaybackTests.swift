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

    @Test
    func trailerMenuPrefersFirstPlayableOfficialAndOffersOnlyDistinctOfficialAlternatives() {
        let unofficial = video(key: "UnOfFiCiAl1", official: false)
        let invalid = video(key: "short")
        let official = video(key: "M7lc1UVf-VE")
        let duplicate = video(key: "M7lc1UVf-VE")
        let alternative = video(key: "Alternat_02")
        let teaser = video(key: "TeaserTest1", type: "Teaser")
        let vimeo = video(site: "Vimeo", key: "VimeoTest01")
        let details = MediaSupplementaryDetails(credits: [], watchAvailability: nil, certification: nil,
            videos: [unofficial, invalid, official, duplicate, teaser, vimeo, alternative])
        #expect(details.trailer?.key == official.key)
        #expect(details.playableTrailers.map(\.id) == [official.key, alternative.key])

        let single = MediaSupplementaryDetails(credits: [], watchAvailability: nil, certification: nil,
            videos: [official, duplicate, unofficial])
        #expect(single.trailer?.key == official.key)
        #expect(single.playableTrailers.map(\.id) == [official.key])

        let fallback = MediaSupplementaryDetails(credits: [], watchAvailability: nil, certification: nil,
            videos: [invalid, vimeo, teaser, unofficial])
        #expect(fallback.trailer?.key == unofficial.key)
        #expect(fallback.playableTrailers.map(\.id) == [unofficial.key])

        let unavailable = MediaSupplementaryDetails(credits: [], watchAvailability: nil, certification: nil,
            videos: [invalid, vimeo, teaser])
        #expect(unavailable.trailer == nil)
        #expect(unavailable.playableTrailers.map(\.id) == [])
    }

    private func video(site: String = "YouTube", key: String = "M7lc1UVf-VE",
                       type: String = "Trailer", official: Bool = true) -> MediaSupplementaryDetails.Video {
        .init(id: "trailer-fixture", name: "Official Trailer", key: key, site: site, type: type, official: official)
    }
}
