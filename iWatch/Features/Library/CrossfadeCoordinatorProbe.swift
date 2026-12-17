// Diagnostic proof only. Install as a background on the actual destination
// selected by .navigationTransition(.crossFade), under a DEBUG-only flag.
#if DEBUG
import SwiftUI
import UIKit

private struct CrossfadeSourceKey: EnvironmentKey {
    static let defaultValue: CGRect? = nil
}
extension EnvironmentValues {
    var crossfadeProbeSource: CGRect? {
        get { self[CrossfadeSourceKey.self] }
        set { self[CrossfadeSourceKey.self] = newValue }
    }
}

struct CrossfadeCoordinatorProbe: UIViewControllerRepresentable {
    let source: CGRect?
    let target: CGRect?
    let enabled: Bool

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.source = source
        controller.target = target
        controller.enabled = enabled
    }
    func makeUIViewController(context: Context) -> Controller { Controller() }

    final class Controller: UIViewController {
        var source: CGRect?
        var target: CGRect?
        var enabled = false
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            measure("appear")
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            measure("disappear")
        }

        private func measure(_ phase: String) {
            guard enabled else { return }
            NSLog("Crossfade probe \(phase): source=\(source != nil), target=\(target != nil)")
            guard let coordinator = transitionCoordinator, coordinator.isAnimated else {
                NSLog("Crossfade probe \(phase): no animated coordinator")
                return
            }
            // A removable, accessibility-hidden marker. It is not a detail
            // overlay or gesture participant.
            let container = coordinator.containerView
            let marker = UIView(frame: CGRect(x: 40, y: 140, width: 16, height: 16))
            marker.backgroundColor = .systemPink
            marker.isUserInteractionEnabled = false
            marker.accessibilityElementsHidden = true
            let bounds = container.bounds
            container.addSubview(marker)
            let admitted = coordinator.animate(alongsideTransition: { _ in
                marker.center.x = bounds.midX
            }, completion: { context in
                marker.removeFromSuperview()
                NSLog("Crossfade probe \(phase): cancelled=\(context.isCancelled)")
            })
            if !admitted { marker.removeFromSuperview() }
            NSLog("Crossfade probe \(phase): admitted=\(admitted), interactive=\(coordinator.initiallyInteractive)")
        }
    }
}

#endif
