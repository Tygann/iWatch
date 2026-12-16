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
            artworkReturn = ArtworkReturn(flight: returnFlight, sourceRadius: sourceRadius, windowSize: window.bounds.size, source: origin.viewIfLoaded)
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

    #if DEBUG
    func installVisualProbe(capture: @escaping (UIImage) -> Void, report: @escaping (String) -> Void) {
        artworkReturn?.renderedSample = capture
        artworkReturn?.report = report
    }
    #endif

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
    private let visibleSourceSnapshot: UIView?
    var target: CGRect = .zero
    var targetRadius: CGFloat = 0
    private var active = false
    #if DEBUG
    var renderedSample: ((UIImage) -> Void)?
    var report: ((String) -> Void)?
    #endif

    init(flight: MoviePosterFlight, sourceRadius: CGFloat, windowSize: CGSize, source: UIView?) {
        self.flight = flight
        self.sourceRadius = sourceRadius
        self.windowSize = windowSize
        // UIKit may not yet have put the source page back on-screen when
        // a pop starts. Capture its visible pixels before the push instead.
        visibleSourceSnapshot = source.flatMap { Self.renderedSnapshot(of: $0) ?? $0.snapshotView(afterScreenUpdates: false) }
    }

    private static func renderedSnapshot(of view: UIView) -> UIView? {
        guard view.window != nil, !view.bounds.isEmpty else { return nil }
        let bounds = CGRect(origin: .zero, size: view.bounds.size)
        var drew = false
        let image = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            drew = view.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        return drew ? UIImageView(image: image) : nil
    }

    func animate(alongside coordinator: any UIViewControllerTransitionCoordinator) {
        let container = coordinator.containerView
        guard !active else { return }
        guard let window = container.window, window.bounds.size == windowSize,
              let from = coordinator.view(forKey: .from), let to = coordinator.view(forKey: .to),
              container.bounds.width > 0, container.bounds.height > 0
        else {
            #if DEBUG
            report?("visual proof skipped: missing window, changed size, or missing transition view")
            #endif
            return
        }
        let start = container.convert(target, from: window)
        let finish = container.convert(flight.source, from: window)
        let visibleBounds = container.bounds.insetBy(dx: -1, dy: -1)
        guard !start.isEmpty, !finish.isEmpty,
              visibleBounds.contains(start), visibleBounds.contains(finish) else {
            #if DEBUG
            report?("visual proof skipped: invalid artwork geometry; start \(start) finish \(finish) visible \(visibleBounds)")
            #endif
            return
        }
        let outgoing = from.snapshotView(afterScreenUpdates: false) ?? Self.renderedSnapshot(of: from)
        let incoming = visibleSourceSnapshot ?? to.snapshotView(afterScreenUpdates: false) ?? Self.renderedSnapshot(of: to)
        guard let outgoing, let incoming else {
            #if DEBUG
            report?("visual proof skipped: outgoing snapshot=\(outgoing != nil), incoming snapshot=\(incoming != nil)")
            #endif
            return
        }

        let overlay = UIView(frame: container.bounds)
        overlay.isUserInteractionEnabled = false
        overlay.accessibilityElementsHidden = true
        overlay.clipsToBounds = true
        overlay.backgroundColor = .systemBackground

        // Ignore the native page translation; the snapshots are stationary and
        // the coordinator drives both the crossfade and artwork motion on swipes.
        outgoing.alpha = 1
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

        #if DEBUG
        let visualProbe = renderedSample.map { capture in
            ArtworkReturnVisualProbe(overlay: overlay, artwork: artwork, outgoing: outgoing, incoming: incoming,
                                     start: start, finish: finish, capture: capture)
        }
        #endif
        let registered = coordinator.animateAlongsideTransition(in: container, animation: { _ in
            incoming.alpha = 1
            outgoing.alpha = 0
            artwork.frame = finish
            artwork.layer.cornerRadius = self.sourceRadius
        }, completion: { context in
            #if DEBUG
            visualProbe?.stop()
            if let visualProbe {
                let outcome = context.isCancelled ? "cancelled" : (context.initiallyInteractive ? "swipe" : "back")
                self.report?(visualProbe.didCapture ? outcome : "\(outcome) missing frame: \(visualProbe.diagnostics)")
            }
            #endif
            overlay.removeFromSuperview()
            self.active = false
        })
        #if DEBUG
        if registered { visualProbe?.startCapture() }
        else { report?("visual proof skipped: native coordinator rejected alongside animation") }
        #endif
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

/// Observes service return without replacing or steering native navigation.
@MainActor
private final class ProviderLogoReturn {
    private let composite: ArtworkReturn
    weak var sourceController: UIViewController?

    var target: CGRect {
        get { composite.target }
        set { composite.target = newValue }
    }

    var targetRadius: CGFloat {
        get { composite.targetRadius }
        set { composite.targetRadius = newValue }
    }

    #if DEBUG
    var report: ((String) -> Void)? {
        get { composite.report }
        set { composite.report = newValue }
    }

    var renderedSample: ((UIImage) -> Void)? {
        get { composite.renderedSample }
        set { composite.renderedSample = newValue }
    }
    #endif

    init(flight: MoviePosterFlight, sourceRadius: CGFloat, window: UIWindow, source: UIViewController) {
        composite = ArtworkReturn(
            flight: flight, sourceRadius: sourceRadius, windowSize: window.bounds.size, source: source.viewIfLoaded
        )
        sourceController = source
    }

    func observe(_ coordinator: (any UIViewControllerTransitionCoordinator)?) {
        guard let coordinator, let sourceController,
              coordinator.viewController(forKey: .to) === sourceController,
              coordinator.viewController(forKey: .from) != nil else { return }
        composite.animate(alongside: coordinator)
    }
}

#if DEBUG
/// On test launches only, require a real in-flight presentation frame, not
/// UIKit's already-committed model layer endpoints.
@MainActor
private final class ArtworkReturnVisualProbe: NSObject {
    private let overlay: UIView
    private let artwork: UIImageView
    private let outgoing: UIView
    private let incoming: UIView
    private let start: CGRect
    private let finish: CGRect
    private let capture: (UIImage) -> Void
    private var displayLink: CADisplayLink?
    private(set) var didCapture = false
    private var ticks = 0
    private var layers = 0
    private var fades = 0
    private var stationary = 0
    private var moving = 0
    private var failedDraws = 0

    var diagnostics: String {
        "ticks=\(ticks), layers=\(layers), faders=\(fades), stationary=\(stationary), moving=\(moving), failedDraws=\(failedDraws)"
    }

    init(overlay: UIView, artwork: UIImageView, outgoing: UIView, incoming: UIView,
         start: CGRect, finish: CGRect, capture: @escaping (UIImage) -> Void) {
        self.overlay = overlay
        self.artwork = artwork
        self.outgoing = outgoing
        self.incoming = incoming
        self.start = start
        self.finish = finish
        self.capture = capture
    }

    func startCapture() {
        let link = CADisplayLink(target: self, selector: #selector(sample(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func sample(_ link: CADisplayLink) {
        ticks += 1
        guard let logo = artwork.layer.presentation(),
              let leaving = outgoing.layer.presentation(),
              let arriving = incoming.layer.presentation(),
              let window = overlay.window, !overlay.isHidden else { return }
        layers += 1
        guard leaving.opacity > 0.03, leaving.opacity < 0.97,
              arriving.opacity > 0.03, arriving.opacity < 0.97 else { return }
        fades += 1
        guard abs(leaving.frame.minX - overlay.bounds.minX) < 1,
              abs(arriving.frame.minX - overlay.bounds.minX) < 1 else { return }
        stationary += 1
        let delta = CGVector(dx: finish.midX - start.midX, dy: finish.midY - start.midY)
        let lengthSquared = delta.dx * delta.dx + delta.dy * delta.dy
        guard lengthSquared > 100 else { return }
        let progress = ((logo.frame.midX - start.midX) * delta.dx + (logo.frame.midY - start.midY) * delta.dy) / lengthSquared
        guard progress > 0.03, progress < 0.97 else { return }
        moving += 1
        var drewFrame = false
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            drewFrame = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard drewFrame else { failedDraws += 1; return }
        didCapture = true
        stop()
        capture(image)
    }
}
#endif

private struct ProviderArtworkReturnReader: UIViewControllerRepresentable {
    let artwork: ProviderLogoReturn?
    let observesArrival: Bool

    func makeUIViewController(context: Context) -> Reader { Reader() }
    func updateUIViewController(_ reader: Reader, context: Context) {
        reader.artwork = artwork
        reader.observesArrival = observesArrival
    }

    final class Reader: UIViewController {
        var artwork: ProviderLogoReturn?
        var observesArrival = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if animated, observesArrival { observe() }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if animated, !observesArrival { observe() }
        }

        private func observe() {
            artwork?.observe(navigationController?.transitionCoordinator ?? transitionCoordinator)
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
    @State private var providerReturn: ProviderLogoReturn?
    #if DEBUG
    @State private var artworkReturnOutcome = ""
    @State private var artworkReturnImage: UIImage?
    #endif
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
                            ProviderArtworkReturnReader(artwork: providerReturn, observesArrival: false)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    #if DEBUG
                    .overlay(alignment: .bottom) { artworkReturnProbe }
                    #endif
            }
            .task { previewAvailable = await TransitionLabView.routeExperimentsAvailable() }
            .background {
                ProviderArtworkReturnReader(artwork: providerReturn, observesArrival: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            #if DEBUG
            .overlay(alignment: .bottom) { artworkReturnProbe }
            #endif
            .background {
                MoviePushBridgeReader(bridge: bridge)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    #if DEBUG
    @ViewBuilder
    private var artworkReturnProbe: some View {
        if ProcessInfo.processInfo.arguments.contains("UITEST_ARTWORK_RETURN_PREVIEW"), !artworkReturnOutcome.isEmpty {
            VStack(spacing: 2) {
                if let artworkReturnImage,
                   ProcessInfo.processInfo.arguments.contains("UITEST_ARTWORK_RETURN_FRAMES") {
                    Image(uiImage: artworkReturnImage)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 190)
                        .accessibilityHidden(true)
                }
                Text(artworkReturnOutcome)
                    .font(.caption2)
                    .accessibilityIdentifier("artwork-return-frame-outcome")
            }
            .allowsHitTesting(false)
        }
    }
    #endif

    #if DEBUG
    private func installVisualProbe(_ install: ((@escaping (UIImage) -> Void, @escaping (String) -> Void) -> Void)) {
        guard ProcessInfo.processInfo.arguments.contains("UITEST_ARTWORK_RETURN_FRAMES") else { return }
        artworkReturnOutcome = ""
        artworkReturnImage = nil
        var sampledImage: UIImage?
        install({ sampledImage = $0 }, { outcome in
            Task { @MainActor in
                artworkReturnImage = sampledImage
                artworkReturnOutcome = outcome
            }
        })
    }
    #endif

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
                if effect != nil, let flight, let window = bridge.reader?.view.window,
                   let source = bridge.reader?.navigationController?.topViewController {
                    let artwork = ProviderLogoReturn(flight: flight, sourceRadius: radius, window: window, source: source)
                    #if DEBUG
                    installVisualProbe { capture, report in
                        artwork.renderedSample = capture
                        artwork.report = report
                    }
                    #endif
                    providerReturn = artwork
                }
                if instant { bridge.arm(returnFlight: nil, sourceRadius: radius) }
                route = ArtworkDetailRoute(destination: requested.destination, flight: flight, contentTransition: effect)
                return
            }
            bridge.arm(returnFlight: effect == nil ? nil : flight, sourceRadius: radius)
            #if DEBUG
            installVisualProbe(bridge.installVisualProbe(capture:report:))
            #endif
        }
        route = ArtworkDetailRoute(destination: requested.destination, flight: flight, contentTransition: effect)
    }
}
