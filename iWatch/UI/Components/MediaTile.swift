import SwiftUI

enum MediaTileTransitionID: Hashable {
    case media(MediaRef)
    case episode(EpisodeRef)
}

private struct MovieCatalogEntryOriginKey: EnvironmentKey {
    static let defaultValue: MovieCatalogSelection.Origin = .other
}

extension EnvironmentValues {
    var movieCatalogEntryOrigin: MovieCatalogSelection.Origin {
        get { self[MovieCatalogEntryOriginKey.self] }
        set { self[MovieCatalogEntryOriginKey.self] = newValue }
    }
}

struct MediaTile<Destination: View, ExtraMenu: View>: View {
    let ref: MediaRef
    let title: String
    let posterPath: String?
    var showTitle: Bool = false
    var showsWatchlistAction = true
    let posterWidth: CGFloat
    let transitionID: MediaTileTransitionID
    let preparesEpisodePicker: Bool
    @State private var episodePickerSeed: EpisodePickerSeed?

    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var extraMenu: () -> ExtraMenu

    @Namespace private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openArtworkDetail) private var openArtworkDetail
    @Environment(\.usesNativeArtworkCrossfade) private var nativeCoverEnabled
    @Environment(\.movieCatalogEntryOrigin) private var movieCatalogEntryOrigin
    @Environment(\.artworkZoomEnabled) private var artworkZoomEnabled
    @Environment(AppContainer.self) private var container
    private var showsDiscoveryWatchBadge: Bool {
        movieCatalogEntryOrigin == .browse && (ref.kind == .movie || ref.kind == .show)
    }

    private var posterWatchLabel: String? {
        guard showsDiscoveryWatchBadge else { return nil }
        return container.contentRepository.posterWatchState.label(for: ref, revision: container.session.libraryRevision)
    }

    private var posterArtwork: some View {
        PosterImage(path: posterPath, width: posterWidth)
            .posterWatchedBadge(posterWatchLabel != nil)
    }

    @State private var isPosterVisible = false
    @State private var posterFrame: CGRect = .zero

    init(
        ref: MediaRef,
        title: String,
        posterPath: String?,
        showTitle: Bool = false,
        showsWatchlistAction: Bool = true,
        posterWidth: CGFloat = 110,
        transitionID: MediaTileTransitionID,
        preparesEpisodePicker: Bool = false,
        @ViewBuilder destination: @escaping () -> Destination,
        @ViewBuilder extraMenu: @escaping () -> ExtraMenu
    ) {
        self.ref = ref
        self.title = title
        self.posterPath = posterPath
        self.showTitle = showTitle
        self.showsWatchlistAction = showsWatchlistAction
        self.posterWidth = posterWidth
        self.transitionID = transitionID
        self.preparesEpisodePicker = preparesEpisodePicker
        self.destination = destination
        self.extraMenu = extraMenu
    }

    var body: some View {
        Group {
            if let openArtworkDetail {
                Button {
                    openArtworkDetail(artworkRoute(fromArtwork: true))
                } label: {
                    tileLabel(measuresPoster: !usesNativeArtworkCrossfade)
                }
            } else {
                NavigationLink {
                    destination()
                        .navigationTransition(.zoom(sourceID: transitionID, in: navigation))
                } label: {
                    tileLabel(measuresPoster: false)
                        .matchedTransitionSource(id: transitionID, in: navigation)
                }
            }
        }
        .buttonStyle(.plain)
        .task(id: transitionID) {
            guard preparesEpisodePicker, nativeCoverEnabled, case let .episode(ref) = transitionID else { return }
            #if DEBUG
            guard !ProcessInfo.processInfo.arguments.contains("UITEST_SKIP_PICKER_SEED") else { return }
            #endif
            let seed = try? await container.libraryRepository.cachedEpisodePicker(for: ref)
            if !Task.isCancelled { episodePickerSeed = seed }
        }
        .accessibilityLabel(title)
        .accessibilityValue(posterWatchLabel ?? "")
        .task(id: showsDiscoveryWatchBadge ? container.session.libraryRevision : nil) {
            guard showsDiscoveryWatchBadge else { return }
            await container.contentRepository.refreshPosterWatchState(revision: container.session.libraryRevision)
        }
        .onScrollVisibilityChange(threshold: 0.45) { isPosterVisible = $0 }
        .task(id: isPosterVisible ? transitionID : nil) {
            guard isPosterVisible, case .media = transitionID, !Task.isCancelled else { return }
            // Ignore fly-by tiles, but start while the poster is on screen rather than on tap.
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            let repository = container.contentRepository
            async let rating: Void = repository.warmSupplementaryDetails(
                for: ref, regionCode: ContentRepository.currentRegion
            )
            await repository.warmDetailBackdrop(for: ref) { path in
                await BackdropImage.warm(path: path, displayScale: displayScale)
            }
            await rating
        }
        .contextMenu {
            if let openArtworkDetail {
                Button {
                    openArtworkDetail(artworkRoute(fromArtwork: false))
                } label: {
                    Label(contextMenuDestinationTitle, systemImage: "info.circle")
                }
            } else {
                NavigationLink {
                    destination()
                } label: {
                    Label(contextMenuDestinationTitle, systemImage: "info.circle")
                }
            }
            extraMenu()
            if showsWatchlistAction {
                WatchlistMenu(ref: ref, title: title, posterPath: posterPath)
            }
        }
    }

    private func artworkRoute(fromArtwork: Bool) -> ArtworkDetailRoute {
        let zoomSource = fromArtwork && usesPreviewMotion
            ? ArtworkZoomSource(id: AnyHashable(transitionID), namespace: navigation) : nil
        switch transitionID {
        case let .media(ref):
            return ArtworkDetailRoute(
                destination: .media(ref),
                flight: fromArtwork && !usesPreviewMotion && !usesNativeArtworkCrossfade ? makePosterFlight() : nil,
                sourcePosterWidth: fromArtwork && !posterFrame.isEmpty ? posterFrame.width : posterWidth,
                zoomSource: zoomSource,
                movieCatalogSelection: ref.kind == .movie
                    ? MovieCatalogSelection(origin: movieCatalogEntryOrigin, title: title, posterPath: posterPath) : nil
            )
        case let .episode(ref):
            return ArtworkDetailRoute(destination: .episode(ref), zoomSource: zoomSource, episodePickerSeed: episodePickerSeed)
        }
    }

    private var usesNativeArtworkCrossfade: Bool {
        return nativeCoverEnabled
    }

    private var usesPreviewMotion: Bool {
        return artworkZoomEnabled && !reduceMotion && posterPath != nil
    }

    private func tileLabel(measuresPoster: Bool) -> some View {
        VStack(spacing: 6) {
            if usesPreviewMotion {
                posterArtwork
                    .matchedTransitionSource(id: transitionID, in: navigation)
            } else if measuresPoster {
                posterArtwork
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        posterFrame = $0
                    }
            } else {
                posterArtwork
            }
            if showTitle {
                Text(title)
                    .font(.caption)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func makePosterFlight() -> MoviePosterFlight? {
        guard !reduceMotion, !posterFrame.isEmpty, let posterPath,
              let artwork = PosterImage.cachedTileArtwork(path: posterPath, width: posterWidth, scale: displayScale)
        else { return nil }
        return MoviePosterFlight(path: posterPath, artwork: artwork, source: posterFrame)
    }

    private var contextMenuDestinationTitle: String {
        switch transitionID {
        case .episode:
            return "Go to Episode"
        case .media:
            return ref.kind == .show ? "Go to Show" : "Go to Movie"
        }
    }
}

extension MediaTile where Destination == MediaDetailView {
    init(
        ref: MediaRef,
        title: String,
        posterPath: String?,
        showTitle: Bool = false,
        showsWatchlistAction: Bool = true,
        posterWidth: CGFloat = 110,
        @ViewBuilder extraMenu: @escaping () -> ExtraMenu
    ) {
        self.init(
            ref: ref,
            title: title,
            posterPath: posterPath,
            showTitle: showTitle,
            showsWatchlistAction: showsWatchlistAction,
            posterWidth: posterWidth,
            transitionID: .media(ref),
            destination: { MediaDetailView(ref: ref, fadesInFromPoster: true) },
            extraMenu: extraMenu
        )
    }
}

extension MediaTile where Destination == MediaDetailView, ExtraMenu == EmptyView {
    init(
        ref: MediaRef,
        title: String,
        posterPath: String?,
        showTitle: Bool = false,
        showsWatchlistAction: Bool = true,
        posterWidth: CGFloat = 110
    ) {
        self.init(
            ref: ref,
            title: title,
            posterPath: posterPath,
            showTitle: showTitle,
            showsWatchlistAction: showsWatchlistAction,
            posterWidth: posterWidth,
            extraMenu: { EmptyView() }
        )
    }
}
