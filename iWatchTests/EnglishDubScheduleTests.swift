import Foundation
import Testing
@testable import iWatch

struct EnglishDubScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test
    func episodeDetailShowsOnlyUnambiguousUpcomingPreferredDub() {
        let upcoming = now.addingTimeInterval(3600)
        let ref = EpisodeRef(showId: 12, season: 1, episode: 2)
        let exact = EnglishDubTimetable.ResolvedEntry(tmdbShowID: 12, season: 1, episode: 2, scheduledAt: upcoming)
        let schedule = EnglishDubSchedule(resolvedEntries: [exact, exact])
        #expect(schedule.upcomingDetailDate(for: ref, preferred: true, now: now) == upcoming)
        #expect(schedule.upcomingDetailDate(for: ref, preferred: false, now: now) == nil)
        #expect(schedule.upcomingDetailDate(for: ref, preferred: true, now: upcoming) == nil)
        #expect(schedule.upcomingDetailDate(for: .init(showId: 12, season: 2, episode: 2), preferred: true, now: now) == nil)
        let ambiguous = EnglishDubSchedule(resolvedEntries: [
            exact, .init(tmdbShowID: 12, season: 1, episode: 2, scheduledAt: upcoming.addingTimeInterval(300))
        ])
        #expect(ambiguous.upcomingDetailDate(for: ref, preferred: true, now: now) == nil)
    }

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
    func resolvedScheduleSupportsMultipleTitlesAndRejectsConflictsAndSpecials() {
        let expected = now.addingTimeInterval(86400)
        let schedule = EnglishDubSchedule(resolvedEntries: [
            .init(tmdbShowID: 73223, season: 2, episode: 10, scheduledAt: expected),
            .init(tmdbShowID: 17, season: 3, episode: 4, scheduledAt: expected),
            .init(tmdbShowID: 17, season: 3, episode: 4, scheduledAt: expected),
            .init(tmdbShowID: 17, season: 3, episode: 5, scheduledAt: expected),
            .init(tmdbShowID: 17, season: 3, episode: 5, scheduledAt: expected.addingTimeInterval(3600)),
            .init(tmdbShowID: 17, season: 0, episode: 1, scheduledAt: expected)
        ])
        #expect(schedule.scheduledDate(showID: 73223, season: 2, episode: 10) == expected)
        #expect(schedule.scheduledDate(showID: 17, season: 3, episode: 4) == expected)
        #expect(schedule.scheduledDate(showID: 17, season: 3, episode: 5) == nil)
        #expect(schedule.scheduledDate(showID: 17, season: 0, episode: 1) == nil)
        #expect(schedule.scheduledDate(showID: 17, season: 2, episode: 4) == nil)
        #expect(schedule.scheduledDate(showID: 999, season: 3, episode: 4) == nil)
    }

    @Test @MainActor
    func fallbackNeedsExactTitleOriginalDayAndEpisodeWithNoAmbiguity() throws {
        let show = makeShow(id: 17)
        let original = try #require(show.progress.nextEpisode?.airDate)
        let originalDay = DateFormatters.tmdbYMD.string(from: original)
        let expected = now.addingTimeInterval(86400)
        let known = EnglishDubTimetable.Candidate(providerRoute: "one", providerEpisode: 3,
            titles: ["fixture 17"], originalAirDate: originalDay, scheduledAt: expected)
        let unavailable = EnglishDubTimetable.Candidate(providerRoute: "one", providerEpisode: 4,
            titles: ["fixture 17"], originalAirDate: originalDay, scheduledAt: expected)
        let conflict = EnglishDubTimetable.Candidate(providerRoute: "two", providerEpisode: 3,
            titles: ["fixture 17"], originalAirDate: originalDay, scheduledAt: expected)
        #expect(EnglishDubSchedule(resolvedEntries: [], candidates: [known, unavailable])
            .scheduledDate(for: show, among: [show]) == expected)
        #expect(EnglishDubSchedule(resolvedEntries: [], candidates: [known, conflict])
            .scheduledDate(for: show, among: [show]) == nil)
        #expect(EnglishDubSchedule(resolvedEntries: [], candidates: [unavailable])
            .scheduledDate(for: show, among: [show]) == nil)
    }

    @Test @MainActor
    func widgetProjectionSharesDubDatesAndBoundsEpisodeLinks() {
        let items = (17...22).map { makeShow(id: $0) }
        let snapshot = ShowLibrarySnapshot(items: items, referenceDate: now)
        let later = now.addingTimeInterval(4 * 86400)
        let schedule = EnglishDubSchedule(resolvedEntries: [
            .init(tmdbShowID: 17, season: 2, episode: 3, scheduledAt: later)
        ])

        let (original, originalUpcoming) = LibraryWidgetPublisher.rows(snapshot, dubSchedule: nil, now: now)
        #expect(original.count == LibraryWidgetSnapshot.limit)
        #expect(original.contains { $0.0.title == "Fixture 17" })
        #expect(originalUpcoming.isEmpty)

        let (continuing, upcoming) = LibraryWidgetPublisher.rows(snapshot, dubSchedule: schedule, now: now)
        #expect(continuing.count == LibraryWidgetSnapshot.limit)
        #expect(!continuing.contains { $0.0.title == "Fixture 17" })
        #expect(upcoming.count == 1)
        #expect(upcoming.first?.0.releaseDate == later)
        #expect(upcoming.first?.0.route == .show(id: 17, traktID: nil))
        #expect(continuing.allSatisfy { row, _ in
            if case let .episode(_, _, season, number, _, _) = row.route { return season == 2 && number == 3 }
            return false
        })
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
