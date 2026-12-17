import Foundation
import Testing
@testable import iWatch

struct EnglishDubScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func providerNumberingDoesNotGuessSeasonOrIdentity() throws {
        let body = Data(#"""
        {"source":"AnimeSchedule","entries":[
           {"providerRoute":"absolute-fixture","firstEpisode":25,"lastEpisode":26,"scheduledAt":"2027-01-20T14:00:00.000Z"},
           {"providerRoute":"relative-fixture","firstEpisode":1,"lastEpisode":1,"scheduledAt":"2027-01-20T14:00:00Z"}
        ]}
        """#.utf8)
        let timetable = try EnglishDubTimetable.decode(body)
        let absolute = EnglishDubEpisodeMapping(providerRoute: "absolute-fixture", tmdbShowID: 70, season: 2,
                                                providerFirst: 25, providerLast: 37, seasonFirstEpisode: 1,
                                                numbering: .absolute)
        let relative = EnglishDubEpisodeMapping(providerRoute: "relative-fixture", tmdbShowID: 71, season: 3,
                                                providerFirst: 1, providerLast: 12, seasonFirstEpisode: 1,
                                                numbering: .seasonRelative)
        let schedule = EnglishDubSchedule(entries: timetable.entries, verifiedMappings: [absolute, relative])
        let date = timetable.entries[0].scheduledAt
        #expect(schedule.scheduledDate(showID: 70, season: 2, episode: 2) == date)
        #expect(schedule.scheduledDate(showID: 71, season: 3, episode: 1) == date)
        #expect(schedule.scheduledDate(showID: 70, season: 1, episode: 25) == nil)
        #expect(schedule.scheduledDate(showID: 70, season: 2, episode: 3) == nil)
        #expect(schedule.scheduledDate(showID: 72, season: 2, episode: 1) == nil)
        #expect(schedule.scheduledDate(showID: 71, season: 0, episode: 1) == nil)

        let conflict = EnglishDubEpisodeMapping(providerRoute: "different-route", tmdbShowID: 70, season: 2,
                                                providerFirst: 25, providerLast: 37, seasonFirstEpisode: 1,
                                                numbering: .absolute)
        let ambiguous = EnglishDubSchedule(entries: timetable.entries, verifiedMappings: [absolute, conflict])
        #expect(ambiguous.scheduledDate(showID: 70, season: 2, episode: 1) == nil)
    }

    @Test
    func futureScheduleChangesRowsButUnknownAndElapsedReturnOriginalPlacement() {
        let eligible = makeShow(id: 17)
        let unknown = makeShow(id: 18)
        let stopped = makeShow(id: 19, disposition: .stopped)
        let snapshot = ShowLibrarySnapshot(items: [eligible, unknown, stopped], referenceDate: now)
        let later = now.addingTimeInterval(4 * 86400)
        let mapping = EnglishDubEpisodeMapping(providerRoute: "relative-fixture", tmdbShowID: 17, season: 2,
                                               providerFirst: 1, providerLast: 13, seasonFirstEpisode: 1,
                                               numbering: .seasonRelative)
        let schedule = EnglishDubSchedule(entries: [
            .init(providerRoute: "relative-fixture", firstEpisode: 3, lastEpisode: 3, scheduledAt: later)
        ], verifiedMappings: [mapping])
        let original = snapshot.continueWatching
        let disabled = EnglishDubPresentation(snapshot: snapshot, continueWatching: original,
                                              preferred: false, schedule: schedule, now: now)
        #expect(disabled.continueWatching == original)
        #expect(disabled.comingUp == snapshot.comingUp)

        let enabled = EnglishDubPresentation(snapshot: snapshot, continueWatching: original,
                                             preferred: true, schedule: schedule, now: now)
        #expect(enabled.continueWatching.map(\.id) == [18])
        #expect(enabled.comingUp.map(\.id) == [17])
        #expect(enabled.scheduledDates == [17: later])
        #expect(enabled.comingUp.first?.progress == eligible.progress)

        let elapsed = EnglishDubPresentation(snapshot: snapshot, continueWatching: original,
                                             preferred: true, schedule: schedule, now: later)
        #expect(elapsed.continueWatching == original)
        #expect(elapsed.comingUp == snapshot.comingUp)
        #expect(elapsed.scheduledDates.isEmpty)
        #expect(snapshot.all.first?.progress.watchedEpisodeKeys == ["ep:17:S2:E2"])
    }

    @Test
    func blackCloverPilotMatchesOnlyVerifiedSeasonEpisodeAndWindow() throws {
        let iso = ISO8601DateFormatter()
        let expected = try #require(iso.date(from: "2026-12-19T15:00:00Z"))
        let outside = try #require(iso.date(from: "2026-12-20T00:00:00Z"))
        let route = "black-clover-2nd-season"
        let schedule = BlackCloverDubPilot.schedule(from: [
            .init(providerRoute: route, firstEpisode: 10, lastEpisode: 10, scheduledAt: expected),
            .init(providerRoute: route, firstEpisode: 10, lastEpisode: 10, scheduledAt: outside),
            .init(providerRoute: route, firstEpisode: 9, lastEpisode: 10, scheduledAt: expected.addingTimeInterval(-3600)),
            .init(providerRoute: "black-clover", firstEpisode: 10, lastEpisode: 10, scheduledAt: expected.addingTimeInterval(-3600)),
            .init(providerRoute: route, firstEpisode: 11, lastEpisode: 11, scheduledAt: expected)
        ])
        #expect(BlackCloverDubPilot.contains(expected))
        #expect(BlackCloverDubPilot.expiresAt == outside)
        #expect(!BlackCloverDubPilot.contains(outside))
        #expect(schedule.scheduledDate(showID: 73223, season: 2, episode: 10) == expected)
        #expect(schedule.scheduledDate(showID: 73223, season: 2, episode: 11) == nil)
        #expect(schedule.scheduledDate(showID: 73223, season: 1, episode: 10) == nil)
        #expect(schedule.scheduledDate(showID: 73223, season: 2, episode: 180) == nil)
        #expect(schedule.scheduledDate(showID: 73224, season: 2, episode: 10) == nil)
    }

    private func makeShow(id: Int, disposition: ShowDisposition = .active) -> LibraryShowItem {
        let next = ShowProgress.NextEpisode(tmdbID: id * 100 + 3, traktID: nil, season: 2, episode: 3,
                                            airDate: now.addingTimeInterval(-86400), airedAt: nil)
        return LibraryShowItem(mediaID: MediaID(kind: .show, id: id), title: "Fixture \(id)", posterPath: nil,
            status: .init(bucket: .returning, nextAirDate: nil),
            progress: .init(watchedEpisodeKeys: ["ep:\(id):S2:E2"], watchedCount: 1, totalEpisodes: 13,
                            remainingReleased: 1, nextEpisode: next, nextUpcomingEpisode: nil,
                            mostRecentWatchedSeason: 2),
            isInWatchlist: true, disposition: disposition, listedAt: nil, lastWatchedAt: now,
            needsProgressEnrichment: false)
    }
}
