import Observation
import SwiftUI
import SwiftData
import UIKit

// MARK: - Media Detail State

@MainActor
@Observable
final class MediaDetailScreenModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded(MediaDetails)
        case failed(String)
    }

    let ref: MediaID
    let movieCatalogSelection: MovieCatalogSelection?
    private(set) var movieCatalogOutcome: MovieCatalogLookupOutcome?

    var movieCatalogReport: String? {
        guard let outcome = movieCatalogOutcome else { return nil }
        let info = Bundle.main.infoDictionary
        return MovieCatalogDiagnostic.report(
            ref: ref, origin: movieCatalogSelection?.origin ?? .other, outcome: outcome,
            version: (info?["CFBundleShortVersionString"] as? String) ?? "unknown",
            build: (info?["CFBundleVersion"] as? String) ?? "unknown"
        )
    }

    func recordCatalogOutcome(_ outcome: MovieCatalogLookupOutcome) {
        guard ref.kind == .movie else { return }
        movieCatalogOutcome = outcome
        session.latestMovieCatalogReport = movieCatalogReport
    }

    private let loadCoreDetails: @MainActor (MediaID, Bool) async throws -> MediaDetails
    private let contentRepository: ContentRepository
    private let libraryRepository: LibraryRepository
    private let session: AppSession
    typealias SeasonLoader = @MainActor (MediaID, Int, Bool, ([EpisodeDetails]) async throws -> Void) async throws -> [EpisodeDetails]
    private let loadEpisodes: SeasonLoader
    private var seasonTasks: [Int: UUID] = [:]
    private var loadedSeasons: Set<Int> = []
    private var detailsTask: UUID?

    var loadState: LoadState = .idle
    var operationError: String?
    var expandedSeason: Int?
    var isInWatchlist = false
    var overviewExpanded = false
    var movieWatchEventID: UUID?
    var moviePlayCount = 0
    var watchedEpisodeKeys: Set<String> = []
    var showDisposition: ShowDisposition = .active
    var remainingReleasedEpisodes = 0
    var nextEpisode: ShowProgress.NextEpisode?
    var nextUpcomingEpisode: ShowProgress.NextEpisode?
    var mostRecentWatchedSeason: Int?
    var episodesBySeason: [Int: [EpisodeDetails]] = [:]
    var loadingSeasons: Set<Int> = []
    var seasonErrors: [Int: String] = [:]
    var supplementaryDetails: MediaSupplementaryDetails?
    var movieCollection: MovieCollection?
    var watchedCollectionParts: Set<Int> = []
    var recommendedMovies: [MovieCollection.Part] = []

    var allowsMovieRecommendations: Bool {
        ref.kind == .movie && supplementaryDetails != nil && supplementaryDetails?.collectionID == nil
    }

    func loadMovieRecommendations() async {
        guard allowsMovieRecommendations,
              let movies = try? await contentRepository.movieRecommendations(id: ref.tmdbID),
              !Task.isCancelled, allowsMovieRecommendations else { return }
        recommendedMovies = movies
    }

    var collectionID: Int? {
        guard ref.kind == .movie, let id = supplementaryDetails?.collectionID, id > 0 else { return nil }
        return id
    }

    func loadMovieCollection() async {
        guard let id = collectionID else { return }
        guard let collection = try? await contentRepository.movieCollection(id: id),
              !Task.isCancelled, collectionID == id else { return }
        movieCollection = collection
        await refreshCollectionWatchedState()
    }

    func refreshCollectionWatchedState() async {
        guard let collection = movieCollection else { return }
        var watched: Set<Int> = []
        for part in collection.otherMovies(excluding: ref.tmdbID) {
            guard !Task.isCancelled else { return }
            if await libraryRepository.latestWatchEventID(for: part.mediaID) != nil { watched.insert(part.id) }
        }
        guard !Task.isCancelled, movieCollection == collection else { return }
        watchedCollectionParts = watched
    }
    var watchConfirmation: EpisodeWatchConfirmation?

    var isMovieWatched: Bool {
        movieWatchEventID != nil
    }

    var shareText: String {
        if let details = currentDetails {
            return details.title
        }
        return "iWatch"
    }

    private var currentDetails: MediaDetails? {
        if case let .loaded(details) = loadState {
            return details
        }
        return nil
    }

    init(ref: MediaID,
         contentRepository: ContentRepository,
         libraryRepository: LibraryRepository,
         session: AppSession,
         movieCatalogSelection: MovieCatalogSelection? = nil,
         loadEpisodes: SeasonLoader? = nil) {
        self.ref = ref
        self.movieCatalogSelection = movieCatalogSelection
        self.loadCoreDetails = { id, forceRefresh in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("UITEST_SAVED_MOVIE_CATALOG_404"), id.kind == .movie, id.tmdbID == 101 {
                throw AppError.httpStatus(code: 404, message: nil)
            }
            #endif
            return try await contentRepository.details(for: id, forceRefresh: forceRefresh)
        }
        self.contentRepository = contentRepository
        self.libraryRepository = libraryRepository
        self.session = session
        self.supplementaryDetails = contentRepository.cachedSupplementaryDetails(
            for: ref, regionCode: ContentRepository.currentRegion
        )
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        var failFirstSeasonLoad = arguments.contains("UITEST_MODE") && arguments.contains("UITEST_FAIL_FIRST_SEASON_LOAD")
        #endif
        self.loadEpisodes = loadEpisodes ?? { showID, seasonNumber, forceRefresh, onCached in
            #if DEBUG
            if failFirstSeasonLoad {
                failFirstSeasonLoad = false
                throw URLError(.notConnectedToInternet)
            }
            #endif
            return try await contentRepository.episodes(for: showID, seasonNumber: seasonNumber, forceRefresh: forceRefresh) { episodes in
                try await onCached(episodes)
                #if DEBUG
                if arguments.contains("UITEST_MODE"), arguments.contains("UITEST_DELAY_SEASON_REFRESH") {
                    try await Task.sleep(for: .seconds(30))
                }
                #endif
            }
        }
    }

    private func present(_ error: Error, context: UserFacingError.Context = .action) {
        guard !error.isCancelled else { return }
        let message = UserFacingError.message(for: error, context: context)
        if currentDetails == nil { loadState = .failed(message) }
        else { operationError = message }
    }

    func load(forceRefresh: Bool = false) async {
        guard forceRefresh || loadState == .idle || loadState == .loading else { return }
        let token = UUID()
        detailsTask = token
        defer { if detailsTask == token { detailsTask = nil } }
        let previous = loadState == .loading ? .idle : loadState
        operationError = nil
        movieCatalogOutcome = nil
        if currentDetails == nil { loadState = .loading }

        do {
            let details = try await loadCoreDetails(ref, forceRefresh)
            try Task.checkCancellation()
            guard detailsTask == token else { return }
            loadState = .loaded(details)
            recordCatalogOutcome(.success(runtime: details.movieRuntimeMinutes))
            await refreshLibraryState()
            guard detailsTask == token else { return }

            if expandedSeason == nil,
               case let .show(show) = details {
                let availableSeasonNumbers = Set(show.seasons.map(\.seasonNumber))
                let nextSeason: Int? = nextEpisode
                    .map(\.season)
                    .flatMap { availableSeasonNumbers.contains($0) ? $0 : nil }
                let upcomingSeason: Int? = nextUpcomingEpisode
                    .map(\.season)
                    .flatMap { availableSeasonNumbers.contains($0) ? $0 : nil }
                let watchedSeason: Int? = mostRecentWatchedSeason
                    .flatMap { availableSeasonNumbers.contains($0) ? $0 : nil }
                let firstRegularSeason: Int? = show.seasons
                    .filter { $0.seasonNumber > 0 }
                    .map(\.seasonNumber)
                    .min()
                let firstAvailableSeason: Int? = show.seasons
                    .filter { $0.seasonNumber >= 0 }
                    .map(\.seasonNumber)
                    .min()

                expandedSeason = nextSeason
                    ?? upcomingSeason
                    ?? watchedSeason
                    ?? firstRegularSeason
                    ?? firstAvailableSeason
            }
        } catch {
            guard detailsTask == token else { return }
            guard !Task.isCancelled, !error.isCancelled else {
                if loadState == .loading { loadState = previous }
                return
            }
            recordCatalogOutcome(MovieCatalogLookupOutcome(error: error))
            present(error, context: .details)
        }
    }

    func loadSupplementaryDetails() async {
        guard supplementaryDetails == nil else { return }
        let regionCode = ContentRepository.currentRegion
        do {
            let details = try await contentRepository.supplementaryDetails(
                for: ref,
                regionCode: regionCode
            )
            try Task.checkCancellation()
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { supplementaryDetails = details }
        } catch {
            // Core details remain useful offline or when optional TMDb blocks fail.
            guard !error.isCancelled else { return }
        }
    }

    func refreshLibraryState() async {
        isInWatchlist = await libraryRepository.isInWatchlist(ref)

        switch ref.kind {
        case .movie:
            let events = await libraryRepository.watchEvents(for: ref)
            movieWatchEventID = events.first?.id
            moviePlayCount = events.count

        case .show:
            showDisposition = await libraryRepository.showDisposition(for: ref)
            do {
                let progress = try await libraryRepository.showProgress(for: ref)
                guard !Task.isCancelled else { return }
                watchedEpisodeKeys = progress.watchedEpisodeKeys
                remainingReleasedEpisodes = progress.remainingReleased
                nextEpisode = progress.nextEpisode
                nextUpcomingEpisode = progress.nextUpcomingEpisode
                mostRecentWatchedSeason = progress.mostRecentWatchedSeason
            } catch {
                guard !Task.isCancelled, !error.isCancelled else { return }
                watchedEpisodeKeys = []
                remainingReleasedEpisodes = 0
                nextEpisode = nil
                nextUpcomingEpisode = nil
                mostRecentWatchedSeason = nil
            }

        default:
            break
        }
    }

    func loadSeason(_ seasonNumber: Int, forceRefresh: Bool = false) async {
        guard case let .loaded(details) = loadState,
              case .show(let show) = details else {
            return
        }

        guard forceRefresh || !loadedSeasons.contains(seasonNumber) else { return }

        let token = UUID()
        seasonTasks[seasonNumber] = token
        seasonErrors[seasonNumber] = nil
        loadingSeasons.insert(seasonNumber)
        defer {
            if seasonTasks[seasonNumber] == token {
                seasonTasks[seasonNumber] = nil
                loadingSeasons.remove(seasonNumber)
            }
        }

        do {
            let showID = MediaID(kind: .show, id: show.common.id, traktID: show.common.traktID)
            let episodes = try await loadEpisodes(showID, seasonNumber, forceRefresh) { cached in
                try Task.checkCancellation()
                guard self.seasonTasks[seasonNumber] == token, !cached.isEmpty else { return }
                self.episodesBySeason[seasonNumber] = cached
            }
            try Task.checkCancellation()
            guard seasonTasks[seasonNumber] == token else { return }
            episodesBySeason[seasonNumber] = episodes
            loadedSeasons.insert(seasonNumber)
            await refreshLibraryState()
        } catch {
            guard !Task.isCancelled, !error.isCancelled, seasonTasks[seasonNumber] == token else { return }
            if episodesBySeason[seasonNumber]?.isEmpty != false {
                seasonErrors[seasonNumber] = UserFacingError.message(for: error, context: .details)
            } else {
                present(error, context: .details)
            }
        }
    }

    func toggleSeason(_ seasonNumber: Int) {
        expandedSeason = expandedSeason == seasonNumber ? nil : seasonNumber
    }

    func toggleWatchlist() async {
        operationError = nil
        do {
            try await libraryRepository.setWatchlist(!isInWatchlist, for: ref)
            isInWatchlist.toggle()
            session.markLibraryUpdated(syncIfConnected: true)
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }

    func toggleMovieWatched() async {
        operationError = nil
        do {
            if let movieWatchEventID {
                try await libraryRepository.removeWatchEvent(eventID: movieWatchEventID)
            } else {
                try await libraryRepository.addWatchEvent(for: ref, watchedAt: Date())
            }
            session.markLibraryUpdated(syncIfConnected: true)
            await refreshLibraryState()
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }

    func addMovieRewatch() async {
        operationError = nil
        do {
            try await libraryRepository.addWatchEvent(for: ref, watchedAt: Date())
            session.markLibraryUpdated(syncIfConnected: true)
            await refreshLibraryState()
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }

    func setShowDisposition(_ disposition: ShowDisposition) async {
        operationError = nil
        do {
            try await libraryRepository.setShowDisposition(disposition, for: ref)
            session.markLibraryUpdated(syncIfConnected: true)
            await refreshLibraryState()
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }

    var primaryLabel: String {
        switch ref.kind {
        case .movie:
            if isInWatchlist { return "Watchlist" }
            if isMovieWatched { return "Watched" }
            return "Watchlist"
        case .show:
            if showDisposition == .stopped { return "Stopped" }
            if watchedEpisodeKeys.isEmpty {
                return "Watchlist"
            }
            if case let .loaded(.show(show)) = loadState,
               show.status?.localizedCaseInsensitiveContains("ended") == true,
               remainingReleasedEpisodes == 0,
               show.totalEpisodes.map({ watchedEpisodeKeys.count >= $0 }) == true {
                return "Completed"
            }
            return remainingReleasedEpisodes == 0 ? "Caught Up" : "Watching"
        default:
            return "Watchlist"
        }
    }

    var hasProgress: Bool {
        isMovieWatched || !watchedEpisodeKeys.isEmpty
    }

    func requestToggleEpisodeWatched(_ episode: EpisodeDetails) async {
        do {
            if let eventID = await libraryRepository.latestWatchEventID(for: episode.mediaID) {
                try await libraryRepository.removeWatchEvent(eventID: eventID)
            } else {
                let previousEpisodes = await libraryRepository.previousUnwatchedEpisodes(before: episode)
                if previousEpisodes.count >= 2 {
                    watchConfirmation = EpisodeWatchConfirmation(
                        target: episode,
                        previousEpisodes: previousEpisodes
                    )
                    return
                }
                try await libraryRepository.addWatchEvent(for: episode.mediaID, watchedAt: Date())
            }
            session.markLibraryUpdated(syncIfConnected: true)
            await refreshLibraryState()
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }

    func confirmEpisodeWatched(_ confirmation: EpisodeWatchConfirmation, includePrevious: Bool) async {
        watchConfirmation = nil

        do {
            let ids = includePrevious
                ? confirmation.previousEpisodes + [confirmation.target.mediaID]
                : [confirmation.target.mediaID]
            try await libraryRepository.addWatchEvents(for: ids, watchedAt: Date())
            session.markLibraryUpdated(syncIfConnected: true)
            await refreshLibraryState()
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }

    func isEpisodeWatched(_ episode: EpisodeDetails) -> Bool {
        watchedEpisodeKeys.contains(episodeKey(for: episode))
    }

    func watchedCount(in seasonNumber: Int) -> Int {
        episodesBySeason[seasonNumber]?.filter(isEpisodeWatched(_:)).count ?? 0
    }

    func releaseLabel(for date: Date?) -> String? {
        guard let date else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func episodeKey(for episode: EpisodeDetails) -> String {
        "ep:\(ref.tmdbID):S\(episode.seasonNumber):E\(episode.episodeNumber)"
    }
}

// MARK: - Media Detail Screen

private enum DetailBannerPlacement {
    case topToolbar
    case sideRail(HorizontalEdge, DetailHorizontalInsets)
    case panel(width: CGFloat)

    init(rail: DetailRailLayout) {
        self = rail.edge.map { .sideRail($0, rail.artworkInsets) } ?? .topToolbar
    }
}

private struct PosterEdgeColumn: Layout {
    let posterHeight: CGFloat
    private let minimumGap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let content = ProposedViewSize(width: width, height: nil)
        let contentHeight = subviews.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(content).height }
        return CGSize(width: width, height: max(posterHeight, contentHeight + minimumGap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let content = ProposedViewSize(width: bounds.width, height: nil)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: content)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: content)
    }
}

struct MediaDetailView: View {
    let ref: MediaRef
    let onClose: (() -> Void)?
    private let closeOnLeading: Bool
    private let posterFlight: MoviePosterFlight?
    private let sourcePosterWidth: CGFloat?
    private let fadesInFromPoster: Bool
    private let previewsBlurEntrance: Bool
    private let movieCatalogSelection: MovieCatalogSelection?
    private let embeddedEpisode: EpisodeRef?
    private let initialEpisodeSeason: Int?
    private let initialPickerTarget: String?
    private let onEpisodeSelection: ((EpisodeDetails) -> Void)?

    @Environment(AppContainer.self) private var container
    @Environment(AppSession.self) private var session

    @State private var model: MediaDetailScreenModel?
    @State private var copiedCatalogDetails = false
    @State private var trailerList: TrailerListSelection?
    @State private var presentedTrailer: YouTubeTrailerPlayback?

    private var shareURL: URL {
        let mediaPath = ref.kind == .movie ? "movie" : "tv"
        return URL(string: "https://www.themoviedb.org/\(mediaPath)/\(ref.tmdbID)")!
    }

    init(
        ref: MediaRef,
        onClose: (() -> Void)? = nil,
        closeOnLeading: Bool = false,
        posterFlight: MoviePosterFlight? = nil,
        sourcePosterWidth: CGFloat? = nil,
        fadesInFromPoster: Bool = false,
        previewsBlurEntrance: Bool = false,
        movieCatalogSelection: MovieCatalogSelection? = nil,
        embeddedEpisode: EpisodeRef? = nil,
        initialEpisodeSeason: Int? = nil,
        preparedPicker: MediaDetailScreenModel? = nil,
        initialPickerTarget: String? = nil,
        onEpisodeSelection: ((EpisodeDetails) -> Void)? = nil
    ) {
        self.ref = ref
        self.onClose = onClose
        self.closeOnLeading = closeOnLeading
        self.posterFlight = posterFlight
        self.sourcePosterWidth = sourcePosterWidth
        self.fadesInFromPoster = fadesInFromPoster
        self.previewsBlurEntrance = previewsBlurEntrance
        self.movieCatalogSelection = movieCatalogSelection
        self.embeddedEpisode = embeddedEpisode
        self.initialEpisodeSeason = initialEpisodeSeason
        self.initialPickerTarget = initialPickerTarget
        _model = State(initialValue: preparedPicker)
        self.onEpisodeSelection = onEpisodeSelection
    }

    var body: some View {
        Group {
            if let model {
                MediaDetailBody(
                    model: model,
                    onClose: onClose,
                    posterFlight: posterFlight,
                    sourcePosterWidth: sourcePosterWidth,
                    fadesInFromPoster: fadesInFromPoster,
                    previewsBlurEntrance: previewsBlurEntrance,
                    copyCatalogDetails: copyCatalogDetails,
                    embeddedEpisode: embeddedEpisode,
                    initialPickerTarget: initialPickerTarget,
                    onEpisodeSelection: onEpisodeSelection
                )
            } else {
                ProgressView()
            }
        }
        .task {
            if model == nil {
                let screenModel = MediaDetailScreenModel(
                    ref: ref,
                    contentRepository: container.contentRepository,
                    libraryRepository: container.libraryRepository,
                    session: session,
                    movieCatalogSelection: movieCatalogSelection
                )
                screenModel.expandedSeason = initialEpisodeSeason
                model = screenModel
            }
            guard let model else { return }
            if onEpisodeSelection != nil {
                if initialPickerTarget != nil {
                    await model.refreshLibraryState()
                } else {
                    await model.load()
                }
            } else {
                // Fetch the content rating alongside core details without gating navigation.
                async let supplementary: Void = model.loadSupplementaryDetails()
                await model.load()
                await supplementary
            }
        }
        .fullScreenCover(item: $trailerList) { selection in
            TrailerListView(trailers: selection.trailers)
        }
        .fullScreenCover(item: $presentedTrailer) { trailer in
            NavigationStack {
                YouTubeTrailerPlayer(trailer: trailer)
            }
        }
        .alert("Catalog details copied", isPresented: $copiedCatalogDetails) {
            Button("OK", role: .cancel) {}
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if onEpisodeSelection == nil { detailMenu }

                if let onClose, !closeOnLeading {
                    Button(role: .close, action: onClose)
                }
            }
            if let onClose, closeOnLeading {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .close, action: onClose)
                        .accessibilityIdentifier("movie-detail-close")
                }
            }
        }
    }

    private var detailMenu: some View {
        Menu {
            ShareLink(item: shareURL) {
                Label("Share", systemImage: "square.and.arrow.up")
            }

            let trailers = model?.supplementaryDetails?.playableTrailers ?? []
            if let main = trailers.first {
                Divider()
                if trailers.count == 1 {
                    Button("Watch Trailer", systemImage: "play.rectangle") {
                        presentedTrailer = main
                    }
                } else {
                    Button("Trailers", systemImage: "film") {
                        trailerList = TrailerListSelection(trailers: trailers)
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityHint(
            model?.supplementaryDetails?.trailer.map { "Includes \($0.name) on YouTube" }
                ?? "Share and additional options"
        )
    }

    private func copyCatalogDetails() {
        guard let report = model?.movieCatalogReport else { return }
        MovieCatalogDiagnostic.copyToClipboard(report)
        copiedCatalogDetails = true
    }

}

// Soften the incoming content without fading or replacing the detail content’s identity.
private struct DetailEntranceAppearance: ViewModifier {
    let opacity: Double
    let softensIn: Bool
    let isSoftened: Bool

    func body(content: Content) -> some View {
        if softensIn {
            content
                .blur(radius: isSoftened ? 8 : 0)
                .scaleEffect(isSoftened ? 0.99 : 1)
        } else {
            content.opacity(opacity)
        }
    }
}

// MARK: - Media Detail Content

/// All distances are in the scroll view's content coordinates. Overlay chrome
/// must not resize the viewport or feed its own height back into these thresholds.
nonisolated enum EpisodePickerPinning: Equatable, Sendable {
    case expanded, show, showAndSeason

    static func resolve(
        offset: CGFloat, introEnd: CGFloat, postersEnd: CGFloat, showHeight: CGFloat, seasonHeight: CGFloat
    ) -> Self {
        guard introEnd > 0, offset + showHeight >= introEnd else { return .expanded }
        return postersEnd > introEnd && offset + showHeight + seasonHeight >= postersEnd ? .showAndSeason : .show
    }

    static func episodeStartAnchor(viewportHeight: CGFloat, chromeHeight: CGFloat) -> CGFloat {
        guard viewportHeight > 0 else { return 0 }
        return min(max(chromeHeight / viewportHeight, 0), 1)
    }
}

private struct MediaDetailBody: View {
    private enum Layout {
        static let horizontalInset: CGFloat = 14
        static let compactHeaderTopInset: CGFloat = 16
        static let wideInformationLeadingInset: CGFloat = 20
        static let entranceFadeDuration: Double = 0.15
    }

    @Bindable var model: MediaDetailScreenModel
    let onClose: (() -> Void)?
    let posterFlight: MoviePosterFlight?
    let sourcePosterWidth: CGFloat?
    let fadesInFromPoster: Bool
    let previewsBlurEntrance: Bool
    let copyCatalogDetails: () -> Void
    let embeddedEpisode: EpisodeRef?
    let initialPickerTarget: String?
    let onEpisodeSelection: ((EpisodeDetails) -> Void)?
    private var isEmbedded: Bool { onEpisodeSelection != nil }
    @Environment(\.openArtworkDetail) private var openArtworkDetail
    @Environment(\.usesNativeArtworkCrossfade) private var usesNativeArtworkCrossfade
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wideBackdropArtwork: DetailPanelArtwork?
    @State private var wideBackdropInput: (path: String, artwork: UIImage)?
    @State private var posterTarget: CGRect = .zero
    @State private var posterArrived = false
    @State private var posterFlightFinished = false
    @State private var detailEntranceStarted = false

    @Environment(AppSession.self) private var session
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var seasonIndicatorNamespace
    @Namespace private var episodeNavigation

    @State private var showsNavigationTitle = false
    @State private var overviewFullLines = 0
    @State private var metadataWidth: CGFloat = 0
    @State private var approachedRecommendations = false
    @State private var observedLibraryRevision: Int?
    @State private var seasonRetry = 0
    @State private var requestedPickerRevealKey: String?
    @State private var placedPreparedPicker = false
    @State private var pickerIntroEnd: CGFloat = 0
    @State private var pickerPostersEnd: CGFloat = 0
    @State private var pickerOffset: CGFloat = 0
    @State private var pickerViewportHeight: CGFloat = 0
    @State private var pickerCompactShowHeight: CGFloat = 60
    @State private var pickerCompactSeasonHeight: CGFloat = 45
    @State private var pickedDockedSeason: Int?
    @State private var keepsDockedSeasonSpace = false
    @Namespace private var pickerSeasonStart

    private var pickerPinning: EpisodePickerPinning {
        EpisodePickerPinning.resolve(
            offset: pickerOffset, introEnd: pickerIntroEnd, postersEnd: pickerPostersEnd,
            showHeight: pickerCompactShowHeight, seasonHeight: pickerCompactSeasonHeight
        )
    }

    private func savedMovieFallback(_ selection: MovieCatalogSelection, outcome: MovieCatalogLookupOutcome) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                PosterImage(path: selection.posterPath, width: 100)
                Text(selection.title == "Unknown" || selection.title.isEmpty ? "Saved Movie" : selection.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Catalog Details Unavailable")
                    .font(.headline)
                Text(outcome.savedEntryMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Retry Catalog Lookup") {
                    Task { await model.load(forceRefresh: true) }
                }
                .buttonStyle(.borderedProminent)
                Button("Copy Catalog Details", action: copyCatalogDetails)
                    .buttonStyle(.bordered)
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Body
    var body: some View {
        Group {
            switch model.loadState {
            case .idle, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .failed(let message):
                if let saved = model.movieCatalogSelection, saved.origin == .savedLibrary,
                   let outcome = model.movieCatalogOutcome {
                    savedMovieFallback(saved, outcome: outcome)
                } else {
                    RetryUnavailableView(title: "Unable to Load", message: message) {
                        Task { await model.load(forceRefresh: true) }
                    }
                }

            case .loaded(let details):
                let backdropPath = details.backdropPath.flatMap { $0.isEmpty ? nil : $0 }

                if isEmbedded {
                    episodePicker(details, initialTarget: initialPickerTarget)
                } else {
                    DetailToolbarLayout { rail in
                        if !dynamicTypeSize.isAccessibilitySize {
                            GeometryReader { geometry in
                                // A long, shallow phone window is still a single-column layout.
                                detailScroll(
                                    details, backdropPath: backdropPath, rail: rail,
                                    width: geometry.size.height >= DetailPanelWidths.minimumWindowHeight ? geometry.size.width : nil
                                )
                            }
                        } else {
                            detailScroll(details, backdropPath: backdropPath, rail: rail)
                        }
                    }
                }
            }
        }
        .overlay {
            if let posterFlight, showsMovingPoster {
                GeometryReader { geometry in
                    let origin = geometry.frame(in: .global).origin
                    let rect = posterArrived ? posterTarget : posterFlight.source
                    let size = sourcePosterWidth == nil ? rect.size : posterFlight.source.size
                    Image(uiImage: posterFlight.artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipShape(.rect(cornerRadius: PosterImage.defaultCornerRadius))
                        .offset(x: rect.minX - origin.x, y: rect.minY - origin.y)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .task(id: wideBackdropInput?.path) {
            guard let input = wideBackdropInput, wideBackdropArtwork?.path != input.path else { return }
            let rendered: PanelWashRenderer.Output?
            if let original = input.artwork.cgImage {
                let preparation = Task.detached(priority: .userInitiated) {
                    PanelWashRenderer.prepare(original)
                }
                rendered = await withTaskCancellationHandler {
                    await preparation.value
                } onCancel: {
                    preparation.cancel()
                }
            } else {
                rendered = nil
            }
            guard !Task.isCancelled, wideBackdropInput?.path == input.path else { return }
            wideBackdropArtwork = DetailPanelArtwork(path: input.path, artwork: input.artwork, rendered: rendered)
        }
        .task {
            guard posterFlight != nil, !reduceMotion else { return }
            // Fall back to the static poster if its destination never lays out in time.
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            if posterTarget.isEmpty { posterFlightFinished = true }
        }
        .task(id: showsMovingPoster) {
            guard showsMovingPoster else { return }
            // Render the first frame at the tile before advancing to the header.
            do {
                try await Task.sleep(for: .milliseconds(20))
                withAnimation(.easeInOut(duration: 0.27)) { posterArrived = true }
                try await Task.sleep(for: .milliseconds(290))
                posterFlightFinished = true
            } catch {
                // The detail disappeared or its layout moved during the animation.
            }
        }
        .task(id: model.collectionID) { await model.loadMovieCollection() }
        .task(id: approachedRecommendations) {
            if approachedRecommendations { await model.loadMovieRecommendations() }
        }
        .task(id: session.libraryRevision) {
            guard observedLibraryRevision != session.libraryRevision else { return }
            observedLibraryRevision = session.libraryRevision
            if case .loaded = model.loadState {
                await model.refreshLibraryState()
                await model.refreshCollectionWatchedState()
            }
        }
        .confirmationDialog(
            "Mark previous episodes as watched?",
            isPresented: Binding(
                get: { model.watchConfirmation != nil },
                set: { if !$0 { model.watchConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: model.watchConfirmation
        ) { confirmation in
            Button("Mark All \(confirmation.totalCount) Episodes Watched") {
                Task { await model.confirmEpisodeWatched(confirmation, includePrevious: true) }
            }
            Button("Mark Only \(confirmation.episodeLabel)") {
                Task { await model.confirmEpisodeWatched(confirmation, includePrevious: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(
                "There are \(confirmation.previousEpisodes.count) unwatched episodes before \(confirmation.episodeLabel)."
            )
        }
    }

    private func episodePicker(_ details: MediaDetails, initialTarget: String?) -> some View {
        let inset: CGFloat = 20
        let posterPath = details.posterPath.flatMap { $0.isEmpty ? nil : $0 }
        let seasons = episodePickerSeasons(details)
        let originInset: CGFloat = 12
        return ScrollViewReader { proxy in
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 16) {
                            introSection(details)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                    pickerIntroEnd = originInset + height
                                }
                            if let message = model.operationError {
                                RecoveryNotice(message: message, actionTitle: "Dismiss") { model.operationError = nil }
                            }
                            if !seasons.isEmpty {
                                seasonPicker(seasons, rail: .init(edge: nil, leadingGutter: inset, trailingGutter: inset))
                            }
                            if model.expandedSeason != nil && !seasons.isEmpty { Divider() }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            pickerPostersEnd = originInset + height
                        }

                        if let season = model.expandedSeason,
                           seasons.contains(where: { $0.seasonNumber == season }) {
                            VStack(alignment: .leading, spacing: 0) {
                                Color.clear.frame(height: 0)
                                    .accessibilityHidden(true)
                                    .id(pickerSeasonStart)
                                LazyVStack(alignment: .leading, spacing: 8) {
                                    seasonEpisodeRows(season)
                                }
                            }
                            // Keep enough scrollable room even when a newly picked
                            // season has not loaded yet or contains only one episode.
                            .frame(minHeight: keepsDockedSeasonSpace ? pickerViewportHeight : 0,
                                   alignment: .topLeading)
                        }
                    }
                    .padding(.top, originInset)
                    .padding(.bottom, 24)
                    .onAppear {
                        guard let initialTarget, !placedPreparedPicker else { return }
                        placedPreparedPicker = true
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo(initialTarget) }
                    }
                }
                #if DEBUG
                .accessibilityValue(episodePickerTestValue(initialTarget: initialTarget, posterPath: posterPath))
                #endif
                .task(id: [model.expandedSeason, seasonRetry]) {
                    guard let season = model.expandedSeason else { return }
                    await model.loadSeason(season)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    // Measure independently from header layout. The sticky phase is
                    // recomputed when either raw scroll or either measured height changes.
                    let offset = geometry.contentOffset.y + geometry.contentInsets.top
                    return floor(offset / 8) * 8
                } action: { _, offset in
                    pickerOffset = offset
                }
                // The viewport owns this margin, so it does not move with a target
                // or the padded stack while the native cover is taking shape.
                .contentMargins(.horizontal, inset, for: .scrollContent)
                .background {
                    if let artwork = wideBackdropArtwork, artwork.path == posterPath {
                        artwork
                            .overlay {
                                LinearGradient(
                                    stops: [
                                        .init(color: Color(uiColor: .systemBackground).opacity(0.10), location: 0),
                                        .init(color: Color(uiColor: .systemBackground).opacity(0.40), location: 0.55),
                                        .init(color: Color(uiColor: .systemBackground).opacity(0.54), location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                            .ignoresSafeArea(.container, edges: .vertical)
                    }
                }
                .task(id: posterPath) {
                    // The picker can start below the header. Load the pane artwork
                    // independently, sharing the same decoded cache as the visible poster.
                    guard let posterPath, wideBackdropInput?.path != posterPath,
                          let url = ImageURLBuilder.make(posterPath, size: posterWidth <= 120 ? .posterTile : .posterLarge)
                    else { return }
                    let size = CGSize(width: posterWidth, height: posterWidth / PosterImage.aspectRatio)
                    let artwork: UIImage?
                    if let cached = PosterImage.cachedTileArtwork(path: posterPath, width: posterWidth, scale: displayScale) {
                        artwork = cached
                    } else {
                        artwork = await ArtworkLoader.shared.image(for: url, targetSize: size, displayScale: displayScale)
                    }
                    guard !Task.isCancelled, let artwork else { return }
                    wideBackdropInput = (posterPath, artwork)
                }
                .scrollIndicators(.hidden)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    pickerViewportHeight = height
                }
                .accessibilityIdentifier("episode-show-pane")
                // The controls are viewport siblings. Putting the ID on a
                // combined scroll/overlay can remove the overlay from the
                // accessible scroll container's hierarchy.
                if pickerPinning != .expanded {
                    episodePickerChrome(details, seasons: seasons, inset: inset)
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .contain)
                        .accessibilitySortPriority(1)
                        .transition(.opacity)
                }

            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: pickerPinning)
            .onChange(of: pickerPinning) { _, phase in
                if phase != .showAndSeason && pickedDockedSeason == nil {
                    keepsDockedSeasonSpace = false
                }
            }
            .task(id: pickedDockedSeason) {
                guard let season = pickedDockedSeason else { return }
                // Apply the new season, including the minimum loading extent,
                // before positioning its first row directly beneath the chrome.
                await Task.yield()
                guard !Task.isCancelled, model.expandedSeason == season else { return }
                let anchor = EpisodePickerPinning.episodeStartAnchor(
                    viewportHeight: pickerViewportHeight,
                    chromeHeight: pickerCompactShowHeight + pickerCompactSeasonHeight
                )
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { proxy.scrollTo(pickerSeasonStart, anchor: UnitPoint(x: 0.5, y: anchor)) }
                pickedDockedSeason = nil
            }
            .onChange(of: embeddedEpisode?.key) { _, key in
                // Only follow changes made after opening. Do not reposition the entering pane.
                requestedPickerRevealKey = key
                if let season = embeddedEpisode?.season, model.expandedSeason != season {
                    model.expandedSeason = season
                }
            }
            .task(id: pickerRevealTarget) {
                guard let target = pickerRevealTarget else { return }
                // Let the selected season's LazyVStack register the new row before scrolling.
                await Task.yield()
                guard !Task.isCancelled, pickerRevealTarget == target else { return }
                requestedPickerRevealKey = nil
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    // With no anchor, SwiftUI only scrolls as far as needed to show the row.
                    proxy.scrollTo(target)
                }
            }
        }
    }

    #if DEBUG
    private func episodePickerTestValue(initialTarget: String?, posterPath: String?) -> String {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("UITEST_MODE") else { return "" }
        if arguments.contains("UITEST_STICKY_PICKER") {
            return "offset=\(pickerOffset), intro=\(pickerIntroEnd), posters=\(pickerPostersEnd), phase=\(pickerPinning)"
        }
        guard initialTarget != nil else { return "" }
        return posterPath != nil && wideBackdropArtwork?.path == posterPath
            ? "Prepared episode list, poster tint ready" : "Prepared episode list"
    }
    #endif

    private func episodePickerSeasons(_ details: MediaDetails) -> [ShowDetails.Season] {
        guard case let .show(show) = details else { return [] }
        return show.seasons.filter { $0.seasonNumber >= 0 }.sorted(by: seasonSort)
    }

    private func episodePickerChrome(_ details: MediaDetails, seasons: [ShowDetails.Season], inset: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PosterImage(path: details.posterPath, width: 32)
                Text(details.title)
                    .font(.headline)
                    .lineLimit(2)
                    // Preserve the title's ideal vertical size when the season
                    // strip joins the stack. Short titles still use one line.
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("episode-picker-pinned-title")
                    .frame(maxWidth: .infinity, alignment: .leading)
                lifecycleControl
                    .controlSize(.small)
                    .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset)
            .padding(.vertical, 6)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if height > 0 { pickerCompactShowHeight = height }
            }
            if pickerPinning == .showAndSeason && !seasons.isEmpty {
                VStack(spacing: 0) {
                    Divider()
                    pinnedSeasonPicker(seasons)
                        .padding(.horizontal, inset)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { pickerCompactSeasonHeight = height }
                }
                .transition(.opacity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(alignment: .bottom) {
            Rectangle().fill(.regularMaterial)
                .overlay(alignment: .bottom) { Divider() }
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func pinnedSeasonPicker(_ seasons: [ShowDetails.Season]) -> some View {
        let selected = seasons.first { $0.seasonNumber == model.expandedSeason }
        return Menu {
            Picker("Season", selection: Binding(
                get: { model.expandedSeason },
                set: { season in
                    guard let season, model.expandedSeason != season else { return }
                    keepsDockedSeasonSpace = true
                    pickedDockedSeason = season
                    model.expandedSeason = season
                }
            )) {
                ForEach(seasons) { season in
                    Text(displayTitle(for: season))
                        .tag(Optional(season.seasonNumber))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 8) {
                Text(selected.map { displayTitle(for: $0) } ?? "Seasons")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let count = selected?.episodeCount {
                    Text("\(count) episodes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("episode-picker-pinned-season")
    }

    private var pickerRevealTarget: String? {
        guard let selected = embeddedEpisode, selected.key == requestedPickerRevealKey,
              model.expandedSeason == selected.season,
              model.episodesBySeason[selected.season]?.contains(where: { $0.ref.key == selected.key }) == true
        else { return nil }
        return selected.key
    }

    private func detailScroll(
        _ details: MediaDetails, backdropPath: String?, rail: DetailRailLayout, width: CGFloat? = nil
    ) -> some View {
        let panels = width.flatMap { DetailPanelWidths(availableWidth: $0) }
        let fullWidthBanner = backdropPath != nil && panels == nil
        return ScrollViewReader { reader in
            let jump: () -> Void = {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    reader.scrollTo("movie-collection-scroll-anchor", anchor: .top)
                }
            }
            if let panels {
                wideDetail(details, backdropPath: backdropPath, panels: panels, rail: rail, onCollectionTap: jump)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        detailHeader(details, backdropPath: backdropPath, placement: .init(rail: rail))
                        VStack(alignment: .leading, spacing: 16) {
                            detailSections(details, rail: rail, onCollectionTap: jump)
                        }
                        .padding(.horizontal, Layout.horizontalInset)
                    }
                }
                .accessibilityIdentifier("media-detail-compact-scroll")
            }
        }
        .navigationTitle(showsNavigationTitle ? details.title : "")
        .navigationBarTitleDisplayMode(.inline)
        .ignoresSafeArea(edges: fullWidthBanner ? .top : [])
        .scrollClipDisabled(panels == nil && rail.edge != nil && (fullWidthBanner || rail.inset > 0))
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden(!showsNavigationTitle, for: .top)
        .task {
            guard fadesInFromPoster || previewsBlurEntrance, !reduceMotion, !detailEntranceStarted else { return }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            withAnimation(.easeOut(duration: previewsBlurEntrance ? 0.27 : Layout.entranceFadeDuration)) {
                detailEntranceStarted = true
            }
        }
    }

    @ViewBuilder
    private func detailSections(
        _ details: MediaDetails, rail: DetailRailLayout, includeOverview: Bool = true,
        onCollectionTap: @escaping () -> Void
    ) -> some View {
        metadataSection(details, rail: rail, onCollectionTap: onCollectionTap)
            .modifier(detailEntranceAppearance)
        if details.mediaID.kind == .movie, let creditScenes = model.supplementaryDetails?.creditScenes {
            Label(creditScenes.label, systemImage: "film")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(creditScenes.label)
                .accessibilityIdentifier("movie-credit-scenes")
                .modifier(detailEntranceAppearance)
        }
        if includeOverview {
            detailOverview(details)
        }
        whereToWatchSection(rail: rail)
            .modifier(detailEntranceAppearance)
        seasonsSection(details, rail: rail)
            .modifier(detailEntranceAppearance)
        collectionSection(rail: rail)
            .modifier(detailEntranceAppearance)
            .id("movie-collection-scroll-anchor")
        creditsSection(rail: rail)
            .modifier(detailEntranceAppearance)
        moreLikeThisSection(rail: rail)
            .modifier(detailEntranceAppearance)
    }

    private func detailHeader(
        _ details: MediaDetails, backdropPath: String?, placement: DetailBannerPlacement
    ) -> some View {
        let artworkObserver: ((UIImage) -> Void)? = if case .panel = placement, let path = backdropPath {
            { image in
                guard wideBackdropInput?.path != path else { return }
                wideBackdropInput = (path, image)
            }
        } else {
            nil
        }
        return VStack(spacing: 16) {
            bannerSection(
                backdropPath: backdropPath, placement: placement,
                featherIntoPanel: backdropPath != nil && wideBackdropArtwork?.path == backdropPath,
                onDisplayedArtwork: artworkObserver
            )
            .modifier(detailEntranceAppearance)
            if let message = model.operationError {
                RecoveryNotice(message: message, actionTitle: "Dismiss") { model.operationError = nil }
            }
            introSection(details)
                .padding(.horizontal, Layout.horizontalInset)

        }
        .frame(maxWidth: .infinity)
        .padding(.top, backdropPath == nil ? Layout.compactHeaderTopInset : 0)
    }

    private func detailOverview(_ details: MediaDetails, alwaysExpanded: Bool = false) -> some View {
        overviewSection(details, alwaysExpanded: alwaysExpanded)
            .modifier(detailEntranceAppearance)
    }

    private func wideDetail(
        _ details: MediaDetails, backdropPath: String?, panels: DetailPanelWidths, rail: DetailRailLayout,
        onCollectionTap: @escaping () -> Void
    ) -> some View {
        // Pull the carousel viewport through the information inset to the shared seam.
        // The mirrored content inset keeps resting cards aligned with headings.
        let detailRail = DetailRailLayout(
            edge: rail.edge == .trailing ? .trailing : nil,
            inset: rail.edge == .trailing ? rail.inset : 0,
            leadingGutter: Layout.wideInformationLeadingInset
        )
        return HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    detailHeader(details, backdropPath: backdropPath, placement: .panel(width: panels.header))
                    detailOverview(details, alwaysExpanded: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Layout.horizontalInset)
                }
                .frame(width: panels.header, alignment: .leading)
                .padding(.bottom, Layout.horizontalInset)
            }
            .frame(width: panels.header)
            .accessibilityIdentifier("media-detail-overview-panel")
            .background {
                if let artwork = wideBackdropArtwork, artwork.path == backdropPath {
                    artwork.ignoresSafeArea(.container, edges: .bottom)
                }
            }
            .ignoresSafeArea(edges: backdropPath == nil ? [] : .top)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    detailSections(details, rail: detailRail, includeOverview: false, onCollectionTap: onCollectionTap)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Layout.wideInformationLeadingInset)
                .padding(.trailing, Layout.horizontalInset)
                .padding(.top, Layout.compactHeaderTopInset)
                .padding(.bottom, Layout.horizontalInset)
            }
            .scrollClipDisabled(detailRail.leadingGutter > 0 || !detailRail.peekEdge.isEmpty)
            .frame(width: panels.details)
            .accessibilityIdentifier("media-detail-information-panel")
        }
    }

    // MARK: - Banner Section
    @ViewBuilder
    private func bannerSection(
        backdropPath: String?, placement: DetailBannerPlacement,
        featherIntoPanel: Bool, onDisplayedArtwork: ((UIImage) -> Void)?
    ) -> some View {
        if let backdropPath {
            let banner = BackdropImage(path: backdropPath, fadesIn: true, onDisplayedArtwork: onDisplayedArtwork)
            switch placement {
            case .topToolbar:
                banner
                    .backgroundExtensionEffect()
                    .safeAreaInset(edge: .top) {
                        EmptyView()
                            .padding(25)
                    }
                    .clipped()
                    .stretchy()
            case let .sideRail(edge, insets):
                DetailRailBackdrop(path: backdropPath, edge: edge, compactArtworkInsets: insets, fadesIn: true)
            case let .panel(width):
                banner
                    .frame(width: width)
                    .clipped()
                    .modifier(DetailBannerFeather(enabled: featherIntoPanel))
                    .stretchy()
            }
        }
    }

    // MARK: - Intro Section
    @ViewBuilder
    private func introSection(_ details: MediaDetails) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 16) {
                poster(for: details)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 16) {
                    introText(for: details)
                    detailActions
                        .frame(maxWidth: .infinity)
                }
                .modifier(detailEntranceAppearance)
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                poster(for: details)
                PosterEdgeColumn(posterHeight: posterWidth / PosterImage.aspectRatio) {
                    introText(for: details)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    detailActions
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(detailEntranceAppearance)
            }
        }
    }

    private var detailEntranceAppearance: DetailEntranceAppearance {
        let startsSoft = !reduceMotion && !detailEntranceStarted
        return DetailEntranceAppearance(
            opacity: fadesInFromPoster && startsSoft ? 0.25 : 1,
            softensIn: previewsBlurEntrance && !reduceMotion,
            isSoftened: previewsBlurEntrance && startsSoft
        )
    }

    private var showsMovingPoster: Bool {
        !reduceMotion && !posterTarget.isEmpty && !posterFlightFinished
    }

    private var posterWidth: CGFloat { sourcePosterWidth ?? 110 }

    @ViewBuilder
    private func poster(for details: MediaDetails) -> some View {
        if let posterFlight, details.posterPath == posterFlight.path {
            PosterImage(path: details.posterPath, width: posterWidth, fallbackArtwork: posterFlight.artwork)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    guard !reduceMotion, !posterFlightFinished else { return }
                    if !posterTarget.isEmpty {
                        if frame.integral != posterTarget.integral { posterFlightFinished = true }
                    } else if !frame.isEmpty, posterFlight.canStart {
                        posterTarget = frame
                    } else {
                        posterFlightFinished = true
                    }
                }
                // Keep the header visible for the moving copy's first frame.
                .opacity(showsMovingPoster ? 0 : 1)
                .shadow(radius: 6)
        } else {
            PosterImage(path: details.posterPath, width: posterWidth)
                .shadow(radius: 6)
        }
    }

    private func introText(for details: MediaDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(details.title)
                .font(.title2.bold())
                .accessibilityAddTraits(isEmbedded ? .isHeader : [])
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(0.85)
                .onGeometryChange(for: Bool.self) { geometry in
                    geometry.frame(in: .scrollView(axis: .vertical)).minY <= 0
                } action: { _, hasReachedToolbar in
                    showsNavigationTitle = hasReachedToolbar
                }

            if let tagline = details.tagline, !tagline.isEmpty {
                Text(tagline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var lifecycleControl: some View {
        if isCompletedShow {
            lifecycleStatusControl
        } else if presentsLifecycleMenu {
            Menu {
                if model.ref.kind == .movie {
                    if model.isMovieWatched {
                        Button {
                            Task { await model.addMovieRewatch() }
                        } label: {
                            Label("Watch Again", systemImage: "arrow.clockwise")
                        }
                        .tint(.primary)
                    } else {
                        Button {
                            Haptics.notification(.success)
                            Task { await model.toggleMovieWatched() }
                        } label: {
                            Label("Mark as Watched", systemImage: "checkmark.circle")
                        }
                        .tint(.primary)
                    }

                    if model.isInWatchlist || model.isMovieWatched {
                        Divider()
                    }

                    if model.isInWatchlist {
                        Button(role: .destructive) {
                            Task { await model.toggleWatchlist() }
                        } label: {
                            Label("Remove from Watchlist", systemImage: "minus.circle")
                        }
                        .tint(.red)
                    }

                    if model.isMovieWatched {
                        Button(role: .destructive) {
                            Task { await model.toggleMovieWatched() }
                        } label: {
                            Label("Remove Latest Play", systemImage: "minus.circle")
                        }
                        .tint(.red)
                    }
                } else if model.showDisposition == .stopped {
                    Button {
                        Task { await model.setShowDisposition(.active) }
                    } label: {
                        Label("Resume Watching", systemImage: "play.circle")
                    }
                    .tint(.primary)
                } else if model.isInWatchlist {
                    Button(role: .destructive) {
                        Task { await model.toggleWatchlist() }
                    } label: {
                        Label("Remove from Watchlist", systemImage: "minus.circle")
                    }
                    .tint(.red)
                } else {
                    Button {
                        Task { await model.setShowDisposition(.stopped) }
                    } label: {
                        Label("Stop Watching", systemImage: "stop.circle")
                    }
                    .tint(.primary)
                }
            } label: {
                lifecycleLabel(isMenu: true)
            }
            .buttonStyle(.borderedProminent)
            .glassEffect(.regular, in: .capsule)
            .clipShape(.capsule)
            .tint(model.showDisposition == .stopped ? Color.secondary : Color.accentColor)
            .accessibilityLabel("Viewing status: \(model.primaryLabel)")
            .accessibilityHint("Shows viewing-status options")
        } else {
            Button {
                Haptics.notification(.success)
                Task { await model.toggleWatchlist() }
            } label: {
                lifecycleLabel(isMenu: false)
            }
            .buttonStyle(.borderedProminent)
            .glassEffect(.regular, in: .capsule)
            .clipShape(.capsule)
            .tint(.secondary)
            .accessibilityLabel("Add to Watchlist")
        }
    }

    @ViewBuilder
    private var detailActions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                lifecycleControl
            }
        } else {
            HStack {
                lifecycleControl
            }
        }
    }

    private var presentsLifecycleMenu: Bool {
        model.isInWatchlist || model.hasProgress || model.showDisposition == .stopped
    }

    private var isCompletedShow: Bool {
        model.ref.kind == .show && model.primaryLabel == "Completed"
    }

    private var lifecycleStatusControl: some View {
        lifecycleLabel(isMenu: false)
            .foregroundStyle(.white)
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .background(Color.accentColor, in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Viewing status: Completed")
    }

    private var lifecycleSymbol: String {
        if !presentsLifecycleMenu { return "plus" }

        switch model.primaryLabel {
        case "Watching": return "play.fill"
        case "Stopped": return "stop.fill"
        case "Completed": return "checkmark.seal.fill"
        case "Watchlist": return "checkmark"
        default: return "checkmark"
        }
    }

    private func lifecycleLabel(isMenu: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: lifecycleSymbol)
            Text(model.primaryLabel)
            if isMenu {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .font(.body.weight(.semibold))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minWidth: 116, minHeight: 25)
        .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
        .padding(.horizontal, 6)
    }

    // MARK: - Metadata Section
    private enum DetailMetric: Identifiable {
        case audienceRating(value: Double, count: Int?)
        case text(title: String, value: String, caption: String?)

        var id: String {
            switch self {
            case .audienceRating: "AUDIENCE"
            case let .text(title, _, _): title
            }
        }
    }

    private func detailMetrics(for details: MediaDetails) -> [DetailMetric] {
        var metrics: [DetailMetric] = []

        if let rating = details.rating, rating.isFinite, rating > 0,
           details.ratingCount.map({ $0 > 0 }) ?? true {
            metrics.append(.audienceRating(value: rating, count: details.ratingCount))
        }

        if let date = details.releaseDate {
            metrics.append(.text(title: "RELEASE",
                                 value: date.formatted(.dateTime.year()),
                                 caption: details.displaysReleaseDay ? date.formatted(.dateTime.month(.abbreviated).day()) : nil))
        }

        if let runtime = details.movieRuntimeMinutes, runtime > 0 {
            metrics.append(.text(title: "RUNTIME", value: "\(runtime)", caption: "Minutes"))
        }

        if let status = details.showStatusDisplayName, !status.isEmpty {
            metrics.append(.text(title: "STATUS", value: status, caption: "Series"))
        }

        if details.mediaID.kind == .show, let counts = model.supplementaryDetails?.seriesCounts {
            metrics.append(.text(title: "SEASONS", value: "\(counts.seasons)", caption: counts.caption))
        }

        if details.mediaID.kind == .movie,
           let count = model.movieCollection?.actionableFilmCount(for: model.ref.tmdbID) {
            metrics.append(.text(title: "COLLECTION", value: "\(count)", caption: "Films"))
        }

        let genres = details.genres.filter { !$0.isEmpty }
        if let primary = genres.first {
            let remaining = genres.count - 2
            let caption = genres.dropFirst().first.map { secondary in
                remaining > 0 ? "\(secondary) + \(remaining) more" : secondary
            }
            metrics.append(.text(title: "GENRE", value: primary, caption: caption))
        }

        return metrics
    }

    @ViewBuilder
    private func metadataSection(_ details: MediaDetails, rail: DetailRailLayout,
                                 onCollectionTap: @escaping () -> Void) -> some View {
        let primaryMetrics = detailMetrics(for: details)
        let rating = model.supplementaryDetails?.certification
        let certification = rating.flatMap {
            $0.isEmpty ? nil : DetailMetric.text(title: "RATING", value: $0, caption: "Content")
        }
        let metrics = primaryMetrics + (certification.map { [$0] } ?? [])
        // The optional rating stays at the end and never changes existing column widths.
        let dividerWidth: CGFloat = 25
        let availableWidth = metadataWidth - CGFloat(max(0, primaryMetrics.count - 1)) * dividerWidth
        let columnWidth = primaryMetrics.count < 3 && !dynamicTypeSize.isAccessibilitySize
            ? max(0, availableWidth) / CGFloat(max(1, primaryMetrics.count))
            : 0

        if !metrics.isEmpty {
            DetailRailCarousel(rail: rail, detailInset: Layout.horizontalInset) {
                HStack(alignment: .center, spacing: 0) {
                    ForEach(primaryMetrics) { metric in
                        if metric.id != primaryMetrics.first?.id { metricDivider }
                        if case let .text(title, count, _) = metric, title == "COLLECTION" {
                            Button(action: onCollectionTap) {
                                detailMetric(metric)
                                    .frame(minWidth: columnWidth)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Collection, \(count) films")
                            .accessibilityHint("Scrolls to the collection")
                            .accessibilityIdentifier("movie-collection-metric")
                        } else {
                            detailMetric(metric)
                                .frame(minWidth: columnWidth)
                        }
                    }
                    if let certification {
                        if !primaryMetrics.isEmpty { metricDivider }
                        detailMetric(certification)
                            .frame(minWidth: columnWidth)
                    }
                }
                .padding(.vertical, 12)
                // The rules belong to the moving content, not the scroll viewport.
                .overlay(alignment: .top) { Divider().allowsHitTesting(false).accessibilityHidden(true) }
                .overlay(alignment: .bottom) { Divider().allowsHitTesting(false).accessibilityHidden(true) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { metadataWidth = $0 }
        }
    }

    @ViewBuilder
    private func detailMetric(_ entry: DetailMetric) -> some View {
        switch entry {
        case let .audienceRating(rating, ratingCount):
            VStack(spacing: 4) {
                HStack(spacing: 3) {
                    if let ratingCount {
                        Text(ratingCount, format: .number.notation(.compactName))
                        Text("RATINGS")
                    } else {
                        Text("RATING")
                    }
                }
                .font(.caption.bold())

                Text(String(format: "%.1f", rating))
                    .font(.title3.bold())
                    .fontDesign(.rounded)
                    .monospacedDigit()

                Text("TMDb")
                    .font(.caption)
            }
            .foregroundStyle(.gray)
            .fixedSize(horizontal: true, vertical: false)

        case let .text(title, value, caption):
            metric(title: title, value: value, caption: caption)
        }
    }

    // MARK: - Overview Section
    @ViewBuilder
    private func overviewSection(_ details: MediaDetails, alwaysExpanded: Bool) -> some View {
        if let overview = details.overview, !overview.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Overview")
                    .font(.title3.bold())

                Text(overview)
                    .font(.callout)
                    .foregroundStyle(alwaysExpanded ? Color.primary.opacity(0.94) : Color.secondary)
                    .lineLimit(alwaysExpanded || model.overviewExpanded ? nil : 3)
                    .truncationMode(.tail)
                    .overlay(alignment: .topLeading) {
                        if !alwaysExpanded {
                            Text(overview)
                                .font(.callout)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .onNumberOfLinesChange { overviewFullLines = $0 }
                                .opacity(0)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !alwaysExpanded, !model.overviewExpanded, overviewFullLines > 3 {
                            let lineHeight = UIFont.preferredFont(forTextStyle: .callout).lineHeight
                            HStack(spacing: 0) {
                                LinearGradient(
                                    colors: [.clear, Color(.systemBackground)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: 75, height: lineHeight)
                                .allowsHitTesting(false)

                                Button("more") {
                                    withAnimation(.snappy) {
                                        model.overviewExpanded = true
                                    }
                                }
                                .font(.caption.bold())
                                .background(Color(.systemBackground).frame(height: lineHeight))
                            }
                        }
                    }

                if !alwaysExpanded, model.overviewExpanded {
                    Button("less") {
                        withAnimation(.snappy) {
                            model.overviewExpanded = false
                        }
                    }
                    .font(.caption.bold())
                }
            }
        }
    }

    // MARK: - Where to Watch Section
    @ViewBuilder
    private func whereToWatchSection(rail: DetailRailLayout) -> some View {
        if let availability = model.supplementaryDetails?.watchAvailability {
            let options = availability.stream.map { ($0, "Stream") }
                + availability.rent.map { ($0, "Rent") }
                + availability.buy.map { ($0, "Buy") }

            if !options.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Where to Watch")
                            .font(.title3.bold())

                        if let link = availability.link {
                            Link("JustWatch", destination: link)
                                .font(.caption2.weight(.medium))
                                .accessibilityLabel("Availability provided by JustWatch, view all options")
                        } else {
                            Text("JustWatch")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Availability provided by JustWatch")
                        }
                    }

                    DetailRailCarousel(rail: rail, detailInset: Layout.horizontalInset) {
                        LazyHStack(spacing: 12) {
                            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                                WatchProviderTile(
                                    provider: option.0,
                                    availabilityLabel: option.1
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Seasons Section
    @ViewBuilder
    private func seasonsSection(_ details: MediaDetails, rail: DetailRailLayout) -> some View {
        if case let .show(show) = details {
            let seasons = show.seasons
                .filter { $0.seasonNumber >= 0 }
                .sorted(by: seasonSort)

            if !seasons.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    seasonPicker(seasons, rail: rail)

                    if let seasonNumber = model.expandedSeason,
                       seasons.contains(where: { $0.seasonNumber == seasonNumber }) {
                        Divider()

                        LazyVStack(alignment: .leading, spacing: 8) {
                            seasonEpisodeRows(seasonNumber)
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.bottom, 24)
                .task(id: [model.expandedSeason, seasonRetry]) {
                    guard let seasonNumber = model.expandedSeason else { return }
                    await model.loadSeason(seasonNumber)
                }
            }
        }
    }

    private var pickerAccent: Color? {
        isEmbedded ? wideBackdropArtwork?.pickerSelectionTint(for: colorScheme) : nil
    }

    private var pickerWatchedTint: Color {
        // Use the deeper shade from the same poster to keep the white glyph legible.
        (isEmbedded ? wideBackdropArtwork?.pickerSelectionTint(for: .light) : nil) ?? .accentColor
    }

    private func seasonPicker(_ seasons: [ShowDetails.Season], rail: DetailRailLayout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Seasons")
                .font(.title3.bold())

            ScrollViewReader { proxy in
                DetailRailCarousel(rail: rail, detailInset: Layout.horizontalInset) {
                    LazyHStack(spacing: 12) {
                        ForEach(seasons) { season in
                            Button {
                                model.toggleSeason(season.seasonNumber)
                            } label: {
                                VStack(spacing: 8) {
                                    PosterImage(path: season.posterPath)

                                Text(displayTitle(for: season))
                                    .font(.headline)
                                        .lineLimit(1)

                                    if let episodeCount = season.episodeCount {
                                        Text("\(episodeCount) episodes")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    }

                                    if model.expandedSeason == season.seasonNumber {
                                        Capsule()
                                            .fill(pickerAccent ?? Color.accentColor)
                                            .frame(width: 28, height: 3)
                                            .matchedGeometryEffect(
                                                id: "seasonIndicator",
                                                in: seasonIndicatorNamespace
                                            )
                                    } else {
                                        Color.clear.frame(height: 3)
                                    }
                                }
                                .frame(width: 110)
                                .padding(.top, 2)
                            }
                            .buttonStyle(.plain)
                            .id(season.seasonNumber)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .onAppear {
                    if let seasonNumber = model.expandedSeason {
                        proxy.scrollTo(seasonNumber, anchor: .center)
                    }
                }
                .onChange(of: model.expandedSeason) { _, seasonNumber in
                    if let seasonNumber {
                        withAnimation(.snappy) {
                            proxy.scrollTo(seasonNumber, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func seasonEpisodeRows(_ seasonNumber: Int) -> some View {
        if let episodes = model.episodesBySeason[seasonNumber], !episodes.isEmpty {
            ForEach(episodes) { episode in
                episodeRow(episode)
                    .id(episode.ref.key)
            }
        } else if let error = model.seasonErrors[seasonNumber] {
            RecoveryNotice(message: error) { seasonRetry += 1 }
        } else if model.episodesBySeason[seasonNumber] != nil {
            Text("No episodes available.")
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading episodes…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func episodeRow(_ episode: EpisodeDetails) -> some View {
        let isSelected = episode.ref.key == embeddedEpisode?.key
        let selectionTint = pickerAccent ?? Color.primary
        return VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                if let onEpisodeSelection {
                    Button {
                        onEpisodeSelection(episode)
                    } label: {
                        episodeRowLabel(episode)
                            .padding(6)

                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("show-pane-episode-\(episode.seasonNumber)-\(episode.episodeNumber)")
                } else if usesNativeArtworkCrossfade, let openArtworkDetail {
                    Button {
                        openArtworkDetail(ArtworkDetailRoute(destination: .episode(episode.ref)))
                    } label: {
                        episodeRowLabel(episode)
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        EpisodeView(ref: episode.ref, onClose: onClose)
                            .navigationTransition(.zoom(sourceID: episode.ref, in: episodeNavigation))
                    } label: {
                        episodeRowLabel(episode)
                    }
                    .buttonStyle(.plain)
                }

                if let airDate = episode.airDate, airDate > Date() {
                    releaseCountdown(for: airDate)
                } else {
                    let isWatched = model.isEpisodeWatched(episode)
                    EpisodeWatchButton(isWatched: isWatched, watchedTint: pickerWatchedTint) {
                        Haptics.notification(.success)
                        Task { await model.requestToggleEpisodeWatched(episode) }
                    }
                    .accessibilityLabel("\(isWatched ? "Mark unwatched" : "Mark watched"), Season \(episode.seasonNumber) Episode \(episode.episodeNumber)")
                }
            }
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(selectionTint.opacity(colorScheme == .dark ? 0.17 : 0.12))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            Divider()
                .padding(.leading, 130)
        }
    }

    private func episodeRowLabel(_ episode: EpisodeDetails) -> some View {
        HStack(alignment: .center, spacing: 12) {
            EpisodeStillImage(path: episode.stillPath)
                .matchedTransitionSource(id: episode.ref, in: episodeNavigation)

            VStack(alignment: .leading, spacing: 4) {
                Text("E\(episode.episodeNumber) • \(episode.name)")
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.tail)

                if let airDate = episode.airDate {
                    Text(airDate.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    // MARK: - Movie Collection
    @ViewBuilder
    private func collectionSection(rail: DetailRailLayout) -> some View {
        if let collection = model.movieCollection {
            let parts = collection.otherMovies(excluding: model.ref.tmdbID)
            if !parts.isEmpty {
                let today = DateFormatters.tmdbYMD.string(from: .now)
                VStack(alignment: .leading, spacing: 12) {
                    Text(collection.name.isEmpty ? "Collection" : collection.name)
                        .font(.title3.bold())
                        .accessibilityIdentifier("movie-collection-heading")
                    DetailRailCarousel(rail: rail, detailInset: Layout.horizontalInset) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(parts) { part in
                                movieRailTile(part, today: today,
                                              watched: model.watchedCollectionParts.contains(part.id),
                                              section: "collection")
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func movieRailTile(_ part: MovieCollection.Part, today: String, watched: Bool,
                               section: String) -> some View {
        let release = part.releaseLabel(today: today)
        let isCollection = section == "collection"
        let label = VStack(alignment: isCollection ? .center : .leading, spacing: 5) {
            PosterImage(path: part.posterPath, width: 100)
                .overlay(alignment: .topTrailing) {
                    if isCollection, let releaseDay = part.releaseDay {
                        Text(String(releaseDay.prefix(4)))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(3)
                            .glassEffect()
                            .padding(3)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isCollection, watched {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.primary)
                            .padding(4)
                            .glassEffect()
                            .padding(3)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            if isCollection {
                Text(part.title)
                    .font(.caption)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                Text(part.title).font(.caption).lineLimit(2)
                Text(release).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 100, alignment: isCollection ? .center : .leading)

        Group {
            if usesNativeArtworkCrossfade, let openArtworkDetail {
                Button {
                    openArtworkDetail(ArtworkDetailRoute(destination: .media(part.mediaID)))
                } label: { label }
            } else {
                NavigationLink {
                    MediaDetailView(ref: part.mediaID, fadesInFromPoster: true)
                } label: { label }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel([part.title, release, watched ? "Watched" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("movie-\(section)-part-\(part.id)")
    }

    @ViewBuilder
    private func moreLikeThisSection(rail: DetailRailLayout) -> some View {
        if model.allowsMovieRecommendations {
            if !model.recommendedMovies.isEmpty {
                let today = DateFormatters.tmdbYMD.string(from: .now)
                VStack(alignment: .leading, spacing: 12) {
                    Text("More Like This")
                        .font(.title3.bold())
                        .accessibilityIdentifier("movie-recommendations-heading")
                    DetailRailCarousel(rail: rail, detailInset: Layout.horizontalInset) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(model.recommendedMovies) { part in
                                movieRailTile(part, today: today, watched: false, section: "recommendation")
                            }
                        }
                    }
                }
            } else if !approachedRecommendations {
                Color.clear
                    .frame(height: 2)
                    .accessibilityHidden(true)
                    .onScrollVisibilityChange(threshold: 0.5) { isVisible in
                        if isVisible { approachedRecommendations = true }
                    }
            }
        }
    }

    // MARK: - Credits Section
    @ViewBuilder
    private func creditsSection(rail: DetailRailLayout) -> some View {
        if let credits = model.supplementaryDetails?.credits, !credits.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cast & Crew")
                    .font(.title3.bold())

                DetailRailCarousel(rail: rail, detailInset: Layout.horizontalInset) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(credits) { credit in
                            NavigationLink {
                                PersonDetailView(personID: credit.id, name: credit.name)
                            } label: {
                                MediaCreditCard(
                                    name: credit.name,
                                    subtitle: credit.subtitle,
                                    profilePath: credit.profilePath
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows details about \(credit.name)")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers
    @ViewBuilder
    private func releaseCountdown(for date: Date) -> some View {
        let now = Date()
        if date > now {
            let calendar = Calendar.current
            let dayCount = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: now),
                to: calendar.startOfDay(for: date)
            ).day ?? 0

            if dayCount >= 1 {
                countdown(value: dayCount, unit: dayCount == 1 ? "day" : "days")
            } else {
                let hourCount = max(1, calendar.dateComponents([.hour], from: now, to: date).hour ?? 0)
                countdown(value: hourCount, unit: hourCount == 1 ? "hour" : "hours")
            }
        }
    }

    private func countdown(value: Int, unit: String) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.headline.weight(.semibold))
            Text(unit)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 34)
    }

    private var metricDivider: some View {
        Divider()
            .frame(height: dynamicTypeSize.isAccessibilitySize ? 120 : 42)
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 20 : 12)
    }

    private func metric(title: String, value: String, caption: String?) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.bold())
                .fontDesign(.rounded)
                .lineLimit(1)
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 12 : 0)
    }

    private func displayTitle(for season: ShowDetails.Season) -> String {
        if !season.name.isEmpty {
            return season.name
        }
        return season.seasonNumber == 0 ? "Specials" : "Season \(season.seasonNumber)"
    }

    private func seasonSort(_ lhs: ShowDetails.Season, _ rhs: ShowDetails.Season) -> Bool {
        switch (lhs.seasonNumber, rhs.seasonNumber) {
        case (0, 0):
            return lhs.id < rhs.id
        case (0, _):
            return false
        case (_, 0):
            return true
        default:
            return lhs.seasonNumber < rhs.seasonNumber
        }
    }
}

// MARK: - Previews
#Preview("Show") {
    let container = AppContainer.tmdbSandboxPreview()

    NavigationStack {
        MediaDetailView(
            ref: MediaID(kind: .show, id: 110492)
        )
    }
    .environment(container)
    .environment(container.session)
    .environment(container.router)
    .modelContainer(container.persistence.modelContainer)
}

#Preview("Movie") {
    let container = AppContainer.tmdbSandboxPreview()

    NavigationStack {
        MediaDetailView(
            ref: MediaID(kind: .movie, id: 1726)
        )
    }
    .environment(container)
    .environment(container.session)
    .environment(container.router)
    .modelContainer(container.persistence.modelContainer)
}

#Preview("Sheet") {
    @Previewable @State var showSheet = true
    let container = AppContainer.tmdbSandboxPreview()

    Color.clear
        .background(Color.gray)
        .sheet(isPresented: $showSheet) {
            NavigationStack {
                MediaDetailView(
                    ref: MediaID(kind: .show, id: 110492),
                    onClose: { showSheet = false }
                )
            }
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
}

// MARK: - Media IDs

// MARK: Shows
// GoT: 1399
// Wednesday: 119051
// Peacemaker: 110492

// MARK: Movies
// Iron Man: 1726
// Superman: 1061474
// How to Train Your Dragon: 1087192
