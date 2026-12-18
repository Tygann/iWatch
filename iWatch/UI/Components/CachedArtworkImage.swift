import SwiftUI
import UIKit

struct CachedArtworkImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let targetSize: CGSize
    let fadesIn: Bool
    let waitsForReveal: Bool
    @State private var wasInitiallyCached: Bool
    let content: (Image) -> Content
    let placeholder: () -> Placeholder
    var onDisplayedArtwork: ((UIImage) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (key: String, image: UIImage)?

    init(
        url: URL?,
        targetSize: CGSize,
        fadesIn: Bool = false,
        waitsForReveal: Bool = false,
        initiallyCached: Bool = false,
        onDisplayedArtwork: ((UIImage) -> Void)? = nil,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.targetSize = targetSize
        self.fadesIn = fadesIn
        self.waitsForReveal = waitsForReveal
        _wasInitiallyCached = State(initialValue: initiallyCached)
        self.content = content
        self.placeholder = placeholder
        self.onDisplayedArtwork = onDisplayedArtwork
    }

    var body: some View {
        Group {
            if let displayedImage {
                content(Image(uiImage: displayedImage))
                    .onAppear { onDisplayedArtwork?(displayedImage) }
                    .transition(fadesIn && !reduceMotion ? .opacity : .identity)
            } else {
                placeholder()
                    .transition(.identity)
            }
        }
        .animation(fadesIn && !reduceMotion ? .easeOut(duration: 0.16) : nil, value: waitsForReveal)
        .task(id: loadID) {
            let requestedID = loadID
            if let image = ArtworkMemoryCache.shared.image(forKey: requestedID) {
                loaded = (requestedID, image)
                return
            }

            loaded = nil
            guard let url else { return }
            let image = await ArtworkLoader.shared.image(
                for: url,
                targetSize: targetSize,
                displayScale: displayScale
            )
            guard !Task.isCancelled, loadID == requestedID, let image else { return }
            if fadesIn && !reduceMotion {
                withAnimation(.easeOut(duration: 0.20)) { loaded = (requestedID, image) }
            } else {
                loaded = (requestedID, image)
            }
        }
    }

    private var displayedImage: UIImage? {
        // The loader can finish during the poster flight; only show first-frame cache hits then.
        guard !waitsForReveal || wasInitiallyCached || reduceMotion else { return nil }
        if let loaded, loaded.key == loadID {
            return loaded.image
        }
        return ArtworkMemoryCache.shared.image(forKey: loadID)
    }

    private var loadID: String {
        guard let url else { return "missing" }
        let pixels = ArtworkLoader.pixelSize(for: targetSize, displayScale: displayScale)
        return ArtworkLoader.cacheKey(url: url, pixelSize: pixels)
    }
}
