import SwiftUI
import UIKit

/// Keeps the native path, back item, and interactive pop. The preview draws its
/// artwork alongside the system transition instead of installing another gesture.
@MainActor
final class MoviePushBridge: NSObject, UINavigationControllerDelegate {
    weak var reader: UIViewController?
    private weak var navigation: UINavigationController?
    private weak var origin: UIViewController?
    private weak var originalDelegate: (any UINavigationControllerDelegate)?
    private var armed = false
    private var expiry: Task<Void, Never>?
    private var artworkReturn: ArtworkReturn?
    private weak var artworkDestination: UIViewController?

    func arm(returnFlight: MoviePosterFlight?, sourceRadius: CGFloat) {
        restore()
        guard let navigation = reader?.navigationController,
              navigation.transitionCoordinator == nil,
              let origin = navigation.topViewController else { return }
        self.navigation = navigation
        self.origin = origin
        if let returnFlight, let window = navigation.view.window {
            artworkReturn = ArtworkReturn(flight: returnFlight, sourceRadius: sourceRadius, windowSize: window.bounds.size)
        }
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
        artworkReturn = nil
        artworkDestination = nil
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
            artworkDestination = artworkReturn == nil ? nil : toVC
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
        guard animated, viewController === origin, let artworkDestination,
              let coordinator = navigationController.transitionCoordinator,
              coordinator.viewController(forKey: .from) === artworkDestination
        else { return }
        artworkReturn?.animate(alongside: coordinator)
    }

    func recordReturnTarget(_ frame: CGRect, radius: CGFloat) {
        artworkReturn?.target = frame
        artworkReturn?.targetRadius = radius
    }

    func navigationController(
        _ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool
    ) {
        originalDelegate?.navigationController?(navigationController, didShow: viewController, animated: animated)
        if artworkDestination != nil, viewController !== origin {
            expiry?.cancel()
            expiry = nil
        } else {
            restore()
        }
    }
}

/// Copies the already-rendered pages only while a real system pop is active. If
/// the tile/header is offscreen or layout changed, it leaves native pop untouched.
@MainActor
private final class ArtworkReturn {
    let flight: MoviePosterFlight
    let sourceRadius: CGFloat
    let windowSize: CGSize
    var target: CGRect = .zero
    var targetRadius: CGFloat = 0
    private var active = false

    init(flight: MoviePosterFlight, sourceRadius: CGFloat, windowSize: CGSize) {
        self.flight = flight
        self.sourceRadius = sourceRadius
        self.windowSize = windowSize
    }

    func animate(alongside coordinator: any UIViewControllerTransitionCoordinator) {
        let container = coordinator.containerView
        guard !active, let window = container.window, window.bounds.size == windowSize,
              let from = coordinator.view(forKey: .from), let to = coordinator.view(forKey: .to),
              container.bounds.width > 0, container.bounds.height > 0
        else { return }
        let start = container.convert(target, from: window)
        let finish = container.convert(flight.source, from: window)
        let visibleBounds = container.bounds.insetBy(dx: -1, dy: -1)
        guard !start.isEmpty, !finish.isEmpty,
              visibleBounds.contains(start), visibleBounds.contains(finish),
              let outgoing = from.snapshotView(afterScreenUpdates: false),
              let incoming = to.snapshotView(afterScreenUpdates: false)
        else { return }

        let overlay = UIView(frame: container.bounds)
        overlay.isUserInteractionEnabled = false
        overlay.accessibilityElementsHidden = true
        overlay.clipsToBounds = true
        overlay.backgroundColor = from.backgroundColor ?? .systemBackground

        // Ignore the native page translation; the snapshots are stationary and
        // the coordinator drives both the crossfade and artwork motion on swipes.
        outgoing.frame = container.bounds
        incoming.frame = container.bounds
        mask(outgoing, around: start, cornerRadius: targetRadius)
        mask(incoming, around: finish, cornerRadius: sourceRadius)
        incoming.alpha = 0
        overlay.addSubview(outgoing)
        overlay.addSubview(incoming)

        let artwork = UIImageView(image: flight.artwork)
        artwork.frame = start
        artwork.contentMode = .scaleAspectFill
        artwork.clipsToBounds = true
        artwork.layer.cornerCurve = .continuous
        artwork.layer.cornerRadius = targetRadius
        overlay.addSubview(artwork)
        container.addSubview(overlay)
        active = true

        let registered = coordinator.animateAlongsideTransition(in: container, animation: { _ in
            incoming.alpha = 1
            outgoing.alpha = 0
            artwork.frame = finish
            artwork.layer.cornerRadius = self.sourceRadius
        }, completion: { _ in
            overlay.removeFromSuperview()
            self.active = false
        })
        if !registered {
            overlay.removeFromSuperview()
            active = false
        }
    }

