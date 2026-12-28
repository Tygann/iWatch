import SwiftUI
import UIKit

/// One-shot adapter for an artwork push. Keep the SwiftUI path, back item and UIKit
/// interactive pop. Do not install a gesture or change navigation for other routes.
@MainActor
final class MoviePushBridge: NSObject, UINavigationControllerDelegate {
    weak var reader: UIViewController?
    private weak var navigation: UINavigationController?
    private weak var origin: UIViewController?
    private weak var originalDelegate: (any UINavigationControllerDelegate)?
    private var armed = false
    private var expiry: Task<Void, Never>?

    func arm() {
        restore()
        guard let navigation = reader?.navigationController,
              navigation.transitionCoordinator == nil,
              let origin = navigation.topViewController else { return }
        self.navigation = navigation
        self.origin = origin
        originalDelegate = navigation.delegate
        armed = true
        navigation.delegate = self
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.restore()
        }
    }

    private func restore() {
        expiry?.cancel()
        expiry = nil
        if let navigation, navigation.delegate === self {
            navigation.delegate = originalDelegate
        }
        armed = false
        origin = nil
        navigation = nil
        originalDelegate = nil
    }

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        if armed, operation == .push, fromVC === origin {
            armed = false
            return InstantMoviePush()
        }
        return originalDelegate?.navigationController?(
            navigationController, animationControllerFor: operation, from: fromVC, to: toVC
        )
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? {
        if animationController is InstantMoviePush { return nil }
        return originalDelegate?.navigationController?(
            navigationController, interactionControllerFor: animationController
        )
    }

    func navigationController(
        _ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool
    ) {
        originalDelegate?.navigationController?(navigationController, willShow: viewController, animated: animated)
    }

    func navigationController(
        _ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool
    ) {
        originalDelegate?.navigationController?(navigationController, didShow: viewController, animated: animated)
        restore()
    }
}

struct MoviePushBridgeReader: UIViewControllerRepresentable {
    let bridge: MoviePushBridge

    func makeUIViewController(context: Context) -> UIViewController {
        let reader = UIViewController()
        reader.view.backgroundColor = .clear
        bridge.reader = reader
        return reader
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

@MainActor
private final class InstantMoviePush: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        0
    }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        guard let destination = transitionContext.viewController(forKey: .to),
              let view = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        view.frame = transitionContext.finalFrame(for: destination)
        transitionContext.containerView.addSubview(view)
        view.layoutIfNeeded()
        transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
    }
}

enum ArtworkDetailDestination {
    case media(MediaRef)
    case episode(EpisodeRef)
    case provider(DiscoveryProvider, regionCode: String)
}

struct ArtworkZoomSource {
    let id: AnyHashable
    let namespace: Namespace.ID
}

struct ArtworkDetailRoute: Hashable, Identifiable {
    let id = UUID()
    let destination: ArtworkDetailDestination
    let flight: MoviePosterFlight?
    let sourcePosterWidth: CGFloat?
    let zoomSource: ArtworkZoomSource?
    let labStyle: ArtworkNavigationStyle?
    let movieCatalogSelection: MovieCatalogSelection?
    let episodePickerSeed: EpisodePickerSeed?

