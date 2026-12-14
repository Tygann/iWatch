import Foundation

@MainActor
final class ContentRepository {
    private let library: LibraryRepository
    private static let supplementaryLifetime: TimeInterval = 600
    private static let supplementaryLimit = 24
    private var lastSupplementaryWarm: [Date] = []
    private var recentSupplementary: [String: (details: MediaSupplementaryDetails, expires: Date)] = [:]

    static var currentRegion: String { Locale.current.region?.identifier ?? "US" }

    private func supplementaryKey(for ref: MediaID, regionCode: String) -> String {
        "\(ref.stableKey):\(regionCode.uppercased())"
    }

    func cachedSupplementaryDetails(for ref: MediaID, regionCode: String) -> MediaSupplementaryDetails? {
        let key = supplementaryKey(for: ref, regionCode: regionCode)
        guard let entry = recentSupplementary[key], entry.expires > .now else { return nil }
        return entry.details
    }

    init(library: LibraryRepository) {
        self.library = library
    }

    func details(for ref: MediaID, forceRefresh: Bool = false) async throws -> MediaDetails {
        try await library.mediaDetails(for: ref, forceRefresh: forceRefresh)
    }

    func cachedBackdropPath(for ref: MediaID) async throws -> String? {
        try await library.cachedBackdropPath(for: ref)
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
        guard cachedSupplementaryDetails(for: ref, regionCode: regionCode) == nil else { return }
        let now = Date()
        lastSupplementaryWarm.removeAll { now.timeIntervalSince($0) >= 10 }
        guard lastSupplementaryWarm.count < 3 else { return }
        lastSupplementaryWarm.append(now)
        _ = try? await supplementaryDetails(for: ref, regionCode: regionCode)
    }

    func supplementaryDetails(for ref: MediaID, regionCode: String) async throws -> MediaSupplementaryDetails {
        if let cached = cachedSupplementaryDetails(for: ref, regionCode: regionCode) { return cached }
        let details = try await library.supplementaryDetails(for: ref, regionCode: regionCode)
        let key = supplementaryKey(for: ref, regionCode: regionCode)
        if recentSupplementary.count >= Self.supplementaryLimit,
           let oldest = recentSupplementary.min(by: { $0.value.expires < $1.value.expires })?.key {
            recentSupplementary.removeValue(forKey: oldest)
        }
        recentSupplementary[key] = (details, Date().addingTimeInterval(Self.supplementaryLifetime))
        return details
    }
}
