import Observation
import SwiftUI
import UIKit
import SwiftData

/// A cache-only snapshot captured before Continue Watching is tapped.
struct EpisodePickerSeed: Sendable {
    let show: MediaDetails
    let episodes: [EpisodeDetails]
    let selected: EpisodeDetails
}

// MARK: - Episode State

@MainActor
@Observable
private final class EpisodeScreenModel {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded(EpisodeDetails)
        case failed(String)
    }

    var ref: EpisodeRef

    private let contentRepository: ContentRepository
    private let libraryRepository: LibraryRepository
    private let session: AppSession

    var loadState: LoadState = .idle
    var operationError: String?
    var showTitle = ""
    var watchEventID: UUID?
    var isWatched = false
    var isUpdatingWatch = false
    private(set) var isWatchStateReady = false
    var previousEpisode: EpisodeDetails?
    var nextEpisode: EpisodeDetails?
    var watchConfirmation: EpisodeWatchConfirmation?
    var showFullOverview = false

    init(ref: EpisodeRef,
         contentRepository: ContentRepository,
         libraryRepository: LibraryRepository,
         session: AppSession) {
        self.ref = ref
        self.contentRepository = contentRepository
        self.libraryRepository = libraryRepository
        self.session = session
    }

    var details: EpisodeDetails? {
        if case let .loaded(details) = loadState {
            return details
        }
        return nil
    }

    var episodeTitle: String {
        guard let name = details?.name, !name.isEmpty else { return "Episode" }
        return name
    }

    var shareText: String {
        return "\(showTitle) • S\(ref.season)E\(ref.episode) • \(episodeTitle)"
    }

    var showRef: MediaID {
        MediaID(kind: .show, id: ref.showId, traktID: ref.showTraktID)
    }

    private func present(_ error: Error, context: UserFacingError.Context = .action) {
        guard !error.isCancelled else { return }
        let message = UserFacingError.message(for: error, context: context)
        if details == nil { loadState = .failed(message) }
        else { operationError = message }
    }

    func load(forceRefresh: Bool = false) async {
        let requestedRef = ref
        let previous = loadState
        operationError = nil
        if details == nil { loadState = .loading }

        do {
            let details = try await contentRepository.episodeDetails(for: requestedRef, forceRefresh: forceRefresh) {
                guard ref == requestedRef else { return }
                loadState = .loaded($0)
            }
            try Task.checkCancellation()
            guard ref == requestedRef else { return }
            loadState = .loaded(details)
        } catch {
            guard ref == requestedRef else { return }
            guard !error.isCancelled else { loadState = previous; return }
            present(error, context: .details)
            guard details != nil else { return }
        }

        await refreshLibraryState()
        guard !Task.isCancelled, ref == requestedRef else { return }

        if showTitle.isEmpty {
            let title = try? await libraryRepository.cachedShowTitle(for: showRef)
            if let title, !title.isEmpty {
                showTitle = title
            } else if case let .show(show)? = try? await contentRepository.details(for: showRef) {
                showTitle = show.common.title
            }
        }

        guard !Task.isCancelled, ref == requestedRef else { return }
        await libraryRepository.prepareAdjacentEpisodeCatalog(for: requestedRef)
        if !Task.isCancelled, ref == requestedRef {
            await refreshEpisodeNavigation()
        }
    }

    func refreshLibraryState() async {
        let requestedRef = ref
        if let details {
            let eventID = await libraryRepository.latestWatchEventID(for: details.mediaID)
            guard !Task.isCancelled, ref == requestedRef else { return }
            watchEventID = eventID
            isWatched = eventID != nil
            isWatchStateReady = true
        } else {
            let watched = await libraryRepository.isEpisodeWatched(requestedRef)
            guard !Task.isCancelled, ref == requestedRef else { return }
            isWatched = watched
        }
        await refreshEpisodeNavigation()
    }

    private func refreshEpisodeNavigation() async {
        let requestedRef = ref
        do {
            let adjacent = try await libraryRepository.adjacentReleasedEpisodes(to: requestedRef)
            guard !Task.isCancelled, ref == requestedRef else { return }
            previousEpisode = adjacent.previous
            nextEpisode = adjacent.next
        } catch {
            guard ref == requestedRef else { return }
            present(error)
        }
    }

    func openEpisode(_ destination: EpisodeDetails) async {
        guard !isUpdatingWatch else { return }
        isUpdatingWatch = true
        defer { isUpdatingWatch = false }
        ref = EpisodeRef(
            showId: ref.showId,
            showTraktID: ref.showTraktID ?? destination.showTraktID,
            season: destination.seasonNumber,
            episode: destination.episodeNumber,
            tmdbID: destination.id,
            traktID: destination.traktID
        )
        previousEpisode = nil
        nextEpisode = nil
        loadState = .idle
        watchEventID = nil
        isWatched = false
        isWatchStateReady = false
        showFullOverview = false
        await load()
    }

    func requestToggleWatched() async {
        guard isWatchStateReady, !isUpdatingWatch else { return }
        isUpdatingWatch = true
        defer { isUpdatingWatch = false }
        operationError = nil
        do {
            if let watchEventID {
                try await libraryRepository.removeWatchEvent(eventID: watchEventID)
            } else if let details {
                let previousEpisodes = await libraryRepository.previousUnwatchedEpisodes(before: details)
                if previousEpisodes.count >= 2 {
                    watchConfirmation = EpisodeWatchConfirmation(
                        target: details,
                        previousEpisodes: previousEpisodes
                    )
                    return
                }
                try await libraryRepository.addWatchEvent(for: details.mediaID, watchedAt: Date())
            } else if let tmdbID = ref.tmdbID {
                try await libraryRepository.addWatchEvent(
                    for: MediaID(kind: .episode, id: tmdbID, traktID: ref.traktID),
                    watchedAt: Date()
                )
            }

            session.markLibraryUpdated(syncIfConnected: true)
            await refreshLibraryState()
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }

    func confirmWatched(_ confirmation: EpisodeWatchConfirmation, includePrevious: Bool) async {
        guard !isUpdatingWatch else { return }
        isUpdatingWatch = true
        defer { isUpdatingWatch = false }
        operationError = nil
        watchConfirmation = nil

        do {
            let ids = includePrevious
                ? confirmation.previousEpisodes + [confirmation.target.mediaID]
                : [confirmation.target.mediaID]
            try await libraryRepository.addWatchEvents(for: ids, watchedAt: Date())
            session.markLibraryUpdated(syncIfConnected: true)
            await refreshLibraryState()
        } catch {
            guard !error.isCancelled else { return }
            present(error)
        }
    }
}

