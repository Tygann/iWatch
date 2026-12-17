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
        // Only the synthetic iWatch UI-test show is mapped by this prototype.
        let row = EnglishDubTimetable.Entry(providerRoute: "synthetic-dub-show", firstEpisode: 2, lastEpisode: 2,
                                            scheduledAt: referenceDate.addingTimeInterval(7 * 86400))
        let map = EnglishDubEpisodeMapping(providerRoute: row.providerRoute, tmdbShowID: 202, season: 1,
                                           providerFirst: 1, providerLast: 2, seasonFirstEpisode: 1,
                                           numbering: .seasonRelative)
        return EnglishDubSchedule(entries: [row], verifiedMappings: [map])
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

    let entries: [Entry]

    static func decode(_ data: Data) throws -> EnglishDubTimetable {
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
        return try decoder.decode(Self.self, from: data)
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
    static let empty = Self(entries: [], verifiedMappings: [])

    init(entries: [EnglishDubTimetable.Entry], verifiedMappings: [EnglishDubEpisodeMapping]) {
        entriesByRoute = Dictionary(grouping: entries.filter {
            !$0.providerRoute.isEmpty && (1...10_000).contains($0.firstEpisode)
                && ($0.firstEpisode...10_000).contains($0.lastEpisode)
        }, by: \.providerRoute)
        mappingsByShow = Dictionary(grouping: verifiedMappings, by: \.tmdbShowID)
    }

    func scheduledDate(showID: Int, season: Int, episode: Int) -> Date? {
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

/// Temporary one-episode internal pilot. Identity is confirmed by TMDB's Season 2
/// record and the authenticated AnimeSchedule W51 response; no other episode is mapped.
nonisolated enum BlackCloverDubPilot {
    static let mapping = EnglishDubEpisodeMapping(
        providerRoute: "black-clover-2nd-season", tmdbShowID: 73223, season: 2,
        providerFirst: 10, providerLast: 10, seasonFirstEpisode: 10, numbering: .seasonRelative
    )
    static let startsAt = Date(timeIntervalSince1970: 1_797_206_400) // Dec 14, 2026 UTC
    static let expiresAt = startsAt.addingTimeInterval(6 * 86_400)

    static func contains(_ date: Date) -> Bool { startsAt <= date && date < expiresAt }

    static func schedule(from entries: [EnglishDubTimetable.Entry]) -> EnglishDubSchedule {
        let exact = entries.filter {
            $0.providerRoute == mapping.providerRoute && $0.firstEpisode == 10
                && $0.lastEpisode == 10 && contains($0.scheduledAt)
        }
        return .init(entries: exact, verifiedMappings: [mapping])
    }
}

/// A presentation layer: original dates, calendar entries, and watched events are never mutated.
struct EnglishDubPresentation {
    let continueWatching: [LibraryShowItem]
    let comingUp: [LibraryShowItem]
    let scheduledDates: [Int: Date]

    static func futureDubDate(for item: LibraryShowItem, schedule: EnglishDubSchedule, now: Date) -> Date? {
        guard item.disposition == .active,
              let next = item.progress.nextEpisode ?? item.progress.nextUpcomingEpisode,
              next.season > 0,
              let date = schedule.scheduledDate(showID: item.id, season: next.season, episode: next.episode),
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
            Self.futureDubDate(for: item, schedule: schedule, now: now).map { (item.id, $0) }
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

    func entries(weekOf date: Date) async throws -> [EnglishDubTimetable.Entry] {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let week = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        let endpoint = URL(string: "https://iwatch-api.tylerkeegan.com/internal/anime-schedule/v1/dub")!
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
        return try EnglishDubTimetable.decode(data).entries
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
    private(set) var schedule = EnglishDubSchedule.empty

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
        guard BlackCloverDubPilot.contains(now),
              Bundle.main.object(forInfoDictionaryKey: "iWatchEnglishDubInternalPreview") as? String == "YES",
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
        // The Worker pilot accepts only ISO 2026-W51. Never query the following week.
        let entries = (try? await client.entries(weekOf: BlackCloverDubPilot.startsAt)) ?? []
        guard !Task.isCancelled else { return }
        schedule = BlackCloverDubPilot.schedule(from: entries)
    }
}
