#if DEBUG
import UIKit
#endif
import Foundation
import Observation
import SwiftData
import UserNotifications

// MARK: - Dependency Container

@MainActor
@Observable
final class AppContainer {
    let config: AppConfig
    let apiClient: APIClient
    let cacheService: CacheService
    let imageService: ImageService
    let persistence: Persistence
    let tmdb: TMDbService
    let trakt: TraktService
    let deviceIdentityStore: DeviceIdentityStore
    let libraryRepository: LibraryRepository
    let contentRepository: ContentRepository
    let peopleRepository: PeopleRepository
    let releaseNotificationCoordinator: ReleaseNotificationCoordinator
    let syncEngine: SyncEngine
    let session: AppSession
    let account: AccountSession
    let router: AppRouter
    private var hasLoadedTMDbSandboxCatalog = false

    init(config: AppConfig,
         apiClient: APIClient,
         cacheService: CacheService,
         imageService: ImageService,
         persistence: Persistence,
         tmdb: TMDbService,
         trakt: TraktService,
         deviceIdentityStore: DeviceIdentityStore,
         libraryRepository: LibraryRepository,
         contentRepository: ContentRepository,
         peopleRepository: PeopleRepository,
         syncEngine: SyncEngine,
         session: AppSession,
         router: AppRouter,
         notificationCoordinator: ReleaseNotificationCoordinator? = nil,
         account: AccountSession? = nil) {
        self.config = config
        self.apiClient = apiClient
        self.cacheService = cacheService
        self.imageService = imageService
        self.persistence = persistence
        self.tmdb = tmdb
        self.trakt = trakt
        self.deviceIdentityStore = deviceIdentityStore
        self.libraryRepository = libraryRepository
        self.contentRepository = contentRepository
        self.peopleRepository = peopleRepository
        self.releaseNotificationCoordinator = notificationCoordinator ?? ReleaseNotificationCoordinator(repository: libraryRepository)
        self.syncEngine = syncEngine
        self.session = session
        self.account = account ?? AccountSession()
        self.router = router
    }

    private var isMaintainingMetadataCache = false

    func maintainMetadataCache() async {
        guard !isMaintainingMetadataCache else { return }
        isMaintainingMetadataCache = true
        defer { isMaintainingMetadataCache = false }
        do {
            if try await libraryRepository.expireProviderMetadata() {
                session.markLibraryUpdated()
            }
        } catch {
            session.cacheMaintenanceMessage = "Unable to remove expired catalog data. Please try again."
        }
    }

    // MARK: Construction

