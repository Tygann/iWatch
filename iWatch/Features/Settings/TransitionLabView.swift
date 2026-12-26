import StoreKit
import SwiftUI

enum ArtworkNavigationStyle: String, CaseIterable, Identifiable {
    case automatic, zoom, crossFade

    static let storageKey = "transitionLabNavigationStyle"
    static func migrateRetiredPosterFade(in defaults: UserDefaults = .standard) {
        if defaults.string(forKey: storageKey) == "posterFade" {
            defaults.set(ArtworkNavigationStyle.zoom.rawValue, forKey: storageKey)
        }
    }

    static let slideKey = "transitionLabSlidesArtwork"

    #if DEBUG
    /// XCTest launches a fresh app process but may reuse its defaults domain.
    /// Start every UI fixture in the normal navigation style; preserve changes
    /// within that launch so Transition Lab can exercise real settings.
    static func resetForUITestLaunch(arguments: [String], defaults: UserDefaults = .standard) {
        guard arguments.contains("UITEST_MODE") else { return }
        defaults.set(Self.automatic.rawValue, forKey: storageKey)
        defaults.set(true, forKey: slideKey)
    }
    #endif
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

    /// Plain Browse lists have no matched artwork source. Automatic uses the
    /// app's crossfade where supported; an explicit Zoom still falls back to
    /// native stack navigation, and Reduce Motion keeps system behavior.
    func usesBrowseListCrossfade(reduceMotion: Bool, crossFadeSupported: Bool) -> Bool {
        crossFadeSupported && !reduceMotion && (self == .automatic || self == .crossFade)
    }

    static var crossFadeSupported: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }
}

/// Internal-only controls for artwork navigation on real app routes.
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
        }
        .task { ArtworkNavigationStyle.migrateRetiredPosterFade() }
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
