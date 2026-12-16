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

struct ArtworkDetailRoute: Hashable {
    let id = UUID()
    let destination: ArtworkDetailDestination
    let flight: MoviePosterFlight?
    let previewNamespace: Namespace.ID?
    let movieCatalogSelection: MovieCatalogSelection?

    init(destination: ArtworkDetailDestination, flight: MoviePosterFlight?, previewNamespace: Namespace.ID? = nil,
         movieCatalogSelection: MovieCatalogSelection? = nil) {
        self.destination = destination
        self.flight = flight
        self.previewNamespace = previewNamespace
        self.movieCatalogSelection = movieCatalogSelection
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct OpenArtworkDetailKey: EnvironmentKey {
    static let defaultValue: (@MainActor (ArtworkDetailRoute) -> Void)? = nil
}

extension EnvironmentValues {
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

private struct ArtworkDetailNavigation: ViewModifier {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var route: ArtworkDetailRoute?
    @State private var bridge = MoviePushBridge()

    func body(content: Content) -> some View {
        content
            .environment(\.openArtworkDetail, open)
            .navigationDestination(item: $route) { route in
                switch route.destination {
                case let .media(ref):
                    if let namespace = route.previewNamespace {
                        MediaDetailView(ref: ref, previewsBlurEntrance: true, movieCatalogSelection: route.movieCatalogSelection)
                            .navigationTransition(.zoom(sourceID: ref, in: namespace))
                    } else {
                        MediaDetailView(ref: ref, posterFlight: route.flight, fadesInFromPoster: true, movieCatalogSelection: route.movieCatalogSelection)
                    }
                case let .episode(ref):
                    EpisodeView(ref: ref, bannerFlight: route.flight, fadesInFromArtwork: true)
                case let .provider(provider, regionCode):
                    if let namespace = route.previewNamespace {
                        ProviderResultsView(provider: provider, regionCode: regionCode, previewsBlurEntrance: true)
                            .navigationTransition(.zoom(sourceID: provider.id, in: namespace))
                    } else {
                        ProviderResultsView(provider: provider, regionCode: regionCode, logoFlight: route.flight, fadesInFromLogo: true)
                    }
                }
            }
            .background {
                MoviePushBridgeReader(bridge: bridge)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private func open(_ requested: ArtworkDetailRoute) {
        guard route == nil else { return }
        if case let .media(ref) = requested.destination {
            container.contentRepository.startSupplementaryDetails(
                for: ref, regionCode: ContentRepository.currentRegion
            )
        }
        let flight = reduceMotion ? nil : requested.flight
        let previewNamespace = reduceMotion ? nil : requested.previewNamespace
        var instant = flight != nil
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if !reduceMotion, arguments.contains("UITEST_MODE"), arguments.contains("UITEST_MOVIE_INSTANT_PUSH") {
            instant = true
        }
        #endif
        if instant && previewNamespace == nil { bridge.arm() }
        route = ArtworkDetailRoute(destination: requested.destination, flight: flight, previewNamespace: previewNamespace,
                                   movieCatalogSelection: requested.movieCatalogSelection)
    }
}
