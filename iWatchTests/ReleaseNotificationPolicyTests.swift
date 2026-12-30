import Foundation
import SwiftData
import Testing
@testable import iWatch

@MainActor
struct ReleaseNotificationPolicyTests {
    @Test
    func customTimingAndSavedPresetsAreCompatible() throws {
        let name = "ReleaseNotificationPolicyTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(ReleaseNotificationPreferences.timing(in: defaults) == .atRelease)
        for option in [ReleaseNotificationTiming.atRelease, .fifteenMinutesBefore, .morningOf, .oneHourBefore, .custom] {
            defaults.set(option.rawValue, forKey: ReleaseNotificationPreferences.timingKey)
            #expect(ReleaseNotificationPreferences.timing(in: defaults) == option)
        }
        defaults.set("unknown", forKey: ReleaseNotificationPreferences.timingKey)
        #expect(ReleaseNotificationPreferences.timing(in: defaults) == .atRelease)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults) == .init(amount: 30, unit: .minutes))

        defaults.set(36, forKey: ReleaseNotificationPreferences.customAmountKey)
        defaults.set("minutes", forKey: ReleaseNotificationPreferences.customUnitKey)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults) == .init(amount: 36, unit: .minutes))
        defaults.set(Int.max, forKey: ReleaseNotificationPreferences.customAmountKey)
        defaults.set("days", forKey: ReleaseNotificationPreferences.customUnitKey)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults).amount == 30)
        defaults.set(0, forKey: ReleaseNotificationPreferences.customAmountKey)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults).amount == 1)
    }

    @Test
    func customReminderDefaultsTheUnitWithoutDiscardingAnExistingAmount() throws {
        let name = "ReleaseNotificationPolicyTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(36, forKey: ReleaseNotificationPreferences.customAmountKey)
        #expect(defaults.object(forKey: ReleaseNotificationPreferences.customUnitKey) == nil)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults) == .init(amount: 36, unit: .minutes))

        defaults.set("unsupported", forKey: ReleaseNotificationPreferences.customUnitKey)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults) == .init(amount: 36, unit: .minutes))

        defaults.set(Int.max, forKey: ReleaseNotificationPreferences.customAmountKey)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults).amount == ReleaseReminderUnit.minutes.maximum)

        defaults.removeObject(forKey: ReleaseNotificationPreferences.customAmountKey)
        #expect(ReleaseNotificationPreferences.customReminder(in: defaults) == .init(amount: 30, unit: .minutes))
    }

    @Test
    func exactAirtimeSupportsHourAndCustomOffsetsWithoutSchedulingInThePast() {
        let calendar = utcCalendar
        let airedAt = date(2026, 8, 12, 20, 0, calendar: calendar)
        let snapshot = ReleaseNotificationSnapshot(
            movies: [], episodes: [episode(airDate: airedAt, airedAt: airedAt)]
        )
        let now = airedAt.addingTimeInterval(-4 * 86_400)
        func result(
            timing: ReleaseNotificationTiming, amount: Int, unit: ReleaseReminderUnit, now: Date
        ) -> [ScheduledReleaseNotification] {
            ReleaseNotificationPolicy.notifications(
                from: snapshot, episodesEnabled: true, moviesEnabled: false, timing: timing,
                customReminder: .init(amount: amount, unit: unit), now: now, calendar: calendar
            )
        }
        #expect(result(timing: .oneHourBefore, amount: 36, unit: .minutes, now: now).first?.fireDate
            == airedAt.addingTimeInterval(-3600))
        #expect(result(timing: .custom, amount: 36, unit: .minutes, now: now).first?.fireDate
            == airedAt.addingTimeInterval(-2160))
        #expect(result(timing: .custom, amount: 3, unit: .hours, now: now).first?.fireDate
            == airedAt.addingTimeInterval(-10_800))
        let early = result(timing: .custom, amount: 3, unit: .days, now: now).first
        #expect(early?.fireDate == date(2026, 8, 9, 20, 0, calendar: calendar))
        #expect(early?.body.contains("today") == false)
        #expect(result(timing: .custom, amount: 36, unit: .minutes,
                       now: airedAt.addingTimeInterval(-2160)).isEmpty)
    }

    @Test
    func customDaysFollowLocalCalendarAcrossDaylightSavingTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        let release = date(2026, 3, 8, 20, 0, calendar: calendar)
        let dayBefore = date(2026, 3, 7, 20, 0, calendar: calendar)
        #expect(CustomReleaseReminder(amount: 1, unit: .days).fireDate(before: release, calendar: calendar)
            == dayBefore)
        #expect(CustomReleaseReminder(amount: 24, unit: .hours).fireDate(before: release, calendar: calendar)
            == dayBefore.addingTimeInterval(-3600))
    }

    @Test
    func exactAirtimeSupportsAtReleaseAndAdvanceReminder() {
        let calendar = utcCalendar
        let airedAt = date(2026, 8, 12, 20, 0, calendar: calendar)
        let snapshot = ReleaseNotificationSnapshot(
            movies: [],
            episodes: [episode(airDate: airedAt, airedAt: airedAt)]
        )

        let atRelease = ReleaseNotificationPolicy.notifications(
            from: snapshot,
            episodesEnabled: true,
            moviesEnabled: false,
            timing: .atRelease,
            now: date(2026, 8, 10, 12, 0, calendar: calendar),
            calendar: calendar
        )
        let early = ReleaseNotificationPolicy.notifications(
            from: snapshot,
            episodesEnabled: true,
            moviesEnabled: false,
            timing: .fifteenMinutesBefore,
            now: date(2026, 8, 10, 12, 0, calendar: calendar),
            calendar: calendar
        )

        #expect(atRelease.first?.fireDate == airedAt)
        #expect(early.first?.fireDate == airedAt.addingTimeInterval(-15 * 60))
        #expect(early.first?.body.contains("airs") == true)
    }

    @Test
    func dateOnlyEpisodesAndMoviesUseMorningOfRelease() {
        let calendar = utcCalendar
        let releaseDate = date(2026, 8, 12, 0, 0, calendar: calendar)
        let snapshot = ReleaseNotificationSnapshot(
            movies: [.init(
                mediaID: MediaID(kind: .movie, id: 42),
                title: "Example Movie",
                releaseDate: releaseDate
            )],
            episodes: [episode(airDate: releaseDate, airedAt: nil)]
        )

        let notifications = ReleaseNotificationPolicy.notifications(
            from: snapshot,
            episodesEnabled: true,
            moviesEnabled: true,
            timing: .custom,
            customReminder: .init(amount: 3, unit: .days),
            now: date(2026, 8, 10, 12, 0, calendar: calendar),
            calendar: calendar
        )

        #expect(notifications.count == 2)
        #expect(notifications.allSatisfy {
            calendar.component(.hour, from: $0.fireDate) == ReleaseNotificationPolicy.defaultMorningHour
        })
    }

    @Test
    func excludesPastAndDisabledReleaseTypes() {
        let calendar = utcCalendar
        let now = date(2026, 8, 10, 12, 0, calendar: calendar)
        let snapshot = ReleaseNotificationSnapshot(
            movies: [.init(
                mediaID: MediaID(kind: .movie, id: 42),
                title: "Example Movie",
                releaseDate: date(2026, 8, 12, 0, 0, calendar: calendar)
            )],
            episodes: [episode(
                airDate: date(2026, 8, 9, 0, 0, calendar: calendar),
                airedAt: nil
            )]
        )

        let notifications = ReleaseNotificationPolicy.notifications(
            from: snapshot,
            episodesEnabled: true,
            moviesEnabled: false,
            timing: .atRelease,
            now: now,
            calendar: calendar
        )

        #expect(notifications.isEmpty)
    }

    @Test
    func snapshotIncludesOnlyEligibleLibraryReleases() async throws {
        let persistence = try Persistence(
            inMemory: true,
            cloudKitDatabase: ModelConfiguration.CloudKitDatabase.none
        )
        let context = persistence.makeContext()
        // Pin the reference day and explicitly distinguish verified Jan 1
        // from a legacy Trakt year-only value. Their timestamps may coincide.
        let reference = date(2026, 12, 30, 12, 0, calendar: utcCalendar)
        let future = date(2027, 1, 1, 12, 0, calendar: utcCalendar)
        let movieID = MediaID(kind: .movie, id: 42)
        let yearOnlyMovieID = MediaID(kind: .movie, id: 43)
        let activeShowID = MediaID(kind: .show, id: 7)
        let stoppedShowID = MediaID(kind: .show, id: 8)

        context.insert(WatchlistRecord(mediaID: movieID, isInWatchlist: true))
        context.insert(WatchlistRecord(mediaID: activeShowID, isInWatchlist: true))
        context.insert(WatchlistRecord(mediaID: stoppedShowID, isInWatchlist: true))
        context.insert(MediaRecord(kind: .movie, tmdbID: 42, title: "Movie", releaseDate: future,
                                   statusRaw: MovieCatalogReleaseEvidence(hasVerifiedDay: true, providerStatus: "Planned").stored))
        context.insert(WatchlistRecord(mediaID: yearOnlyMovieID, isInWatchlist: true))
        context.insert(MediaRecord(kind: .movie, tmdbID: 43, title: "Unverified legacy year", releaseDate: future))
        context.insert(MediaRecord(kind: .show, tmdbID: 7, title: "Active Show"))
        context.insert(MediaRecord(kind: .show, tmdbID: 8, title: "Stopped Show"))
        context.insert(EpisodeRecord(
            showTMDbID: 7,
            tmdbID: 701,
            seasonNumber: 1,
            episodeNumber: 1,
            name: "Upcoming",
            airDate: future
        ))
        context.insert(EpisodeRecord(showTMDbID: 7, tmdbID: 703, seasonNumber: 1, episodeNumber: 3,
                                     name: "Exact time only", airedAt: future))
        context.insert(WatchlistRecord(mediaID: .init(kind: .show, id: 9), isInWatchlist: true))
        context.insert(MediaRecord(kind: .show, tmdbID: 9, title: "Canceled Show", statusRaw: "Canceled"))
        context.insert(EpisodeRecord(showTMDbID: 9, tmdbID: 901, seasonNumber: 1, episodeNumber: 1,
                                     name: "Stale canceled schedule", airDate: future))
        context.insert(EpisodeRecord(
            showTMDbID: 7,
            tmdbID: 702,
            seasonNumber: 1,
            episodeNumber: 2,
            name: "Already Watched",
            airDate: future
        ))
        context.insert(EpisodeRecord(
            showTMDbID: 8,
            tmdbID: 801,
            seasonNumber: 1,
            episodeNumber: 1,
            name: "Stopped",
            airDate: future
        ))
        context.insert(ShowDispositionRecord(showID: stoppedShowID, disposition: .stopped))
        context.insert(WatchedEventRecord(
            kind: .episode,
            tmdbID: 702,
            showTMDbID: 7,
            seasonNumber: 1,
            episodeNumber: 2,
            watchedAt: .now
        ))
        try context.save()

        let snapshot = try await LibrarySnapshotReader(persistence: persistence)
            .releaseNotificationSnapshot(referenceDate: reference)

        #expect(snapshot.movies.map(\.mediaID) == [movieID])
        #expect(Set(snapshot.episodes.map(\.episode.tmdbID)) == [701, 703])
    }

    @Test
    func movieRemindersUseRegionalDayAndExcludeCancelledAndYearOnlyItems() async throws {
        let persistence = try Persistence(inMemory: true, cloudKitDatabase: ModelConfiguration.CloudKitDatabase.none)
        let context = persistence.makeContext()
        let calendar = utcCalendar
        let reference = date(2026, 12, 24, 12, 0, calendar: calendar)
        let future = date(2027, 1, 1, 12, 0, calendar: calendar)
        let staleLater = date(2027, 2, 10, 12, 0, calendar: calendar)
        let regional = MovieCatalogCalendar(catalogDay: "2027-02-10", publicDaysByRegion: [MovieCatalogCalendar.currentRegion: "2026-12-18"])
        let upcoming = MovieCatalogCalendar(catalogDay: "2026-12-01", publicDaysByRegion: [MovieCatalogCalendar.currentRegion: "2026-12-25"])
        let cases: [(Int, Date, MovieCatalogReleaseEvidence)] = [
            (1, staleLater, .init(hasVerifiedDay: true, providerStatus: "Released", releaseCalendar: regional)),
            (2, future, .init(hasVerifiedDay: false, providerStatus: "Planned")),
            (3, staleLater, .init(hasVerifiedDay: true, providerStatus: "Canceled")),
            (4, date(2026, 12, 1, 12, 0, calendar: calendar), .init(hasVerifiedDay: true, providerStatus: "Released", releaseCalendar: upcoming))
        ]
        for (id, date, evidence) in cases {
            context.insert(WatchlistRecord(mediaID: .init(kind: .movie, id: id), isInWatchlist: true))
            context.insert(MediaRecord(kind: .movie, tmdbID: id, title: "Fixture", releaseDate: date, statusRaw: evidence.stored))
        }
        try context.save()
        let snapshot = try await LibrarySnapshotReader(persistence: persistence).releaseNotificationSnapshot(referenceDate: reference)
        #expect(snapshot.movies.map(\.mediaID.tmdbID) == [4])
        let release = try #require(snapshot.movies.first?.releaseDate)
        let expected = try #require(upcoming.releaseDate())
        #expect(Calendar.current.isDate(release, inSameDayAs: expected))
    }

    @Test
    func morningOfEpisodeUsesLocalExactAirtimeRatherThanNominalDate() {
        let calendar = utcCalendar
        let nominal = date(2026, 8, 12, 0, 0, calendar: calendar)
        let actual = date(2026, 8, 11, 20, 0, calendar: calendar)
        let snapshot = ReleaseNotificationSnapshot(movies: [], episodes: [episode(airDate: nominal, airedAt: actual)])
        let result = ReleaseNotificationPolicy.notifications(from: snapshot, episodesEnabled: true, moviesEnabled: false,
            timing: .morningOf, now: date(2026, 8, 10, 12, 0, calendar: calendar), calendar: calendar)
        #expect(result.first?.fireDate == date(2026, 8, 11, 9, 0, calendar: calendar))
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int,
        _ minute: Int,
        calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        ))!
    }

    private func episode(airDate: Date, airedAt: Date?) -> ReleaseNotificationSnapshot.EpisodeRelease {
        .init(
            showID: MediaID(kind: .show, id: 7),
            episode: EpisodeRef(showId: 7, season: 3, episode: 8, tmdbID: 99),
            showTitle: "Example Show",
            episodeTitle: "The Release",
            airDate: airDate,
            airedAt: airedAt
        )
    }
}
