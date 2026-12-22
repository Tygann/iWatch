import Foundation

final class CacheService {
    let urlCache: URLCache

    init(memoryMB: Int = 32, diskMB: Int = 256) {
        self.urlCache = URLCache(memoryCapacity: memoryMB * 1024 * 1024,
                                 diskCapacity: diskMB * 1024 * 1024,
                                 diskPath: "iWatch.URLCache")
    }

    static let `default` = CacheService()

    func clear() {
        urlCache.removeAllCachedResponses()
    }
}

func clearOnDeviceCaches(cacheService: CacheService) async {
    cacheService.clear()
    MetadataFreshnessStore().clear()
    await clearImageCache()
}

// Fetch freshness belongs to this device's cache, not to replicated library edits.
@MainActor
final class MetadataFreshnessStore {
    private let defaults: UserDefaults
    private static let key = "iWatch.metadataFetchDates"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func needsRefresh(_ resource: String, after interval: TimeInterval, now: Date = .now) -> Bool {
        let dates = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
        if let attemptedAt = dates["attempt:" + resource], now.timeIntervalSince1970 - attemptedAt < 60 { return false }
        guard let fetchedAt = dates[resource] else { return true }
        return now.timeIntervalSince1970 < fetchedAt || now.timeIntervalSince1970 - fetchedAt >= interval
    }

    func markAttempt(_ resource: String) { markFetched("attempt:" + resource) }

    func markFetched(_ resource: String, now: Date = .now) {
        var dates = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
        dates[resource] = now.timeIntervalSince1970
        if dates.count > 2048 {
            dates = Dictionary(uniqueKeysWithValues: dates.sorted { $0.value > $1.value }.prefix(2048).map { ($0.key, $0.value) })
        }
        defaults.set(dates, forKey: Self.key)
    }

    func clear() { defaults.removeObject(forKey: Self.key) }
}

/// Evidence about public catalog IDs. No user library state is written here.
@MainActor
final class SavedMovieCatalogAvailability {
    private struct Evidence: Codable {
        var firstMissingAt: Date
        var lastAttemptAt: Date
        var confirmed: Bool
    }

    private static let key = "iWatch.catalog404Evidence.v1"
    private static let confirmationDelay: TimeInterval = 15 * 60
    private static let pendingLifetime: TimeInterval = 7 * 86400
    private static let batchDelay: TimeInterval = 30 * 60
    private static let confirmedRetryDelay: TimeInterval = 86400
    private static let limit = 256
    private let defaults: UserDefaults?
    private var movies: [Int: Evidence]
    private var lastBatch: Date?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let data = defaults?.data(forKey: Self.key)
        movies = data.flatMap { try? JSONDecoder().decode([Int: Evidence].self, from: $0) } ?? [:]
    }

    /// Match the canonical TMDB metadata relay contract, not an HTML/proxy
    /// error, API throttling, a similar title, or a failed image request.
    static func isCanonicalMissing(_ error: Error, for id: MediaID) -> Bool {
        struct RelayError: Decodable { let error: String }
        guard id.kind == .movie, (1...9_999_999_999).contains(id.tmdbID),
              let appError = error as? AppError,
              case let .httpStatus(code, message) = appError, code == 404,
              let message, message.utf8.count < 128,
              let body = try? JSONDecoder().decode(RelayError.self, from: Data(message.utf8))
        else { return false }
        return body.error == "not_found"
    }

    func isUnavailable(_ id: Int) -> Bool { movies[id]?.confirmed == true }

    func hasRecentMissingEvidence(_ id: Int, now: Date = .now) -> Bool {
        guard let evidence = movies[id] else { return false }
        return evidence.confirmed || (0...Self.pendingLifetime).contains(now.timeIntervalSince(evidence.firstMissingAt))
    }

    /// Called once for a real underlying request, after repository coalescing.
    /// Returns true only when presentation should change.
    @discardableResult
    func observeMissing(_ id: Int, at now: Date = .now) -> Bool {
        if var evidence = movies[id] {
            evidence.lastAttemptAt = now
            if evidence.confirmed {
                movies[id] = evidence
                save(at: now)
                return false
            }
            let elapsed = now.timeIntervalSince(evidence.firstMissingAt)
            if (Self.confirmationDelay...Self.pendingLifetime).contains(elapsed) {
                evidence.confirmed = true
                movies[id] = evidence
                save(at: now)
                return true
            }
            if elapsed >= 0 && elapsed < Self.confirmationDelay {
                movies[id] = evidence
                save(at: now)
                return false
            }
        }
        movies[id] = Evidence(firstMissingAt: now, lastAttemptAt: now, confirmed: false)
        save(at: now)
        return false
    }

    @discardableResult
    func observeSuccess(_ id: Int, at now: Date = .now) -> Bool {
        guard let evidence = movies.removeValue(forKey: id) else { return false }
        save(at: now)
        return evidence.confirmed
    }

    /// Rechecks only still-saved IDs with previous evidence, at most three
    /// per foreground batch. Reservations also throttle transient failures.
    func reserveRechecks(savedIDs: Set<Int>, at now: Date = .now) -> [Int] {
        if let lastBatch, (0..<Self.batchDelay).contains(now.timeIntervalSince(lastBatch)) { return [] }
        let candidates = movies.filter { id, evidence in
            guard savedIDs.contains(id), hasRecentMissingEvidence(id, now: now) else { return false }
            let age = now.timeIntervalSince(evidence.lastAttemptAt)
            return age >= (evidence.confirmed ? Self.confirmedRetryDelay : Self.batchDelay)
        }.sorted { $0.value.lastAttemptAt < $1.value.lastAttemptAt }
        let batch = candidates.prefix(3).map(\.key)
        guard !batch.isEmpty else { return [] }
        lastBatch = now
        for id in batch { movies[id]?.lastAttemptAt = now }
        save(at: now)
        return batch
    }

    private func save(at now: Date) {
        movies = movies.filter { $0.value.confirmed || (0...Self.pendingLifetime).contains(now.timeIntervalSince($0.value.firstMissingAt)) }
        if movies.count > Self.limit {
            let retained = movies.sorted {
                if $0.value.confirmed != $1.value.confirmed { return $0.value.confirmed }
                return $0.value.lastAttemptAt > $1.value.lastAttemptAt
            }.prefix(Self.limit)
            movies = Dictionary(uniqueKeysWithValues: retained.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(movies) { defaults?.set(data, forKey: Self.key) }
    }
}
