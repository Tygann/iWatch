import SwiftUI
import Observation
import SwiftData
import UIKit

enum MovieSortOption: String, CaseIterable, Identifiable {
    case recentActivity
    case title
    case releaseDate

    var id: Self { self }

    var label: String {
        switch self {
        case .recentActivity: "Recent Activity"
        case .title: "Title"
        case .releaseDate: "Release Date"
        }
    }
}

enum MovieSortDirection: String, CaseIterable, Identifiable {
    case ascending
    case descending

    var id: Self { self }
}

enum MovieLibrarySection {
    case watchlist
    case watched
}

enum MovieLibrarySorter {
    static func sort(
        _ items: [LibraryMovieItem],
        by option: MovieSortOption,
        direction: MovieSortDirection,
        section: MovieLibrarySection
    ) -> [LibraryMovieItem] {
        // Resolve civil days once, rather than once per sort comparison.
        let releaseDates = option == .releaseDate
            ? Dictionary(items.map { ($0.id, $0.verifiedReleaseDate ?? $0.releaseDate) }, uniquingKeysWith: { first, _ in first })
            : [:]
        return items.sorted { lhs, rhs in
            switch option {
            case .recentActivity:
                let lhsDate = activityDate(for: lhs, in: section)
                let rhsDate = activityDate(for: rhs, in: section)
                if lhsDate != rhsDate {
                    return ordered(lhsDate, before: rhsDate, direction: direction)
                }
            case .title:
                let comparison = lhs.title.localizedStandardCompare(rhs.title)
                if comparison != .orderedSame {
                    return direction == .ascending
                        ? comparison == .orderedAscending
                        : comparison == .orderedDescending
                }
            case .releaseDate:
                let lhsDate = releaseDates[lhs.id] ?? nil
                let rhsDate = releaseDates[rhs.id] ?? nil
                if lhsDate != rhsDate {
                    return orderedKnownDatesFirst(
                        lhsDate,
                        before: rhsDate,
                        direction: direction
                    )
                }
            }

            let titleComparison = lhs.title.localizedStandardCompare(rhs.title)
            if titleComparison != .orderedSame {
                return titleComparison == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private static func activityDate(
        for item: LibraryMovieItem,
        in section: MovieLibrarySection
    ) -> Date? {
        switch section {
        case .watchlist: item.listedAt
        case .watched: item.lastWatchedAt
        }
    }

    private static func ordered(
        _ lhs: Date?,
        before rhs: Date?,
        direction: MovieSortDirection
    ) -> Bool {
        orderedKnownDatesFirst(lhs, before: rhs, direction: direction)
    }

    private static func orderedKnownDatesFirst(
        _ lhs: Date?,
        before rhs: Date?,
        direction: MovieSortDirection
    ) -> Bool {
        switch (lhs, rhs) {
        case let (lhs?, rhs?):
            return direction == .ascending ? lhs < rhs : lhs > rhs
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return false
        }
    }
}

// MARK: - Movies State

@MainActor
@Observable
final class MoviesScreenModel {
    private let repository: LibraryRepository
    private let session: AppSession
    private let loadItems: @MainActor (Int, Bool) async throws -> [LibraryMovieItem]

    var items: [LibraryMovieItem] = []
    var isShowingSavedSnapshot = false
    var isLoading = false
    var isEnriching = false
    var errorText: String?
    private var loadToken: UUID?
    private var loadedRevision: Int?
    private var enrichedRevision: Int?

    init(repository: LibraryRepository, session: AppSession,
         loadItems: (@MainActor (Int, Bool) async throws -> [LibraryMovieItem])? = nil) {
        self.repository = repository
        if let saved = repository.savedMovieLibraryItems() {
            self.items = saved
            self.isShowingSavedSnapshot = true
        }
        self.session = session
        self.loadItems = loadItems ?? { revision, force in
            try await repository.movieLibraryItems(revision: revision, forceRefresh: force)
        }
    }

    func load(revision: Int, forceRefresh: Bool = false) async {
        guard forceRefresh || loadedRevision != revision else { return }
        let token = UUID()
        loadToken = token
        let shouldShowLoading = items.isEmpty
        if shouldShowLoading { isLoading = true }
        defer {
            if loadToken == token { isLoading = false }
        }

        do {
            let loaded = try await loadItems(revision, forceRefresh)
            try Task.checkCancellation()
            guard loadToken == token else { return }
            items = loaded
            isShowingSavedSnapshot = false
            loadedRevision = revision
            errorText = nil
        } catch {
            guard loadToken == token, !error.isCancelled else { return }
            errorText = UserFacingError.message(for: error, context: .library)
        }
    }

    func enrichMissingMetadata() async {
        let revision = session.libraryRevision
        guard !isEnriching, enrichedRevision != revision else { return }
        isEnriching = true
        defer {
            isEnriching = false
            if !Task.isCancelled {
                enrichedRevision = revision
            }
        }

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_MOVIE_RELEASE_GROUPS") { return }
        #endif
        let needsRegionalDates = watchlistItems.filter {
            ($0.releaseCalendar == nil ||
                ($0.verifiedReleaseDate == nil && ($0.releaseStatus == nil || $0.releaseStatus == .unreleased)))
                && repository.shouldEnrichMovieArtwork($0.mediaID)
        }
        // Backfill upcoming or unknown dates first inside the existing batch cap.
        let today = Calendar.current.startOfDay(for: .now)
        let relevant = needsRegionalDates.filter { ($0.verifiedReleaseDate ?? .distantFuture) >= today }
        let remaining = needsRegionalDates.filter { ($0.verifiedReleaseDate ?? .distantFuture) < today }
        let needsReleaseStatus = (relevant + remaining).map(\.mediaID)
        let releaseIDs = Set(needsReleaseStatus)
        let missing = items.filter {
            $0.posterPath == nil && !releaseIDs.contains($0.mediaID) && repository.shouldEnrichMovieArtwork($0.mediaID)
        }
        let releaseUpdated = await repository.refreshMissingMovieReleaseMetadata(for: needsReleaseStatus)
        for item in missing {
            guard !Task.isCancelled else { return }
            do {
                try await repository.enrichMetadata(for: item.mediaID)
            } catch {
                guard !error.isCancelled else { return }
                // Metadata is optional; keep the imported library usable if enrichment fails.
            }
        }
        if releaseUpdated || !missing.isEmpty {
            await load(revision: session.libraryRevision, forceRefresh: true)
        }
    }

    var watchlistItems: [LibraryMovieItem] {
        items
            .filter { $0.isInWatchlist && !$0.isCatalogUnavailable }
            .sorted { ($0.listedAt ?? .distantPast) > ($1.listedAt ?? .distantPast) }
    }

    var unavailableMovies: [LibraryMovieItem] {
        items.filter { $0.isInWatchlist && $0.isCatalogUnavailable }
    }

    func recheckKnownCatalogEntries() async {
        await repository.recheckKnownSavedMovieCatalog(items)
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

    var watchedItems: [LibraryMovieItem] {
        items
            .filter(\.isWatched)
            .sorted { ($0.lastWatchedAt ?? .distantPast) > ($1.lastWatchedAt ?? .distantPast) }
    }

    func markWatched(_ item: LibraryMovieItem, showsFeedback: Bool = false) async {
        do {
            try await repository.addWatchEvent(for: item.mediaID, watchedAt: Date(), allowRewatch: item.isWatched)
            if showsFeedback {
                session.showMovieWatchSuccess(title: item.title, isRewatch: item.isWatched)
            }
            session.markLibraryUpdated(syncIfConnected: true)
            await load(revision: session.libraryRevision)
        } catch {
            errorText = UserFacingError.message(for: error, context: .action)
        }
    }

    func markUnwatched(_ item: LibraryMovieItem) async {
        if let eventID = await repository.latestWatchEventID(for: item.mediaID) {
            do {
                try await repository.removeWatchEvent(eventID: eventID)
                session.markLibraryUpdated(syncIfConnected: true)
            await load(revision: session.libraryRevision)
            } catch {
                errorText = UserFacingError.message(for: error, context: .action)
            }
        }
    }
}

// MARK: - Movies Screen

struct MoviesView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppSession.self) private var session

    @State private var model: MoviesScreenModel?

    var body: some View {
        Group {
            if let model {
                MoviesViewBody(model: model)
            } else {
                ProgressView()
                    .task {
                        let newModel = MoviesScreenModel(repository: container.libraryRepository, session: session)
                        model = newModel
                    }
            }
        }
    }
}

// MARK: - Movies Content

private struct MoviesViewBody: View {
    @Bindable var model: MoviesScreenModel
    @Environment(AppSession.self) private var session
    @Environment(AppContainer.self) private var container
    @AppStorage(ArtworkNavigationStyle.storageKey) private var navigationStyle: ArtworkNavigationStyle = .automatic
    @State private var presentedMovie: PresentedMovie?

    private struct PresentedMovie: Identifiable {
        let item: LibraryMovieItem
        let posterWidth: CGFloat
        var id: LibraryMovieItem.ID { item.id }
    }

    private var usesMovieCover: Bool {
        guard #available(iOS 27.0, *), navigationStyle == .automatic else { return false }
        #if DEBUG
        // Preserve the dedicated native-push regression probes.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("UITEST_MODE"),
           arguments.contains("UITEST_MOVIE_INSTANT_PUSH") ||
           arguments.contains("UITEST_ARTWORK_RETURN_PREVIEW") { return false }
        #endif
        return true
    }

    private func movieCoverAction(_ item: LibraryMovieItem, posterWidth: CGFloat) -> (() -> Void)? {
        guard usesMovieCover else { return nil }
        return {
            guard presentedMovie == nil else { return }
            container.contentRepository.startSupplementaryDetails(
                for: item.mediaID, regionCode: ContentRepository.currentRegion
            )
            presentedMovie = PresentedMovie(item: item, posterWidth: posterWidth)
        }
    }


    @AppStorage("movieSortOption") private var sortOption = MovieSortOption.recentActivity
    @AppStorage("movieSortDirection") private var sortDirection = MovieSortDirection.descending

    private var sortedWatchlistItems: [LibraryMovieItem] {
        MovieLibrarySorter.sort(
            model.watchlistItems,
            by: sortOption,
            direction: sortDirection,
            section: .watchlist
        )
    }

    private var sortedWatchedItems: [LibraryMovieItem] {
        MovieLibrarySorter.sort(
            model.watchedItems,
            by: sortOption,
            direction: sortDirection,
            section: .watched
        )
    }

    var body: some View {
        NavigationStack {
            moviesContent
        }
    }

    // Keep the native title on a stable stack root, independent of the toolbar axis.
    private var moviesContent: some View {
        Group {
            if model.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.items.isEmpty, let errorText = model.errorText {
                RetryUnavailableView(title: "Unable to Load Movies", message: errorText) {
                    Task { await model.load(revision: session.libraryRevision, forceRefresh: true) }
                }
            } else if model.items.isEmpty {
                ContentUnavailableView(
                    "No movies yet",
                    systemImage: "film",
                    description: Text("Add movies to your Watchlist from Search.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if let errorText = model.errorText {
                        RecoveryNotice(message: errorText) {
                            Task { await model.load(revision: session.libraryRevision, forceRefresh: true) }
                        }
                    }
                    let now = Date.now
                    let calendar = Calendar.current
                    let groups = MovieWatchlistReleaseGroups(items: sortedWatchlistItems, now: now, calendar: calendar)
                    releaseRow("Coming Up", items: groups.comingUp, now: now, calendar: calendar, isComingUp: true)
                    toWatchSection(items: groups.toWatch)
                    releaseRow("Unknown Release", items: groups.unknown, now: now, calendar: calendar)
                    watchedSection
                    UnavailableMoviesSection(items: model.unavailableMovies, retry: model.retryCatalog,
                                             remove: model.removeUnavailableMovie)
                }
            }
        }
        .artworkDetailNavigation()
        .fullScreenCover(item: $presentedMovie) { presentation in
            if #available(iOS 27.0, *) {
                let item = presentation.item
                NavigationStack {
                    MediaDetailView(
                        ref: item.mediaID,
                        onClose: { presentedMovie = nil },
                        closeOnLeading: true,
                        sourcePosterWidth: presentation.posterWidth,
                        movieCatalogSelection: MovieCatalogSelection(
                            origin: .savedLibrary, title: item.title, posterPath: item.posterPath
                        )
                    )
                }
                .environment(\.adaptiveMovieDetailEnabled, true)
                .navigationTransition(.crossFade)
            }
        }
        .navigationTitle("Movies")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            if #available(iOS 27.1, *) {
                MoviesAxisToolbar(sortMenu: sortMenu, settingsButton: settingsButton)
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    sortMenu
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    settingsButton
                }
            }
        }
        .task(id: session.libraryRevision) {
            await model.load(revision: session.libraryRevision)
            await model.enrichMissingMetadata()
            await model.recheckKnownCatalogEntries()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
               ProcessInfo.processInfo.arguments.contains("UITEST_RETAINED_LIBRARY_ERROR") {
                model.errorText = UserFacingError.message(for: URLError(.notConnectedToInternet))
            }
            #endif
        }
    }

    private var settingsButton: some View {
        AccountSettingsToolbarButton()
    }

    @ViewBuilder
    // MARK: Library Sections

    private var sortMenu: some View {
        NativeMovieSortMenu(
            sortOption: $sortOption,
            sortDirection: $sortDirection
        )
        .frame(width: 24, height: 24)
    }

    @ViewBuilder
    private func toWatchSection(items: [LibraryMovieItem]) -> some View {
        if !items.isEmpty || model.watchlistItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("To Watch")
                    .font(.title3.weight(.bold))
                    .padding(.horizontal)

                if model.watchlistItems.isEmpty {
                    ContentUnavailableView(
                        model.unavailableMovies.isEmpty ? "Nothing to watch" : "No available saved movies",
                        systemImage: "checkmark.circle",
                        description: Text(model.unavailableMovies.isEmpty
                                          ? "Add movies from Search to your Watchlist."
                                          : "Your unavailable movies are still saved below.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    MediaPosterGrid { posterWidth in
                        ForEach(items) { item in
                            movieTile(item, showTitle: true, posterWidth: posterWidth)
                        }
                    }
                }
            }
            .padding(.top, 12)
        }
    }

    @ViewBuilder
    private func releaseRow(_ title: String, items: [LibraryMovieItem], now: Date, calendar: Calendar,
                            isComingUp: Bool = false) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items) { item in
                            let yearHint = item.releaseYearHint(in: calendar)
                            let timing = MovieReleaseTiming(date: item.verifiedReleaseDate, status: item.releaseStatus,
                                                            now: now, calendar: calendar, yearHint: yearHint)
                            if isComingUp {
                                let countdown: String? = {
                                    switch timing {
                                    case let .datedUpcoming(date): return ComingUpArtworkPill.countdown(for: date, now: now, calendar: calendar)
                                    case let .yearOnlyUpcoming(year): return String(year)
                                    case .undatedUpcoming: return "TBA"
                                    case .released, .unknown: return nil
                                    }
                                }()
                                movieTile(item, showTitle: true, comingUpPill: countdown)
                            } else {
                                let badge = item.releaseStatus == .cancelled ? "Canceled" : timing.label(now: now, calendar: calendar, yearHint: yearHint)
                                movieTile(item, showTitle: true, releaseBadge: badge)
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                }
            }
            .padding(.top, 12)
        }
    }

    @ViewBuilder
    private var watchedSection: some View {
        if !model.watchedItems.isEmpty {
            let items = sortedWatchedItems
            MediaCollectionRow(title: "Watched") {
                MovieCollectionView(
                    title: "Watched",
                    items: items,
                    showsReleaseYear: sortOption == .releaseDate,
                    markUnwatched: model.markUnwatched
                )
            } content: {
                ForEach(items.prefix(12)) { item in
                    movieTile(item, showTitle: false)
                }
            }
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func movieTile(
        _ item: LibraryMovieItem, showTitle: Bool, posterWidth: CGFloat = 110,
        releaseBadge: String? = nil,
        comingUpPill: String? = nil
    ) -> some View {
        let tile = MediaTile(
            ref: item.mediaID,
            title: item.title,
            posterPath: item.posterPath,
            showTitle: showTitle,
            showsWatchlistAction: !item.isWatched,
            posterWidth: posterWidth,
            onOpen: movieCoverAction(item, posterWidth: posterWidth),
            extraMenu: {
                if item.isWatched {
                    Button {
                        Haptics.notification(.success)
                        Task { await model.markWatched(item) }
                    } label: {
                        Label("Add Rewatch", systemImage: "arrow.clockwise")
                    }
                    Divider()
                    Button(role: .destructive) {
                        Haptics.notification(.success)
                        Task { await model.markUnwatched(item) }
                    } label: {
                        Label("Remove Latest Play", systemImage: "minus.circle")
                    }
                } else {
                    Button {
                        Haptics.notification(.success)
                        Task { await model.markWatched(item) }
                    } label: {
                        Label("Mark as Watched", systemImage: "checkmark.circle")
                    }
                }
            }
        )
        .environment(\.movieCatalogEntryOrigin, .savedLibrary)
        .overlay(alignment: .topLeading) {
            if let comingUpPill { ComingUpArtworkPill(title: comingUpPill) }
        }
        .overlay(alignment: .topTrailing) {
            if let releaseBadge {
                Text(releaseBadge)
                    .font(.caption2.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(4)
                    .glassEffect()
                    .padding(4)
                    .allowsHitTesting(false)
            } else if comingUpPill == nil && sortOption == .releaseDate,
                      let releaseDate = item.verifiedReleaseDate ?? item.releaseDate {
                Text(releaseDate.formatted(.dateTime.year()))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(3)
                    .glassEffect()
                    .padding(3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: posterWidth)

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_UNAVAILABLE_SAVED_MOVIES") {
            tile.accessibilityIdentifier("actionable-movie-\(item.id)")
        } else {
            tile
        }
        #else
        tile
        #endif
    }
}

@available(iOS 27.1, *)
private struct MoviesAxisToolbar<Sort: View, Settings: View>: ToolbarContent {
    @Environment(\.toolbarVerticalEdge) private var edge
    let sortMenu: Sort
    let settingsButton: Settings

    var body: some ToolbarContent {
        if edge != nil {
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
                .axisBehavior(.verticalPreferred)
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarPinnedTrailing) { settingsButton }
                .axisBehavior(.verticalPreferred)
        } else {
            ToolbarItem(placement: .topBarTrailing) { sortMenu }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) { settingsButton }
        }
    }
}

private struct NativeMovieSortMenu: UIViewRepresentable {
    @Binding var sortOption: MovieSortOption
    @Binding var sortDirection: MovieSortDirection

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "line.3.horizontal.decrease"), for: .normal)
        button.tintColor = .label
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = "Sort Movies"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.menu = UIMenu(
            options: .singleSelection,
            children: MovieSortOption.allCases.map { option in
                UIAction(
                    title: option.label,
                    subtitle: option == sortOption ? sortDirection.label : nil,
                    state: option == sortOption ? .on : .off
                ) { _ in
                    if option == sortOption {
                        sortDirection.toggle()
                    } else {
                        sortOption = option
                    }
                }
            }
        )
    }
}

