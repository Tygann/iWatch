import SwiftUI
import Observation
import SwiftData

// MARK: - Search State

enum SearchMediaScope: String, CaseIterable, Identifiable {
    case all = "All"
    case movies = "Movies"
    case shows = "Shows"

    var id: String { rawValue }

    func filter(_ items: [SearchItem]) -> [SearchItem] {
        switch self {
        case .all: items
        case .movies: items.filter { $0.kind == .movie }
        case .shows: items.filter { $0.kind == .show }
        }
    }
}

@MainActor
@Observable
final class SearchScreenModel {
    private let repository: LibraryRepository
    private var searchTask: Task<Void, Never>?
    private let search: @MainActor (String) async throws -> [SearchItem]
    private var queryRevision = 0
    private var resultsQuery: String?
    private var activeSearchID: UUID?
    private var activeSearchQuery: String?
    private let trendingLoader: @MainActor () async throws -> [SearchItem]
    private let providersLoader: @MainActor (String) async throws -> [DiscoveryProvider]

    struct RailStatus {
        var hasResolved = false
        var isLoading = false
        var errorText: String?
        var lastSuccess: Date?

        func needsLoad(force: Bool, now: Date = .now) -> Bool {
            !isLoading && (force || !hasResolved ||
                (lastSuccess.map { now.timeIntervalSince($0) >= 300 } ?? false))
        }
    }

    var query = ""
    var isSearching = false
    var results: [SearchItem] = []
    var trending: [SearchItem] = []
    var providers: [DiscoveryProvider] = []
    private(set) var trendingStatus = RailStatus()
    private(set) var providersStatus = RailStatus()
    var selectedFilter: SearchMediaScope = .all
    var errorText: String?

    let regionCode: String

    init(repository: LibraryRepository, regionCode: String,
         search: (@MainActor (String) async throws -> [SearchItem])? = nil,
         loadTrending: (@MainActor () async throws -> [SearchItem])? = nil,
         loadProviders: (@MainActor (String) async throws -> [DiscoveryProvider])? = nil) {
        self.repository = repository
        self.regionCode = regionCode
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        var providerAttempts = 0
        if arguments.contains("UITEST_MODE"), arguments.contains("UITEST_BROWSE_LOADING") {
            self.trendingLoader = loadTrending ?? {
                try await Task.sleep(for: .seconds(6))
                return [SearchItem(id: 101, kind: .movie, title: "Loading Fixture Movie", posterPath: nil, year: "2024")]
            }
            self.providersLoader = loadProviders ?? { _ in
                providerAttempts += 1
                try await Task.sleep(for: .seconds(9))
                if providerAttempts == 1 { throw URLError(.notConnectedToInternet) }
                return [DiscoveryProvider(id: 8, name: "Loading Fixture Service", logoPath: nil, displayPriority: 1)]
            }
        } else if ProviderHeaderTestFixture.isEnabled {
            self.trendingLoader = loadTrending ?? {
                if arguments.contains("UITEST_DISCOVERY_CROSSFADE") {
                    return [SearchItem(id: 101, kind: .movie, title: "Trending Fixture", posterPath: nil, year: "2024")]
                }
                return []
            }
            self.providersLoader = loadProviders ?? { _ in
                ProviderHeaderTestFixture.seedLogo()
                return [ProviderHeaderTestFixture.provider]
            }
        } else {
            self.trendingLoader = loadTrending ?? { try await repository.mixedTrending() }
            self.providersLoader = loadProviders ?? { try await repository.watchProviders(regionCode: $0) }
        }
        if search == nil, arguments.contains("UITEST_MODE"), arguments.contains("UITEST_SEARCH_ACCOUNT") {
            self.search = { query in
                query == "Fixture" ? [SearchItem(id: 101, kind: .movie, title: "Search Fixture", posterPath: nil, year: "2024")] : []
            }
            return
        }
        #else
        self.trendingLoader = loadTrending ?? { try await repository.mixedTrending() }
        self.providersLoader = loadProviders ?? { try await repository.watchProviders(regionCode: $0) }
        #endif
        self.search = search ?? { try await repository.search(query: $0) }
    }

