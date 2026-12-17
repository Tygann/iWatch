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

/// Prevents the synthetic movie's low-numbered IDs from resolving to live
/// catalog titles on this one simulator path. No disk state or external I/O.
final class CrossfadeProbeCatalog: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let fixture = url.path.hasSuffix("/movie/101")
            ? #"{"id":101,"title":"UI Test Movie","poster_path":"/ui-test-movie.jpg","genres":[],"release_date":"2024-03-01","status":"Released"}"#
            : nil
        guard let response = HTTPURLResponse(url: url, statusCode: fixture == nil ? 503 : 200,
                                             httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if let fixture { client?.urlProtocol(self, didLoad: Data(fixture.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
#endif
