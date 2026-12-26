import SwiftUI
import UIKit

/// The SwiftUI stack owns the path and Back control. This adapter uses the
/// same local UIKit reader technique as MoviePushBridge, but keeps the exact
/// origin/destination pair until its return so only those two noninteractive
/// transitions can fade. The original delegate owns all other transitions.
@MainActor
final class BrowseListTransitionBridge: NSObject, UINavigationControllerDelegate {
    weak var reader: UIViewController?
    private weak var navigation: UINavigationController?
    private weak var origin: UIViewController?
    private weak var destination: UIViewController?
    private weak var originalDelegate: (any UINavigationControllerDelegate)?
    private var routeID: UUID?
    private var waitingForPush = false
    private var expiry: Task<Void, Never>?
    private let interactivePop: (UINavigationController) -> Bool
    private let reduceMotion: () -> Bool

    init(
        interactivePop: @escaping (UINavigationController) -> Bool = BrowseListTransitionBridge.hasNativePopGesture,
        reduceMotion: @escaping () -> Bool = { UIAccessibility.isReduceMotionEnabled }
    ) {
        self.interactivePop = interactivePop
        self.reduceMotion = reduceMotion
        super.init()
    }

    /// The UIKit gesture remains system-owned. Do not supply a custom
    /// animator during either the leading-edge or full-content pop gesture.
    static func hasNativePopGesture(_ navigation: UINavigationController) -> Bool {
        let active: (UIGestureRecognizer?) -> Bool = { gesture in
            gesture?.state == .began || gesture?.state == .changed
        }
        if navigation.transitionCoordinator?.isInteractive == true || active(navigation.interactivePopGestureRecognizer) {
            return true
        }
        if #available(iOS 27.0, *) {
            return active(navigation.interactiveContentPopGestureRecognizer)
        }
        return false
    }

    @discardableResult
    func arm(routeID: UUID, in explicitNavigation: UINavigationController? = nil) -> Bool {
        restore()
        guard let navigation = explicitNavigation ?? reader?.navigationController,
              navigation.transitionCoordinator == nil,
              let origin = navigation.topViewController else { return false }
        self.navigation = navigation
        self.origin = origin
        self.routeID = routeID
        originalDelegate = navigation.delegate
        waitingForPush = true
        navigation.delegate = self
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.restore()
        }
        return true
    }

    /// Preserve the bridge across a cancelled swipe or a nested destination.
    /// If the SwiftUI route or native stack actually disappears, release it.
    func validate(routeID: UUID?) {
        guard self.routeID != nil else { return }
        guard let navigation else {
            restore()
            return
        }
        // The existing artwork bridge can temporarily own this delegate
        // during a nested push. Never reclaim it or discard its forwarding
        // target while our matched pair is still alive.
        if navigation.transitionCoordinator != nil || navigation.delegate !== self { return }
        guard let origin, navigation.viewControllers.contains(where: { $0 === origin }) else {
            restore()
            return
        }
        if waitingForPush, routeID != self.routeID {
            restore()
        } else if let destination, !navigation.viewControllers.contains(where: { $0 === destination }) {
            restore()
        }
        // A native Back can clear the SwiftUI item's binding before UIKit
        // asks for its pop animator. Keep the exact pair until didShow(origin)
        // or an observed removal from the native stack, never just nil state.
    }

    func detachReader(_ candidate: UIViewController) {
        guard reader === candidate else { return }
        reader = nil
        restore()
    }

    private func restore() {
        expiry?.cancel()
        expiry = nil
        if let navigation, navigation.delegate === self {
            navigation.delegate = originalDelegate
        }
        routeID = nil
        waitingForPush = false
        navigation = nil
        origin = nil
        destination = nil
        originalDelegate = nil
    }

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        if navigationController === navigation, routeID != nil {
            if waitingForPush, operation == .push, fromVC === origin, toVC !== origin {
                waitingForPush = false
                destination = toVC
                expiry?.cancel()
                expiry = nil
                if !reduceMotion() {
                    return BrowseListFadeAnimator(operation: .push)
                }
            } else if operation == .pop, fromVC === destination, toVC === origin,
                      !reduceMotion(), !interactivePop(navigationController) {
                return BrowseListFadeAnimator(operation: .pop)
            }
        }
        return originalDelegate?.navigationController?(
            navigationController, animationControllerFor: operation, from: fromVC, to: toVC
        )
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? {
        // A custom animator is returned only for a button-driven transition.
        if animationController is BrowseListFadeAnimator { return nil }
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
        if navigationController === navigation, destination != nil, viewController === origin {
            restore()
        }
    }

    // A longer-lived scoped delegate must preserve the original optional
    // orientation methods, especially on the Duo. Advertise them only if the
    // original delegate did; otherwise UIKit uses its normal defaults.
    nonisolated override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(UINavigationControllerDelegate.navigationControllerSupportedInterfaceOrientations(_:))
            || selector == #selector(UINavigationControllerDelegate.navigationControllerPreferredInterfaceOrientationForPresentation(_:)) {
            guard Thread.isMainThread else { return false }
            return MainActor.assumeIsolated { originalDelegate?.responds(to: selector) == true }
        }
        return super.responds(to: selector)
    }

    func navigationControllerSupportedInterfaceOrientations(
        _ navigationController: UINavigationController
    ) -> UIInterfaceOrientationMask {
        originalDelegate?.navigationControllerSupportedInterfaceOrientations?(navigationController)
            ?? navigationController.topViewController?.supportedInterfaceOrientations ?? .all
    }

    func navigationControllerPreferredInterfaceOrientationForPresentation(
        _ navigationController: UINavigationController
    ) -> UIInterfaceOrientation {
        originalDelegate?.navigationControllerPreferredInterfaceOrientationForPresentation?(navigationController)
            ?? navigationController.topViewController?.preferredInterfaceOrientationForPresentation ?? .portrait
    }
}

