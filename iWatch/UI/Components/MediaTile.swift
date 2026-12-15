import SwiftUI

enum MediaTileTransitionID: Hashable {
    case media(MediaRef)
    case episode(EpisodeRef)
}

struct MediaTile<Destination: View, ExtraMenu: View>: View {
    let ref: MediaRef
    let title: String
    let posterPath: String?
    var showTitle: Bool = false
    var showsWatchlistAction = true
    let posterWidth: CGFloat
    let transitionID: MediaTileTransitionID

    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var extraMenu: () -> ExtraMenu

    @Namespace private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var posterFrame: CGRect = .zero
    private let onOpenPoster: ((MoviePosterFlight?) -> Void)?

    init(
        ref: MediaRef,
        title: String,
        posterPath: String?,
        showTitle: Bool = false,
        showsWatchlistAction: Bool = true,
        posterWidth: CGFloat = 110,
        transitionID: MediaTileTransitionID,
        onOpenPoster: ((MoviePosterFlight?) -> Void)? = nil,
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
        self.onOpenPoster = onOpenPoster
        self.destination = destination
        self.extraMenu = extraMenu
    }

    var body: some View {
        Group {
            if let onOpenPoster {
                Button {
                    onOpenPoster(makePosterFlight())
                } label: {
                    tileLabel(measuresPoster: true)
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
        .accessibilityLabel(title)
        .contextMenu {
            NavigationLink {
                destination()
            } label: {
                Label(contextMenuDestinationTitle, systemImage: "info.circle")
            }
            extraMenu()
            if showsWatchlistAction {
                WatchlistMenu(ref: ref, title: title, posterPath: posterPath)
            }
        }
    }

    private func tileLabel(measuresPoster: Bool) -> some View {
        VStack(spacing: 6) {
            if measuresPoster {
                PosterImage(path: posterPath, width: posterWidth)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        posterFrame = $0
                    }
            } else {
                PosterImage(path: posterPath, width: posterWidth)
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
        onOpenPoster: ((MoviePosterFlight?) -> Void)? = nil,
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
            onOpenPoster: onOpenPoster,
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
