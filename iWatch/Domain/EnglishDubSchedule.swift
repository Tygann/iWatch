import Foundation
import Observation
import StoreKit

enum EnglishDubPreview {
    static let preferenceKey = "preferEnglishDubs"

    #if DEBUG

    static var usesFixture: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("UITEST_MODE") && arguments.contains("UITEST_ENGLISH_DUB_SCHEDULE")
    }

    static let fixture: EnglishDubSchedule = makeFixture()

    private static func makeFixture(referenceDate: Date = .now) -> EnglishDubSchedule {
        guard usesFixture else { return .empty }
        return EnglishDubSchedule(resolvedEntries: [
            .init(tmdbShowID: 202, season: 1, episode: 2,
                  scheduledAt: referenceDate.addingTimeInterval(7 * 86400))
        ])
    }
    #endif
}

/// Normalized output of any private schedule adapter. A scheduled time is not availability.
nonisolated struct EnglishDubTimetable: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let providerRoute: String
        let firstEpisode: Int
        let lastEpisode: Int
        let scheduledAt: Date
    }

    struct ResolvedEntry: Decodable, Sendable {
        let tmdbShowID: Int
        let season: Int
        let episode: Int
        let scheduledAt: Date
    }

    struct Candidate: Decodable, Sendable, Hashable {
        let providerRoute: String
        let providerEpisode: Int
        let titles: [String]
        let originalAirDate: String
        let scheduledAt: Date
    }

    struct Resolved: Decodable, Sendable {
        let source: String
        let year: Int
        let week: Int
        let entries: [ResolvedEntry]
        let candidates: [Candidate]?
    }

    let entries: [Entry]

    static func decode(_ data: Data) throws -> EnglishDubTimetable { try decode(data, as: Self.self) }

    static func decode<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let box = try decoder.singleValueContainer()
            let raw = try box.decode(String.self)
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: raw) { return date }
            format.formatOptions = [.withInternetDateTime]
            if let date = format.date(from: raw) { return date }
            throw DecodingError.dataCorruptedError(in: box, debugDescription: "Invalid UTC schedule timestamp.")
        }
        return try decoder.decode(type, from: data)
    }
}

/// An explicitly verified range links one provider route to one TMDB season.
/// Names never establish identity and a global offset is never inferred.
nonisolated struct EnglishDubEpisodeMapping: Sendable {
    enum Numbering: Sendable { case seasonRelative, absolute }
    let providerRoute: String
    let tmdbShowID: Int
    let season: Int
    let providerFirst: Int
    let providerLast: Int
    let seasonFirstEpisode: Int
    let numbering: Numbering

    func providerNumber(forSeason season: Int, episode: Int) -> Int? {
        guard tmdbShowID > 0, self.season == season, season > 0,
              (1...10_000).contains(episode), (1...10_000).contains(seasonFirstEpisode),
              (1...10_000).contains(providerFirst), (providerFirst...10_000).contains(providerLast),
              episode >= seasonFirstEpisode
        else { return nil }
        switch numbering {
        case .seasonRelative where providerFirst != seasonFirstEpisode: return nil
        default: break
        }
        let number = providerFirst + episode - seasonFirstEpisode
        return number <= providerLast ? number : nil
    }
}