struct BrowseListTransitionReader: UIViewControllerRepresentable {
    let bridge: BrowseListTransitionBridge

    func makeUIViewController(context: Context) -> UIViewController {
        let reader = UIViewController()
        reader.view.backgroundColor = .clear
        bridge.reader = reader
        return reader
    }

    func makeCoordinator() -> BrowseListTransitionBridge { bridge }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: BrowseListTransitionBridge) {
        coordinator.detachReader(uiViewController)
    }
}

/// The two controller views stay at their native final frames. Crossfade
/// compositing uses a stationary source and destination, with no transforms,
/// snapshots, overlays, or replacement navigation controllers.
@MainActor
final class BrowseListFadeAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let operation: UINavigationController.Operation

    init(operation: UINavigationController.Operation) {
        self.operation = operation
        super.init()
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        0.28
    }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        guard let destination = transitionContext.viewController(forKey: .to),
              let from = transitionContext.view(forKey: .from),
              let to = transitionContext.view(forKey: .to), from !== to else {
            transitionContext.completeTransition(false)
            return
        }
        let container = transitionContext.containerView
        let originalToAlpha = to.alpha
        let originalToFrame = to.frame
        let originalIndex = container.subviews.firstIndex(where: { $0 === to })
        to.frame = transitionContext.finalFrame(for: destination)
        // On both push and pop, opaque outgoing content stays stationary
        // underneath the incoming alpha ramp. This composites a true fade
        // without darkening the background or moving either screen.
        container.addSubview(to)
        to.alpha = 0
        to.layoutIfNeeded()
        UIView.animate(withDuration: transitionDuration(using: transitionContext), delay: 0,
                       options: [.curveEaseInOut, .beginFromCurrentState]) {
            to.alpha = originalToAlpha
        } completion: { _ in
            let cancelled = transitionContext.transitionWasCancelled
            if cancelled {
                to.frame = originalToFrame
                if let originalIndex, to.superview === container {
                    container.insertSubview(to, at: min(originalIndex, container.subviews.count - 1))
                } else {
                    to.removeFromSuperview()
                }
            }
            transitionContext.completeTransition(!cancelled)
            to.alpha = originalToAlpha
        }
    }
}