    static func bootstrap() async throws -> AppContainer {
        if isRunningTests {
            return testHost()
        }

        if isRunningPreviews {
            return preview()
        }

        if ProcessInfo.processInfo.arguments.contains("UITEST_MODE") {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("UITEST_STORE_OPEN_FAILURE") {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            #endif
            return uiTest()
        }

        let persistence = try await Task.detached(priority: .userInitiated) {
            try Persistence()
        }.value
        return live(persistence: persistence)
    }

    private static func live(persistence: Persistence) -> AppContainer {
        let config = AppConfig.load()
        let cacheService = CacheService.default
        let apiClient = APIClient.makeDefault(cacheService: cacheService)

        let imageService = ImageService()
        let tmdb = TMDbService(apiClient: apiClient)
        let trakt = TraktService(
            apiClient: apiClient,
            clientId: config.traktClientId,
            clientSecret: config.traktClientSecret,
            authStore: KeychainTraktAuthStore()
        )
        let deviceIdentityStore = KeychainDeviceIdentityStore()
        let resetGate = AppDataResetGate()
        let libraryRepository = LibraryRepository(
            persistence: persistence,
            tmdb: tmdb,
            airtimeProvider: trakt,
            resetGate: resetGate,
            deviceIdentityStore: deviceIdentityStore,
            previewStore: .live()
        )
        let contentRepository = ContentRepository(library: libraryRepository)
        let peopleRepository = PeopleRepository(tmdb: tmdb)
        let syncEngine = SyncEngine(persistence: persistence, trakt: trakt, deviceIdentityStore: deviceIdentityStore, resetGate: resetGate)
        let cloudExportMonitor = CloudKitExportMonitor(containerIdentifier: "iCloud.com.tyler.iWatch")
        let session = AppSession(
            trakt: trakt,
            syncEngine: syncEngine,
            traktRedirectURI: config.traktRedirectURI,
            cacheService: cacheService,
            cloudExportMonitor: cloudExportMonitor,
            cloudActivityDefaults: .standard,
            invalidateLibrarySnapshots: { libraryRepository.invalidateSnapshots() }
        )
        libraryRepository.onMetadataChanged = { [weak session] in session?.scheduleLibraryInvalidation() }
        let router = AppRouter()

        return AppContainer(
            config: config,
            apiClient: apiClient,
            cacheService: cacheService,
            imageService: imageService,
            persistence: persistence,
            tmdb: tmdb,
            trakt: trakt,
            deviceIdentityStore: deviceIdentityStore,
            libraryRepository: libraryRepository,
            contentRepository: contentRepository,
            peopleRepository: peopleRepository,
            syncEngine: syncEngine,
            session: session,
            router: router,
            account: AccountSession(backend: config.accountBackend.map(AccountBackend.init))
        )
    }

    // MARK: Test and Preview Environments

    static func testHost() -> AppContainer {
        let config = AppConfig.load()
        let cacheService = CacheService.default
        let apiClient = APIClient.makeDefault(cacheService: cacheService)

        let imageService = ImageService()
        let persistence = try! Persistence(
            inMemory: true,
            cloudKitDatabase: ModelConfiguration.CloudKitDatabase.none
        )
        let tmdb = TMDbService(apiClient: apiClient)
        let trakt = TraktService(
            apiClient: apiClient,
            clientId: config.traktClientId,
            clientSecret: config.traktClientSecret,
            authStore: InMemoryTraktAuthStore()
        )
        let deviceIdentityStore = PreviewDeviceIdentityStore()
        let resetGate = AppDataResetGate()
        let libraryRepository = LibraryRepository(
            persistence: persistence,
            tmdb: tmdb,
            airtimeProvider: trakt,
            resetGate: resetGate,
            deviceIdentityStore: deviceIdentityStore
        )
        let contentRepository = ContentRepository(library: libraryRepository)
        let peopleRepository = PeopleRepository(tmdb: tmdb)
        let syncEngine = SyncEngine(persistence: persistence, trakt: trakt, deviceIdentityStore: deviceIdentityStore, resetGate: resetGate)
        let cloudExportMonitor = ImmediateCloudExportMonitor()
        let session = AppSession(
            trakt: trakt,
            syncEngine: syncEngine,
            traktRedirectURI: config.traktRedirectURI,
            cacheService: cacheService,
            cloudExportMonitor: cloudExportMonitor,
            invalidateLibrarySnapshots: { libraryRepository.invalidateSnapshots() }
        )
        let router = AppRouter(defaultTab: 0)

        return AppContainer(
            config: config,
            apiClient: apiClient,
            cacheService: cacheService,
            imageService: imageService,
            persistence: persistence,
            tmdb: tmdb,
            trakt: trakt,
            deviceIdentityStore: deviceIdentityStore,
            libraryRepository: libraryRepository,
            contentRepository: contentRepository,
            peopleRepository: peopleRepository,
            syncEngine: syncEngine,
            session: session,
            router: router
        )
    }

    static func uiTest() -> AppContainer {
        let cacheService = CacheService.default
        #if DEBUG
        let isMarketing = MarketingCapture.enabled
        let config = isMarketing
            ? AppConfig(traktClientId: "", traktClientSecret: "", traktRedirectURI: "")
            : AppConfig.load()
        let apiClient = isMarketing
            ? APIClient(session: MarketingCapture.offlineSession())
            : APIClient.makeDefault(cacheService: cacheService)
        #else
        let config = AppConfig.load()
        let apiClient = APIClient.makeDefault(cacheService: cacheService)
        #endif

        let imageService = ImageService()
        let persistence = try! Persistence(
            inMemory: true,
            cloudKitDatabase: ModelConfiguration.CloudKitDatabase.none
        )
        let tmdb = TMDbService(apiClient: apiClient)
        let trakt = TraktService(
            apiClient: apiClient,
            clientId: config.traktClientId,
            clientSecret: config.traktClientSecret,
            authStore: InMemoryTraktAuthStore()
        )
        let deviceIdentityStore = PreviewDeviceIdentityStore()
        let resetGate = AppDataResetGate()
        let previewStore: LibraryPreviewStore? = ProcessInfo.processInfo.arguments.contains("UITEST_LIBRARY_PREVIEW")
            ? LibraryPreviewStore(directory: URL.cachesDirectory.appendingPathComponent("UITestLibraryPreviews")) : nil
        if ProcessInfo.processInfo.arguments.contains("UITEST_CLEAR_LIBRARY_PREVIEW") { previewStore?.clear() }
        let metadataFreshness = MetadataFreshnessStore()
        let isQuickWatch = ProcessInfo.processInfo.arguments.contains("UITEST_QUICK_WATCH")
        let usesSeededEpisodeDetails = ProcessInfo.processInfo.arguments.contains("UITEST_SEEDED_EPISODE_DETAILS")
        if isQuickWatch || usesSeededEpisodeDetails {
            metadataFreshness.markFetched(MediaID(kind: .show, id: 202).stableKey)
            metadataFreshness.markFetched("season:202:1")
            for episode in 1...(isQuickWatch ? quickWatchFixtureEpisodeCount : 2) {
                metadataFreshness.markFetched("episode:202:1:\(episode)")
            }
        }
        let libraryRepository = LibraryRepository(persistence: persistence, tmdb: tmdb, resetGate: resetGate,
            deviceIdentityStore: deviceIdentityStore, metadataFreshness: metadataFreshness, previewStore: previewStore)
        let contentRepository = ContentRepository(library: libraryRepository)
        let peopleRepository = PeopleRepository(tmdb: tmdb)
        let syncEngine = SyncEngine(persistence: persistence, trakt: trakt, deviceIdentityStore: deviceIdentityStore, resetGate: resetGate)
        let cloudExportMonitor = ImmediateCloudExportMonitor()
        let session = AppSession(
            trakt: trakt,
            syncEngine: syncEngine,
            traktRedirectURI: config.traktRedirectURI,
            cacheService: cacheService,
            cloudExportMonitor: cloudExportMonitor,
            invalidateLibrarySnapshots: { libraryRepository.invalidateSnapshots() }
        )
        let router = AppRouter(defaultTab: ProcessInfo.processInfo.arguments.contains("UITEST_START_ON_SHOWS") ? 1 : 0)

        let account: AccountSession
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("UITEST_ACCOUNT_PROFILE") || arguments.contains("UITEST_FRIENDS") {
            account = AccountSession(previewDisplayName: "Sample Viewer")
        } else if arguments.contains("UITEST_ACCOUNT_SIGN_IN"),
                  let config = AccountBackend.Configuration(
                    url: "https://iwatch-account-ui-test.invalid", publishableKey: "sb_publishable_fixture"
                  ) {
            account = AccountSession(backend: AccountBackend(configuration: config))
        } else {
            account = AccountSession()
        }
        #else
        account = AccountSession()
        #endif

        #if DEBUG
        if isMarketing {
            MarketingCapture.seed(persistence)
            for id in 81_001...81_006 {
                let ref = MediaID(kind: .movie, id: id)
                metadataFreshness.markFetched(ref.stableKey)
                metadataFreshness.markFetched("regional-release-v1:" + ref.stableKey)
            }
            for id in 81_100...81_101 {
                metadataFreshness.markFetched(MediaID(kind: .show, id: id).stableKey)
                metadataFreshness.markFetched("season:\(id):1")
            }
        } else {
            seedPreviewCatalog(into: persistence)
        }
        #else
        seedPreviewCatalog(into: persistence)
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_SHOW_COLLECTION") {
            let context = persistence.makeContext()
            let now = Date()
            for index in 1...90 {
                let id = 10_000 + index
                let record = MediaRecord(kind: .show, tmdbID: id, title: "Collection Show \(index)",
                    overview: "Offline fixture", posterPath: "/fixture.jpg")
                record.seasonsData = Data("[]".utf8)
                context.insert(record)
                context.insert(WatchlistRecord(mediaID: MediaID(kind: .show, id: id), isInWatchlist: true,
                    localUpdatedAt: now.addingTimeInterval(Double(-index))))
            }
            try! context.save()
        }
        #endif


        return AppContainer(
            config: config,
            apiClient: apiClient,
            cacheService: cacheService,
            imageService: imageService,
            persistence: persistence,
            tmdb: tmdb,
            trakt: trakt,
            deviceIdentityStore: deviceIdentityStore,
            libraryRepository: libraryRepository,
            contentRepository: contentRepository,
            peopleRepository: peopleRepository,
            syncEngine: syncEngine,
            session: session,
            router: router,
            account: account
        )
    }

