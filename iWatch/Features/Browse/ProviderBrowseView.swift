import Observation
import SwiftUI
import UIKit
import SwiftData

// MARK: - Provider Browser State

@MainActor
@Observable
final class ProviderBrowseModel {
    private let loadProviders: @MainActor (String) async throws -> [DiscoveryProvider]
    let regionCode: String

    var providers: [DiscoveryProvider] = []
    var isLoading = false
    var hasResolved = false
    var errorText: String?

    init(repository: LibraryRepository, regionCode: String,
         loadProviders: (@MainActor (String) async throws -> [DiscoveryProvider])? = nil) {
        self.loadProviders = loadProviders ?? { try await repository.watchProviders(regionCode: $0) }
        self.regionCode = regionCode
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        #if DEBUG
        if ProviderHeaderTestFixture.isEnabled {
            ProviderHeaderTestFixture.seedLogo()
            providers = [ProviderHeaderTestFixture.provider]
            hasResolved = true
            return
        }
        #endif
        do {
            let loaded = try await loadProviders(regionCode)
            try Task.checkCancellation()
            providers = loaded
            hasResolved = true
            errorText = nil
        } catch {
            guard !error.isCancelled else { return }
            hasResolved = true
            errorText = UserFacingError.message(for: error)
        }
    }
}

// MARK: - Provider Browser Screen

