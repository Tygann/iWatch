// BackdropImage.swift
import SwiftUI
import UIKit

struct BackdropImage: View {
    let path: String?
    var height: CGFloat = 220
    var fadesIn: Bool = false
    var waitsForReveal: Bool = false
    var fallbackArtwork: UIImage?
    var onDisplayedArtwork: ((UIImage) -> Void)? = nil
    @Environment(\.displayScale) private var displayScale

    private static func decodeSize(height: CGFloat) -> CGSize {
        CGSize(width: 780.0 / 3.0, height: height)
    }

    static func warm(path: String, displayScale: CGFloat) async {
        guard let url = ImageURLBuilder.make(path, size: .backdrop) else { return }
        _ = await ArtworkLoader.shared.image(
            for: url, targetSize: decodeSize(height: 220), displayScale: displayScale
        )
    }

    var body: some View {
        let url = ImageURLBuilder.make(path, size: .backdrop)
        let size = Self.decodeSize(height: height)
        let initiallyCached = url.map {
            let pixels = ArtworkLoader.pixelSize(for: size, displayScale: displayScale)
            return ArtworkMemoryCache.shared.image(forKey: ArtworkLoader.cacheKey(url: $0, pixelSize: pixels)) != nil
        } ?? false

        CachedArtworkImage(
            url: url,
            targetSize: size,
            fadesIn: fadesIn,
            waitsForReveal: waitsForReveal,
            initiallyCached: initiallyCached,
            onDisplayedArtwork: onDisplayedArtwork
        ) { image in
            image
                .resizable()
                .scaledToFill()
        } placeholder: {
            if let fallbackArtwork {
                Image(uiImage: fallbackArtwork).resizable().scaledToFill()
            } else {
                Rectangle().fill(.gray.opacity(0.12))
            }
        }
        .id(url)
        .frame(height: height)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// A layout value, not a hardware check: a Duo can move its bars back to the top.
struct DetailToolbarLayout<Content: View>: View {
    @ViewBuilder let content: (DetailRailLayout) -> Content

    var body: some View {
        if #available(iOS 27.1, *) {
            VerticalToolbarReader(content: content)
        } else {
            content(.init(edge: nil))
        }
    }
}

@available(iOS 27.1, *)
private struct VerticalToolbarReader<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    @State private var railInset: CGFloat = 0
    let content: (DetailRailLayout) -> Content

    var body: some View {
        let activeEdge = edge
        content(.init(edge: activeEdge, inset: railInset))
            .onGeometryChange(for: CGFloat.self) { geometry in
                switch activeEdge {
                case .leading: geometry.safeAreaInsets.leading
                case .trailing: geometry.safeAreaInsets.trailing
                case nil: 0
                }
            } action: { railInset = $0 }
    }
}

struct DetailRailLayout {
    let edge: HorizontalEdge?
    var inset: CGFloat = 0
    var leadingGutter: CGFloat = 0
    var trailingGutter: CGFloat = 0

    static func wideEpisode(trailingRailInset: CGFloat, contentInset: CGFloat) -> Self {
        let extendsIntoRail = trailingRailInset > 0
        return .init(
            edge: extendsIntoRail ? .trailing : nil,
            inset: trailingRailInset,
            leadingGutter: contentInset,
            trailingGutter: extendsIntoRail ? 0 : contentInset
        )
    }

    var peekEdge: Edge.Set {
        guard inset > 0 else { return [] }
        switch edge {
        case .leading: return .leading
        case .trailing: return .trailing
        case nil: return []
        }
    }

    func peekWidth(detailInset: CGFloat) -> CGFloat {
        peekEdge.isEmpty ? 0 : inset + detailInset
    }
}

/// Extend the viewport only. The same inset inside the scroll content keeps
/// the first and last items clear of the native controls at their resting ends.
struct DetailRailCarousel<Content: View>: View {
    let rail: DetailRailLayout
    let detailInset: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        let edge = rail.peekEdge
        let extensionWidth = rail.peekWidth(detailInset: detailInset)
        ScrollView(.horizontal, showsIndicators: false) {
            content()
                .padding(edge, extensionWidth)
                .padding(.leading, rail.leadingGutter)
                .padding(.trailing, rail.trailingGutter)
        }
        .clipped()
        .padding(edge, -extensionWidth)
        .padding(.leading, -rail.leadingGutter)
        .padding(.trailing, -rail.trailingGutter)
    }
}

/// Paint the actual artwork under the native rail instead of reflecting a blurred copy.
/// Its layout and hit testing stay in the detail column.
struct DetailRailBackdrop: View {
    let path: String
    let edge: HorizontalEdge
    var fadesIn: Bool = false
    var waitsForReveal: Bool = false
    var fallbackArtwork: UIImage?
    var onArtworkFrameChange: ((CGRect) -> Void)? = nil
    var stabilizesCompactPull: Bool = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        let compactPull = stabilizesCompactPull && horizontalSizeClass == .compact
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 220)
            .background {
                BackdropImage(path: path, fadesIn: fadesIn, waitsForReveal: waitsForReveal, fallbackArtwork: fallbackArtwork)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: edge == .leading ? .leading : .trailing) {
                        LinearGradient(
                            colors: [.black.opacity(0.28), .clear],
                            startPoint: edge == .leading ? .leading : .trailing,
                            endPoint: edge == .leading ? .trailing : .leading
                        )
                        .frame(width: 72)
                    }
                    .onGeometryChange(for: CGRect.self) { geometry in
                        onArtworkFrameChange == nil ? .zero : geometry.frame(in: .global)
                    } action: { frame in
                        onArtworkFrameChange?(frame)
                    }
                    .ignoresSafeArea(
                        .container, edges: compactPull ? .horizontal : (edge == .leading ? .leading : .trailing)
                    )
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .stretchy(stretchesHorizontally: !compactPull)
    }
}