    // Each public catalog rail owns its first-load/refresh/error state. A
    // failed or legitimately empty rail cannot block the other or its retry.
    func bootstrap(force: Bool = false) async {
        async let trending: Void = loadTrending(force: force)
        async let providers: Void = loadServices(force: force)
        _ = await (trending, providers)
    }

    func loadTrending(force: Bool = true) async {
        guard trendingStatus.needsLoad(force: force) else { return }
        trendingStatus.isLoading = true
        defer { trendingStatus.isLoading = false }
        do {
            let items = try await trendingLoader()
            try Task.checkCancellation()
            trending = items
            trendingStatus.hasResolved = true
            trendingStatus.lastSuccess = .now
            trendingStatus.errorText = nil
        } catch {
            guard !Task.isCancelled, !error.isCancelled else { return }
            trendingStatus.hasResolved = true
            trendingStatus.errorText = UserFacingError.message(for: error)
        }
    }

    func loadServices(force: Bool = true) async {
        guard providersStatus.needsLoad(force: force) else { return }
        providersStatus.isLoading = true
        defer { providersStatus.isLoading = false }
        do {
            let items = try await providersLoader(regionCode)
            try Task.checkCancellation()
            providers = items
            providersStatus.hasResolved = true
            providersStatus.lastSuccess = .now
            providersStatus.errorText = nil
        } catch {
            guard !Task.isCancelled, !error.isCancelled else { return }
            providersStatus.hasResolved = true
            providersStatus.errorText = UserFacingError.message(for: error)
        }
    }

    func updateQuery(_ newValue: String) {
        query = newValue
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        queryRevision += 1
        searchTask?.cancel()
        activeSearchID = nil
        activeSearchQuery = nil
        if trimmed != resultsQuery {
            results = []
            errorText = nil
        }
        // The debounce is part of loading; never briefly report No Results
        // for a query that has not been sent yet.
        isSearching = !trimmed.isEmpty && trimmed != resultsQuery
        guard !trimmed.isEmpty else {
            resultsQuery = nil
            results = []
            errorText = nil
            return
        }
        searchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.performSearch()
        }
    }

    func performSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            resultsQuery = nil
            errorText = nil
            isSearching = false
            return
        }
        guard activeSearchQuery != trimmed else { return }
        if resultsQuery != trimmed { results = [] }
        let revision = queryRevision
        let request = UUID()
        activeSearchID = request
        activeSearchQuery = trimmed
        isSearching = true
        defer {
            if activeSearchID == request {
                isSearching = false
                activeSearchID = nil
                activeSearchQuery = nil
            }
        }

        do {
            let response = try await search(trimmed)
            guard activeSearchID == request, queryRevision == revision,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed, !Task.isCancelled else { return }
            results = response
            resultsQuery = trimmed
            errorText = nil
        } catch {
            guard !error.isCancelled, activeSearchID == request, queryRevision == revision,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            errorText = UserFacingError.message(for: error, context: .search)
        }
    }

    var filteredResults: [SearchItem] {
        selectedFilter.filter(results)
    }
}

// MARK: - Search Screen

struct SearchView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.locale) private var locale

    var body: some View {
        let region = locale.region?.identifier ?? "US"
        NavigationStack {
            SearchScreenContent(repository: container.libraryRepository, regionCode: region)
                .id(region)
                .artworkDetailNavigation()
        }
    }
}

private struct SearchScreenContent: View {
    @State private var model: SearchScreenModel

    init(repository: LibraryRepository, regionCode: String) {
        _model = State(initialValue: SearchScreenModel(repository: repository, regionCode: regionCode))
    }

    var body: some View {
        SearchViewBody(model: model)
            .task { await model.bootstrap() }
    }
}

// MARK: - Search Content

private struct SearchViewBody: View {
    @Bindable var model: SearchScreenModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasAwayFromActiveScene = false
    @State private var accountToolbarGeneration = 0

    private let featuredStreamingProviderIDs: [Int] = [
        8,    // Netflix
        350,  // Apple TV+
        337,  // Disney+
        9,    // Amazon Prime Video
        15,   // Hulu
        1899, // Max
        386,  // Peacock
        531,  // Paramount+
        73,   // Tubi
        300,  // Pluto TV
        207,  // The Roku Channel
        283   // Crunchyroll
    ]