struct ProviderBrowseView: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.locale) private var locale

    var body: some View {
        let region = locale.region?.identifier ?? "US"
        ProviderBrowseContent(repository: container.libraryRepository, regionCode: region)
            .id(region)
            .artworkDetailNavigation()
            .navigationTitle("Services")
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ProviderBrowseContent: View {
    @State private var model: ProviderBrowseModel

    init(repository: LibraryRepository, regionCode: String) {
        _model = State(initialValue: ProviderBrowseModel(repository: repository, regionCode: regionCode))
    }

    var body: some View {
        ProviderBrowseBody(model: model)
            .task { if !model.hasResolved { await model.load() } }
    }
}

// MARK: - Provider Browser Content

enum ServiceProviderGridSizing {
    static let logoSize: CGFloat = 64
    static let columnSpacing: CGFloat = 10
    static let horizontalInset: CGFloat = 16
    private static let captionAllowance: CGFloat = 14

    static func columnCount(availableWidth: CGFloat, usesAccessibilitySize: Bool) -> Int {
        guard !usesAccessibilitySize else { return 2 }
        // Use the folded tile rhythm to decide when an extra column fits.
        let gridWidth = max(0, availableWidth - 2 * horizontalInset)
        let columnPitch = logoSize + captionAllowance + columnSpacing
        return max(4, Int((gridWidth + columnSpacing) / columnPitch))
    }
}

private struct ProviderBrowseBody: View {
    @Bindable var model: ProviderBrowseModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private func columns(availableWidth: CGFloat) -> [GridItem] {
        let count = ServiceProviderGridSizing.columnCount(
            availableWidth: availableWidth, usesAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        return Array(repeating: GridItem(.flexible(), spacing: ServiceProviderGridSizing.columnSpacing), count: count)
    }

    private var providerSize: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 72 : ServiceProviderGridSizing.logoSize
    }

    var body: some View {
        Group {
            if model.providers.isEmpty, let errorText = model.errorText {
                RetryUnavailableView(title: "Services Unavailable", message: errorText) {
                    Task { await model.load() }
                }
                .disabled(model.isLoading)
            } else if model.hasResolved && model.providers.isEmpty {
                ContentUnavailableView("No Services", systemImage: "play.tv")
            } else {
                GeometryReader { geometry in
                    ScrollView {
                        if let errorText = model.errorText {
                            RecoveryNotice(message: errorText) { Task { await model.load() } }
                                .disabled(model.isLoading)
                        }
                        LazyVGrid(columns: columns(availableWidth: geometry.size.width), spacing: 20) {
                            if !model.hasResolved {
                                ForEach(0..<12, id: \.self) { _ in
                                    LoadingProviderTile(size: providerSize, showsCaption: true)
                                }
                            }
                            ForEach(model.providers) { provider in
                                ProviderArtworkLink(
                                    provider: provider, regionCode: model.regionCode, size: providerSize
                                )
                            }
                        }
                        .padding(.horizontal, ServiceProviderGridSizing.horizontalInset)
                        .padding(.vertical)

                        Text("Availability for \(Locale.current.localizedString(forRegionCode: model.regionCode) ?? "US"). Provider data by JustWatch.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                            .padding(.bottom, 24)
                    }
                    .refreshable { await model.load() }
                }
            }
        }

    }
}

// MARK: - Provider Components

struct ProviderArtworkLink: View {
    let provider: DiscoveryProvider
    let regionCode: String
    let size: CGFloat
    var showsCaption = true
    @Namespace private var navigation

    @Environment(\.openArtworkDetail) private var openArtworkDetail
    @Environment(\.usesNativeArtworkCrossfade) private var usesNativeArtworkCrossfade
    @Environment(\.artworkZoomEnabled) private var artworkZoomEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var logoFrame: CGRect = .zero

    var body: some View {
        Group {
            if let openArtworkDetail {
                Button {
                    openArtworkDetail(ArtworkDetailRoute(
                        destination: .provider(provider, regionCode: regionCode),
                        flight: usesPreviewMotion || usesNativeArtworkCrossfade ? nil : logoFlight,
                        zoomSource: usesPreviewMotion ? ArtworkZoomSource(id: AnyHashable(provider.id), namespace: navigation) : nil
                    ))
                } label: {
                    tile
                }
            } else {
                NavigationLink {
                    ProviderResultsView(provider: provider, regionCode: regionCode)
                } label: {
                    tile
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var usesPreviewMotion: Bool {
        artworkZoomEnabled && !reduceMotion && provider.logoPath != nil && openArtworkDetail != nil
    }

    private var tile: some View {
        ServiceProviderTile(
            name: provider.name,
            logoPath: provider.logoPath,
            size: size,
            caption: showsCaption ? provider.name : nil,
            captionWeight: .regular,
            onLogoFrameChange: usesPreviewMotion || usesNativeArtworkCrossfade ? nil : { logoFrame = $0 },
            previewTransitionSource: usesPreviewMotion ? (provider.id, navigation) : nil
        )
    }

    private var logoFlight: MoviePosterFlight? {
        guard !reduceMotion, !logoFrame.isEmpty, let path = provider.logoPath,
              let url = ImageURLBuilder.make(path, size: .profile)
        else { return nil }
        let pixels = ArtworkLoader.pixelSize(for: CGSize(width: size, height: size), displayScale: displayScale)
        guard let image = ArtworkMemoryCache.shared.image(forKey: ArtworkLoader.cacheKey(url: url, pixelSize: pixels))
        else { return nil }
        return MoviePosterFlight(path: path, artwork: image, source: logoFrame)
    }
}

// MARK: - Provider Results State

@MainActor
@Observable
private final class ProviderResultsModel {
    private let repository: LibraryRepository
    private let providerID: Int
    private let regionCode: String
    let loadsRemotely: Bool

    var mediaScope: ProviderMediaScope = .all
    var offerType: ProviderOfferType = .stream
    var items: [SearchItem] = []
    var recentItems: [SearchItem] = []
    var isLoading = true
    private(set) var isLoadingMore = false
    var errorText: String?
    private(set) var loadMoreError: String?
    private(set) var mayAutoLoadMore = true
    private var pageState = ProviderPagingState()
    private var hasLoadedPages = false
    private var generation = UUID()
    private var loadedFilter: String?
    private var loadingFilter: String?
    private var recentFilter: String?
    private var recentGeneration = UUID()
    private var loadingRecentFilter: String?

    init(
        providerID: Int,
        regionCode: String,
        repository: LibraryRepository,
        loadsRemotely: Bool = true
    ) {
        self.providerID = providerID
        self.regionCode = regionCode
        self.repository = repository
        self.loadsRemotely = loadsRemotely
    }

    func load() async {
        let scope = filterID
        guard loadingFilter != scope else { return }
        let sameScope = loadedFilter == scope
        let request = UUID()
        generation = request
        loadingFilter = scope
        loadedFilter = scope
        defer { if generation == request { loadingFilter = nil; isLoading = false } }
        isLoading = true
        isLoadingMore = false
        errorText = nil
        loadMoreError = nil
        mayAutoLoadMore = true
        if !sameScope {
            pageState = ProviderPagingState()
            hasLoadedPages = false
            items = []
        }

        #if DEBUG
        if ProviderHeaderTestFixture.isEnabled && !ProviderHeaderTestFixture.pagingEnabled {
            loadedFilter = scope
            items = ProviderHeaderTestFixture.items
            mayAutoLoadMore = false
            isLoading = false
            return
        }
        #endif
        await loadBatch(request: request, initial: true)
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        let request = generation
        isLoadingMore = true
        defer { if request == generation { isLoadingMore = false } }
        await loadBatch(request: request, initial: false)
    }

    func loadRecent() async {
        let requestedFilter = filterID
        guard loadingRecentFilter != requestedFilter else { return }
        let request = UUID()
        recentGeneration = request
        loadingRecentFilter = requestedFilter
        defer { if recentGeneration == request { loadingRecentFilter = nil } }
        if recentFilter != requestedFilter { recentItems = [] }
        #if DEBUG
        if ProviderHeaderTestFixture.isEnabled && !ProviderHeaderTestFixture.pagingEnabled { return }
        #endif
        let window = ProviderReleaseWindow.last30Days()
        let requestedOffer = offerType
        async let movies = fetch(kind: .movie, page: mediaScope == .shows ? nil : 1,
                                 offer: requestedOffer, recent: window)
        async let shows = fetch(kind: .show, page: mediaScope == .movies ? nil : 1,
                                offer: requestedOffer, recent: window)
        let (movie, show) = await (movies, shows)
        guard !Task.isCancelled, request == recentGeneration, requestedFilter == filterID else { return }
        guard movie.error == nil, show.error == nil else { return }
        recentFilter = requestedFilter
        let dated = (movie.page?.datedItems ?? []) + (show.page?.datedItems ?? [])
        var seen = Set<String>()
        recentItems = Array(dated.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            if $0.item.title != $1.item.title { return $0.item.title < $1.item.title }
            if $0.item.kind != $1.item.kind { return $0.item.kind.rawValue < $1.item.kind.rawValue }
            return $0.item.id < $1.item.id
        }.filter { seen.insert($0.item.mediaID.stableKey).inserted }.prefix(16).map(\.item))
    }

    private func loadBatch(request: UUID, initial: Bool) async {
        let requestedFilter = filterID
        let requestedOffer = offerType
        async let movies = fetch(kind: .movie, page: initial ? (mediaScope == .shows ? nil : 1) : nextPage(.movie), offer: requestedOffer)
        async let shows = fetch(kind: .show, page: initial ? (mediaScope == .movies ? nil : 1) : nextPage(.show), offer: requestedOffer)
        let (movie, show) = await (movies, shows)
        guard request == generation, requestedFilter == filterID, !Task.isCancelled else { return }
        let failure = movie.error ?? show.error
        if initial, !items.isEmpty, let failure {
            errorText = failure
            mayAutoLoadMore = false
            return
        }
        if initial { pageState = ProviderPagingState() }
        let countBeforeMerge = initial ? 0 : items.count
        pageState.merge(movie: movie.page, show: show.page)
        hasLoadedPages = true
        items = pageState.items
        isLoading = false
        if initial, items.isEmpty, let failure {
            errorText = failure
        } else {
            loadMoreError = failure
        }
        // A repeated/empty page should never loop just because the footer is still visible.
        mayAutoLoadMore = items.count > countBeforeMerge && failure == nil
    }

    private func nextPage(_ kind: MediaKind) -> Int? {
        if kind == .movie && mediaScope == .shows { return nil }
        if kind == .show && mediaScope == .movies { return nil }
        return pageState.nextPage(kind)
    }

    private struct PageOutcome: Sendable {
        var page: ProviderDiscoveryPage?
        var error: String?
    }

    private func fetch(
        kind: MediaKind, page: Int?, offer: ProviderOfferType, recent: ProviderReleaseWindow? = nil
    ) async -> PageOutcome {
        guard let page else { return PageOutcome() }
        #if DEBUG
        if ProviderHeaderTestFixture.pagingEnabled {
            return PageOutcome(page: ProviderHeaderTestFixture.discoverPage(kind: kind, page: page, recent: recent))
        }
        #endif
        do {
            return PageOutcome(page: try await repository.discoverPage(
                kind: kind, providerID: providerID, offerType: offer, regionCode: regionCode,
                pageNumber: page, recent: recent))
        } catch {
            return PageOutcome(error: error.isCancelled ? nil : UserFacingError.message(for: error))
        }
    }

    var showsInitialLoading: Bool { (loadsRemotely && loadedFilter != filterID) || (isLoading && items.isEmpty) }
    var visibleItems: [SearchItem] { !loadsRemotely || loadedFilter == filterID ? items : [] }
    var visibleRecentItems: [SearchItem] { !loadsRemotely || recentFilter == filterID ? recentItems : [] }
    var hasMore: Bool { hasLoadedPages && loadedFilter == filterID && !isLoading && (nextPage(.movie) != nil || nextPage(.show) != nil) }
    var filterID: String { "\(mediaScope.rawValue)-\(offerType.rawValue)" }
    var pageID: String { "\(filterID)-\(nextPage(.movie) ?? 0)-\(nextPage(.show) ?? 0)" }
}

private enum ProviderMediaScope: String, CaseIterable, Identifiable {
    case all
    case movies
    case shows

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

// MARK: - Provider Results Screen

struct ProviderResultsView: View {
    let provider: DiscoveryProvider
    let regionCode: String
    var logoFlight: MoviePosterFlight? = nil
    var fadesInFromLogo = false
    var previewsBlurEntrance = false

    @Environment(AppContainer.self) private var container

    var body: some View {
        ProviderResultsContent(
            provider: provider, regionCode: regionCode, repository: container.libraryRepository,
            logoFlight: logoFlight, fadesInFromLogo: fadesInFromLogo, previewsBlurEntrance: previewsBlurEntrance
        )
        .artworkDetailNavigation()
    }
}

/// Own the results model from the first frame. Starting on a different screen
/// would briefly install a title and move the logo's landing point.
private struct ProviderResultsContent: View {
    let provider: DiscoveryProvider
    let regionCode: String
    let logoFlight: MoviePosterFlight?
    let fadesInFromLogo: Bool
    let previewsBlurEntrance: Bool
    @State private var model: ProviderResultsModel

    init(
        provider: DiscoveryProvider, regionCode: String, repository: LibraryRepository,
        logoFlight: MoviePosterFlight?, fadesInFromLogo: Bool, previewsBlurEntrance: Bool
    ) {
        self.provider = provider
        self.regionCode = regionCode
        self.logoFlight = logoFlight
        self.fadesInFromLogo = fadesInFromLogo
        self.previewsBlurEntrance = previewsBlurEntrance
        _model = State(initialValue: ProviderResultsModel(
            providerID: provider.id, regionCode: regionCode, repository: repository
        ))
    }

    var body: some View {
        ProviderResultsBody(
            model: model, provider: provider, regionCode: regionCode,
            logoFlight: logoFlight, fadesInFromLogo: fadesInFromLogo, previewsBlurEntrance: previewsBlurEntrance
        )
    }
}

// MARK: - Provider Results Content

private struct ProviderResultsBody: View {
    @Bindable var model: ProviderResultsModel
    let provider: DiscoveryProvider
    let regionCode: String

    var logoFlight: MoviePosterFlight? = nil
    var fadesInFromLogo = false
    var previewsBlurEntrance = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsToolbarTitle = false
    @State private var headerHeight: CGFloat = 0
    @State private var scrollTravel: CGFloat = 0
    @State private var entranceStarted = false
    @Namespace private var logoViewport
    @State private var logoTarget: CGRect = .zero
    @State private var logoArrived = false
    @State private var flightFinished = false

    private var entranceOpacity: Double {
        fadesInFromLogo && !reduceMotion && !entranceStarted ? 0.25 : 1
    }

    private var showsFlyingLogo: Bool {
        logoFlight != nil && !reduceMotion && !logoTarget.isEmpty && !flightFinished
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ProviderResultsHeader(
                    provider: provider,
                    fallbackLogo: logoFlight?.artwork,
                    logoOpacity: hidesHeaderLogo ? 0 : 1,
                    titleOpacity: entranceOpacity,
                    viewport: logoViewport,
                    onLogoFrameChange: updateLogoTarget
                )
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    headerHeight = height
                    updateToolbarTitle(travel: scrollTravel, header: height)
                }

                if previewsBlurEntrance && !reduceMotion {
                    ZStack(alignment: .top) {
                        if model.showsInitialLoading {
                            LoadingPosterGrid()
                                .transition(AnyTransition(.blurReplace))
                        } else {
                            VStack(spacing: 0) { results }
                                .transition(AnyTransition(.blurReplace))
                        }
                    }
                    .animation(.easeInOut(duration: 0.27), value: model.isLoading)
                } else {
                    results.opacity(entranceOpacity)
                }
            }
        }
        .refreshable {
            guard model.loadsRemotely else { return }
            async let results: Void = model.load()
            async let recent: Void = model.loadRecent()
            _ = await (results, recent)
        }
        .accessibilityIdentifier("provider-results-scroll")
        .coordinateSpace(name: logoViewport)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            (geometry.contentOffset.y + geometry.contentInsets.top).rounded()
        } action: { _, travel in
            scrollTravel = travel
            updateToolbarTitle(travel: travel, header: headerHeight)
        }
        .overlay {
            if let logoFlight, showsFlyingLogo {
                GeometryReader { geometry in
                    let origin = geometry.frame(in: .global).origin
                    let start = logoFlight.source.offsetBy(dx: -origin.x, dy: -origin.y)
                    let rect = logoArrived ? logoTarget : start
                    Image(uiImage: logoFlight.artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: rect.width, height: rect.height)
                        .clipShape(.rect(cornerRadius: logoArrived ? 12 : max(10, start.width * 0.22)))
                        .position(x: rect.midX, y: rect.midY)
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .task {
            guard fadesInFromLogo, !reduceMotion, !entranceStarted else { return }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            withAnimation(.easeOut(duration: 0.15)) { entranceStarted = true }
        }
        .task {
            guard logoFlight != nil, !reduceMotion else { return }
            // If the header cannot supply a landing point, reveal its normal image.
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            if logoTarget.isEmpty { flightFinished = true }
        }
        .task(id: !logoTarget.isEmpty) {
            guard showsFlyingLogo else { return }
            // Let the overlay render at the tap position before moving it. The
            // task's identity must not depend on transient layout coordinates.
            do {
                try await Task.sleep(for: .milliseconds(32))
                withAnimation(.easeInOut(duration: 0.27), completionCriteria: .removed) {
                    logoArrived = true
                } completion: {
                    flightFinished = true
                }
            } catch {
                // The destination was dismissed before the flight started.
            }
        }
        // Only the native title text changes: keep toolbar placement stable as the logo scrolls away.
        .navigationTitle(showsToolbarTitle ? provider.name : "")
        .toolbarTitleDisplayMode(.inline)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollEdgeEffectHidden(!showsToolbarTitle, for: .top)
        .task(id: model.filterID) {
            guard model.loadsRemotely else { return }
            async let results: Void = model.load()
            async let recent: Void = model.loadRecent()
            _ = await (results, recent)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Section("Media Type") {
                        Picker("Media Type", selection: $model.mediaScope) {
                            ForEach(ProviderMediaScope.allCases) { scope in
                                Text(scope.title).tag(scope)
                            }
                        }
                    }

                    Section("Availability") {
                        Picker("Availability", selection: $model.offerType) {
                            ForEach(ProviderOfferType.allCases) { offerType in
                                Text(offerType.title).tag(offerType)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                .accessibilityLabel("Filters")
                .accessibilityValue("\(model.mediaScope.title), \(model.offerType.title)")
            }
        }
    }

    private var hidesHeaderLogo: Bool {
        // Do not flash the logo at the destination before the overlay mounts.
        logoFlight != nil && !reduceMotion && !flightFinished
    }

    private func updateLogoTarget(_ frame: CGRect) {
        guard let logoFlight, !reduceMotion, !flightFinished, !frame.isEmpty else { return }
        if logoTarget.isEmpty, !logoFlight.canStart {
            flightFinished = true
        } else {
            logoTarget = frame
        }
    }

    private func updateToolbarTitle(travel: CGFloat, header: CGFloat) {
        guard header > 0 else { return }
        // Keep small bounces or inset changes near the edge from flipping
        // between title locations on successive frames.
        let boundary = header - (showsToolbarTitle ? 8 : 0)
        let visible = travel >= boundary
        if visible != showsToolbarTitle { showsToolbarTitle = visible }
    }

    @ViewBuilder
    private var results: some View {
        if model.showsInitialLoading {
            LoadingPosterGrid()
        } else if model.visibleItems.isEmpty, let errorText = model.errorText {
            RetryUnavailableView(title: "Titles Unavailable", message: errorText) {
                Task { await model.load() }
            }
        } else {
            if let errorText = model.errorText {
                RecoveryNotice(message: errorText) { Task { await model.load() } }
                    .disabled(model.isLoading)
            }
            recentReleases

            if model.visibleItems.isEmpty {
                ContentUnavailableView("No Titles", systemImage: "play.tv", description: Text("No \(model.offerType.title.lowercased()) titles were found for this service in \(regionCode)."))
            } else {
                posterGrid
            }

            if model.hasMore {
                paginationFooter
            }

            Text("Availability for \(regionCode). Provider data by JustWatch.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.bottom, 24)
        }
    }

    private var posterGrid: some View {
        MediaPosterGrid(horizontalPadding: 0, rowSpacing: 16) { posterWidth in
            ForEach(model.visibleItems, id: \.mediaID) { item in
                DiscoveryPosterTile(
                    item: item,
                    showTitle: true,
                    showKindBadge: model.mediaScope == .all,
                    posterWidth: posterWidth
                )
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 16)
    }

    @ViewBuilder private var recentReleases: some View {
        if !model.visibleRecentItems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent Releases")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal)
                Text("Movies released or series premiered in the past 30 days.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(model.visibleRecentItems, id: \.mediaID) { item in
                            DiscoveryPosterTile(item: item, showTitle: true, showKindBadge: model.mediaScope == .all,
                                                posterWidth: 100)
                        }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder private var paginationFooter: some View {
        if let message = model.loadMoreError {
            RecoveryNotice(message: message) { Task { await model.loadMore() } }
                .padding(.horizontal)
        } else if !model.mayAutoLoadMore {
            Button("Load More") { Task { await model.loadMore() } }
                .padding(.bottom, 12)
        } else {
            ProviderPageSentinel(isLoading: model.isLoadingMore, load: model.loadMore)
                .id(model.pageID)
        }
    }
}

private struct ProviderPageSentinel: View {
    let isLoading: Bool
    let load: () async -> Void
    @State private var isNearBottom = false

    var body: some View {
        Color.clear
            .frame(height: 44)
            .overlay(alignment: .top) {
                if isLoading { ProgressView().padding(.top, 8) }
            }
            .onScrollVisibilityChange(threshold: 0.3) { isNearBottom = $0 }
            .task(id: isNearBottom) {
                if isNearBottom { await load() }
            }
    }
}

private struct ProviderResultsHeader: View {
    let provider: DiscoveryProvider
    let fallbackLogo: UIImage?
    let logoOpacity: Double
    let titleOpacity: Double
    let viewport: Namespace.ID
    let onLogoFrameChange: (CGRect) -> Void

    private let logoSize: CGFloat = 52
    private let logoCornerRadius: CGFloat = 12

    var body: some View {
        VStack(spacing: 8) {
            if let url = ImageURLBuilder.make(provider.logoPath, size: .profile) {
                CachedArtworkImage(url: url, targetSize: CGSize(width: logoSize, height: logoSize)) { image in
                    image
                        .resizable()
                        .scaledToFit()
                } placeholder: {
                    if let fallbackLogo {
                        Image(uiImage: fallbackLogo).resizable().scaledToFit()
                    } else {
                        Color.clear
                    }
                }
                .frame(width: logoSize, height: logoSize)
                .clipShape(.rect(cornerRadius: logoCornerRadius))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(viewport)).integral } action: { onLogoFrameChange($0) }
                .opacity(logoOpacity)
                .accessibilityHidden(true)
            }

            Text(provider.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("provider-header-name")
                .opacity(titleOpacity)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 18)
    }
}

#if DEBUG
@MainActor
enum ProviderHeaderTestFixture {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("UITEST_PROVIDER_HEADER")
    }

    static var pagingEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("UITEST_PROVIDER_PAGINATION")
    }

    static func discoverPage(kind: MediaKind, page: Int, recent: ProviderReleaseWindow?) -> ProviderDiscoveryPage {
        if let recent {
            let title = kind == .movie ? "Recent Fixture Movie" : "Recent Fixture Show"
            let item = SearchItem(id: 9_001, kind: kind, title: title, posterPath: nil, year: "2026")
            return .init(items: [item], nextPage: nil, datedItems: [.init(item: item, date: recent.end)])
        }
        let titles = (1...18).map {
            SearchItem(id: page * 2_000 + $0, kind: kind,
                       title: "\(kind == .movie ? "Movie" : "Show") Page \(page) Title \($0)",
                       posterPath: nil, year: "2026")
        }
        return .init(items: titles, nextPage: page == 1 ? 2 : nil, datedItems: [])
    }

    static let provider = DiscoveryProvider(
        id: 8, name: "Fixture Service", logoPath: "/test-provider-header.png", displayPriority: 1
    )

    static func seedLogo() {
        guard let url = ImageURLBuilder.make(provider.logoPath, size: .profile) else { return }
        let baseSize = CGSize(width: 64, height: 64)
        let image = UIGraphicsImageRenderer(size: baseSize).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(origin: .zero, size: baseSize))
        }
        for pointSize in [52, 64, 72] as [CGFloat] {
            for scale in [1, 2, 3] as [CGFloat] {
                let size = CGSize(width: pointSize, height: pointSize)
                let pixels = ArtworkLoader.pixelSize(for: size, displayScale: scale)
                ArtworkMemoryCache.shared.insert(image, forKey: ArtworkLoader.cacheKey(url: url, pixelSize: pixels))
            }
        }
    }
    static let items = (1...36).map {
        SearchItem(id: 4_000 + $0, kind: .movie, title: "Provider Fixture \($0)", posterPath: nil, year: "2025")
    }
}
#endif

// MARK: - Previews

#Preview("Services") {
    ProviderBrowserPreview()
}

#Preview("Services, Accessibility Text") {
    ProviderBrowserPreview()
        .environment(\.dynamicTypeSize, .accessibility3)
}

#Preview("Provider Results") {
    ProviderResultsPreview()
}

// MARK: - Preview Support

private enum ProviderPreviewFixtures {
    static let providers = [
        DiscoveryProvider(id: 8, name: "Netflix", logoPath: nil, displayPriority: 1),
        DiscoveryProvider(id: 350, name: "Apple TV+", logoPath: nil, displayPriority: 2),
        DiscoveryProvider(id: 337, name: "Disney+", logoPath: nil, displayPriority: 3),
        DiscoveryProvider(id: 9, name: "Prime Video", logoPath: nil, displayPriority: 4),
        DiscoveryProvider(id: 15, name: "Hulu", logoPath: nil, displayPriority: 5),
        DiscoveryProvider(id: 1899, name: "Max", logoPath: nil, displayPriority: 6),
        DiscoveryProvider(id: 386, name: "Peacock", logoPath: nil, displayPriority: 7),
        DiscoveryProvider(id: 531, name: "Paramount+", logoPath: nil, displayPriority: 8)
    ]

    static let items = [
        SearchItem(id: 301, kind: .movie, title: "Midnight Signal", posterPath: nil, year: "2025"),
        SearchItem(id: 302, kind: .show, title: "Northern Lights", posterPath: nil, year: "2024"),
        SearchItem(id: 303, kind: .movie, title: "The Long Way Home", posterPath: nil, year: "2023"),
        SearchItem(id: 304, kind: .show, title: "Foundation", posterPath: nil, year: "2021")
    ]
}

private struct ProviderBrowserPreview: View {
    private let container: AppContainer
    @State private var model: ProviderBrowseModel

    init() {
        let container = AppContainer.preview()
        let model = ProviderBrowseModel(repository: container.libraryRepository, regionCode: "US")
        model.providers = ProviderPreviewFixtures.providers
        model.hasResolved = true
        model.isLoading = false
        self.container = container
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            ProviderBrowseBody(model: model)
                .navigationTitle("Services")
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
    }
}

private struct ProviderResultsPreview: View {
    private let container: AppContainer
    private let provider: DiscoveryProvider
    @State private var model: ProviderResultsModel

    init() {
        let container = AppContainer.preview()
        let provider = ProviderPreviewFixtures.providers[0]
        let model = ProviderResultsModel(
            providerID: provider.id,
            regionCode: "US",
            repository: container.libraryRepository,
            loadsRemotely: false
        )
        model.items = ProviderPreviewFixtures.items
        model.recentItems = Array(ProviderPreviewFixtures.items.prefix(2))
        model.isLoading = false
        self.container = container
        self.provider = provider
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            ProviderResultsBody(model: model, provider: provider, regionCode: "US")
                .navigationBarTitleDisplayMode(.inline)
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
    }
}