private extension MovieSortDirection {
    var label: String {
        self == .ascending ? "Ascending" : "Descending"
    }

    mutating func toggle() {
        self = self == .ascending ? .descending : .ascending
    }
}

// MARK: - Collection Screen

private struct MovieCollectionView: View {
    let title: String
    let items: [LibraryMovieItem]
    let showsReleaseYear: Bool
    let markUnwatched: (LibraryMovieItem) async -> Void

    var body: some View {
        ScrollView {
            MediaPosterGrid { posterWidth in
                ForEach(items) { item in
                    MediaTile(
                        ref: item.mediaID,
                        title: item.title,
                        posterPath: item.posterPath,
                        showTitle: true,
                        showsWatchlistAction: false,
                        posterWidth: posterWidth,
                        extraMenu: {
                            Button(role: .destructive) {
                                Haptics.notification(.success)
                                Task { await markUnwatched(item) }
                            } label: {
                                Label("Remove Latest Play", systemImage: "minus.circle")
                            }
                        }
                    )
                    .environment(\.movieCatalogEntryOrigin, .savedLibrary)
                    .overlay(alignment: .topTrailing) {
                        if showsReleaseYear, let releaseDate = item.verifiedReleaseDate ?? item.releaseDate {
                            Text(releaseDate.formatted(.dateTime.year()))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                                .padding(3)
                                .glassEffect()
                                .padding(3)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(width: posterWidth)
                }
            }
            .padding(.top, 12)
        }
        .artworkDetailNavigation()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Previews

#Preview {
    let container = AppContainer.preview()
    MoviesView()
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
}