    static func preview(seedCatalog: Bool = true, notificationStatus: UNAuthorizationStatus? = nil) -> AppContainer {
        let config = AppConfig.load()
        let cacheService = CacheService.default
        let apiClient = APIClient.makeDefault(cacheService: cacheService)

        let imageService = ImageService()
        let persistence = try! Persistence(
            inMemory: true,
            cloudKitDatabase: ModelConfiguration.CloudKitDatabase.none
        )
        let tmdb = TMDbService(apiClient: apiClient)
        let trakt = TraktService(
            apiClient: apiClient,
            clientId: config.traktClientId,
            clientSecret: config.traktClientSecret,
            authStore: InMemoryTraktAuthStore()
        )
        let deviceIdentityStore = PreviewDeviceIdentityStore()
        let resetGate = AppDataResetGate()
        let libraryRepository = LibraryRepository(persistence: persistence, tmdb: tmdb, resetGate: resetGate, deviceIdentityStore: deviceIdentityStore)
        let contentRepository = ContentRepository(library: libraryRepository)
        let peopleRepository = PeopleRepository(tmdb: tmdb)
        let syncEngine = SyncEngine(persistence: persistence, trakt: trakt, deviceIdentityStore: deviceIdentityStore, resetGate: resetGate)
        let cloudExportMonitor = ImmediateCloudExportMonitor()
        let session = AppSession(
            trakt: trakt,
            syncEngine: syncEngine,
            traktRedirectURI: config.traktRedirectURI,
            cacheService: cacheService,
            cloudExportMonitor: cloudExportMonitor,
            invalidateLibrarySnapshots: { libraryRepository.invalidateSnapshots() }
        )
        let router = AppRouter(defaultTab: 0)

        let container = AppContainer(
            config: config,
            apiClient: apiClient,
            cacheService: cacheService,
            imageService: imageService,
            persistence: persistence,
            tmdb: tmdb,
            trakt: trakt,
            deviceIdentityStore: deviceIdentityStore,
            libraryRepository: libraryRepository,
            contentRepository: contentRepository,
            peopleRepository: peopleRepository,
            syncEngine: syncEngine,
            session: session,
            router: router,
            notificationCoordinator: notificationStatus.map { status in
                ReleaseNotificationCoordinator(repository: libraryRepository,
                    readAuthorization: { status }, requestAuthorization: { false })
            }
        )
        if seedCatalog {
            seedPreviewCatalog(into: persistence)
        }
        return container
    }

