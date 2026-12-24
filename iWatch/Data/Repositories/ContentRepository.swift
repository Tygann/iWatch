import Foundation
import Observation

/// A small, local-only projection keyed by canonical TMDB identity, not a
/// poster's title or a Trakt ID. An unknown or incomplete status is unbadged.
struct PosterWatchSnapshot: Equatable, Sendable {
    let watchedMovieIDs: Set<Int>
    let completedShowIDs: Set<Int>

    static let empty = PosterWatchSnapshot(watchedMovieIDs: [], completedShowIDs: [])

    init(watchedMovieIDs: Set<Int>, completedShowIDs: Set<Int>) {
        self.watchedMovieIDs = watchedMovieIDs
        self.completedShowIDs = completedShowIDs
    }

    init(movies: [LibraryMovieItem], shows: [LibraryShowItem]) {
        watchedMovieIDs = Set(movies.filter(\.isWatched).map(\.id))
        completedShowIDs = Set(shows.filter {
            $0.lifecycle == .completed && !$0.needsProgressEnrichment
        }.map(\.id))
    }

    func label(for ref: MediaID) -> String? {
        switch ref.kind {
        case .movie: watchedMovieIDs.contains(ref.tmdbID) ? "Watched" : nil
        case .show: completedShowIDs.contains(ref.tmdbID) ? "Completed" : nil
        default: nil
        }
    }
}

/// All discovery surfaces share a single library snapshot per revision.
/// A tile that scrolls away cannot cancel another tile's in-flight read.
@MainActor
@Observable
final class PosterWatchState {
    private var snapshot: (revision: Int, value: PosterWatchSnapshot)?
    @ObservationIgnored private var request: (revision: Int, task: Task<Void, Never>)?

    func label(for ref: MediaID, revision: Int) -> String? {
        guard let snapshot, snapshot.revision == revision else { return nil }
        return snapshot.value.label(for: ref)
    }

    func refresh(revision: Int, load: @escaping @MainActor () async throws -> PosterWatchSnapshot) async {
        guard !Task.isCancelled, (snapshot?.revision ?? -1) < revision else { return }
        if let request {
            if request.revision == revision {
                await request.task.value
                return
            }
            guard request.revision < revision else { return }
            request.task.cancel()
        }
        let task = Task<Void, Never> { [weak self] in
            let value = (try? await load()) ?? .empty
            guard let self, self.request?.revision == revision, !Task.isCancelled else { return }
            self.snapshot = (revision, value)
            self.request = nil
        }
        request = (revision, task)
        await task.value
    }
}


@MainActor
final class ContentRepository {
    typealias SupplementaryLoader = @MainActor (MediaID, String) async throws -> MediaSupplementaryDetails

    private let library: LibraryRepository
    let posterWatchState = PosterWatchState()

    func refreshPosterWatchState(revision: Int) async {
        await posterWatchState.refresh(revision: revision) { [library] in
            async let movies = library.movieLibraryItems(revision: revision)
            async let shows = library.showLibrarySnapshot(revision: revision)
            return try await PosterWatchSnapshot(movies: movies, shows: shows.all)
        }
    }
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