    var body: some View {
        ZStack {
            if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        trendingSection

                        providerSection

                        VStack(alignment: .leading, spacing: 12) {
                            Text("Browse")
                                .font(.title2.bold())
                                .padding(.horizontal)

                            BrowseGrid()
                                .padding(.horizontal)
                        }
                        .padding(.bottom, 16)
                    }
                    .padding(.top, 8)
                }
                .refreshable { await model.bootstrap(force: true) }
            } else {
                resultsSection
            }
        }
        .navigationTitle("Search")
        .toolbarTitleDisplayMode(.inlineLarge)
        // The searchable view and its toolbar belong to the same stable
        // navigation destination, rather than different owning containers.
        .searchable(text: Binding(
            get: { model.query },
            set: { model.updateQuery($0) }
        ), placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Movies and TV Shows")
        .modifier(SearchAccountToolbarPresentation())
        .toolbar {
            if #available(iOS 27.1, *) {
                // Keep one standard item in the same placement as search
                // changes state. The system moves it to the vertical rail.
                ToolbarItem(placement: .topBarTrailing) {
                    searchAccountButton
                }
                .axisBehavior(.verticalPreferred)
            } else {
                ToolbarItem(placement: .primaryAction) {
                    searchAccountButton
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .inactive || phase == .background {
                wasAwayFromActiveScene = true
            } else if phase == .active, wasAwayFromActiveScene {
                wasAwayFromActiveScene = false
                // A Duo scene may merely become inactive as another app takes
                // focus. Reattach just the account item on return in either
                // case, preserving the query, field and navigation stack.
                if !model.query.isEmpty { accountToolbarGeneration += 1 }
                else { Task { await model.bootstrap() } }
            }
        }
    }

    @ViewBuilder
    private var searchAccountButton: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
           ProcessInfo.processInfo.arguments.contains("UITEST_SEARCH_ACCOUNT") {
            // Expose the real reattachment generation to XCUITest, not a
            // synthesized lifecycle event. The production button is unchanged.
            AccountSettingsToolbarButton()
                .id(accountToolbarGeneration)
                .accessibilityValue("Search resume \(accountToolbarGeneration)")
        } else {
            AccountSettingsToolbarButton().id(accountToolbarGeneration)
        }
        #else
        AccountSettingsToolbarButton().id(accountToolbarGeneration)
        #endif
    }

    // MARK: Trending

    private var trendingSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if !model.trending.isEmpty { trendingLink(items: model.trending) }
                else { Text("Trending").font(.title3.bold()).accessibilityAddTraits(.isHeader) }
                Spacer()
                if !model.trending.isEmpty, let error = model.trendingStatus.errorText {
                    railRetry("Trending", error: error, identifier: "browse-trending-retry") {
                        Task { await model.loadTrending() }
                    }
                    .disabled(model.trendingStatus.isLoading)
                }
            }
            .padding(.horizontal)

            if !model.trending.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(model.trending, id: \.mediaID.stableKey) { item in
                            DiscoveryPosterTile(item: item, showTitle: false, showKindBadge: true)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.top, 8)
            } else if model.trendingStatus.isLoading || !model.trendingStatus.hasResolved {
                LoadingPosterRail(showsCaption: false, label: "Loading trending titles")
                    .accessibilityIdentifier("browse-trending-loading")
                    .padding(.top, 8)
            } else {
                railEmpty(message: "No trending titles available.", error: model.trendingStatus.errorText,
                          minHeight: 110 / PosterImage.aspectRatio, identifier: "browse-trending-retry") {
                    Task { await model.loadTrending() }
                }
                .padding(.top, 8)
            }
        }
        .padding(.top, 12)
    }

    private func trendingLink(items: [SearchItem]) -> some View {
        NavigationLink {
            ScopedDiscoveryGrid(title: "Trending", items: items)
        } label: {
            HStack(spacing: 6) {
                Text("Trending")
                    .font(.title3.bold())
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.callout.bold())
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: Streaming Services

    private var providerSection: some View {
        let previewProviders = DiscoveryProvider.featuredFirst(model.providers, featuredIDs: featuredStreamingProviderIDs)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                if !previewProviders.isEmpty {
                    NavigationLink {
                        ProviderBrowseView()
                    } label: {
                        HStack(spacing: 6) {
                            Text("Services").font(.title3.bold()).lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.callout.bold()).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("Services").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if !previewProviders.isEmpty, let error = model.providersStatus.errorText {
                    railRetry("Services", error: error, identifier: "browse-services-retry") {
                        Task { await model.loadServices() }
                    }
                    .disabled(model.providersStatus.isLoading)
                }
            }
            .padding(.horizontal)

            if !previewProviders.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(previewProviders) { provider in
                            ProviderArtworkLink(provider: provider, regionCode: model.regionCode, size: 64, showsCaption: false)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.top, 8)
            } else if model.providersStatus.isLoading || !model.providersStatus.hasResolved {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(0..<7, id: \.self) { _ in LoadingProviderTile(size: 64) }
                    }
                    .padding(.horizontal)
                }
                .scrollDisabled(true)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading services")
                .accessibilityIdentifier("browse-services-loading")
                .padding(.top, 8)
            } else {
                railEmpty(message: "No services available.", error: model.providersStatus.errorText,
                          minHeight: 64, identifier: "browse-services-retry") {
                    Task { await model.loadServices() }
                }
                .padding(.top, 8)
            }
        }
        .padding(.top, 12)
    }

    private func railRetry(_ title: String, error: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button("Retry", systemImage: "arrow.clockwise", action: action)
            .font(.caption)
            .buttonStyle(.borderless)
            .accessibilityLabel("Retry \(title)")
            .accessibilityHint(error)
            .accessibilityIdentifier(identifier)
    }

    private func railEmpty(message: String, error: String?, minHeight: CGFloat, identifier: String,
                           retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(error ?? message).font(.caption).foregroundStyle(.secondary)
            if error != nil {
                Button("Try Again", action: retry)
                    .font(.subheadline)
                    .accessibilityIdentifier(identifier)
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
        .padding(.horizontal)
    }

    // MARK: Results

    @ViewBuilder
    private var resultsSection: some View {
        if model.isSearching && model.results.isEmpty {
            ScrollView { LoadingPosterGrid(label: "Searching titles") }
                .accessibilityIdentifier("search-results-loading")
        } else if model.results.isEmpty, let errorText = model.errorText {
            RetryUnavailableView(title: "Search Unavailable", message: errorText) {
                Task { await model.performSearch() }
            }
        } else if model.results.isEmpty {
            ContentUnavailableView("No Results",
                                   systemImage: "magnifyingglass",
                                   description: Text("Try a different title or keyword."))
        } else {
            ScrollView {
                VStack(spacing: 16) {
                    if let errorText = model.errorText {
                        RecoveryNotice(message: errorText) { Task { await model.performSearch() } }
                    }
                    DiscoveryScopePicker("Filter", selection: $model.selectedFilter) {
                        ForEach(SearchMediaScope.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }

                    if model.filteredResults.isEmpty {
                        ContentUnavailableView(
                            "No \(model.selectedFilter.rawValue)",
                            systemImage: "magnifyingglass",
                            description: Text("Try another filter or search.")
                        )
                    } else {
                        MediaPosterGrid { posterWidth in
                            ForEach(model.filteredResults, id: \.mediaID.stableKey) { item in
                                DiscoveryPosterTile(
                                    item: item,
                                    showTitle: true,
                                    showKindBadge: model.selectedFilter == .all,
                                    posterWidth: posterWidth
                                )
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }
}

// MARK: - Discovery Components

private struct ScopedDiscoveryGrid: View {
    let title: String
    let items: [SearchItem]

    @State private var scope: SearchMediaScope = .all

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                DiscoveryScopePicker("Filter", selection: $scope) {
                    ForEach(SearchMediaScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }

                MediaPosterGrid { posterWidth in
                    ForEach(scope.filter(items), id: \.mediaID.stableKey) { item in
                        DiscoveryPosterTile(
                            item: item,
                            showTitle: true,
                            showKindBadge: scope == .all,
                            posterWidth: posterWidth
                        )
                    }
                }
            }
            .padding(.top, 4)
        }
        .artworkDetailNavigation()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SearchCollectionView: View {
    let title: String
    let items: [SearchItem]


    var body: some View {
        ScrollView {
            MediaPosterGrid { posterWidth in
                ForEach(items, id: \.mediaID.stableKey) { item in
                    MediaTile(
                        ref: item.mediaID,
                        title: item.title,
                        posterPath: item.posterPath,
                        showTitle: true,
                        posterWidth: posterWidth
                    )
                    .environment(\.movieCatalogEntryOrigin, .browse)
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

// MARK: - Browse Components

private struct BrowseGrid: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            [GridItem(.flexible())]
        } else {
            [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        }
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            NavigationLink { BrowseCategoryView(kind: .movie) } label: {
                AppStoreCategoryButton(
                    title: "Movies",
                    symbol: "film",
                    gradient: .appStorePurple
                )
            }
            NavigationLink { BrowseCategoryView(kind: .show) } label: {
                AppStoreCategoryButton(
                    title: "Shows",
                    symbol: "tv",
                    gradient: .appStoreBlue
                )
            }
        }
        .buttonStyle(.plain)
    }
}

private struct AppStoreCategoryButton: View {
    let title: String
    let symbol: String
    let gradient: LinearGradient

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(gradient)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [.white.opacity(0.35), .white.opacity(0.15), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .blendMode(.plusLighter)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 1)
                .blendMode(.overlay)

            HStack(alignment: .center) {
                VStack(alignment: .leading) {
                    Spacer(minLength: 0)
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                }

                Spacer(minLength: 0)

                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
            }
            .padding(16)
        }
        .frame(height: 110)
    }
}

private extension LinearGradient {
    static let appStorePurple = LinearGradient(
        colors: [Color(red: 0.55, green: 0.30, blue: 0.96), Color(red: 0.78, green: 0.35, blue: 0.93)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let appStoreBlue = LinearGradient(
        colors: [Color(red: 0.17, green: 0.53, blue: 0.96), Color(red: 0.26, green: 0.78, blue: 0.94)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

// MARK: - Previews

#Preview("Browse") {
    SearchPreview(mode: .browse)
}

#Preview("Results") {
    SearchPreview(mode: .results)
}

// MARK: - Preview Support

private enum SearchPreviewFixtures {
    static let items = [
        SearchItem(id: 101, kind: .movie, title: "The Long Way Home", posterPath: nil, year: "2025"),
        SearchItem(id: 102, kind: .show, title: "Foundation", posterPath: nil, year: "2021"),
        SearchItem(id: 103, kind: .movie, title: "Midnight Signal", posterPath: nil, year: "2024"),
        SearchItem(id: 104, kind: .show, title: "Northern Lights", posterPath: nil, year: "2023")
    ]

    static let providers = [
        DiscoveryProvider(id: 8, name: "Netflix", logoPath: nil, displayPriority: 1),
        DiscoveryProvider(id: 350, name: "Apple TV+", logoPath: nil, displayPriority: 2),
        DiscoveryProvider(id: 337, name: "Disney+", logoPath: nil, displayPriority: 3),
        DiscoveryProvider(id: 9, name: "Prime Video", logoPath: nil, displayPriority: 4),
        DiscoveryProvider(id: 15, name: "Hulu", logoPath: nil, displayPriority: 5)
    ]
}

/// Keep native search's normal toolbar adaptation on horizontal layouts.
/// On a vertical rail, avoid hiding the navigation toolbar in the first
/// place: its independent region can host the account control during search.
private struct SearchAccountToolbarPresentation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(VerticalSearchAccountToolbarPresentation())
        } else {
            content
        }
    }
}

@available(iOS 27.1, *)
private struct VerticalSearchAccountToolbarPresentation: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge

    func body(content: Content) -> some View {
        content.searchPresentationToolbarBehavior(edge == nil ? .automatic : .avoidHidingContent)
    }
}

private struct SearchPreview: View {
    enum Mode {
        case browse
        case results
    }

    private let container: AppContainer
    @State private var model: SearchScreenModel

    init(mode: Mode) {
        let container = AppContainer.preview()
        let model = SearchScreenModel(
            repository: container.libraryRepository,
            regionCode: "US"
        )
        switch mode {
        case .browse:
            model.trending = SearchPreviewFixtures.items
            model.providers = SearchPreviewFixtures.providers
        case .results:
            model.query = "Foundation"
            model.results = SearchPreviewFixtures.items
        }
        self.container = container
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            SearchViewBody(model: model)
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
    }
}
