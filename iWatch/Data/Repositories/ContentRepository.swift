import Foundation

@MainActor
final class ContentRepository {
    typealias SupplementaryLoader = @MainActor (MediaID, String) async throws -> MediaSupplementaryDetails

    private let library: LibraryRepository
    private let loadSupplementary: SupplementaryLoader
    private static let supplementaryLifetime: TimeInterval = 600
    private static let supplementaryLimit = 24
    static let supplementaryWarmLimit = 4
    private var lastSupplementaryWarm: [Date] = []
    private var lastBackdropWarm: [Date] = []
    private var activeBackdropWarms: Set<String> = []
    private var recentSupplementary: [String: (details: MediaSupplementaryDetails, expires: Date)] = [:]
    private var supplementaryRequests: [String: Task<MediaSupplementaryDetails, Error>] = [:]

    private var collections: [Int: (collection: MovieCollection, expires: Date)] = [:]
    private var collectionRequests: [Int: Task<MovieCollection, Error>] = [:]

    func movieCollection(id: Int) async throws -> MovieCollection {
        if let cached = collections[id], cached.expires > .now { return cached.collection }
        if let pending = collectionRequests[id] { return try await pending.value }
        let request = Task {
            defer { collectionRequests.removeValue(forKey: id) }
            let collection = try await library.movieCollection(id: id)
            if collections.count >= Self.supplementaryLimit,
               let oldest = collections.min(by: { $0.value.expires < $1.value.expires })?.key {
                collections.removeValue(forKey: oldest)
            }
            collections[id] = (collection, Date().addingTimeInterval(Self.supplementaryLifetime))
            return collection
        }
        collectionRequests[id] = request
        return try await request.value
    }

    private var recommendations: [Int: (movies: [MovieCollection.Part], expires: Date)] = [:]
    private var recommendationRequests: [Int: Task<[MovieCollection.Part], Error>] = [:]

    func movieRecommendations(id: Int) async throws -> [MovieCollection.Part] {
        if let cached = recommendations[id], cached.expires > .now { return cached.movies }
        if let pending = recommendationRequests[id] { return try await pending.value }
        let request = Task {
            defer { recommendationRequests.removeValue(forKey: id) }
            let movies = try await library.movieRecommendations(id: id)
            if recommendations.count >= Self.supplementaryLimit,
               let oldest = recommendations.min(by: { $0.value.expires < $1.value.expires })?.key {
                recommendations.removeValue(forKey: oldest)
            }
            recommendations[id] = (movies, Date().addingTimeInterval(Self.supplementaryLifetime))
            return movies
        }
        recommendationRequests[id] = request
        return try await request.value
    }

    static var currentRegion: String { Locale.current.region?.identifier ?? "US" }

    private func supplementaryKey(for ref: MediaID, regionCode: String) -> String {
        "\(ref.stableKey):\(regionCode.uppercased())"
    }

    func cachedSupplementaryDetails(for ref: MediaID, regionCode: String) -> MediaSupplementaryDetails? {
        let key = supplementaryKey(for: ref, regionCode: regionCode)
        guard let entry = recentSupplementary[key], entry.expires > .now else { return nil }
        return entry.details
    }

    init(library: LibraryRepository, loadSupplementary: SupplementaryLoader? = nil) {
        self.library = library
        self.loadSupplementary = loadSupplementary ?? { ref, regionCode in
            try await library.supplementaryDetails(for: ref, regionCode: regionCode)
        }
    }

    func details(for ref: MediaID, forceRefresh: Bool = false) async throws -> MediaDetails {
        try await library.mediaDetails(for: ref, forceRefresh: forceRefresh)
    }

