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
        let url = ImageURLBuilder.make(path, size: width <= 120 ? .posterTile : .posterLarge)

        CachedArtworkImage(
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
    /// The same glass checkmark everywhere, anchored to the artwork rather than
    /// the surrounding tile (which can include a caption).
    func posterWatchedBadge(_ visible: Bool) -> some View {
        overlay(alignment: .bottomTrailing) {
            if visible {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.primary)
                    .padding(4)
                    .glassEffect(.regular, in: .circle)
                    .padding(3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    func artworkGlassBorder(cornerRadius: CGFloat) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}