// MARK: - Episode Screen

struct EpisodeView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppSession.self) private var session
    @Environment(\.usesNativeArtworkCrossfade) private var usesNativeArtworkCrossfade

    static let wideBannerDecodeSize = CGSize(width: 540, height: 304)

    let ref: EpisodeRef
    let onClose: (() -> Void)?
    private let closeOnLeading: Bool
    private let bannerFlight: MoviePosterFlight?
    private let fadesInFromArtwork: Bool
    private let pickerSeed: EpisodePickerSeed?

    @State private var model: EpisodeScreenModel?
    @State private var preparedPicker: MediaDetailScreenModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var showRef: MediaID {
        MediaID(kind: .show, id: ref.showId, traktID: ref.showTraktID)
    }

    init(
        ref: EpisodeRef,
        onClose: (() -> Void)? = nil,
        closeOnLeading: Bool = false,
        bannerFlight: MoviePosterFlight? = nil,
        fadesInFromArtwork: Bool = false,
        pickerSeed: EpisodePickerSeed? = nil
    ) {
        self.ref = ref
        self.onClose = onClose
        self.closeOnLeading = closeOnLeading
        self.bannerFlight = bannerFlight
        self.fadesInFromArtwork = fadesInFromArtwork
        self.pickerSeed = pickerSeed?.selected.ref.key == ref.key ? pickerSeed : nil
    }

    var body: some View {
        Group {
            if let model {
                if dynamicTypeSize.isAccessibilitySize {
                    GeometryReader { geometry in
                        episodeBody(model, windowWidth: geometry.size.width)
                    }
                } else {
                    GeometryReader { geometry in
                        if geometry.size.height >= DetailPanelWidths.minimumWindowHeight,
                           let panels = DetailPanelWidths(availableWidth: geometry.size.width) {
                            DetailToolbarLayout { rail in
                                let trailingRailInset = rail.edge == .trailing ? rail.inset : 0
                                let topInset = geometry.safeAreaInsets.top
                                let bottomInset = geometry.safeAreaInsets.bottom
                                HStack(alignment: .top, spacing: 0) {
                                    MediaDetailView(
                                        ref: showRef, embeddedEpisode: model.ref, initialEpisodeSeason: ref.season,
                                        preparedPicker: preparedPicker, initialPickerTarget: pickerSeed?.selected.ref.key,
                                        onEpisodeSelection: { episode in
                                            guard model.ref.key != episode.ref.key else { return }
                                            Task { await model.openEpisode(episode) }
                                        }
                                    )
                                    // The scroll views clip their own content. Clipping this wrapper
                                    // would also cut off the poster wash at the vertical safe areas.
                                    .frame(width: panels.header)

                                    episodeBody(
                                        model, paneWidth: panels.details,
                                        bannerTopInset: topInset, trailingRailInset: trailingRailInset
                                    )
                                        .frame(width: panels.details)
                                        // Open the clip to the safe areas and rail, not across the pane seam.
                                        // Opposite padding leaves the pane's layout and resting position unchanged.
                                        .padding(EdgeInsets(top: topInset, leading: 0, bottom: bottomInset, trailing: trailingRailInset))
                                        .clipped()
                                        .padding(EdgeInsets(top: -topInset, leading: 0, bottom: -bottomInset, trailing: -trailingRailInset))
                                }
                            }
                            .toolbar { episodeToolbar(includesMenu: false) }
                        } else {
                            episodeBody(model, windowWidth: geometry.size.width)
                        }
                    }
                }
            } else {
                ProgressView()
                    .toolbar { episodeToolbar() }
            }
        }
        .task {
            guard model == nil else { return }

            let newModel = EpisodeScreenModel(
                ref: ref,
                contentRepository: container.contentRepository,
                libraryRepository: container.libraryRepository,
                session: session
            )
            if let pickerSeed {
                let picker = MediaDetailScreenModel(
                    ref: showRef, contentRepository: container.contentRepository,
                    libraryRepository: container.libraryRepository, session: session
                )
                picker.loadState = .loaded(pickerSeed.show)
                picker.expandedSeason = ref.season
                picker.episodesBySeason[ref.season] = pickerSeed.episodes
                preparedPicker = picker
                newModel.loadState = .loaded(pickerSeed.selected)
                newModel.showTitle = pickerSeed.show.title
            }
            model = newModel
            await newModel.load()
        }
    }

    @ToolbarContentBuilder
    private func episodeToolbar(includesMenu: Bool = true) -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if includesMenu {
                Menu {
                    if onClose == nil || usesNativeArtworkCrossfade {
                        ArtworkMediaDetailLink(ref: showRef) {
                            Label("Go to Show", systemImage: "info.circle")
                        }
                    } else {
                        NavigationLink {
                            MediaDetailView(ref: showRef, onClose: onClose)
                        } label: {
                            Label("Go to Show", systemImage: "info.circle")
                        }
                    }
                    if let model, let details = model.details {
                        ShareLink(
                            item: model.shareText,
                            subject: Text(details.name.isEmpty ? "Episode" : details.name)
                        ) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
                .accessibilityIdentifier("episode-detail-menu")
            }

            if let onClose, !closeOnLeading {
                Button(role: .close, action: onClose)
            }
        }
        if let onClose, closeOnLeading {
            ToolbarItem(placement: .topBarLeading) {
                Button(role: .close, action: onClose)
                    .accessibilityIdentifier("episode-detail-close")
            }
        }
    }

    private func episodeBody(
        _ model: EpisodeScreenModel, paneWidth: CGFloat? = nil,
        bannerTopInset: CGFloat = 0, trailingRailInset: CGFloat = 0, windowWidth: CGFloat = 0
    ) -> some View {
        EpisodeViewBody(
            model: model,
            bannerFlight: paneWidth == nil && model.ref == ref ? bannerFlight : nil,
            fadesInFromArtwork: paneWidth == nil && model.ref == ref && fadesInFromArtwork,
            paneWidth: paneWidth,
            bannerTopInset: bannerTopInset,
            trailingRailInset: trailingRailInset,
            windowWidth: windowWidth
        )
        .toolbar {
            if paneWidth == nil { episodeToolbar() }
        }
    }
}

