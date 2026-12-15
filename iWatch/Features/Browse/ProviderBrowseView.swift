import Observation
import SwiftUI
import UIKit
import SwiftData

// MARK: - Provider Browser State

@MainActor
@Observable
private final class ProviderBrowseModel {
    private let repository: LibraryRepository
    let regionCode: String

    var providers: [DiscoveryProvider] = []
    var isLoading = true
    var errorText: String?

    init(repository: LibraryRepository, regionCode: String) {
        self.repository = repository
        self.regionCode = regionCode
    }

    func load() async {
        #if DEBUG
        if ProviderHeaderTestFixture.isEnabled {
            ProviderHeaderTestFixture.seedLogo()
            providers = [ProviderHeaderTestFixture.provider]
            isLoading = false
            return
        }
        #endif
        isLoading = true
        defer { isLoading = false }
        do {
            providers = try await repository.watchProviders(regionCode: regionCode)
            errorText = nil
        } catch {
            guard !error.isCancelled else { return }
            providers = []
            errorText = UserFacingError.message(for: error)
        }
    }
}

// MARK: - Provider Browser Screen

struct ProviderBrowseView: View {
    @Environment(AppContainer.self) private var container
    @State private var model: ProviderBrowseModel?

    var body: some View {
        Group {
            if let model {
                ProviderBrowseBody(model: model)
            } else {
                ProgressView()
                    .task {
                        let newModel = ProviderBrowseModel(
                            repository: container.libraryRepository,
                            regionCode: Locale.current.region?.identifier ?? "US"
                        )
                        await newModel.load()
                        guard !Task.isCancelled else { return }
                        model = newModel
                    }
            }
        }
        .artworkDetailNavigation()
        .navigationTitle("Services")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Provider Browser Content

private struct ProviderBrowseBody: View {
    @Bindable var model: ProviderBrowseModel
    @State private var previewsProviderMotion = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 2 : 4
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
    }

    private var providerSize: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 72 : 64
    }

    var body: some View {
        Group {
            if model.isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText = model.errorText {
                ContentUnavailableView("Services Unavailable", systemImage: "wifi.exclamationmark", description: Text(errorText))
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(model.providers) { provider in
                            ProviderArtworkLink(
                                provider: provider, regionCode: model.regionCode, size: providerSize,
                                previewsProviderMotion: previewsProviderMotion
                            )
                        }
                    }
                    .padding()

                    Text("Availability for \(Locale.current.localizedString(forRegionCode: model.regionCode) ?? model.regionCode). Provider data by JustWatch.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .padding(.bottom, 24)
                }
            }
        }
        .task { previewsProviderMotion = await TransitionLabView.routeExperimentsAvailable() }
    }
}

// MARK: - Provider Components

struct ProviderArtworkLink: View {
    let provider: DiscoveryProvider
    let regionCode: String
    let size: CGFloat
    var showsCaption = true
    var previewsProviderMotion = false
    @Namespace private var navigation

    @Environment(\.openArtworkDetail) private var openArtworkDetail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var logoFrame: CGRect = .zero

