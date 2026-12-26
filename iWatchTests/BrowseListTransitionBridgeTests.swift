import Foundation
import Testing
import UIKit
@testable import iWatch

@Suite(.serialized)
@MainActor
struct BrowseListTransitionBridgeTests {
    @Test
    func onlyMatchedNoninteractivePairFadesAndNativeSwipeIsForwarded() throws {
        let origin = UIViewController()
        let destination = UIViewController()
        let nested = UIViewController()
        let navigation = UINavigationController(rootViewController: origin)
        let original = BrowseTransitionSpy()
        navigation.delegate = original

        var interactive = false
        let bridge = BrowseListTransitionBridge(interactivePop: { _ in interactive }, reduceMotion: { false })
        let route = UUID()
        #expect(bridge.arm(routeID: route, in: navigation))
        #expect(navigation.delegate === bridge)

        let push = try #require(bridge.navigationController(
            navigation, animationControllerFor: .push, from: origin, to: destination
        ) as? BrowseListFadeAnimator)
        #expect(push.operation == .push)
        #expect(bridge.navigationController(navigation, interactionControllerFor: push) == nil)
        navigation.setViewControllers([origin, destination], animated: false)
        bridge.navigationController(navigation, didShow: destination, animated: true)
        #expect(navigation.delegate === bridge)

        // SwiftUI can clear its item binding ahead of its UIKit pop callback.
        bridge.validate(routeID: nil)
        #expect(navigation.delegate === bridge)

        let nestedAnimator = bridge.navigationController(
            navigation, animationControllerFor: .push, from: destination, to: nested
        )
        #expect(nestedAnimator === original.animator)
        #expect(bridge.navigationController(navigation, interactionControllerFor: original.animator) === original.interaction)

        interactive = true
        #expect(bridge.navigationController(navigation, animationControllerFor: .pop,
                                            from: destination, to: origin) === original.animator)
        // A cancelled native gesture returns to the destination.
        bridge.navigationController(navigation, didShow: destination, animated: true)
        #expect(navigation.delegate === bridge)

        interactive = false
        let pop = try #require(bridge.navigationController(navigation, animationControllerFor: .pop,
                                                           from: destination, to: origin) as? BrowseListFadeAnimator)
        #expect(pop.operation == .pop)
        #expect(bridge.navigationController(navigation, interactionControllerFor: pop) == nil)
        bridge.navigationController(navigation, didShow: origin, animated: true)
        #expect(navigation.delegate === original)
        #expect(original.shown.contains(where: { $0 === origin }))
    }

    @Test
    func reduceMotionAndInterruptedRouteUseOriginalDelegate() {
        let origin = UIViewController()
        let destination = UIViewController()
        let navigation = UINavigationController(rootViewController: origin)
        let original = BrowseTransitionSpy()
        navigation.delegate = original
        let bridge = BrowseListTransitionBridge(interactivePop: { _ in false }, reduceMotion: { true })
        let route = UUID()
        #expect(bridge.arm(routeID: route, in: navigation))
        bridge.validate(routeID: nil)
        #expect(navigation.delegate === original)

        #expect(bridge.arm(routeID: route, in: navigation))
        #expect(bridge.navigationController(navigation, animationControllerFor: .push,
                                            from: origin, to: destination) === original.animator)
        navigation.setViewControllers([origin, destination], animated: false)
        bridge.navigationController(navigation, didShow: destination, animated: true)
        #expect(bridge.navigationController(navigation, animationControllerFor: .pop,
                                            from: destination, to: origin) === original.animator)
        bridge.navigationController(navigation, didShow: origin, animated: true)
        #expect(navigation.delegate === original)
    }

    @Test
    func completeNativePopAndReaderTeardownRestoreDelegateWithoutStealingReplacement() {
        let origin = UIViewController()
        let destination = UIViewController()
        let navigation = UINavigationController(rootViewController: origin)
        let original = BrowseTransitionSpy()
        let replacement = BrowseTransitionSpy()
        navigation.delegate = original
        let bridge = BrowseListTransitionBridge(interactivePop: { _ in true }, reduceMotion: { false })
        let reader = UIViewController()
        bridge.reader = reader
        #expect(bridge.arm(routeID: UUID(), in: navigation))
        _ = bridge.navigationController(navigation, animationControllerFor: .push, from: origin, to: destination)
        bridge.navigationController(navigation, didShow: destination, animated: true)
        #expect(bridge.navigationController(navigation, animationControllerFor: .pop,
                                            from: destination, to: origin) === original.animator)
        bridge.navigationController(navigation, didShow: origin, animated: true)
        #expect(navigation.delegate === original)
        #expect(bridge.arm(routeID: UUID(), in: navigation))
        navigation.delegate = replacement
        bridge.detachReader(reader)
        #expect(navigation.delegate === replacement)
    }

    @Test
    func nestedDelegateCanTemporarilyOwnStackWithoutLosingForwarding() throws {
        let origin = UIViewController()
        let destination = UIViewController()
        let navigation = UINavigationController(rootViewController: origin)
        let original = BrowseTransitionSpy()
        let nestedDelegate = BrowseTransitionSpy()
        navigation.delegate = original
        let bridge = BrowseListTransitionBridge(interactivePop: { _ in false }, reduceMotion: { false })
        let route = UUID()
        #expect(bridge.arm(routeID: route, in: navigation))
        _ = bridge.navigationController(navigation, animationControllerFor: .push, from: origin, to: destination)
        navigation.setViewControllers([origin, destination], animated: false)
        bridge.navigationController(navigation, didShow: destination, animated: true)
        navigation.delegate = nestedDelegate
        bridge.validate(routeID: route)
        #expect(navigation.delegate === nestedDelegate)
        navigation.delegate = bridge
        #expect(bridge.navigationController(navigation, animationControllerFor: .pop,
                                            from: destination, to: origin) is BrowseListFadeAnimator)
        bridge.navigationController(navigation, didShow: origin, animated: true)
        #expect(navigation.delegate === original)
    }

    @Test
    func unusedArmExpiresAndRestoresTheOriginalDelegate() async throws {
        let navigation = UINavigationController(rootViewController: UIViewController())
        let original = BrowseTransitionSpy()
        navigation.delegate = original
        let bridge = BrowseListTransitionBridge(interactivePop: { _ in false }, reduceMotion: { false })
        #expect(bridge.arm(routeID: UUID(), in: navigation))
        try await Task.sleep(for: .milliseconds(1250))
        #expect(navigation.delegate === original)
    }

    @Test
    func forwardsOriginalOrientationPreference() {
        let navigation = UINavigationController(rootViewController: UIViewController())
        let original = BrowseTransitionSpy()
        navigation.delegate = original
        let bridge = BrowseListTransitionBridge(interactivePop: { _ in false }, reduceMotion: { false })
        #expect(bridge.arm(routeID: UUID(), in: navigation))
        #expect(bridge.responds(to: #selector(UINavigationControllerDelegate.navigationControllerSupportedInterfaceOrientations(_:))))
        #expect(bridge.navigationControllerSupportedInterfaceOrientations(navigation) == .landscape)
        #expect(bridge.navigationControllerPreferredInterfaceOrientationForPresentation(navigation) == .landscapeLeft)
        bridge.validate(routeID: nil)
        #expect(navigation.delegate === original)
    }
}

@MainActor
private final class BrowseTransitionSpy: NSObject, UINavigationControllerDelegate {
    let animator = BrowseTransitionSpyAnimator()
    let interaction = UIPercentDrivenInteractiveTransition()
    var shown: [UIViewController] = []

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController, to toVC: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? { animator }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning
    ) -> (any UIViewControllerInteractiveTransitioning)? { interaction }

    func navigationController(
        _ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool
    ) { shown.append(viewController) }

    func navigationControllerSupportedInterfaceOrientations(
        _ navigationController: UINavigationController
    ) -> UIInterfaceOrientationMask { .landscape }

    func navigationControllerPreferredInterfaceOrientationForPresentation(
        _ navigationController: UINavigationController
    ) -> UIInterfaceOrientation { .landscapeLeft }
}

@MainActor
private final class BrowseTransitionSpyAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval { 0 }
    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
    }
}