// MARK: - Episode Content

struct EpisodeTopToolbarBannerLayout {
    let height: CGFloat

    init(windowWidth: CGFloat) {
        // Keep the original compact height on phones, but give a 16:9 still enough room
        // on taller/wider portrait windows rather than clipping it into a 220-point strip.
        height = max(220, windowWidth * 9 / 16)
    }

    static func topCropOffset(imageSize: CGSize, targetSize: CGSize, progress: CGFloat) -> CGFloat {
        guard imageSize.width > 0 else { return 0 }
        let excessHeight = targetSize.width * imageSize.height / imageSize.width - targetSize.height
        return max(0, excessHeight) / 2 * min(max(progress, 0), 1)
    }
}

struct WideEpisodeBannerLayout {
    let paneSize: CGSize
    let artworkFrame: CGRect

    init(paneWidth: CGFloat, topInset: CGFloat, trailingRailInset: CGFloat) {
        let height = min(300, paneWidth * 9 / 16)
        paneSize = CGSize(width: paneWidth, height: height)
        artworkFrame = CGRect(x: 0, y: -topInset,
                              width: paneWidth + trailingRailInset, height: height + topInset)
    }

    static func pullDistance(scrollOffset: CGFloat, topInset: CGFloat) -> CGFloat {
        max(0, -(scrollOffset + topInset))
    }

