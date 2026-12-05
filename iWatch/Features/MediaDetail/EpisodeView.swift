import Observation
import SwiftUI
import SwiftData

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

    let ref: EpisodeRef
    let onClose: (() -> Void)?

    @State private var model: EpisodeScreenModel?

    private var showRef: MediaID {
        MediaID(kind: .show, id: ref.showId, traktID: ref.showTraktID)
    }

    init(ref: EpisodeRef, onClose: (() -> Void)? = nil) {
        self.ref = ref
        self.onClose = onClose
    }

    var body: some View {
        Group {
            if let model {
                EpisodeViewBody(model: model)
            } else {
                ProgressView()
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
            model = newModel
            await newModel.load()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    NavigationLink {
                        MediaDetailView(ref: showRef, onClose: onClose)
                    } label: {
                        Label("Go to Show", systemImage: "info.circle")
                    }
                    if let model, let details = model.details {
                        ShareLink(item: model.shareText, subject: Text(details.name.isEmpty ? "Episode" : details.name))
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")

                if let onClose {
                    Button(role: .close, action: onClose)
                }
            }
        }
    }
}

// MARK: - Episode Content

private struct EpisodeViewBody: View {
    @Bindable var model: EpisodeScreenModel
    @Environment(AppSession.self) private var session

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var showsNavigationTitle = false
    @State private var observedLibraryRevision: Int?

    private var bannerShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 26,
            bottomTrailingRadius: 26,
            topTrailingRadius: 0,
            style: .continuous
        )
    }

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
                DetailToolbarLayout { railEdge in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            bannerSection(details, railEdge: railEdge)
                            if let message = model.operationError {
                                RecoveryNotice(message: message, actionTitle: "Dismiss") { model.operationError = nil }
                            }
                            VStack(alignment: .leading, spacing: 16) {
                                metadataSection(details)
                                actionsSection
                                overviewSection(details)
                                creditsSection(details)
                            }
                            .padding(.horizontal, 20)
                        }
                        .padding(.bottom, 28)
                    }
                    .navigationTitle(showsNavigationTitle ? model.episodeTitle : "")
                    .navigationBarTitleDisplayMode(.inline)
                    .ignoresSafeArea(edges: details.stillPath == nil ? [] : .top)
                    .scrollClipDisabled(railEdge != nil && details.stillPath != nil)
                    .scrollIndicators(.hidden)
                    .scrollContentBackground(.hidden)
                    .scrollEdgeEffectHidden(!showsNavigationTitle, for: .top)
                }
            }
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

    // MARK: - Banner Section
    @ViewBuilder
    private func bannerSection(_ details: EpisodeDetails, railEdge: HorizontalEdge?) -> some View {
        if let stillPath = details.stillPath, let railEdge {
            DetailRailBackdrop(path: stillPath, edge: railEdge)
        } else if let stillPath = details.stillPath {
            BackdropImage(path: stillPath)
                .frame(height: 220)
                .clipShape(bannerShape)
                .backgroundExtensionEffect()
                .safeAreaInset(edge: .top) {
                    EmptyView()
                        .padding(25)
                }
                .clipped()
                .glassEffect(.regular, in: bannerShape)
                .stretchy()
        } else {
            Color.clear
                .frame(height: 220)
        }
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

            HStack(spacing: 14) {
                if let airedAt = details.airedAt {
                    Label(
                        airedAt.formatted(date: .abbreviated, time: .shortened),
                        systemImage: "calendar"
                    )
                } else if let airDate = details.airDate {
                    Label(airDate.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar")
                }
                if let runtime = details.extras?.runtime {
                    Label("\(runtime) min", systemImage: "clock")
                }
                if let rating = details.extras?.voteAverage {
                    Label(String(format: "%.1f", rating), systemImage: "star.fill")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
    private func creditsSection(_ details: EpisodeDetails) -> some View {
        let credits = mergedCredits(from: details.extras)
        if !credits.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cast & Crew")
                    .font(.title3.bold())

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(credits, id: \.id) { credit in
                            NavigationLink {
                                PersonDetailView(personID: credit.id, name: credit.name)
                            } label: {
                                MediaCreditCard(
                                    name: credit.name,
                                    subtitle: credit.role ?? credit.job,
                                    profilePath: credit.profilePath
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows details about \(credit.name)")
                        }
                    }
                }
                // Respect the detail column when the system tabs sit on the trailing edge.
                .clipped()
            }
        }
    }

    // MARK: - Helpers
    private func mergedCredits(from extras: EpisodeDetails.Extras?) -> [EpisodeDetails.Extras.Credit] {
        guard let extras else { return [] }

        let orderedCast = extras.cast.sorted { ($0.order ?? .max) < ($1.order ?? .max) }
        let sources = [orderedCast, extras.guestStars, extras.directors, extras.writers]

        var seen = Set<Int>()
        var merged: [EpisodeDetails.Extras.Credit] = []

        for source in sources {
            for credit in source where !seen.contains(credit.id) {
                seen.insert(credit.id)
                merged.append(credit)
            }
        }

        return merged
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
