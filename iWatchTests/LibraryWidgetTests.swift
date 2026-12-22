import Foundation
import Testing
@testable import iWatch

struct LibraryWidgetTests {
    @Test
    func routesRoundTripAndRejectInvalidURLs() throws {
        let routes: [LibraryWidgetSnapshot.Route] = [
            .shows, .show(id: 202, traktID: nil), .show(id: 0, traktID: 2002),
            .episode(showID: 202, showTraktID: 2002, season: 0, number: 2, tmdbID: 302, traktID: 3002)
        ]
        for route in routes {
            #expect(LibraryWidgetSnapshot.Route(url: route.url) == route)
        }
        for text in [
            "https://library/episode?show=202&season=1&episode=2",
            "iwatch-widget://other/episode?show=202&season=1&episode=2",
            "iwatch-widget://library/episode?show=202&season=-1&episode=2",
            "iwatch-widget://library/episode?show=202&season=1",
            "iwatch-widget://library/episode?show=202&show=203&season=1&episode=2",
            "iwatch-widget://library/show?show=0"
        ] {
            let url = try #require(URL(string: text))
            #expect(LibraryWidgetSnapshot.Route(url: url) == nil)
        }
    }

    @Test
    func onlyWidgetProjectionIsPersistedAndCanBeReplaced() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(LibraryWidgetSnapshot.read(from: directory) == nil)
        let snapshot = LibraryWidgetSnapshot(
            continuing: [.init(title: "Pilot", subtitle: "S1 E2", route: .shows, releaseDate: nil)],
            upcoming: []
        )
        try snapshot.write(to: directory)
        #expect(LibraryWidgetSnapshot.read(from: directory) == snapshot)
        try LibraryWidgetSnapshot.empty.write(to: directory)
        #expect(LibraryWidgetSnapshot.read(from: directory) == .empty)
    }
}