    /// A Canvas-only, in-memory library backed by live TMDb discovery results.
    /// It intentionally has no Trakt credentials, CloudKit database, or durable store.
    static func tmdbSandboxPreview() -> AppContainer {
        preview(seedCatalog: false)
    }

    /// Loads a small, current TMDb catalog into the sandbox's ephemeral library.
    /// Safe to call from Canvas more than once.
    func loadTMDbSandboxCatalog() async -> String? {
        guard !hasLoadedTMDbSandboxCatalog else { return nil }
        hasLoadedTMDbSandboxCatalog = true

        do {
            async let movies = libraryRepository.trending(kind: .movie)
            async let shows = libraryRepository.trending(kind: .show)
            let items = try await (movies, shows)

            let sandboxShows = Array(items.1.prefix(6))
            let now = Date()
            // Keep the title lengths useful for Canvas comparisons across trending refreshes.
            let historySamples: [(showID: Int, nextEpisode: Int)] = [
                (84773, 2),  // The Lord of the Rings: The Rings of Power
                (136315, 2), // The Bear
                (73107, 4)   // Barry
            ]
            var watchHistory: [(episode: EpisodeDetails, watchedAt: Date)] = []
            for (index, sample) in historySamples.enumerated() {
                try Task.checkCancellation()
                let showID = MediaID(kind: .show, id: sample.showID)
                guard let episodes = try? await libraryRepository.episodes(for: showID, seasonNumber: 1) else {
                    continue
                }
                let released = episodes.filter {
                    EpisodeAvailability.isReleased(airDate: $0.airDate, airedAt: $0.airedAt, relativeTo: now)
                }
                let watched = released.filter { $0.episodeNumber < sample.nextEpisode }
                guard !watched.isEmpty,
                      released.contains(where: { $0.episodeNumber == sample.nextEpisode }),
                      (try? await libraryRepository.mediaDetails(for: showID)) != nil else { continue }

                let watchedAt = now.addingTimeInterval(-Double(index) * 3600)
                watchHistory += watched.map { (episode: $0, watchedAt: watchedAt) }
            }

            try Task.checkCancellation()
            let context = persistence.makeContext()
            for (episode, watchedAt) in watchHistory {
                context.insert(WatchedEventRecord(
                    kind: .episode,
                    tmdbID: episode.id,
                    showTMDbID: episode.showId,
                    seasonNumber: episode.seasonNumber,
                    episodeNumber: episode.episodeNumber,
                    watchedAt: watchedAt
                ))
            }
            for item in Array(items.0.prefix(6)) + sandboxShows {
                let record = WatchlistRecord(
                    mediaID: item.mediaID,
                    isInWatchlist: true,
                    listedAt: now,
                    localUpdatedAt: now,
                    dirty: false
                )
                context.insert(record)
            }
            try context.save()
            session.markLibraryUpdated()
            return nil
        } catch {
            hasLoadedTMDbSandboxCatalog = false
            return error.localizedDescription
        }
    }
}