    func warmDetailBackdrop(for ref: MediaID, prepare: (String) async -> Void) async {
        let key = ref.stableKey
        guard !Task.isCancelled, !activeBackdropWarms.contains(key) else { return }
        let now = Date()
        lastBackdropWarm.removeAll { now.timeIntervalSince($0) >= 10 }
        guard lastBackdropWarm.count < Self.supplementaryWarmLimit else { return }
        lastBackdropWarm.append(now)
        activeBackdropWarms.insert(key)
        defer { activeBackdropWarms.remove(key) }

        // Lightweight suggestions may only have a poster. Reuse the normal detail
        // request in that case; a subsequent tap joins the repository's in-flight fetch.
        let cachedPath = try? await library.cachedBackdropPath(for: ref)
        guard !Task.isCancelled else { return }
        let path: String?
        if let cachedPath, !cachedPath.isEmpty {
            path = cachedPath
        } else {
            path = try? await details(for: ref).backdropPath
        }
        guard !Task.isCancelled, let path, !path.isEmpty else { return }
        await prepare(path)
    }

    func cachedEpisodes(for showID: MediaID, seasonNumber: Int) async throws -> [EpisodeDetails] {
        try await library.cachedEpisodes(for: showID, seasonNumber: seasonNumber)
    }

    func episodes(for showID: MediaID, seasonNumber: Int, forceRefresh: Bool = false,
                  onCached: ([EpisodeDetails]) async throws -> Void = { _ in }) async throws -> [EpisodeDetails] {
        try await library.episodes(for: showID, seasonNumber: seasonNumber,
                                   forceRefresh: forceRefresh, onCached: onCached)
    }

    func episodeDetails(
        for ref: EpisodeRef, forceRefresh: Bool = false, onCached: (EpisodeDetails) -> Void = { _ in }
    ) async throws -> EpisodeDetails {
        try await library.episodeDetails(for: ref, forceRefresh: forceRefresh, onCached: onCached)
    }

    func warmSupplementaryDetails(for ref: MediaID, regionCode: String) async {
        let key = supplementaryKey(for: ref, regionCode: regionCode)
        guard !Task.isCancelled,
              cachedSupplementaryDetails(for: ref, regionCode: regionCode) == nil,
              supplementaryRequests[key] == nil else { return }
        let now = Date()
        lastSupplementaryWarm.removeAll { now.timeIntervalSince($0) >= 10 }
        guard lastSupplementaryWarm.count < Self.supplementaryWarmLimit else { return }
        lastSupplementaryWarm.append(now)
        _ = try? await supplementaryDetails(for: ref, regionCode: regionCode)
    }

    /// The poster tap can queue the foreground request without awaiting it.
    /// An on-screen preload and the detail view join the same request.
    func startSupplementaryDetails(for ref: MediaID, regionCode: String) {
        guard cachedSupplementaryDetails(for: ref, regionCode: regionCode) == nil else { return }
        _ = supplementaryRequest(for: ref, regionCode: regionCode, priority: .userInitiated)
    }

    func supplementaryDetails(for ref: MediaID, regionCode: String) async throws -> MediaSupplementaryDetails {
        if let cached = cachedSupplementaryDetails(for: ref, regionCode: regionCode) { return cached }
        return try await supplementaryRequest(for: ref, regionCode: regionCode, priority: nil).value
    }

    private func supplementaryRequest(
        for ref: MediaID, regionCode: String, priority: TaskPriority?
    ) -> Task<MediaSupplementaryDetails, Error> {
        let key = supplementaryKey(for: ref, regionCode: regionCode)
        if let pending = supplementaryRequests[key] { return pending }

        // Keep cache insertion and cleanup on the shared task, not its first waiter.
        let request = Task(priority: priority) {
            defer { supplementaryRequests.removeValue(forKey: key) }
            let details = try await loadSupplementary(ref, regionCode)
            if recentSupplementary.count >= Self.supplementaryLimit,
               let oldest = recentSupplementary.min(by: { $0.value.expires < $1.value.expires })?.key {
                recentSupplementary.removeValue(forKey: oldest)
            }
            recentSupplementary[key] = (details, Date().addingTimeInterval(Self.supplementaryLifetime))
            return details
        }
        supplementaryRequests[key] = request
        return request
    }
}
