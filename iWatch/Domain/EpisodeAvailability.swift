import Foundation

nonisolated struct EpisodeAirtime: Equatable, Sendable {
    let traktID: Int?
    let tmdbID: Int?
    let seasonNumber: Int
    let episodeNumber: Int
    let airedAt: Date?
}

nonisolated enum EpisodeAvailability {
    /// For countdowns keep today's date-only entries, but do not call an
    /// episode upcoming after its known exact airtime has passed. A catalog
    /// next-air day matching known episode data is only a fallback.
    static func nextScheduledDay(catalogDay: Date?,
                                 episodes: [(season: Int, airDate: Date?, airedAt: Date?)],
                                 now: Date = .now,
                                 calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let regular = episodes.filter { $0.season > 0 }
        var dates = regular.compactMap { episode -> Date? in
            if let airedAt = episode.airedAt { return airedAt > now ? airedAt : nil }
            guard let nominal = episode.airDate, calendar.startOfDay(for: nominal) >= today else { return nil }
            return nominal
        }
        if let catalogDay, calendar.startOfDay(for: catalogDay) >= today,
           !regular.contains(where: { episode in
               episode.airDate.map { calendar.isDate($0, inSameDayAs: catalogDay) } == true
                   || episode.airedAt.map { calendar.isDate($0, inSameDayAs: catalogDay) } == true
           }) {
            dates.append(catalogDay)
        }
        return dates.min()
    }

    static func isReleased(
        airDate: Date?,
        airedAt: Date?,
        relativeTo now: Date = .now,
        calendar: Calendar = .current
    ) -> Bool {
        if let airedAt {
            return airedAt <= now
        }
        guard let airDate else { return false }
        return calendar.startOfDay(for: airDate) <= calendar.startOfDay(for: now)
    }
}

extension EpisodeDetails {
    func merging(airtime: EpisodeAirtime, showTraktID: Int?) -> EpisodeDetails {
        EpisodeDetails(
            id: airtime.tmdbID ?? id,
            traktID: airtime.traktID ?? traktID,
            showId: showId,
            showTraktID: showTraktID ?? self.showTraktID,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            name: name,
            airDate: airDate,
            airedAt: airtime.airedAt ?? airedAt,
            stillPath: stillPath,
            overview: overview,
            extras: extras
        )
    }
}