    init(
        destination: ArtworkDetailDestination, flight: MoviePosterFlight? = nil,
        sourcePosterWidth: CGFloat? = nil,
        zoomSource: ArtworkZoomSource? = nil, labStyle: ArtworkNavigationStyle? = nil,
        movieCatalogSelection: MovieCatalogSelection? = nil, episodePickerSeed: EpisodePickerSeed? = nil
    ) {
        self.destination = destination
        self.flight = flight
        self.sourcePosterWidth = sourcePosterWidth
        self.zoomSource = zoomSource
        self.labStyle = labStyle
        self.movieCatalogSelection = movieCatalogSelection
        self.episodePickerSeed = episodePickerSeed
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct OpenArtworkDetailKey: EnvironmentKey {
    static let defaultValue: (@MainActor (ArtworkDetailRoute) -> Void)? = nil
}

private struct NativeArtworkCrossfadeKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ArtworkZoomEnabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var usesNativeArtworkCrossfade: Bool {
        get { self[NativeArtworkCrossfadeKey.self] }
        set { self[NativeArtworkCrossfadeKey.self] = newValue }
    }

    var artworkZoomEnabled: Bool {
        get { self[ArtworkZoomEnabledKey.self] }
        set { self[ArtworkZoomEnabledKey.self] = newValue }
    }


    var openArtworkDetail: (@MainActor (ArtworkDetailRoute) -> Void)? {
        get { self[OpenArtworkDetailKey.self] }
        set { self[OpenArtworkDetailKey.self] = newValue }
    }
}

extension View {
    /// Install on the screen, outside its lazy grids, so pushes stay on its native stack.
    func artworkDetailNavigation() -> some View {
        modifier(ArtworkDetailNavigation())
    }
}

struct ArtworkMediaDetailLink<Label: View>: View {
    @Environment(\.openArtworkDetail) private var openArtworkDetail
    let ref: MediaRef
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let openArtworkDetail {
            Button { openArtworkDetail(ArtworkDetailRoute(destination: .media(ref))) } label: { label() }
        } else {
            NavigationLink { MediaDetailView(ref: ref) } label: { label() }
        }
    }
}

/// Native sheets support interactive swipe-down on compact layouts. On a
/// truly wide window they constrain the detail to a narrow centered column;
/// preserve the existing two-pane cover rather than regress that layout.
enum PosterSheetPresentation {
    static func usesSheet(for size: CGSize) -> Bool {
        guard size.width.isFinite, size.height.isFinite,
              size.height >= DetailPanelWidths.minimumWindowHeight else { return true }
        return DetailPanelWidths(availableWidth: size.width) == nil
    }
}

private struct ArtworkDetailNavigation: ViewModifier {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var route: ArtworkDetailRoute?
    @State private var presentedDetail: ArtworkDetailRoute?
    @State private var presentedSheet: ArtworkDetailRoute?
    @State private var presenterSize = CGSize.zero
    @State private var bridge = MoviePushBridge()
    @State private var labAvailable = false
    @AppStorage(ArtworkNavigationStyle.storageKey) private var navStyle: ArtworkNavigationStyle = .automatic
    @AppStorage(ArtworkNavigationStyle.slideKey) private var slidesArtwork = true

