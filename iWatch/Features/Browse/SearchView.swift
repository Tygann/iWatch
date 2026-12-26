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

    var query = ""
    var isSearching = false
    var results: [SearchItem] = []
    var trending: [SearchItem] = []
    var providers: [DiscoveryProvider] = []
    var selectedFilter: SearchMediaScope = .all
    var errorText: String?

    let regionCode: String

    init(repository: LibraryRepository, regionCode: String,
         search: (@MainActor (String) async throws -> [SearchItem])? = nil) {
        self.repository = repository
        self.regionCode = regionCode
        #if DEBUG
        if search == nil, ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
           ProcessInfo.processInfo.arguments.contains("UITEST_SEARCH_ACCOUNT") {
            self.search = { query in
                query == "Fixture" ? [SearchItem(id: 101, kind: .movie, title: "Search Fixture", posterPath: nil, year: "2024")] : []
            }
            return
        }
        #endif
        self.search = search ?? { try await repository.search(query: $0) }
    }

    func bootstrap() async {
        guard trending.isEmpty && providers.isEmpty else { return }
        #if DEBUG
        if ProviderHeaderTestFixture.isEnabled {
            ProviderHeaderTestFixture.seedLogo()
            providers = [ProviderHeaderTestFixture.provider]
            if ProcessInfo.processInfo.arguments.contains("UITEST_DISCOVERY_CROSSFADE") {
                trending = [SearchItem(id: 101, kind: .movie, title: "Trending Fixture", posterPath: nil, year: "2024")]
            }
            return
        }
        #endif
        async let loadedTrending = try? repository.mixedTrending()
        async let loadedProviders = try? repository.watchProviders(regionCode: regionCode)
        let (trending, providers) = await (loadedTrending, loadedProviders)
        guard !Task.isCancelled else { return }
        self.trending = trending ?? []
        self.providers = providers ?? []
    }

    func updateQuery(_ newValue: String) {
        query = newValue
        queryRevision += 1
        if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != resultsQuery {
            results = []
            errorText = nil
        }
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.performSearch()
        }
    }

    func performSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            errorText = nil
            return
        }

        if resultsQuery != trimmed { results = [] }
        let revision = queryRevision
        isSearching = true
        defer { if queryRevision == revision { isSearching = false } }

        do {
            let response = try await search(trimmed)
            guard queryRevision == revision, query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed, !Task.isCancelled else { return }
            results = response
            resultsQuery = trimmed
            errorText = nil
        } catch {
            guard !error.isCancelled, queryRevision == revision, query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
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

    @State private var model: SearchScreenModel?

    var body: some View {
        NavigationStack {
            Group {
                if let model {
                    SearchViewBody(model: model)
                } else {
                    ProgressView()
                }
            }
            .artworkDetailNavigation()
        }
        .task {
            if model == nil {
                model = SearchScreenModel(
                    repository: container.libraryRepository,
                    regionCode: Locale.current.region?.identifier ?? "US"
                )
            }
            await model?.bootstrap()
        }
    }
}

// MARK: - Search Content

private struct SearchViewBody: View {
    @Bindable var model: SearchScreenModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasAwayFromActiveScene = false
    @State private var accountToolbarGeneration = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ArtworkNavigationStyle.storageKey) private var navigationStyle: ArtworkNavigationStyle = .automatic
    @State private var browseRoute: BrowseListRoute?
    @State private var browseTransition = BrowseListTransitionBridge()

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
            if model.query.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        trendingSection

                        providerSection

                        VStack(alignment: .leading, spacing: 12) {
                            Text("Browse")
                                .font(.title2.bold())
                                .padding(.horizontal)

                            BrowseGrid { kind in openBrowse(.category(kind)) }
                                .padding(.horizontal)
                        }
                        .padding(.bottom, 16)
                    }
                    .padding(.top, 8)
                }
            } else {
                resultsSection
            }
        }
        .navigationDestination(item: $browseRoute) { route in
            switch route.destination {
            case let .trending(items):
                ScopedDiscoveryGrid(title: "Trending", items: items)
            case .services:
                ProviderBrowseView()
            case let .category(kind):
                BrowseCategoryView(kind: kind)
            }
        }
        .background {
            BrowseListTransitionReader(bridge: browseTransition)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: browseRoute?.id) { _, id in
            browseTransition.validate(routeID: id)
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
                browseTransition.validate(routeID: browseRoute?.id)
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

    private func openBrowse(_ destination: BrowseListRoute.Destination) {
        guard browseRoute == nil else { return }
        let route = BrowseListRoute(destination: destination)
        if #available(iOS 27.0, *),
           navigationStyle.usesBrowseListCrossfade(reduceMotion: reduceMotion, crossFadeSupported: true) {
            browseTransition.arm(routeID: route.id)
        }
        // The existing SwiftUI NavigationStack still owns navigation, native
        // toolbar Back, and the interactive swipe. Fallback is standard push.
        browseRoute = route
    }

    // MARK: Trending

    @ViewBuilder private var trendingSection: some View {
        if !model.trending.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                trendingLink(items: model.trending)
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(model.trending, id: \.mediaID.stableKey) { item in
                            DiscoveryPosterTile(item: item, showTitle: false, showKindBadge: true)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                }
            }
            .padding(.top, 12)
        }
    }

    private func trendingLink(items: [SearchItem]) -> some View {
        Button { openBrowse(.trending(items)) } label: {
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
        .accessibilityIdentifier("browse-list-trending")
    }

    // MARK: Streaming Services

    @ViewBuilder private var providerSection: some View {
        if !model.providers.isEmpty {
            let previewProviders = DiscoveryProvider.featuredFirst(model.providers, featuredIDs: featuredStreamingProviderIDs)

            VStack(alignment: .leading, spacing: 4) {
                Button { openBrowse(.services) } label: {
                    HStack(spacing: 6) {
                        Text("Services")
                            .font(.title3.bold())
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.callout.bold())
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("browse-list-services")
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(previewProviders) { provider in
                            ProviderArtworkLink(
                                provider: provider, regionCode: model.regionCode, size: 64, showsCaption: false
                            )
                        }
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                }
            }
            .padding(.top, 12)
        }
    }

    // MARK: Results

    @ViewBuilder
    private var resultsSection: some View {
        if model.isSearching && model.results.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

/// Use one stable native navigation item for the four Browse list routes.
private struct BrowseListRoute: Identifiable, Hashable {
    enum Destination: Hashable {
        case trending([SearchItem])
        case services
        case category(MediaKind)
    }

    let id = UUID()
    let destination: Destination
}

// MARK: - Browse Components

private struct BrowseGrid: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let open: (MediaKind) -> Void

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            [GridItem(.flexible())]
        } else {
            [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        }
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            Button { open(.movie) } label: {
                AppStoreCategoryButton(
                    title: "Movies",
                    symbol: "film",
                    gradient: .appStorePurple
                )
            }
            .accessibilityIdentifier("browse-list-movies")
            Button { open(.show) } label: {
                AppStoreCategoryButton(
                    title: "Shows",
                    symbol: "tv",
                    gradient: .appStoreBlue
                )
            }
            .accessibilityIdentifier("browse-list-shows")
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
