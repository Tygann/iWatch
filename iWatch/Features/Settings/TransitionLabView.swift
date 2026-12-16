import StoreKit
import SwiftUI
import UIKit

enum ArtworkNavigationStyle: String, CaseIterable, Identifiable {
    case automatic, zoom, crossFade

    static let storageKey = "transitionLabNavigationStyle"
    static let slideKey = "transitionLabSlidesArtwork"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .zoom: "Zoom"
        case .crossFade: "Crossfade"
        }
    }

    func resolved(reduceMotion: Bool, hasSource: Bool, crossFadeSupported: Bool) -> Self {
        if reduceMotion || (self == .zoom && !hasSource) || (self == .crossFade && !crossFadeSupported) {
            return .automatic
        }
        return self
    }

    func allowsArtworkSlide(reduceMotion: Bool) -> Bool { self == .automatic && !reduceMotion }

    static var crossFadeSupported: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }
}

/// Internal-only controls for SwiftUI navigation and a separate local effects sample.
struct TransitionLabView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ArtworkNavigationStyle.storageKey) private var navigationStyle: ArtworkNavigationStyle = .automatic
    @AppStorage(ArtworkNavigationStyle.slideKey) private var slidesArtwork = true

    static func isAvailable() async -> Bool {
        #if DEBUG
        return true
        #else
        if Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" { return true }
        guard case let .verified(transaction)? = try? await AppTransaction.shared else { return false }
        return transaction.environment == .sandbox
        #endif
    }

    static func routeExperimentsAvailable() async -> Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("UITEST_MODE") {
            return arguments.contains("UITEST_TRANSITION_LAB")
        }
        #endif
        return await isAvailable()
    }

    var body: some View {
        Form {
            Section {
                Picker("Navigation", selection: $navigationStyle) {
                    ForEach(ArtworkNavigationStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .accessibilityIdentifier("transition-lab-navigation")
                Toggle("Slide Artwork", isOn: $slidesArtwork)
                    .disabled(!navigationStyle.allowsArtworkSlide(reduceMotion: reduceMotion))
                    .accessibilityIdentifier("transition-lab-slide")
            } header: {
                Text("In iWatch")
            } footer: {
                Text(navigationExplanation)
            }
            Section {
                ForEach(ArtworkLabSample.allCases) { sample in
                    ArtworkLabSampleLink(sample: sample)
                }
            } header: {
                Text("Try It")
            } footer: {
                Text("These local samples use the same navigation settings as iWatch. Open either one, then tap Back or try a swipe.")
            }
        }
        .artworkDetailNavigation()
        .navigationTitle("Transition Lab")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var navigationExplanation: String {
        if reduceMotion { return "Reduce Motion is on. iWatch uses Automatic without a separate artwork slide." }
        switch navigationStyle {
        case .automatic: return "Uses system navigation. Slide Artwork moves the artwork on opening when its image is ready; Back and swipe remain system-controlled."
        case .zoom: return "The system animates from the tapped artwork. A second slide is disabled. Tiles without artwork use Automatic."
        case .crossFade:
            return ArtworkNavigationStyle.crossFadeSupported
                ? "The system fades between screens. A separate artwork slide is disabled."
                : "Crossfade requires iOS 27 or newer. This device uses Automatic."
        }
    }

}

/// Local only: these fixtures never load TMDB, Trakt, or the user library.
enum ArtworkLabSample: String, CaseIterable, Identifiable {
    case poster, service
    var id: String { rawValue }
    var title: String { self == .poster ? "Sample Poster" : "Sample Service" }
    var size: CGSize { self == .poster ? CGSize(width: 58, height: 87) : CGSize(width: 58, height: 58) }
    var radius: CGFloat { self == .poster ? 9 : 13 }

    @MainActor var artwork: UIImage {
        let frame = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            (self == .poster ? UIColor.systemIndigo : UIColor.systemTeal).setFill()
            renderer.fill(frame)
            UIColor.white.setFill()
            if self == .poster {
                renderer.fill(CGRect(x: 12, y: 17, width: 7, height: 54))
                renderer.fill(CGRect(x: 24, y: 44, width: 23, height: 7))
            } else {
                let play = UIBezierPath()
                play.move(to: CGPoint(x: 23, y: 17))
                play.addLine(to: CGPoint(x: 42, y: 29))
                play.addLine(to: CGPoint(x: 23, y: 41))
                play.close()
                play.fill()
            }
        }
    }
}

private struct ArtworkLabSampleLink: View {
    let sample: ArtworkLabSample
    @Environment(\.openArtworkDetail) private var openArtworkDetail
    @Environment(\.artworkZoomEnabled) private var artworkZoomEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var navigation
    @State private var frame: CGRect = .zero

    var body: some View {
        Button {
            let source = artworkZoomEnabled ? ArtworkZoomSource(id: AnyHashable(sample), namespace: navigation) : nil
            let flight = (!artworkZoomEnabled && !reduceMotion && !frame.isEmpty)
                ? MoviePosterFlight(path: sample.id, artwork: sample.artwork, source: frame, sourceCornerRadius: sample.radius)
                : nil
            openArtworkDetail?(ArtworkDetailRoute(destination: .labSample(sample), flight: flight, zoomSource: source))
        } label: {
            HStack(spacing: 14) {
                if artworkZoomEnabled {
                    image.matchedTransitionSource(id: sample, in: navigation)
                } else {
                    image.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                }
                Text(sample.title)
            }
        }
        .accessibilityIdentifier("transition-lab-sample-\(sample.id)")
    }

    private var image: some View {
        Image(uiImage: sample.artwork)
            .resizable()
            .frame(width: sample.size.width, height: sample.size.height)
            .clipShape(.rect(cornerRadius: sample.radius))
            .accessibilityHidden(true)
    }
}

struct ArtworkLabSampleDetail: View {
    let sample: ArtworkLabSample
    let flight: MoviePosterFlight?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var target: CGRect = .zero
    @State private var arrived = false
    @State private var finished = false

    var body: some View {
        VStack(spacing: 18) {
            Image(uiImage: sample.artwork)
                .resizable()
                .frame(width: sample.size.width * 2, height: sample.size.height * 2)
                .clipShape(.rect(cornerRadius: sample.radius * 1.4))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in target = frame }
                .opacity(flying ? 0 : 1)
                .accessibilityHidden(true)
            Text(sample.title).font(.title2.bold())
                .accessibilityIdentifier("transition-lab-detail-\(sample.id)")
            Text("Swipe from the edge or tap Back.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 32)
        .overlay {
            if let flight, flying {
                GeometryReader { geometry in
                    let origin = geometry.frame(in: .global).origin
                    let rect = (arrived ? target : flight.source).offsetBy(dx: -origin.x, dy: -origin.y)
                    Image(uiImage: flight.artwork)
                        .resizable()
                        .frame(width: rect.width, height: rect.height)
                        .clipShape(.rect(cornerRadius: arrived ? sample.radius * 1.4 : sample.radius))
                        .position(x: rect.midX, y: rect.midY)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .task(id: !target.isEmpty) {
            guard flying else { return }
            do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
            withAnimation(.easeInOut(duration: 0.27), completionCriteria: .removed) {
                arrived = true
            } completion: {
                finished = true
            }
        }
        .navigationTitle(sample.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var flying: Bool { flight != nil && !target.isEmpty && !reduceMotion && !finished }
}