    var body: some View {
        Group {
            if let openArtworkDetail {
                Button {
                    openArtworkDetail(ArtworkDetailRoute(
                        destination: .provider(provider, regionCode: regionCode),
                        flight: usesPreviewMotion ? nil : logoFlight,
                        previewNamespace: usesPreviewMotion ? navigation : nil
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
        previewsProviderMotion && !reduceMotion && provider.logoPath != nil && openArtworkDetail != nil
    }

    private var tile: some View {
        ServiceProviderTile(
            name: provider.name,
            logoPath: provider.logoPath,
            size: size,
            caption: showsCaption ? provider.name : nil,
            captionWeight: .regular,
            onLogoFrameChange: usesPreviewMotion ? nil : { logoFrame = $0 },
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
    var isLoading = true
    var errorText: String?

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
        #if DEBUG
        if ProviderHeaderTestFixture.isEnabled {
            items = ProviderHeaderTestFixture.items
            isLoading = false
            return
        }
        #endif
        let requestedScope = mediaScope
        let requestedOfferType = offerType
        isLoading = true
        errorText = nil

        do {
            let loadedItems: [SearchItem]
            switch requestedScope {
            case .all:
                async let movies = repository.discover(
                    kind: .movie,
                    providerID: providerID,
                    offerType: requestedOfferType,
                    regionCode: regionCode
                )
                async let shows = repository.discover(
                    kind: .show,
                    providerID: providerID,
                    offerType: requestedOfferType,
                    regionCode: regionCode
                )
                loadedItems = try await interleaved(movies, shows)
            case .movies:
                loadedItems = try await repository.discover(
                    kind: .movie,
                    providerID: providerID,
                    offerType: requestedOfferType,
                    regionCode: regionCode
                )
            case .shows:
                loadedItems = try await repository.discover(
                    kind: .show,
                    providerID: providerID,
                    offerType: requestedOfferType,
                    regionCode: regionCode
                )
            }

            guard !Task.isCancelled, requestedScope == mediaScope, requestedOfferType == offerType else { return }
            items = loadedItems
        } catch {
            guard !error.isCancelled else { return }
            guard requestedScope == mediaScope, requestedOfferType == offerType else { return }
            items = []
            errorText = UserFacingError.message(for: error)
        }
        guard requestedScope == mediaScope, requestedOfferType == offerType else { return }
        isLoading = false
    }

    var filterID: String { "\(mediaScope.rawValue)-\(offerType.rawValue)" }
}

private enum ProviderMediaScope: String, CaseIterable, Identifiable {
    case all
    case movies
    case shows

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

private func interleaved(_ movies: [SearchItem], _ shows: [SearchItem]) -> [SearchItem] {
    var items: [SearchItem] = []
    items.reserveCapacity(movies.count + shows.count)

    for index in 0 ..< max(movies.count, shows.count) {
        if movies.indices.contains(index) { items.append(movies[index]) }
        if shows.indices.contains(index) { items.append(shows[index]) }
    }
    return items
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
        .navigationBarTitleDisplayMode(.inline)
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
        DetailToolbarLayout { rail in
            providerScroll(usesContentTitle: usesContentTitle(for: rail))
        }
    }

    private func usesContentTitle(for rail: DetailRailLayout) -> Bool {
        #if DEBUG
        if ProviderHeaderTestFixture.forcesContentTitle { return true }
        #endif
        return rail.edge != nil
    }

    private func providerScroll(usesContentTitle: Bool) -> some View {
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
                        if model.isLoading {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 180)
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
        .overlay(alignment: .top) {
            // The vertical toolbar does not present its principal item on Duo.
            // Pin the compact title to the content instead, without moving it.
            if usesContentTitle && showsToolbarTitle {
                compactTitle
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.regularMaterial)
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
        .navigationTitle("")
        .task(id: model.filterID) {
            guard model.loadsRemotely else { return }
            await model.load()
        }
        .toolbar {
            // Keep the toolbar structure constant while scrolling. Changing
            // navigationTitle here reflows the Duo chrome and its scroll insets.
            if !usesContentTitle {
                ToolbarItem(placement: .principal) {
                    compactTitle
                        .opacity(showsToolbarTitle ? 1 : 0)
                        .accessibilityHidden(!showsToolbarTitle)
                }
            }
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

    private var compactTitle: some View {
        Text(provider.name)
            .font(.headline)
            .lineLimit(1)
            .accessibilityIdentifier("provider-toolbar-title")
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
        if model.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 180)
        } else if let errorText = model.errorText {
            ContentUnavailableView("Titles Unavailable", systemImage: "wifi.exclamationmark", description: Text(errorText))
        } else if model.items.isEmpty {
            ContentUnavailableView("No Titles", systemImage: "play.tv", description: Text("No \(model.offerType.title.lowercased()) titles were found for this service in \(regionCode)."))
        } else {
            MediaPosterGrid(horizontalPadding: 0, rowSpacing: 16) { posterWidth in
                ForEach(model.items, id: \.mediaID) { item in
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

            Text("Availability for \(regionCode). Provider data by JustWatch.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.bottom, 24)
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

    static var forcesContentTitle: Bool {
        isEnabled && ProcessInfo.processInfo.arguments.contains("UITEST_PROVIDER_CONTENT_TITLE")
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
