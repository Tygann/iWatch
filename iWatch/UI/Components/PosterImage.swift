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
           (ProcessInfo.processInfo.arguments.contains("UITEST_WATCHED_POSTERS") ||
            ProcessInfo.processInfo.arguments.contains("UITEST_MOVIE_COLLECTION")),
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
    /// Outline only the glyph, not the glass surface. One point or less keeps
    /// the existing mark and badge geometry intact.
    static let watchedOutlineOffset: CGFloat = 0.75

    static func usesOpaqueBackground(reduceTransparency: Bool, increasedContrast: Bool) -> Bool {
        reduceTransparency || increasedContrast
    }

    static func usesOpaqueMaterial(reduceTransparency: Bool, increasedContrast: Bool) -> Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("UITEST_MODE"), arguments.contains("UITEST_WATCHED_POSTERS"),
           arguments.contains("UITEST_POSTER_BADGE_ACCESSIBILITY") { return true }
        #endif
        return usesOpaqueBackground(reduceTransparency: reduceTransparency, increasedContrast: increasedContrast)
    }

    static func watchedSymbolColor(for traits: UITraitCollection, outlined: Bool = false) -> UIColor {
        // On translucent glass the underlying artwork can have any luminance.
        // Use the bright high-contrast variant with a narrow black keyline,
        // which remains discernible over both extremes of artwork.
        let style = outlined ? UITraitCollection(userInterfaceStyle: .dark) : traits
        let highContrast = UITraitCollection(accessibilityContrast: .high)
        return UIColor.systemGreen.resolvedColor(with: UITraitCollection(traitsFrom: [style, highContrast]))
    }
}

private struct PosterBadgeBackground: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if PosterBadgeAppearance.usesOpaqueMaterial(reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased) {
            content
                .background { Circle().fill(Color(uiColor: .systemBackground)) }
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1) }
        } else {
            content.glassEffect(.regular, in: .circle)
        }
    }
}

private struct PosterWatchedSymbol: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var outline: Bool {
        !PosterBadgeAppearance.usesOpaqueMaterial(reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
    }

    private var checkmark: some View {
        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
    }

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let o = PosterBadgeAppearance.watchedOutlineOffset
        checkmark
            .foregroundStyle(Color(uiColor: PosterBadgeAppearance.watchedSymbolColor(for: traits, outlined: outline)))
            .background {
                if outline {
                    // The eight offset copies form a symmetric, glyph-local
                    // keyline without adding a filled disk or a second pill.
                    ZStack {
                        ForEach(0..<8, id: \.self) { index in
                            let angle = Double(index) * .pi / 4
                            checkmark.foregroundStyle(.black)
                                .offset(x: o * CGFloat(cos(angle)), y: o * CGFloat(sin(angle)))
                        }
                    }
                }
            }
            .padding(4)
            .posterBadgeGlass()
            .padding(3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Neutral glass shared by the poster type and watched badges.
    func posterBadgeGlass() -> some View {
        modifier(PosterBadgeBackground())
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
