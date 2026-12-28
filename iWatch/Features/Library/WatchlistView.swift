import SwiftUI
import Observation
import SwiftData

// MARK: - Watchlist State

@MainActor
@Observable
private final class WatchlistScreenModel {
    let kind: MediaKind
    private let repository: LibraryRepository
    private let session: AppSession

    var movieItems: [LibraryMovieItem] = []
    var showItems: [LibraryShowItem] = []
    var isLoading = true
    var errorText: String?
    private(set) var markingShowIDs: Set<Int> = []
    private var continueWatchingOrder: [Int] = []
    private var loadedRevision: Int?
    private var loadingToken: UUID?

    init(
        kind: MediaKind,
        repository: LibraryRepository,
        session: AppSession,
        initialShowItems: [LibraryShowItem] = [],
        initialRevision: Int? = nil
    ) {
        self.kind = kind
        self.repository = repository
        self.session = session
        self.showItems = initialShowItems
        self.continueWatchingOrder = initialShowItems.map(\.id)
        self.loadedRevision = initialRevision
        self.isLoading = initialRevision == nil
        if kind == .movie, let saved = repository.savedMovieLibraryItems() {
            self.movieItems = saved.filter(\.isInWatchlist)
            self.isLoading = false
        }
    }

    func load(revision: Int, forceRefresh: Bool = false) async {
        guard forceRefresh || loadedRevision != revision else { return }
        let token = UUID()
        loadingToken = token
        isLoading = loadedRevision == nil && movieItems.isEmpty && showItems.isEmpty
        defer { if loadingToken == token { isLoading = false } }

        do {
            if kind == .movie {
                let loaded = try await repository.movieLibraryItems(revision: revision, forceRefresh: forceRefresh)
                    .filter(\.isInWatchlist)
                try Task.checkCancellation()
                guard loadingToken == token, session.libraryRevision == revision else { return }
                movieItems = loaded
            } else {
                let items = try await repository.showLibrarySnapshot(revision: revision, forceRefresh: forceRefresh).continueWatching
                try Task.checkCancellation()
                guard loadingToken == token, session.libraryRevision == revision else { return }
                for item in items where !continueWatchingOrder.contains(item.id) {
                    continueWatchingOrder.append(item.id)
                }
                showItems = items.sorted {
                    (continueWatchingOrder.firstIndex(of: $0.id) ?? .max) <
                    (continueWatchingOrder.firstIndex(of: $1.id) ?? .max)
                }
            }
            loadedRevision = revision
            errorText = nil
        } catch {
            guard loadingToken == token, !error.isCancelled else { return }
            errorText = UserFacingError.message(for: error, context: .library)
        }
    }

    var availableMovies: [LibraryMovieItem] { movieItems.filter { !$0.isCatalogUnavailable } }
    var unavailableMovies: [LibraryMovieItem] { movieItems.filter(\.isCatalogUnavailable) }

    func recheckKnownCatalogEntries() async {
        guard kind == .movie else { return }
        await repository.recheckKnownSavedMovieCatalog(movieItems)
    }

    func retryCatalog(_ item: LibraryMovieItem) async throws {
        _ = try await repository.mediaDetails(for: item.mediaID, forceRefresh: true)
        await load(revision: session.libraryRevision, forceRefresh: true)
    }

    func removeUnavailableMovie(_ item: LibraryMovieItem) async throws {
        try await repository.setWatchlist(false, for: item.mediaID)
        session.markLibraryUpdated(syncIfConnected: true)
        await load(revision: session.libraryRevision, forceRefresh: true)
    }

    var title: String { kind == .movie ? "Watchlist" : "Continue Watching" }

    func markNextEpisodeWatched(
        for item: LibraryShowItem, showsFeedback: Bool = false, onSaved: () -> Void = {}
    ) async {
        guard let next = item.progress.nextEpisode,
              markingShowIDs.insert(item.id).inserted else { return }
        defer { markingShowIDs.remove(item.id) }
        do {
            let eventID = try await repository.addWatchEvent(
                for: MediaID(kind: .episode, id: next.tmdbID, traktID: next.traktID),
                watchedAt: Date(), allowRewatch: false
            )
            if eventID != nil { onSaved() }
            if showsFeedback, let eventID {
                session.showEpisodeWatchSuccess(showTitle: item.title, season: next.season,
                    episode: next.episode, undo: { [self] in
                        do {
                            try await repository.removeWatchEvent(eventID: eventID)
                            session.markLibraryUpdated(syncIfConnected: true)
                            await load(revision: session.libraryRevision)
                        } catch {
                            errorText = UserFacingError.message(for: error, context: .action)
                        }
                    })
            }
            session.markLibraryUpdated(syncIfConnected: true)
            let revision = session.libraryRevision
            let updated = try? await repository.showLibraryItem(for: item.id)
            guard session.libraryRevision == revision, loadedRevision != revision else { return }
            if let updated, let index = showItems.firstIndex(where: { $0.id == item.id }) {
                if updated.lifecycle == .watching {
                    showItems[index] = updated
                } else {
                    showItems.remove(at: index)
                }
            } else {
                await load(revision: revision)
            }
        } catch {
            errorText = UserFacingError.message(for: error, context: .action)
        }
    }

