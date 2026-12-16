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

    static func cachedTileArtwork(path: String, width: CGFloat, scale: CGFloat) -> UIImage? {
        guard let url = ImageURLBuilder.make(path, size: width <= 120 ? .posterTile : .posterLarge)
        else { return nil }
        let size = CGSize(width: width, height: width / aspectRatio)
        let pixels = ArtworkLoader.pixelSize(for: size, displayScale: scale)
        return ArtworkMemoryCache.shared.image(forKey: ArtworkLoader.cacheKey(url: url, pixelSize: pixels))
    }

    #if DEBUG
    @Environment(\.displayScale) private var displayScale
    @State private var returnFixtureArtwork: UIImage?

    /// Seed the exact cache key used by this tile, including adaptive grid
    /// widths. No URL fetch or test-only bypass of the return path is required.
    private func seedReturnFixture(url: URL?) {
        guard ProcessInfo.processInfo.arguments.contains("UITEST_ARTWORK_RETURN_FRAMES"),
              let path, let url,
              ["/ui-test-movie.jpg", "/ui-test-show.jpg"].contains(path) else { return }
        let key = ArtworkLoader.cacheKey(
            url: url, pixelSize: ArtworkLoader.pixelSize(
                for: CGSize(width: width, height: height), displayScale: displayScale
            )
        )
        if let cached = ArtworkMemoryCache.shared.image(forKey: key) {
            returnFixtureArtwork = cached
            return
        }
        let size = CGSize(width: 80, height: 120)
        let image = UIGraphicsImageRenderer(size: size).image { renderer in
            (path.contains("movie") ? UIColor.systemMint : UIColor.systemPink).setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            renderer.fill(CGRect(x: 12, y: 16, width: 18, height: 68))
            UIColor.white.setFill()
            renderer.fill(CGRect(x: 42, y: 67, width: 25, height: 24))
        }
        ArtworkMemoryCache.shared.insert(image, forKey: key)
        returnFixtureArtwork = image
    }
    #endif

    private var placeholderArtwork: UIImage? {
        #if DEBUG
        fallbackArtwork ?? returnFixtureArtwork
        #else
        fallbackArtwork
        #endif
    }

    private var height: CGFloat {
        width / Self.aspectRatio
    }

    var body: some View {
        let url = ImageURLBuilder.make(path, size: width <= 120 ? .posterTile : .posterLarge)

        CachedArtworkImage(url: url, targetSize: CGSize(width: width, height: height)) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            if let placeholderArtwork {
                Image(uiImage: placeholderArtwork)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        #if DEBUG
        .onAppear { seedReturnFixture(url: url) }
        #endif
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .clipped()
        .artworkGlassBorder(cornerRadius: cornerRadius)
        .accessibilityHidden(true)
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

extension View {
    func artworkGlassBorder(cornerRadius: CGFloat) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}
