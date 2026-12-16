import StoreKit
import SwiftUI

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
    private enum Effect: String, CaseIterable, Identifiable {
        case iWatch = "iWatch Baseline"
        case fade = "Fade"
        case blur = "Blur Replace"
        case slide = "Slide"
        case push = "Push"
        case scale = "Scale"

        var id: Self { self }

        var transition: AnyTransition {
            switch self {
            case .iWatch, .fade: .opacity
            case .blur: AnyTransition(.blurReplace)
            case .slide: .slide
            case .push: .push(from: .trailing)
            case .scale: .scale
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ArtworkNavigationStyle.storageKey) private var navigationStyle: ArtworkNavigationStyle = .automatic
    @AppStorage(ArtworkNavigationStyle.slideKey) private var slidesArtwork = true
    @State private var effect: Effect = .iWatch
    @State private var replay = 0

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
                Picker("Sample Effect", selection: $effect) {
                    ForEach(Effect.allCases) { Text($0.rawValue).tag($0) }
                }
                MockTransition(effect: effect, reduceMotion: reduceMotion)
                    .id(replay)
                    .frame(height: 220)
                    .accessibilityHidden(true)
                Button("Replay") { replay += 1 }
            } header: {
                Text("Local Sample Only")
            } footer: {
                Text(effect == .iWatch
                     ? "Mock of iWatch’s 150 ms fade and 270 ms poster slide."
                     : "SwiftUI transition at 270 ms. The same mock screens are used for every effect.")
            }
        }
        .navigationTitle("Transition Lab")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: effect) { _, _ in replay += 1 }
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

    private struct MockTransition: View {
        let effect: Effect
        let reduceMotion: Bool
        @State private var detail = false
        @State private var faded = false
        @State private var posterArrived = false

        var body: some View {
            GeometryReader { geometry in
                let source = CGPoint(x: geometry.size.width * 0.38, y: 94)
                let destination = CGPoint(x: geometry.size.width * 0.19, y: 139)
                let baseline = effect == .iWatch && !reduceMotion

                ZStack {
                    if detail {
                        screen(detail: true, showsPoster: !baseline)
                            .opacity(baseline && !faded ? 0.25 : 1)
                            .transition(baseline ? .identity : effect.transition)
                            .zIndex(1)
                    } else {
                        screen(detail: false, showsPoster: !baseline)
                            .transition(baseline ? .identity : effect.transition)
                    }
                    if baseline {
                        poster
                            .frame(width: posterArrived ? 76 : 61, height: posterArrived ? 108 : 87)
                            .position(posterArrived ? destination : source)
                            .zIndex(2)
                    }
                }
                .clipShape(.rect(cornerRadius: 14))
            }
            .task {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                if reduceMotion {
                    detail = true
                } else if effect == .iWatch {
                    detail = true
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    withAnimation(.easeOut(duration: 0.15)) { faded = true }
                    withAnimation(.easeInOut(duration: 0.27)) { posterArrived = true }
                } else {
                    withAnimation(.easeInOut(duration: 0.27)) { detail = true }
                }
            }
        }

        private var poster: some View {
            RoundedRectangle(cornerRadius: 9)
                .fill(LinearGradient(colors: [.teal, .blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: "mountain.2.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                }
        }

        private func screen(detail: Bool, showsPoster: Bool) -> some View {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .topLeading) {
                    Color(uiColor: .secondarySystemGroupedBackground)
                    if detail {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(.indigo.gradient)
                            .frame(height: 76)
                            .padding(10)
                        if showsPoster {
                            poster.frame(width: 76, height: 108).position(x: width * 0.19, y: 139)
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Blue Horizon").font(.headline)
                            Text("Movie · 2026").font(.caption).foregroundStyle(.secondary)
                            Text("A journey beyond the familiar.").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.leading, width * 0.19 + 48)
                        .padding(.trailing, 8)
                        .padding(.top, 97)
                    } else {
                        Text("Discover").font(.headline).padding(10)
                        ForEach([0.14, 0.62, 0.86], id: \.self) { fraction in
                            RoundedRectangle(cornerRadius: 9)
                                .fill(.purple.opacity(0.28).gradient)
                                .frame(width: 48, height: 87)
                                .position(x: width * fraction, y: 94)
                        }
                        if showsPoster {
                            poster.frame(width: 61, height: 87).position(x: width * 0.38, y: 94)
                        }
                        Text("Blue Horizon").font(.caption).position(x: width * 0.38, y: 151)
                    }
                }
            }
        }
    }
}