    func body(content: Content) -> some View {
        content
            .environment(\.openArtworkDetail, open)
            .environment(\.usesNativeArtworkCrossfade, usesAutomaticDetailPresentation)
            .environment(\.artworkZoomEnabled, labAvailable && navStyle == .zoom && !reduceMotion)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { presenterSize = $0 }
            .task {
                ArtworkNavigationStyle.migrateRetiredPosterFade()
                labAvailable = await TransitionLabView.routeExperimentsAvailable()
            }
            .navigationDestination(item: $route) { route in
                labDestination(for: route)
            }
            .fullScreenCover(item: $presentedDetail) { presentation in
                if #available(iOS 27.0, *) {
                    ArtworkCoverContent(route: presentation) { presentedDetail = nil }
                        .navigationTransition(.crossFade)
                }
            }
            .sheet(item: $presentedSheet) { presentation in
                if #available(iOS 27.0, *) {
                    ArtworkCoverContent(route: presentation) { presentedSheet = nil }
                        .navigationTransition(.crossFade)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                        .presentationContentInteraction(.scrolls)
                }
            }
            .background {
                MoviePushBridgeReader(bridge: bridge)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    @ViewBuilder
    private func labDestination(for route: ArtworkDetailRoute) -> some View {
        if route.labStyle == .zoom, let source = route.zoomSource {
            detail(for: route).navigationTransition(.zoom(sourceID: source.id, in: source.namespace))
        } else if #available(iOS 27.0, *), route.labStyle == .crossFade {
            detail(for: route).navigationTransition(.crossFade)
        } else {
            detail(for: route)
        }
    }

    @ViewBuilder
    private func detail(for route: ArtworkDetailRoute) -> some View {
        let preserveEntrance = route.labStyle == nil || route.flight != nil
        switch route.destination {
        case let .media(ref):
            MediaDetailView(ref: ref, posterFlight: route.flight, fadesInFromPoster: preserveEntrance,
                            movieCatalogSelection: route.movieCatalogSelection)
        case let .episode(ref):
            EpisodeView(ref: ref, bannerFlight: route.flight, fadesInFromArtwork: preserveEntrance)
        case let .provider(provider, regionCode):
            ProviderResultsView(provider: provider, regionCode: regionCode, logoFlight: route.flight, fadesInFromLogo: preserveEntrance)
        }
    }

    private var usesAutomaticDetailPresentation: Bool {
        guard #available(iOS 27.0, *), navStyle == .automatic else { return false }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("UITEST_MODE"),
           arguments.contains("UITEST_MOVIE_INSTANT_PUSH") ||
           arguments.contains("UITEST_ARTWORK_RETURN_PREVIEW") { return false }
        #endif
        return true
    }

    private func open(_ requested: ArtworkDetailRoute) {
        guard route == nil, presentedDetail == nil, presentedSheet == nil else { return }
        if case let .media(ref) = requested.destination {
            container.contentRepository.startSupplementaryDetails(
                for: ref, regionCode: ContentRepository.currentRegion
            )
        }
        if usesAutomaticDetailPresentation {
            // Poster details use native sheet interaction with a stationary
            // crossfade for tap/close. Keep episode and provider covers and
            // ordinary stack navigation unchanged.
            if case .media = requested.destination,
               PosterSheetPresentation.usesSheet(for: presenterSize) {
                presentedSheet = requested
                return
            }
            presentedDetail = requested
            return
        }
        let resolved = labAvailable ? navStyle.resolved(
            reduceMotion: reduceMotion, hasSource: requested.zoomSource != nil,
            crossFadeSupported: ArtworkNavigationStyle.crossFadeSupported
        ) : nil
        let allowsSlide = !reduceMotion && (!labAvailable || (slidesArtwork && navStyle.allowsArtworkSlide(reduceMotion: reduceMotion)))
        let flight = allowsSlide ? requested.flight : nil
        var instant = flight != nil
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if !reduceMotion, arguments.contains("UITEST_MODE"), arguments.contains("UITEST_MOVIE_INSTANT_PUSH") {
            instant = true
        }
        #endif
        if instant && (resolved == nil || resolved == .automatic) { bridge.arm() }
        route = ArtworkDetailRoute(destination: requested.destination, flight: flight,
                                   zoomSource: requested.zoomSource, labStyle: resolved,
                                   movieCatalogSelection: requested.movieCatalogSelection)
    }
}


/// Keep the presenting list in place while the native cover owns its own navigation.
private struct ArtworkCoverContent: View {
    let route: ArtworkDetailRoute
    let close: () -> Void

    var body: some View {
        NavigationStack {
            switch route.destination {
            case let .media(ref):
                MediaDetailView(
                    ref: ref, onClose: close, closeOnLeading: true,
                    sourcePosterWidth: route.sourcePosterWidth, movieCatalogSelection: route.movieCatalogSelection
                )
                .artworkDetailNavigation()
            case let .episode(ref):
                EpisodeView(ref: ref, onClose: close, closeOnLeading: true, pickerSeed: route.episodePickerSeed)
                    .artworkDetailNavigation()
            case let .provider(provider, regionCode):
                ProviderResultsView(provider: provider, regionCode: regionCode)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(role: .close, action: close)
                                .accessibilityIdentifier("provider-detail-close")
                        }
                    }
            }
        }
    }
}