nonisolated struct EnglishDubSchedule: Sendable {
    private let entriesByRoute: [String: [EnglishDubTimetable.Entry]]
    private let mappingsByShow: [Int: [EnglishDubEpisodeMapping]]
    private struct EpisodeKey: Hashable {
        let showID: Int
        let season: Int
        let episode: Int
    }
    private struct OriginalEpisodeKey: Hashable {
        let title: String
        let civilDate: String
        let episode: Int
    }
    private struct Evidence: Hashable {
        let route: String
        let date: Date
    }
    private let candidatesByOriginal: [OriginalEpisodeKey: Set<Evidence>]
    private let resolvedDates: [EpisodeKey: Set<Date>]
    static let empty = Self(resolvedEntries: [])

    init(resolvedEntries: [EnglishDubTimetable.ResolvedEntry], candidates: [EnglishDubTimetable.Candidate] = []) {
        entriesByRoute = [:]
        mappingsByShow = [:]
        var dates: [EpisodeKey: Set<Date>] = [:]
        for row in resolvedEntries where row.tmdbShowID > 0 && (1...10_000).contains(row.season)
            && (1...10_000).contains(row.episode) {
            dates[.init(showID: row.tmdbShowID, season: row.season, episode: row.episode), default: []]
                .insert(row.scheduledAt)
        }
        resolvedDates = dates
        var byOriginal: [OriginalEpisodeKey: Set<Evidence>] = [:]
        for row in candidates where !row.providerRoute.isEmpty
            && (1...10_000).contains(row.providerEpisode) {
            for title in row.titles {
                let normalized = Self.normalizedTitle(title)
                guard !normalized.isEmpty else { continue }
                let key = OriginalEpisodeKey(title: normalized, civilDate: row.originalAirDate,
                                             episode: row.providerEpisode)
                byOriginal[key, default: []].insert(.init(route: row.providerRoute, date: row.scheduledAt))
            }
        }
        candidatesByOriginal = byOriginal
    }

    init(entries: [EnglishDubTimetable.Entry], verifiedMappings: [EnglishDubEpisodeMapping]) {
        resolvedDates = [:]
        candidatesByOriginal = [:]
        entriesByRoute = Dictionary(grouping: entries.filter {
            !$0.providerRoute.isEmpty && (1...10_000).contains($0.firstEpisode)
                && ($0.firstEpisode...10_000).contains($0.lastEpisode)
        }, by: \.providerRoute)
        mappingsByShow = Dictionary(grouping: verifiedMappings, by: \.tmdbShowID)
    }

    private static func normalizedTitle(_ title: String) -> String {
        title.precomposedStringWithCanonicalMapping
            .lowercased(with: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// An original date backed by both catalogs is required for fallback.
    /// Never strip subtitles, punctuation or season markers to force a match.
    @MainActor
    func scheduledDate(for item: LibraryShowItem, among items: [LibraryShowItem]) -> Date? {
        guard let next = item.progress.nextEpisode ?? item.progress.nextUpcomingEpisode,
              next.season > 0, next.episode > 0 else { return nil }
        let canonicalKey = EpisodeKey(showID: item.id, season: next.season, episode: next.episode)
        if resolvedDates[canonicalKey] != nil || mappingsByShow[item.id] != nil {
            return scheduledDate(showID: item.id, season: next.season, episode: next.episode)
        }
        guard !candidatesByOriginal.isEmpty else { return nil }
        func original(_ show: LibraryShowItem) -> OriginalEpisodeKey? {
            guard let next = show.progress.nextEpisode ?? show.progress.nextUpcomingEpisode,
                  next.season > 0, let date = next.airDate else { return nil }
            // Library airDate is a TMDB date-only value decoded with this same formatter.
            return .init(title: Self.normalizedTitle(show.title),
                         civilDate: DateFormatters.tmdbYMD.string(from: date), episode: next.episode)
        }
        guard let key = original(item), let matches = candidatesByOriginal[key], matches.count == 1,
              let match = matches.first, let airDate = next.airDate, match.date >= airDate,
              Set(items.filter { original($0) == key }.map(\.id)) == Set([item.id])
        else { return nil }
        return match.date
    }

    func scheduledDate(showID: Int, season: Int, episode: Int) -> Date? {
        if let dates = resolvedDates[.init(showID: showID, season: season, episode: episode)] {
            return dates.count == 1 ? dates.first : nil
        }
        let matches = (mappingsByShow[showID] ?? []).compactMap { mapping -> (route: String, number: Int)? in
            mapping.providerNumber(forSeason: season, episode: episode).map { (mapping.providerRoute, $0) }
        }
        guard let first = matches.first, matches.allSatisfy({ $0 == first }) else { return nil }
        let times = Set((entriesByRoute[first.route] ?? []).filter {
            ($0.firstEpisode...$0.lastEpisode).contains(first.number)
        }.map(\.scheduledAt))
        return times.count == 1 ? times.first : nil
    }
}

/// A presentation layer: original dates, calendar entries, and watched events are never mutated.
struct EnglishDubPresentation {
    let continueWatching: [LibraryShowItem]
    let comingUp: [LibraryShowItem]
    let scheduledDates: [Int: Date]

    static func futureDubDate(for item: LibraryShowItem, among items: [LibraryShowItem], schedule: EnglishDubSchedule, now: Date) -> Date? {
        guard item.disposition == .active,
              let next = item.progress.nextEpisode ?? item.progress.nextUpcomingEpisode,
              next.season > 0,
              let date = schedule.scheduledDate(for: item, among: items),
              date > now else { return nil }
        return date
    }

    init(snapshot: ShowLibrarySnapshot, continueWatching original: [LibraryShowItem],
         preferred: Bool, schedule: EnglishDubSchedule = .empty, now: Date = .now) {
        guard preferred else {
            continueWatching = original
            comingUp = snapshot.comingUp
            scheduledDates = [:]
            return
        }
        let waits = Dictionary(snapshot.all.compactMap { item -> (Int, Date)? in
            Self.futureDubDate(for: item, among: snapshot.all, schedule: schedule, now: now).map { (item.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        // Once a scheduled time passes use original behavior again. The schedule
        // neither asserts a dub is playable nor grants an additional watch action.
        scheduledDates = waits
        if waits.isEmpty {
            continueWatching = original
            comingUp = snapshot.comingUp
            return
        }
        continueWatching = original.filter { waits[$0.id] == nil }
        let originals = Set(snapshot.comingUp.map(\.id))
        comingUp = snapshot.all.filter { originals.contains($0.id) || waits[$0.id] != nil }
            .sorted { lhs, rhs in
                let left = waits[lhs.id] ?? lhs.status.nextAirDate ?? .distantFuture
                let right = waits[rhs.id] ?? rhs.status.nextAirDate ?? .distantFuture
                if left != right { return left < right }
                return lhs.id < rhs.id
            }
    }
}

/// Uses the same iWatch Worker host. No AnimeSchedule key or user credentials go
/// in this request. The Worker must stay disabled until production use is approved.
nonisolated struct EnglishDubWeekClient: Sendable {
    let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    func entries(weekOf date: Date) async throws -> (entries: [EnglishDubTimetable.ResolvedEntry], candidates: [EnglishDubTimetable.Candidate]) {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let week = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        let endpoint = URL(string: "https://iwatch-api.tylerkeegan.com/internal/anime-schedule/v2/dub")!
        let url = endpoint.appending(queryItems: [
            .init(name: "year", value: String(week.yearForWeekOfYear ?? 0)),
            .init(name: "week", value: String(week.weekOfYear ?? 0))
        ])
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == endpoint.host,
              http.url?.path == endpoint.path else {
            throw AppError.network("Dub timetable unavailable.")
        }
        let timetable = try EnglishDubTimetable.decode(data, as: EnglishDubTimetable.Resolved.self)
        guard timetable.source == "AnimeSchedule", timetable.year == week.yearForWeekOfYear,
              timetable.week == week.weekOfYear, timetable.entries.count <= 2000, (timetable.candidates?.count ?? 0) <= 2000,
              let window = calendar.dateInterval(of: .weekOfYear, for: date) else {
            throw AppError.network("Dub timetable response didn’t match the requested week.")
        }
        return (
            timetable.entries.filter { window.start <= $0.scheduledAt && $0.scheduledAt < window.end },
            (timetable.candidates ?? []).filter { window.start <= $0.scheduledAt && $0.scheduledAt < window.end }
        )
    }
}

/// App-side surface eligibility, not endpoint authentication. Only distribute
/// a build with the opt-in through the approved internal TestFlight group.
@MainActor
@Observable
final class EnglishDubPreviewState {
    static let shared = EnglishDubPreviewState()
    private let client: EnglishDubWeekClient
    private var lastAttempt: Date?
    private var loading = false
    private(set) var isAvailable = false
    private(set) var widgetRevision = 0
    private(set) var schedule = EnglishDubSchedule.empty {
        didSet { widgetRevision &+= 1 }
    }

    init(client: EnglishDubWeekClient = .init()) { self.client = client }

    func refresh(preferred: Bool, now: Date = .now) async {
        #if DEBUG
        if EnglishDubPreview.usesFixture {
            isAvailable = true
            // The view applies the preference; avoid two screen tasks racing to clear the fixture.
            schedule = EnglishDubPreview.fixture
            return
        }
        #endif
        guard Bundle.main.object(forInfoDictionaryKey: "iWatchEnglishDubInternalPreview") as? String == "YES",
              case let .verified(transaction)? = try? await AppTransaction.shared,
              transaction.environment == .sandbox else {
            isAvailable = false
            schedule = .empty
            return
        }
        isAvailable = true
        guard preferred, !loading,
              lastAttempt.map({ now.timeIntervalSince($0) >= 300 }) ?? true
        else { return }

        lastAttempt = now
        loading = true
        defer { loading = false }
        // Current and next ISO week cover a typical weekly delay and the Sunday boundary.
        async let current = try? client.entries(weekOf: now)
        async let next = try? client.entries(weekOf: now.addingTimeInterval(7 * 86_400))
        let (currentRows, nextRows) = await (current, next)
        guard !Task.isCancelled else {
            lastAttempt = nil
            return
        }
        schedule = EnglishDubSchedule(
            resolvedEntries: (currentRows?.entries ?? []) + (nextRows?.entries ?? []),
            candidates: (currentRows?.candidates ?? []) + (nextRows?.candidates ?? [])
        )
    }
}