    func markMovieWatched(_ item: LibraryMovieItem, showsFeedback: Bool = false) async {
        do {
            try await repository.addWatchEvent(for: item.mediaID, watchedAt: Date(), allowRewatch: false)
            if showsFeedback {
                session.showMovieWatchSuccess(title: item.title, isRewatch: item.isWatched)
            }
            session.markLibraryUpdated(syncIfConnected: true)
            loadedRevision = nil
            await load(revision: session.libraryRevision)
        } catch {
            errorText = error.localizedDescription
        }
    }

    func stopWatching(_ item: LibraryShowItem) async {
        do {
            try await repository.setShowDisposition(.stopped, for: item.mediaID)
            session.markLibraryUpdated(syncIfConnected: true)
            loadedRevision = nil
            await load(revision: session.libraryRevision)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Watchlist Screen

struct WatchlistView: View {
    let kind: MediaKind
    let initialShowItems: [LibraryShowItem]
    let initialRevision: Int?

    @Environment(AppContainer.self) private var container
    @Environment(AppSession.self) private var session

    @State private var model: WatchlistScreenModel?

    init(
        kind: MediaKind,
        initialShowItems: [LibraryShowItem] = [],
        initialRevision: Int? = nil
    ) {
        self.kind = kind
        self.initialShowItems = initialShowItems
        self.initialRevision = initialRevision
    }

    var body: some View {
        Group {
            if let model {
                WatchlistBody(model: model)
            } else {
                ScrollView { LoadingPosterGrid(label: "Loading watchlist") }
                    .task {
                        let newModel = WatchlistScreenModel(
                            kind: kind,
                            repository: container.libraryRepository,
                            session: session,
                            initialShowItems: initialShowItems,
                            initialRevision: initialRevision
                        )
                        model = newModel
                    }
            }
        }
    }
}

// MARK: - Watchlist Content

private struct WatchlistBody: View {
    @Bindable var model: WatchlistScreenModel
    @Environment(AppSession.self) private var session

    @AppStorage(EnglishDubTracking.preferenceKey) private var prefersEnglishDubs = false
    @State private var dubReferenceDate = Date.now
    @State private var englishDub = EnglishDubScheduleState.shared

    private var visibleShowItems: [LibraryShowItem] {
        if prefersEnglishDubs {
            return model.showItems.filter {
                EnglishDubPresentation.futureDubDate(for: $0, among: model.showItems,
                                                     schedule: englishDub.schedule,
                                                     now: dubReferenceDate) == nil
            }
        }
        return model.showItems
    }

    var body: some View {
        ScrollView {
            if let errorText = model.errorText, !model.movieItems.isEmpty || !model.showItems.isEmpty {
                RecoveryNotice(message: errorText) {
                    Task { await model.load(revision: session.libraryRevision, forceRefresh: true) }
                }
            }
            if model.isLoading {
                LoadingPosterGrid(label: "Loading watchlist")
            } else if model.movieItems.isEmpty, model.showItems.isEmpty, let errorText = model.errorText {
                RetryUnavailableView(title: "Unable to Load Watchlist", message: errorText) {
                    Task { await model.load(revision: session.libraryRevision, forceRefresh: true) }
                }
            } else if model.kind == .movie, model.movieItems.isEmpty {
                ContentUnavailableView(
                    "Nothing to watch",
                    systemImage: "film",
                    description: Text("Add movies from Search to start tracking.")
                )
                .frame(maxWidth: .infinity, minHeight: 300)
                .padding(.top, 40)
            } else if model.kind == .show, visibleShowItems.isEmpty {
                ContentUnavailableView(
                    "You’re all caught up",
                    systemImage: "tv",
                    description: Text("No followed shows have a released unwatched episode.")
                )
                .frame(maxWidth: .infinity, minHeight: 300)
                .padding(.top, 40)
            } else {
                MediaPosterGrid { posterWidth in
                    if model.kind == .movie {
                        ForEach(model.availableMovies) { item in
                            MediaTile(
                                ref: item.mediaID,
                                title: item.title,
                                posterPath: item.posterPath,
                                showTitle: true,
                                posterWidth: posterWidth,
                                extraMenu: {
                                    Button {
                                        Haptics.notification(.success)
                                        Task { await model.markMovieWatched(item) }
                                    } label: {
                                        Label("Mark as Watched", systemImage: "checkmark.circle")
                                    }
                                }
                            )
                            .environment(\.movieCatalogEntryOrigin, .savedLibrary)
                            .frame(width: posterWidth)
                        }
                    } else {
                        ForEach(visibleShowItems) { item in
                            continueWatchingTile(item, posterWidth: posterWidth)
                            .accessibilityLabel(
                                item.progress.nextEpisode.map { "\(item.title), Season \($0.season) Episode \($0.episode), Continue Watching" }
                                    ?? item.title
                            )
                            .accessibilityIdentifier("continue-watching-grid-episode-\(item.id)")
                            .overlay(alignment: .topLeading) {
                                if let next = item.progress.nextEpisode {
                                    Text("S\(next.season) E\(next.episode)")
                                        .font(.caption2.bold())
                                        .padding(3)
                                        .glassEffect()
                                        .padding(3)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if item.progress.remainingReleased > 0 {
                                    SystemBadge(label: "\(item.progress.remainingReleased)", color: .red, height: 20)
                                        .offset(x: 8, y: -8)
                                }
                            }
                            .frame(width: posterWidth)
                            .overlay(alignment: .topTrailing) {
                                if let next = item.progress.nextEpisode {
                                    QuickEpisodeWatchButton(showTitle: item.title, season: next.season,
                                        episode: next.episode, isWorking: model.markingShowIDs.contains(item.id)) { onSaved in
                                            await model.markNextEpisodeWatched(for: item, showsFeedback: true, onSaved: onSaved)
                                        }
                                        .padding(.top, posterWidth / PosterImage.aspectRatio - 44)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 12)
                if model.kind == .movie {
                    UnavailableMoviesSection(items: model.unavailableMovies, retry: model.retryCatalog,
                                             remove: model.removeUnavailableMovie)
                }
            }
        }
        .task(id: prefersEnglishDubs) {
            guard model.kind == .show else { return }
            dubReferenceDate = .now
            await englishDub.refresh(preferred: prefersEnglishDubs)
            guard prefersEnglishDubs else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                dubReferenceDate = .now
                await englishDub.refresh(preferred: true)
            }
        }
        .artworkDetailNavigation()
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: session.libraryRevision) {
            await model.load(revision: session.libraryRevision)
            await model.recheckKnownCatalogEntries()
        }
    }

    // MARK: Show Actions

    @ViewBuilder
    private func continueWatchingTile(_ item: LibraryShowItem, posterWidth: CGFloat) -> some View {
        if let next = item.progress.nextEpisode {
            let episodeRef = EpisodeRef(
                showId: item.mediaID.tmdbID,
                showTraktID: item.mediaID.traktID,
                season: next.season,
                episode: next.episode,
                tmdbID: next.tmdbID,
                traktID: next.traktID
            )

            MediaTile(
                ref: item.mediaID,
                title: item.title,
                posterPath: item.posterPath,
                showTitle: true,
                showsWatchlistAction: false,
                posterWidth: posterWidth,
                transitionID: .episode(episodeRef),
                preparesEpisodePicker: true,
                destination: { EpisodeView(ref: episodeRef) },
                extraMenu: { continueWatchingMenu(for: item) }
            )
        } else {
            MediaTile(
                ref: item.mediaID,
                title: item.title,
                posterPath: item.posterPath,
                showTitle: true,
                showsWatchlistAction: false,
                posterWidth: posterWidth,
                extraMenu: { continueWatchingMenu(for: item) }
            )
        }
    }

    @ViewBuilder
    private func continueWatchingMenu(for item: LibraryShowItem) -> some View {
        if item.progress.nextEpisode != nil {
            ArtworkMediaDetailLink(ref: item.mediaID) {
                Label("Go to Show", systemImage: "info.circle")
            }
            Divider()
            Button {
                Task { await model.markNextEpisodeWatched(for: item, showsFeedback: true) }
            } label: {
                Label("Mark as Watched", systemImage: "checkmark.circle")
            }
        }
        Button {
            Haptics.notification(.success)
            Task { await model.stopWatching(item) }
        } label: {
            Label("Stop Watching", systemImage: "stop.circle")
        }
    }
}

// MARK: - Previews

#Preview("Movie Watchlist") {
    WatchlistPreview(mode: .movies)
}

#Preview("Continue Watching") {
    WatchlistPreview(mode: .shows)
}

#Preview("Empty Watchlist") {
    WatchlistPreview(mode: .empty)
}

// MARK: - Preview Support

private enum WatchlistPreviewFixtures {
    static let movies = [
        LibraryMovieItem(
            mediaID: MediaID(kind: .movie, id: 401),
            title: "The Long Way Home",
            posterPath: nil,
            releaseDate: .now,
            listedAt: .now,
            isInWatchlist: true,
            playCount: 0,
            lastWatchedAt: nil
        ),
        LibraryMovieItem(
            mediaID: MediaID(kind: .movie, id: 402),
            title: "Midnight Signal",
            posterPath: nil,
            releaseDate: .now,
            listedAt: .now,
            isInWatchlist: true,
            playCount: 0,
            lastWatchedAt: nil
        )
    ]

    static let shows = [
        show(id: 501, title: "Northern Lights", season: 2, episode: 4, remaining: 3),
        show(id: 502, title: "Foundation", season: 1, episode: 8, remaining: 1)
    ]

    private static func show(
        id: Int,
        title: String,
        season: Int,
        episode: Int,
        remaining: Int
    ) -> LibraryShowItem {
        LibraryShowItem(
            mediaID: MediaID(kind: .show, id: id),
            title: title,
            posterPath: nil,
            status: ShowStatusSnapshot(bucket: .airing, nextAirDate: .now),
            progress: ShowProgress(
                watchedEpisodeKeys: [],
                watchedCount: episode - 1,
                totalEpisodes: episode + remaining,
                remainingReleased: remaining,
                nextEpisode: ShowProgress.NextEpisode(
                    tmdbID: id * 10,
                    traktID: nil,
                    season: season,
                    episode: episode,
                    airDate: .now,
                    airedAt: nil
                ),
                nextUpcomingEpisode: nil,
                mostRecentWatchedSeason: season
            ),
            isInWatchlist: true,
            disposition: .active,
            listedAt: .now,
            lastWatchedAt: .now,
            needsProgressEnrichment: false
        )
    }
}

private struct WatchlistPreview: View {
    enum Mode: Equatable {
        case movies
        case shows
        case empty
    }

    private let container: AppContainer
    @State private var model: WatchlistScreenModel

    init(mode: Mode) {
        let container = AppContainer.preview()
        let kind: MediaKind = mode == .shows ? .show : .movie
        let model = WatchlistScreenModel(
            kind: kind,
            repository: container.libraryRepository,
            session: container.session,
            initialShowItems: mode == .shows ? WatchlistPreviewFixtures.shows : [],
            initialRevision: container.session.libraryRevision
        )
        if mode == .movies {
            model.movieItems = WatchlistPreviewFixtures.movies
        }
        self.container = container
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            WatchlistBody(model: model)
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
    }
}

/// Separate from actionable movie grids and watch history. Opening is a
/// catalog lookup only; removal goes through the regular Watchlist command.
struct UnavailableMoviesSection: View {
    let items: [LibraryMovieItem]
    let retry: (LibraryMovieItem) async throws -> Void
    let remove: (LibraryMovieItem) async throws -> Void

    @State private var selectedForRemoval: LibraryMovieItem?
    @State private var working: Int?
    @State private var note: String?

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Unavailable")
                    .font(.title3.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("saved-movies-unavailable")
                Text("These movies are still saved. The catalog no longer returns their details.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 12) {
                        PosterImage(path: item.posterPath, width: 44)
                        VStack(alignment: .leading, spacing: 8) {
                            NavigationLink {
                                MediaDetailView(ref: item.mediaID, movieCatalogSelection: MovieCatalogSelection(
                                    origin: .savedLibrary, title: item.title, posterPath: item.posterPath
                                ))
                            } label: {
                                Text(item.title).font(.headline)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("unavailable-movie-\(item.id)")
                            HStack {
                                Button("Retry") { Task { await run(retry, for: item) } }
                                    .accessibilityLabel("Retry \(item.title)")
                                Button("Remove", role: .destructive) { selectedForRemoval = item }
                                    .accessibilityLabel("Remove \(item.title)")
                            }
                            .buttonStyle(.bordered)
                            .disabled(working != nil)
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .confirmationDialog(
                "Remove from Watchlist?",
                isPresented: Binding(get: { selectedForRemoval != nil }, set: { if !$0 { selectedForRemoval = nil } }),
                titleVisibility: .visible, presenting: selectedForRemoval
            ) { item in
                Button("Remove from Watchlist", role: .destructive) { Task { await run(remove, for: item) } }
            } message: { item in
                Text(item.title)
            }
        }
    }

    private func run(_ action: (LibraryMovieItem) async throws -> Void, for item: LibraryMovieItem) async {
        guard working == nil else { return }
        working = item.id
        note = nil
        defer { working = nil }
        do {
            try await action(item)
        } catch {
            guard !error.isCancelled else { return }
            note = UserFacingError.message(for: error, context: .details)
        }
    }
}