    func stretchingArtwork(by pullDistance: CGFloat) -> CGRect {
        let pull = max(0, pullDistance)
        return CGRect(x: artworkFrame.minX, y: artworkFrame.minY - pull,
                      width: artworkFrame.width, height: artworkFrame.height + pull)
    }
}

private struct EpisodeViewBody: View {
    @Bindable var model: EpisodeScreenModel
    let bannerFlight: MoviePosterFlight?
    let fadesInFromArtwork: Bool
    let paneWidth: CGFloat?
    let bannerTopInset: CGFloat
    let trailingRailInset: CGFloat
    let windowWidth: CGFloat
    private let contentInset: CGFloat = 20
    private var embedded: Bool { paneWidth != nil }
    @Environment(AppSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var showsNavigationTitle = false
    @State private var observedLibraryRevision: Int?
    @State private var entranceStarted = false
    @State private var bannerTarget: CGRect = .zero
    @State private var bannerProgress: CGFloat = 0
    @State private var bannerOverlayOpacity = 1.0
    @State private var showsSettledBanner = false
    @State private var bannerFinished = false
    @State private var bannerPullDistance: CGFloat = 0
    @AppStorage(EnglishDubTracking.preferenceKey) private var prefersDubs = false
    @State private var englishDub = EnglishDubScheduleState.shared
    @State private var elapsedDubDate: Date?

    // MARK: - Body
    var body: some View {
        Group {
            switch model.loadState {
            case .idle, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .failed(let message):
                RetryUnavailableView(title: "Unable to Load Episode", message: message) {
                    Task { await model.load(forceRefresh: true) }
                }

            case .loaded(let details):
                let path = (details.stillPath ?? bannerFlight?.path).flatMap { $0.isEmpty ? nil : $0 }
                if embedded {
                    episodeContent(
                        details, path: path,
                        rail: .wideEpisode(trailingRailInset: trailingRailInset, contentInset: contentInset)
                    )
                } else {
                    DetailToolbarLayout { rail in
                        episodeContent(details, path: path, rail: rail)
                    }
                }
            }
        }
        .overlay {
            if let bannerFlight, hasBannerTarget, !bannerFinished, !reduceMotion {
                GeometryReader { geometry in
                    let origin = geometry.frame(in: .global).origin
                    EpisodeBannerFlightArtwork(
                        artwork: bannerFlight.artwork, source: bannerFlight.source,
                        target: bannerTarget, origin: origin,
                        sourceRadius: bannerFlight.sourceCornerRadius,
                        progress: bannerProgress
                    )
                }
                .opacity(bannerOverlayOpacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .task(id: hasBannerTarget) {
            guard hasBannerTarget, !bannerFinished, !reduceMotion else { return }
            do {
                try await Task.sleep(for: .milliseconds(20))
                withAnimation(.easeInOut(duration: 0.27)) { bannerProgress = 1 }
                try await Task.sleep(for: .milliseconds(280))
                // Overlap the two copies at the measured crop, rather than
                // removing a bright moving image before the rail scrim is visible.
                showsSettledBanner = true
                withAnimation(.easeOut(duration: 0.10)) { bannerOverlayOpacity = 0 }
                try await Task.sleep(for: .milliseconds(110))
                bannerFinished = true
            } catch {
                // The episode was dismissed while the artwork was moving.
            }
        }
        .task {
            guard bannerFlight != nil, !reduceMotion else { return }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if !hasBannerTarget { bannerFinished = true }
        }
        .task(id: prefersDubs) {
            guard prefersDubs, !session.isReadOnlyPreview else { return }
            await englishDub.refresh(preferred: true)
        }
        .task(id: session.libraryRevision) {
            guard observedLibraryRevision != session.libraryRevision else { return }
            observedLibraryRevision = session.libraryRevision
            guard model.loadState != .idle else { return }
            await model.refreshLibraryState()
        }
        .confirmationDialog(
            "Mark previous episodes as watched?",
            isPresented: Binding(
                get: { model.watchConfirmation != nil },
                set: { if !$0 { model.watchConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: model.watchConfirmation
        ) { confirmation in
            Button("Mark All \(confirmation.totalCount) Episodes Watched") {
                Task { await model.confirmWatched(confirmation, includePrevious: true) }
            }
            Button("Mark Only \(confirmation.episodeLabel)") {
                Task { await model.confirmWatched(confirmation, includePrevious: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(
                "There are \(confirmation.previousEpisodes.count) unwatched episodes before \(confirmation.episodeLabel)."
            )
        }
    }

    private func episodeContent(
        _ details: EpisodeDetails, path: String?, rail: DetailRailLayout
    ) -> some View {
        let stretchesBanner = embedded && !reduceMotion && path != nil
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                bannerSection(path: path, rail: embedded ? nil : rail)
                    .opacity(isWaitingForBannerHandoff ? 0 : 1)
                if let message = model.operationError {
                    RecoveryNotice(message: message, actionTitle: "Dismiss") { model.operationError = nil }
                }
                VStack(alignment: .leading, spacing: 16) {
                    metadataSection(details)
                    actionsSection
                    overviewSection(details)
                    creditsSection(details, rail: rail)
                }
                .padding(.horizontal, contentInset)
                .opacity(fadesInFromArtwork && !reduceMotion && !entranceStarted ? 0.25 : 1)
            }
            .padding(.top, embedded && path == nil ? 12 : 0)
            .padding(.bottom, 28)
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            guard stretchesBanner else { return 0 }
            return WideEpisodeBannerLayout.pullDistance(
                scrollOffset: geometry.contentOffset.y, topInset: geometry.contentInsets.top
            )
        } action: { _, pull in
            bannerPullDistance = pull
        }
        .accessibilityIdentifier(embedded ? "episode-selected-pane" : "episode-compact-scroll")
        .navigationTitle(!embedded && showsNavigationTitle ? model.episodeTitle : "")
        .navigationBarTitleDisplayMode(.inline)
        .ignoresSafeArea(edges: !embedded && path != nil ? .top : [])
        .scrollClipDisabled(
            embedded || (rail.edge != nil && (path != nil || rail.inset > 0))
        )
        .scrollIndicators(.hidden)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden(embedded || !showsNavigationTitle, for: .top)
        .task {
            guard fadesInFromArtwork, !reduceMotion, !entranceStarted else { return }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            withAnimation(.easeOut(duration: 0.15)) { entranceStarted = true }
        }
    }

    // MARK: - Banner Section
    private var hasBannerTarget: Bool { !bannerTarget.isEmpty }

    private var isWaitingForBannerHandoff: Bool {
        bannerFlight != nil && !reduceMotion && !bannerFinished && !showsSettledBanner
    }

    private func updateBannerTarget(_ frame: CGRect) {
        guard !frame.isEmpty else { return }
        guard let bannerFlight, !reduceMotion, !bannerFinished, !showsSettledBanner,
              hasBannerTarget || bannerFlight.canStart else { return }
        bannerTarget = frame
    }

    @ViewBuilder
    private func bannerSection(path: String?, rail: DetailRailLayout?) -> some View {
        let fallback = bannerFlight?.path == path ? bannerFlight?.artwork : nil
        if let path, let rail, let railEdge = rail.edge {
            DetailRailBackdrop(
                path: path,
                edge: railEdge,
                compactArtworkInsets: rail.artworkInsets,
                fallbackArtwork: fallback,
                onArtworkFrameChange: updateBannerTarget,
                fadesBottomEdge: true,
                cropAlignment: .top
            )
        } else if let paneWidth {
            if let path {
                wideEpisodeBanner(path: path, width: paneWidth)
            }
        } else if let path {
            let layout = EpisodeTopToolbarBannerLayout(windowWidth: windowWidth)
            BackdropImage(
                path: path, height: layout.height, fallbackArtwork: fallback,
                cropWidth: windowWidth > 0 ? windowWidth : nil, cropAlignment: .top
            )
                .onGeometryChange(for: CGRect.self) { geometry in
                    bannerFlight == nil ? .zero : geometry.frame(in: .global)
                } action: { frame in
                    updateBannerTarget(frame)
                }
                .modifier(EpisodeBannerBottomFade())
                .stretchy()
        } else {
            Color.clear
                .frame(height: 220)
        }
    }

    private func wideEpisodeBanner(path: String, width: CGFloat) -> some View {
        let layout = WideEpisodeBannerLayout(
            paneWidth: width, topInset: bannerTopInset, trailingRailInset: trailingRailInset
        )
        // Let aspect-fill recrop the artwork as the frame grows upward; no sideways scale or layout shift.
        let artworkFrame = layout.stretchingArtwork(by: reduceMotion ? 0 : bannerPullDistance)
        return Color.clear
            .frame(width: layout.paneSize.width, height: layout.paneSize.height)
            .overlay(alignment: .topLeading) {
                CachedArtworkImage(
                    url: ImageURLBuilder.make(path, size: .backdrop),
                    targetSize: EpisodeView.wideBannerDecodeSize
                ) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(.gray.opacity(0.12))
                }
                .frame(width: artworkFrame.width, height: artworkFrame.height, alignment: .top)
                .clipped()
                .modifier(EpisodeBannerBottomFade())
                .offset(y: artworkFrame.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Episode artwork")
            .accessibilityIdentifier("wide-episode-banner")
            .accessibilityHidden(!exposesBannerFrameForUITests)
    }

    private var exposesBannerFrameForUITests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("UITEST_MODE")
        #else
        false
        #endif
    }

    // MARK: - Metadata Section
    private func metadataSection(_ details: EpisodeDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.showTitle.isEmpty {
                Text(model.showTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            let episodeName = details.name.isEmpty ? "" : details.name
            let separator = episodeName.isEmpty ? "" : " • "

            Text("S\(model.ref.season) E\(model.ref.episode)\(separator)\(episodeName)")
                .font(.title2.bold())
                .fontDesign(.rounded)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: Bool.self) { geometry in
                    geometry.frame(in: .scrollView(axis: .vertical)).minY <= 0
                } action: { _, hasReachedToolbar in
                    showsNavigationTitle = hasReachedToolbar
                }

            let dubDate = englishDub.schedule.upcomingDetailDate(for: details.ref, preferred: prefersDubs, now: .now)
            if let dubDate, dubDate != elapsedDubDate {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        EpisodeDubDateLabel(date: dubDate, originalDate: originalAirDateLabel(details))
                        runtimeAndRating(details)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        EpisodeDubDateLabel(date: dubDate, originalDate: originalAirDateLabel(details))
                        HStack(spacing: 14) { runtimeAndRating(details) }
                    }
                }
                .id(details.ref)
                .task(id: dubDate) {
                    do {
                        try await Task.sleep(for: .seconds(max(0, dubDate.timeIntervalSinceNow)))
                        elapsedDubDate = dubDate
                    } catch { /* Leaving the episode cancels the presentation update. */ }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 14) {
                    if let original = originalAirDateLabel(details) {
                        Label(original, systemImage: "calendar")
                    }
                    runtimeAndRating(details)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func originalAirDateLabel(_ details: EpisodeDetails) -> String? {
        details.airedAt?.formatted(date: .abbreviated, time: .shortened)
            ?? details.airDate?.formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder
    private func runtimeAndRating(_ details: EpisodeDetails) -> some View {
        if let runtime = details.extras?.runtime {
            Label("\(runtime) min", systemImage: "clock")
        }
        if let rating = details.extras?.voteAverage {
            Label(String(format: "%.1f", rating), systemImage: "star.fill")
        }
    }

    // MARK: - Actions Section
    private var actionsSection: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    watchAction.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    episodeNavigationActions.fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                watchAction
                ViewThatFits(in: .horizontal) {
                    episodeNavigationActions.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 0) {
                        previousEpisodeAction
                        Rectangle()
                            .fill(.primary.opacity(0.28))
                            .frame(height: 1)
                            .padding(.horizontal, 8)
                            .accessibilityHidden(true)
                        nextEpisodeAction
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .glassEffect(.regular, in: .capsule)
                }
            }
        }
    }

    private var watchAction: some View {
        Button {
            Haptics.notification(.success)
            Task { await model.requestToggleWatched() }
        } label: {
            Label(model.isWatched ? "Watched" : "Mark Watched",
                  systemImage: model.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 116, minHeight: 25)
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
                .padding(.horizontal, 6)
        }
        .disabled(model.isUpdatingWatch || !model.isWatchStateReady)
        .buttonStyle(.borderedProminent)
        .tint(model.isWatched ? .accentColor : .secondary)
        .glassEffect(.regular, in: .capsule)
        .clipShape(.capsule)
    }

    private var episodeNavigationActions: some View {
        HStack(spacing: 0) {
            previousEpisodeAction
            Rectangle()
                .fill(.primary.opacity(0.28))
                .frame(width: 1, height: 24)
                .accessibilityHidden(true)
            nextEpisodeAction
        }
        .glassEffect(.regular, in: .capsule)
    }

    private var previousEpisodeAction: some View {
        episodeNavigationButton("Previous Episode", isPrevious: true, destination: model.previousEpisode)
    }

    private var nextEpisodeAction: some View {
        episodeNavigationButton("Next Episode", isPrevious: false, destination: model.nextEpisode)
    }

    private func episodeNavigationButton(
        _ title: LocalizedStringKey,
        isPrevious: Bool,
        destination: EpisodeDetails?
    ) -> some View {
        let number = destination.map {
            $0.seasonNumber == model.ref.season
                ? "E\($0.episodeNumber)"
                : "S\($0.seasonNumber) E\($0.episodeNumber)"
        } ?? "—"

        return Button {
            guard let destination else { return }
            showsNavigationTitle = false
            Task { await model.openEpisode(destination) }
        } label: {
            HStack(spacing: 5) {
                if isPrevious {
                    Image(systemName: "chevron.backward")
                        .foregroundStyle(.secondary)
                }
                Text(number)
                if !isPrevious {
                    Image(systemName: "chevron.forward")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(destination == nil ? .secondary : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(destination == nil || model.isUpdatingWatch)
        .accessibilityLabel(Text(title))
        .accessibilityValue(destination.map { "S\($0.seasonNumber) E\($0.episodeNumber) \($0.name)" } ?? "")
    }

    // MARK: - Overview Section
    @ViewBuilder
    private func overviewSection(_ details: EpisodeDetails) -> some View {
        if let overview = details.overview, !overview.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Overview")
                    .font(.title3.bold())

                Text(overview)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(model.showFullOverview ? nil : 4)

                if overview.count > 220 {
                    Button(model.showFullOverview ? "Show Less" : "Read More") {
                        withAnimation(.snappy) {
                            model.showFullOverview.toggle()
                        }
                    }
                    .font(.caption)
                }
            }
        }
    }

    // MARK: - Credits Section
    @ViewBuilder
    private func creditsSection(_ details: EpisodeDetails, rail: DetailRailLayout) -> some View {
        let credits = details.extras?.creditCards ?? []
        if !credits.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cast & Crew")
                    .font(.title3.bold())

                DetailRailCarousel(rail: rail, detailInset: contentInset) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(credits, id: \.id) { credit in
                            NavigationLink {
                                PersonDetailView(personID: credit.id, name: credit.name)
                            } label: {
                                MediaCreditCard(
                                    name: credit.name,
                                    subtitle: credit.subtitle,
                                    profilePath: credit.profilePath
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows details about \(credit.name)")
                        }
                    }
                }
            }
        }
    }

}

private struct EpisodeDubDateLabel: View {
    let date: Date
    let originalDate: String?
    @State private var showsOriginalDate = false

    var body: some View {
        Button {
            showsOriginalDate = true
        } label: {
            HStack(spacing: 6) {
                Label(date.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar")
                Text("Dub expected")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.secondary.opacity(0.12), in: .capsule)
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("English dub expected \(date.formatted(date: .abbreviated, time: .omitted))")
        .accessibilityHint("Shows the original air date")
        .accessibilityIdentifier("episode-dub-expected")
        .popover(isPresented: $showsOriginalDate) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Original Air Date").font(.headline)
                Text(originalDate ?? "Unavailable").foregroundStyle(.secondary)
            }
            .padding()
            .presentationCompactAdaptation(.popover)
        }
    }
}

// MARK: - Previews
#Preview("Standard") {
    let container = AppContainer.preview()

    NavigationStack {
        EpisodeView(
            ref: EpisodeRef(showId: 1399, season: 1, episode: 1)
        )
    }
    .environment(container)
    .environment(container.session)
    .environment(container.router)
    .modelContainer(container.persistence.modelContainer)
}

#Preview("Sheet") {
    @Previewable @State var showSheet = true
    let container = AppContainer.preview()

    Color.clear
        .background(Color.gray)
        .sheet(isPresented: $showSheet) {
            NavigationStack {
                EpisodeView(
                    ref: EpisodeRef(showId: 1399, season: 1, episode: 1),
                    onClose: { showSheet = false }
                )
            }
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
}

// MARK: - Show IDs
// GoT: 1399
// Wednesday: 119051
// Peacemaker: 110492
// The Last of Us: 100088

private struct EpisodeBannerFlightArtwork: View, Animatable {
    let artwork: UIImage
    let source: CGRect
    let target: CGRect
    let origin: CGPoint
    let sourceRadius: CGFloat
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let width = mix(source.width, target.width)
        let height = mix(source.height, target.height)
        Image(uiImage: artwork)
            .resizable()
            .scaledToFill()
            .offset(y: EpisodeTopToolbarBannerLayout.topCropOffset(
                imageSize: artwork.size, targetSize: CGSize(width: width, height: height), progress: progress
            ))
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: mix(sourceRadius, 0), style: .continuous))
            // Keep the source tile unchanged, then match the destination at handoff.
            .modifier(EpisodeBannerBottomFade(amount: Double(min(max(progress, 0), 1))))
            .position(
                x: mix(source.midX, target.midX) - origin.x,
                y: mix(source.midY, target.midY) - origin.y
            )
    }

    private func mix(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }
}
