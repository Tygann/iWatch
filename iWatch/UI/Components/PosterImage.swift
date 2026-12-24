// PosterImage.swift
import SwiftUI
import UIKit

/// A copy of the tile's already-decoded artwork, in window coordinates.
struct MoviePosterFlight {
    let path: String
    let artwork: UIImage
    let source: CGRect
    var sourceCornerRadius: CGFloat = PosterImage.defaultCornerRadius
    let startedAt = ContinuousClock.now

    var canStart: Bool {
        startedAt.duration(to: .now) < .milliseconds(250)
    }
}

struct PosterImage: View {
    static let aspectRatio: CGFloat = 2.0 / 3.0

    static let defaultCornerRadius: CGFloat = 12

    let path: String?
    var width: CGFloat = 110
    var cornerRadius: CGFloat = Self.defaultCornerRadius
    var fallbackArtwork: UIImage?
    var onDisplayedArtwork: ((UIImage) -> Void)? = nil

    static func cachedTileArtwork(path: String, width: CGFloat, scale: CGFloat) -> UIImage? {
        guard let url = ImageURLBuilder.make(path, size: width <= 120 ? .posterTile : .posterLarge)
        else { return nil }
        let size = CGSize(width: width, height: width / aspectRatio)
        let pixels = ArtworkLoader.pixelSize(for: size, displayScale: scale)
        return ArtworkMemoryCache.shared.image(forKey: ArtworkLoader.cacheKey(url: url, pixelSize: pixels))
    }

    private var height: CGFloat {
        width / Self.aspectRatio
    }

    var body: some View {
        posterContents
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .clipped()
            .artworkGlassBorder(cornerRadius: cornerRadius)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var posterContents: some View {
        #if DEBUG
        // Deterministic, non-green test artwork at the actual poster sizes.
        // Do not use real posters, network, accounts or image caches in this
        // contrast fixture. Production artwork rendering is unchanged.
        if ProcessInfo.processInfo.arguments.contains("UITEST_MODE"),
           ProcessInfo.processInfo.arguments.contains("UITEST_WATCHED_POSTERS"),
           let path, path.hasPrefix("/ui-test-badge-") {
            let colors: [Color] = path == "/ui-test-badge-bright.jpg"
                ? [Color(red: 0.98, green: 0.91, blue: 0.85), .white]
                : [Color(red: 0.12, green: 0.10, blue: 0.22), .black]
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            cachedPosterContents
        }
        #else
        cachedPosterContents
        #endif
    }

    private var cachedPosterContents: some View {
        let url = ImageURLBuilder.make(path, size: width <= 120 ? .posterTile : .posterLarge)
        return CachedArtworkImage(
            url: url, targetSize: CGSize(width: width, height: height), onDisplayedArtwork: onDisplayedArtwork
        ) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            if let fallbackArtwork {
                Image(uiImage: fallbackArtwork)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.gray.opacity(0.12))
            Image(systemName: "film")
                .font(.title3)
                .foregroundStyle(.gray.opacity(0.5))
        }
    }
}

/// Keep icon tint independent of the neutral badge material. Resolve the
/// system semantic green with Apple's higher-contrast trait so the small
/// status glyph remains readable in both appearances.
enum PosterBadgeAppearance {
    /// The glass can follow the local poster’s luminance rather than the app
    /// appearance. A nearly opaque neutral backstop inside the watched badge
    /// limits that variation without coloring the glass or sampling artwork.
    static let watchedBackingOpacity: Double = 0.92

    static func usesOpaqueBackground(reduceTransparency: Bool, increasedContrast: Bool) -> Bool {
        reduceTransparency || increasedContrast
    }

    static func watchedSymbolColor(for traits: UITraitCollection) -> UIColor {
        let highContrast = UITraitCollection(accessibilityContrast: .high)
        return UIColor.systemGreen.resolvedColor(with: UITraitCollection(traitsFrom: [traits, highContrast]))
    }
}

private struct PosterBadgeBackground: ViewModifier {
    var requiresStableSymbolContrast = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var useOpaqueBackground: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("UITEST_MODE"), arguments.contains("UITEST_WATCHED_POSTERS"),
           arguments.contains("UITEST_POSTER_BADGE_ACCESSIBILITY") { return true }
        #endif
        return PosterBadgeAppearance.usesOpaqueBackground(
            reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if useOpaqueBackground {
            content
                .background { Circle().fill(Color(uiColor: .systemBackground)) }
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1) }
        } else if requiresStableSymbolContrast {
            content
                .background {
                    Circle().fill(Color(uiColor: .systemBackground).opacity(PosterBadgeAppearance.watchedBackingOpacity))
                }
                .glassEffect(.regular, in: .circle)
        } else {
            content.glassEffect(.regular, in: .circle)
        }
    }
}

private struct PosterWatchedSymbol: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color(uiColor: PosterBadgeAppearance.watchedSymbolColor(for: traits)))
            .padding(4)
            .posterBadgeGlass(requiresStableSymbolContrast: true)
            .padding(3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Neutral glass shared by the poster type and watched badges.
    func posterBadgeGlass(requiresStableSymbolContrast: Bool = false) -> some View {
        modifier(PosterBadgeBackground(requiresStableSymbolContrast: requiresStableSymbolContrast))
    }

    /// The same green checkmark everywhere, anchored to the artwork rather
    /// than the surrounding tile (which can include a caption).
    func posterWatchedBadge(_ visible: Bool) -> some View {
        overlay(alignment: .bottomTrailing) {
            if visible { PosterWatchedSymbol() }
        }
    }

    func artworkGlassBorder(cornerRadius: CGFloat) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}