// MARK: - Preview Support

private actor PreviewDeviceIdentityStore: DeviceIdentityStore {
    func currentDeviceID() async -> String { "preview-device" }
}

private extension AppContainer {
    static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    static var isRunningPreviews: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }
}

@MainActor
private var quickWatchFixtureEpisodeCount: Int {
    ProcessInfo.processInfo.arguments.contains("UITEST_EPISODE_REVEAL") ? 18 : 3
}

private func seedPreviewCatalog(into persistence: Persistence) {
    let context = persistence.makeContext()

    let movie = MediaRecord(
        kind: .movie,
        tmdbID: 101,
        traktID: 1001,
        title: "UI Test Movie",
        overview: "A deterministic local movie used for UI smoke testing.",
        tagline: "Offline-first foundations",
        posterPath: "/ui-test-movie.jpg",
        backdropPath: "/ui-test-backdrop.jpg",
        rating: 8.4,
        ratingCount: 1240,
        genres: ["Drama", "Sci-Fi"],
        releaseDate: Calendar.current.date(from: DateComponents(year: 2024, month: 3, day: 1)),
        runtimeMinutes: 118,
        statusRaw: MovieCatalogReleaseEvidence(hasVerifiedDay: true, providerStatus: "Released").stored
    )
    let watchedMovie = MediaRecord(
        kind: .movie,
        tmdbID: 102,
        traktID: 1002,
        title: "UI Test Watched Movie",
        posterPath: "/ui-test-watched-movie.jpg",
        releaseDate: Calendar.current.date(from: DateComponents(year: 2022, month: 8, day: 12)),
        runtimeMinutes: 104
    )
    let isQuickWatchFixture = ProcessInfo.processInfo.arguments.contains("UITEST_QUICK_WATCH")
    var showSeasons = [
        StoredShowSeason(id: 201, traktID: 2001, seasonNumber: 1, name: "Season 1",
                         episodeCount: isQuickWatchFixture ? quickWatchFixtureEpisodeCount : 2, posterPath: "/ui-test-show-season-1.jpg")
    ]
    let isStickyPickerFixture = ProcessInfo.processInfo.arguments.contains("UITEST_STICKY_PICKER")
    if isStickyPickerFixture {
        showSeasons.append(.init(id: 219, traktID: 2019, seasonNumber: 2, name: "Season 2",
                                 episodeCount: 1, posterPath: nil))
    }
    let seasonsData = try? JSONEncoder().encode(showSeasons)
    let show = MediaRecord(
        kind: .show,
        tmdbID: 202,
        traktID: 2002,
        title: isStickyPickerFixture ? "The Enchanted Chronicles of an Unexpected Expedition" : "UI Test Show",
        overview: "A deterministic local show used for UI smoke testing.",
        tagline: "Watch progress without the network",
        posterPath: "/ui-test-show.jpg",
        backdropPath: "/ui-test-show-backdrop.jpg",
        rating: 7.8,
        ratingCount: 860,
        genres: ["Mystery", "Drama"],
        releaseDate: Calendar.current.date(from: DateComponents(year: 2023, month: 10, day: 1)),
        totalEpisodes: 2,
        nextAirDate: Calendar.current.date(byAdding: .day, value: 2, to: .now),
        statusRaw: "Returning Series",
        seasonsData: seasonsData
    )

    var episodes = [
        EpisodeRecord(
            showTMDbID: 202,
            showTraktID: 2002,
            tmdbID: 301,
            traktID: 3001,
            seasonNumber: 1,
            episodeNumber: 1,
            name: "Pilot",
            airDate: Calendar.current.date(byAdding: .day, value: -7, to: .now),
            stillPath: "/ui-test-episode-1.jpg",
            overview: "The first episode for UI testing."
        ),
        EpisodeRecord(
            showTMDbID: 202,
            showTraktID: 2002,
            tmdbID: 302,
            traktID: 3002,
            seasonNumber: 1,
            episodeNumber: 2,
            name: "Second Look",
            airDate: Calendar.current.date(byAdding: .day, value: -1, to: .now),
            stillPath: "/ui-test-episode-2.jpg",
            overview: "The second episode for UI testing."
        )
    ]

    if isQuickWatchFixture {
        episodes.append(EpisodeRecord(showTMDbID: 202, showTraktID: 2002,
            tmdbID: 303, traktID: 3003, seasonNumber: 1, episodeNumber: 3,
            name: "Third Time", airDate: Date().addingTimeInterval(-3600),
            stillPath: "/ui-test-episode-3.jpg", overview: "The next episode for quick watch testing."))
        let count = quickWatchFixtureEpisodeCount
        if count > 3 {
            for number in 4...count {
                episodes.append(EpisodeRecord(
                    showTMDbID: 202, showTraktID: 2002, tmdbID: 300 + number, traktID: 3000 + number,
                    seasonNumber: 1, episodeNumber: number, name: "Fixture Episode \(number)",
                    airDate: Date().addingTimeInterval(-1800),
                    stillPath: "/ui-test-episode-\(number).jpg", overview: "A seeded episode for picker scrolling."
                ))
            }
        }
        show.totalEpisodes = count
    }
    if isStickyPickerFixture {
        episodes.append(EpisodeRecord(
            showTMDbID: 202, showTraktID: 2002, tmdbID: 380, traktID: 3080,
            seasonNumber: 2, episodeNumber: 1, name: "A New Season",
            airDate: Date().addingTimeInterval(-1200), stillPath: nil,
            overview: "A shorter season for the pinned picker."
        ))
        show.totalEpisodes = (show.totalEpisodes ?? 0) + 1
    }
    if ProcessInfo.processInfo.arguments.contains("UITEST_QUICK_WATCH")
        || ProcessInfo.processInfo.arguments.contains("UITEST_SEEDED_EPISODE_DETAILS") {
        let fixtureCast: [EpisodeDetails.Extras.Credit] = ProcessInfo.processInfo.arguments.contains("UITEST_EPISODE_PANE_CREDITS")
            ? (1...10).map {
                .init(id: -$0, name: "Episode Cast \($0)", role: "Guest", job: nil, profilePath: nil, order: $0)
            }
            : []
        for episode in episodes {
            let extras = EpisodeDetails.Extras(seasonNumber: episode.seasonNumber, runtime: 45,
                voteAverage: nil, voteCount: nil, productionCode: nil,
                cast: fixtureCast, directors: [], writers: [], guestStars: [], crew: [],
                images: [], videos: [], externalIDs: .init(imdb: "tt-ui-test", tvdb: nil,
                    facebook: nil, instagram: nil, twitter: nil))
            episode.extrasData = try? JSONEncoder().encode(extras)
        }
    }

    #if DEBUG
    if (ProcessInfo.processInfo.arguments.contains("UITEST_EPISODE_PANE_CREDITS")
        || ProcessInfo.processInfo.arguments.contains("UITEST_EPISODE_REVEAL")),
       let posterURL = ImageURLBuilder.make("/ui-test-show.jpg", size: .posterTile) {
        // Exercise the actual poster-to-background path without relying on the network.
        let size = CGSize(width: 110, height: 165)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(red: 0.94, green: 0.46, blue: 0.15, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.49, green: 0.17, blue: 0.23, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 85, width: 110, height: 80))
        }
        for scale in [1.0, 2.0, 3.0] as [CGFloat] {
            let pixels = ArtworkLoader.pixelSize(for: size, displayScale: scale)
            ArtworkMemoryCache.shared.insert(image, forKey: ArtworkLoader.cacheKey(url: posterURL, pixelSize: pixels))
        }
    }
    if ProcessInfo.processInfo.arguments.contains("UITEST_EPISODE_PANE_CREDITS"),
       let url = ImageURLBuilder.make("/ui-test-episode-2.jpg", size: .backdrop) {
        let size = EpisodeView.wideBannerDecodeSize
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(red: 0.09, green: 0.24, blue: 0.41, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.38, green: 0.56, blue: 0.72, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.59))
        }
        for scale in [1.0, 2.0, 3.0] as [CGFloat] {
            let pixels = ArtworkLoader.pixelSize(for: size, displayScale: scale)
            ArtworkMemoryCache.shared.insert(image, forKey: ArtworkLoader.cacheKey(url: url, pixelSize: pixels))
        }
    }
    #endif

    let watchlist = [
        WatchlistRecord(mediaID: MediaID(kind: .movie, id: 101, traktID: 1001), isInWatchlist: true),
        WatchlistRecord(mediaID: MediaID(kind: .show, id: 202, traktID: 2002), isInWatchlist: true)
    ]

    let watchEvent = WatchedEventRecord(
        kind: .episode,
        tmdbID: 301,
        traktID: 3001,
        showTMDbID: 202,
        showTraktID: 2002,
        seasonNumber: 1,
        episodeNumber: 1,
        watchedAt: Calendar.current.date(byAdding: .day, value: -2, to: .now) ?? .now
    )
    let movieWatchEvent = WatchedEventRecord(
        kind: .movie,
        tmdbID: 102,
        traktID: 1002,
        watchedAt: Calendar.current.date(byAdding: .day, value: -3, to: .now) ?? .now
    )

    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("UITEST_MOVIE_RELEASE_GROUPS") {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let fixtures: [(Int, String, Int?, String?)] = [
            (9101, "Later Catalog Release", 18, "Planned"),
            (9102, "Soon Catalog Release", 3, "Post Production"),
            (9103, "Planned With No Date", nil, "In Production"),
            (9104, "Unclassified Catalog Movie", nil, nil)
        ]
        for (id, title, days, status) in fixtures {
            let date = days.flatMap { calendar.date(byAdding: .day, value: $0, to: today) }
            // Exercise a pre-151 catalog record through the real Movies snapshot.
            // On a run around Jan 1 keep the countdown fixture explicitly tagged;
            // the dedicated persistence test covers the legacy case on fixed dates.
            let locallyRecoverable = MovieCatalogReleaseEvidence.hasUsableDay(date: date, stored: nil, importCalendar: calendar)
            let useLegacy = id == 9102 && locallyRecoverable
            let filmFallback = calendar.date(byAdding: .day, value: 1, to: today)
            let dateFormatter = DateFormatters.tmdbYMD
            // The Movies entry point must order the public regional date, not
            // the earlier global date, without opening this film first.
            let regionalCalendar: MovieCatalogCalendar? = id == 9101 ? MovieCatalogCalendar(
                catalogDay: filmFallback.map { dateFormatter.string(from: $0) },
                publicDaysByRegion: date.map {
                    [MovieCatalogCalendar.currentRegion: dateFormatter.string(from: $0)]
                } ?? [:]) : nil
            let storedFallback = id == 9101 ? filmFallback : date
            context.insert(MediaRecord(kind: .movie, tmdbID: id, title: title, releaseDate: storedFallback,
                                       statusRaw: useLegacy ? nil : MovieCatalogReleaseEvidence(
                                        hasVerifiedDay: storedFallback != nil, providerStatus: status,
                                        releaseCalendar: regionalCalendar).stored))
            context.insert(WatchlistRecord(mediaID: MediaID(kind: .movie, id: id), isInWatchlist: true))
        }
    }
    if ProcessInfo.processInfo.arguments.contains("UITEST_UNAVAILABLE_SAVED_MOVIES") {
        let calendarFixturePastDate = Calendar.current.date(byAdding: .year, value: -2, to: .now)
        for (id, name) in [(410031, "Recoverable Catalog Fixture"), (410032, "Single Miss Catalog Fixture")] {
            let ref = MediaID(kind: .movie, id: id)
            context.insert(MediaRecord(kind: .movie, tmdbID: id, title: name,
                                       releaseDate: calendarFixturePastDate,
                                       statusRaw: MovieCatalogReleaseEvidence(hasVerifiedDay: true, providerStatus: "Released").stored))
            context.insert(WatchlistRecord(mediaID: ref, isInWatchlist: true))
        }
    }
    #endif

    context.insert(movie)
    context.insert(watchedMovie)
    context.insert(show)
    episodes.forEach(context.insert(_:))
    watchlist.forEach(context.insert(_:))
    context.insert(watchEvent)
    if isQuickWatchFixture && quickWatchFixtureEpisodeCount > 3 {
        for number in 2...12 {
            context.insert(WatchedEventRecord(
                kind: .episode, tmdbID: 300 + number, traktID: 3000 + number,
                showTMDbID: 202, showTraktID: 2002, seasonNumber: 1, episodeNumber: number,
                watchedAt: Date().addingTimeInterval(Double(number - 13) * 60)
            ))
        }
    }
    context.insert(movieWatchEvent)
    try? context.save()
}