    private func mask(_ snapshot: UIView, around frame: CGRect, cornerRadius: CGFloat) {
        let artworkFrame = frame.offsetBy(dx: -snapshot.frame.minX, dy: -snapshot.frame.minY)
        let mask = CAShapeLayer()
        mask.frame = snapshot.bounds
        let path = UIBezierPath(rect: snapshot.bounds)
        path.append(UIBezierPath(roundedRect: artworkFrame, cornerRadius: cornerRadius))
        mask.path = path.cgPath
        mask.fillRule = .evenOdd
        snapshot.layer.mask = mask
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

/// Observes the service destination's own native disappearance without
/// keeping a replacement navigation delegate installed during swipe-back.
private struct ProviderArtworkReturnReader: UIViewControllerRepresentable {
    let artwork: ArtworkReturn

    func makeUIViewController(context: Context) -> Reader { Reader(artwork: artwork) }
    func updateUIViewController(_ reader: Reader, context: Context) { reader.artwork = artwork }

    final class Reader: UIViewController {
        var artwork: ArtworkReturn

        init(artwork: ArtworkReturn) {
            self.artwork = artwork
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard animated,
                  let navigationController,
                  let coordinator = transitionCoordinator,
                  let from = coordinator.viewController(forKey: .from),
                  let to = coordinator.viewController(forKey: .to),
                  navigationController.viewControllers.contains(to),
                  from.isMovingFromParent || !navigationController.viewControllers.contains(from)
            else { return }
            var ancestor: UIViewController? = self
            while let current = ancestor {
                if current === from {
                    artwork.animate(alongside: coordinator)
                    return
                }
                ancestor = current.parent
            }
        }
    }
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
    let contentTransition: InternalArtworkContentTransition?

    init(destination: ArtworkDetailDestination, flight: MoviePosterFlight?, contentTransition: InternalArtworkContentTransition? = nil) {
        self.destination = destination
        self.flight = flight
        self.contentTransition = contentTransition
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct OpenArtworkDetailKey: EnvironmentKey {
    static let defaultValue: (@MainActor (ArtworkDetailRoute) -> Void)? = nil
}

private struct ArtworkContentTransitionKey: EnvironmentKey {
    static let defaultValue: InternalArtworkContentTransition? = nil
}

private struct ReportArtworkReturnTargetKey: EnvironmentKey {
    static let defaultValue: (@MainActor (CGRect, CGFloat) -> Void)? = nil
}

extension EnvironmentValues {
    var artworkContentTransition: InternalArtworkContentTransition? {
        get { self[ArtworkContentTransitionKey.self] }
        set { self[ArtworkContentTransitionKey.self] = newValue }
    }

    var reportArtworkReturnTarget: (@MainActor (CGRect, CGFloat) -> Void)? {
        get { self[ReportArtworkReturnTargetKey.self] }
        set { self[ReportArtworkReturnTargetKey.self] = newValue }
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

private struct ArtworkDetailNavigation: ViewModifier {
    @Environment(AppContainer.self) private var container
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var route: ArtworkDetailRoute?
    @State private var bridge = MoviePushBridge()
    @State private var providerReturn: ArtworkReturn?
    @State private var previewAvailable = false
    @AppStorage(InternalArtworkContentTransition.storageKey) private var previewEffect: InternalArtworkContentTransition = .blurReplace

    func body(content: Content) -> some View {
        content
            .environment(\.openArtworkDetail, open)
            .navigationDestination(item: $route) { route in
                destination(for: route)
                    .environment(\.artworkContentTransition, route.contentTransition)
                    .environment(\.reportArtworkReturnTarget, returnTargetReporter(for: route))
                    .background {
                        if case .provider = route.destination, let providerReturn {
                            ProviderArtworkReturnReader(artwork: providerReturn)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .task { previewAvailable = await TransitionLabView.routeExperimentsAvailable() }
            .background {
                MoviePushBridgeReader(bridge: bridge)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private func returnTargetReporter(for route: ArtworkDetailRoute) -> (@MainActor (CGRect, CGFloat) -> Void)? {
        guard route.contentTransition != nil else { return nil }
        if case .provider = route.destination {
            guard let providerReturn else { return nil }
            return { frame, radius in
                providerReturn.target = frame
                providerReturn.targetRadius = radius
            }
        }
        return { frame, radius in bridge.recordReturnTarget(frame, radius: radius) }
    }

    @ViewBuilder
    private func destination(for route: ArtworkDetailRoute) -> some View {
        let usesBlur = route.contentTransition == .blurReplace
        switch route.destination {
        case let .media(ref):
            MediaDetailView(ref: ref, posterFlight: route.flight, fadesInFromPoster: !usesBlur, previewsBlurEntrance: usesBlur)
        case let .episode(ref):
            EpisodeView(ref: ref, bannerFlight: route.flight, fadesInFromArtwork: true)
        case let .provider(provider, regionCode):
            ProviderResultsView(provider: provider, regionCode: regionCode, logoFlight: route.flight, fadesInFromLogo: true)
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
        let effect = previewAvailable && !reduceMotion ? previewEffect : nil
        var instant = flight != nil
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if !reduceMotion, arguments.contains("UITEST_MODE"), arguments.contains("UITEST_MOVIE_INSTANT_PUSH") {
            instant = true
        }
        #endif
        providerReturn = nil
        if instant || effect != nil {
            let radius: CGFloat
            switch requested.destination {
            case .media: radius = PosterImage.defaultCornerRadius
            case .episode: radius = flight?.sourceCornerRadius ?? 18
            case .provider:
                radius = max(10, (flight?.source.width ?? 0) * 0.22)
                if effect != nil, let flight, let window = bridge.reader?.view.window {
                    providerReturn = ArtworkReturn(flight: flight, sourceRadius: radius, windowSize: window.bounds.size)
                }
                if instant { bridge.arm(returnFlight: nil, sourceRadius: radius) }
                route = ArtworkDetailRoute(destination: requested.destination, flight: flight, contentTransition: effect)
                return
            }
            bridge.arm(returnFlight: effect == nil ? nil : flight, sourceRadius: radius)
        }
        route = ArtworkDetailRoute(destination: requested.destination, flight: flight, contentTransition: effect)
    }
}
