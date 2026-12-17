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
        let key = ArtworkLoader.cacheKey(url: url, pixelSize: pixels)
        #if DEBUG
        let flags = ProcessInfo.processInfo.arguments
        if path == "/ui-test-movie.jpg", flags.contains("UITEST_MODE"),
           flags.contains("UITEST_CROSSFADE_PROBE"), ArtworkMemoryCache.shared.image(forKey: key) == nil {
            let fixture = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 90)).image {
                UIColor.systemIndigo.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 60, height: 90))
            }
            ArtworkMemoryCache.shared.insert(fixture, forKey: key)
        }
        #endif
        return ArtworkMemoryCache.shared.image(forKey: key)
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
            if let fallbackArtwork {
                Image(uiImage: fallbackArtwork)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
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
