import SwiftUI

struct MyWatchHistoryView: View {
    @Environment(AppContainer.self) private var container
    @Environment(AppSession.self) private var session

    var body: some View {
        WatchHistoryView(title: "My Watch History", person: nil, loadKey: session.libraryRevision) {
            FriendWatch.snapshot(await container.libraryRepository.watchHistory(), limit: .max)
        }
    }
}

struct FriendHistoryView: View {
    let model: FriendsScreenModel
    let connection: FriendConnection
    let onRemoved: @MainActor () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemoval = false
    @State private var confirmBlock = false
    @State private var removalFailed = false
    @State private var blockFailed = false

    var body: some View {
        WatchHistoryView(title: "Recent Watch History", person: connection, loadKey: 0) {
            try await model.watchHistory(of: connection)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Remove Friend", systemImage: "person.badge.minus", role: .destructive) { confirmRemoval = true }
                    Button("Block", systemImage: "nosign", role: .destructive) { confirmBlock = true }
                } label: { Label("Friend Options", systemImage: "ellipsis.circle") }
                    .disabled(model.isBusy)
            }
        }
        .alert("Remove \(connection.displayName)?", isPresented: $confirmRemoval) {
            Button("Remove Friend", role: .destructive) {
                Task {
                    guard await model.remove(connection) else {
                        if model.isCurrent { removalFailed = true }
                        return
                    }
                    dismiss()
                    await onRemoved()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Neither of you will be able to see the other’s watch history.")
        }
        .alert("Block @\(connection.handle)?", isPresented: $confirmBlock) {
            Button("Block", role: .destructive) {
                Task {
                    guard await model.block(connection.handle, person: connection.personID) else {
                        if model.isCurrent { blockFailed = true }
                        return
                    }
                    dismiss()
                    await onRemoved()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your friendship will be removed. Neither of you will be able to see the other’s watch history or find each other through Friends. Unblocking won’t restore the friendship.")
        }
        .alert("Couldn’t Verify Block", isPresented: $blockFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Refresh Friends before trying again.")
        }
        .alert("Couldn’t Remove Friend", isPresented: $removalFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection and try again.")
        }
    }
}

private struct WatchHistoryView: View {
    @Environment(\.scenePhase) private var scenePhase
    let title: String
    let person: FriendConnection?
    let loadKey: Int
    let load: @MainActor () async throws -> [FriendWatch]
    @State private var entries: [FriendWatch] = []
    @State private var status = Status.loading

    private enum Status { case loading, loaded, unavailable }

    private struct WatchDay: Identifiable {
        let day: Date
        let entries: [FriendWatch]
        var id: Date { day }
    }

    private var datedEntries: [WatchDay] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.watchedAt) }
        return groups.keys.sorted(by: >).map { WatchDay(day: $0, entries: groups[$0] ?? []) }
    }

    var body: some View {
        Group {
            if person == nil, case .loaded = status, !entries.isEmpty {
                personalHistory
            } else {
                historyList
            }
        }
        .navigationTitle(title)
        .task(id: RefreshKey(revision: loadKey, active: scenePhase == .active)) {
            if scenePhase == .active { await reload() }
            else if person != nil {
                entries = []
                status = .loading
            }
        }
        .refreshable { await reload() }
    }

    private var personalHistory: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                MediaCollectionRow(title: "Recent Watches") {
                    // Measure all six captions together so scrolling never clips a taller title.
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(entries.prefix(6)) { item in
                            WatchHistoryArtwork(item: item, prominent: true, personalWidth: 168)
                                .accessibilityIdentifier("history-recent")
                        }
                    }
                }
                ForEach(datedEntries) { group in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(group.day, format: .dateTime.weekday(.wide).month(.abbreviated).day().year())
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 12)
                        MediaPosterGrid { width in
                            ForEach(group.entries) { item in
                                WatchHistoryArtwork(item: item, prominent: false, personalWidth: width)
                                    .accessibilityIdentifier("history-dated")
                            }
                        }
                    }
                }
            }
            .padding(.bottom)
        }
    }

    private var historyList: some View {
        List {
            if let person {
                Section {
                    FriendIdentityRow(displayName: person.displayName, handle: person.handle, size: 52)
                    .listRowBackground(Color.clear)
                } footer: { Text("Up to 100 recent watches shared by this friend.") }
            }
            switch status {
            case .loading:
                ProgressView("Loading Watch History…")
            case .unavailable:
                ContentUnavailableView {
                    Label("Watch History Unavailable", systemImage: "clock.badge.exclamationmark")
                } description: {
                    Text(person == nil ? "Your history couldn’t be loaded." :
                            "Check your connection. If you’re no longer friends, this history is private.")
                } actions: {
                    Button("Try Again") { Task { await reload() } }
                }
            case .loaded where entries.isEmpty:
                ContentUnavailableView("Nothing Watched Yet", systemImage: "popcorn",
                                       description: Text(person == nil
                                            ? "Movies and episodes you mark watched will appear here."
                                            : "Your friend hasn’t shared any recent watches yet."))
            case .loaded:
                Section("Recent Watches") {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: AppSpacing.medium) {
                            ForEach(entries.prefix(6)) { item in WatchHistoryArtwork(item: item, prominent: true) }
                        }
                        .padding(.vertical, AppSpacing.xSmall)
                    }
                    .scrollIndicators(.hidden)
                }
                ForEach(datedEntries) { group in
                    Section {
                        ForEach(group.entries) { item in WatchHistoryArtwork(item: item, prominent: false) }
                    } header: {
                        Text(group.day, format: .dateTime.weekday(.wide).month(.abbreviated).day().year())
                    }
                }
            }
        }
    }

    private struct RefreshKey: Equatable {
        let revision: Int
        let active: Bool
    }

    private func reload() async {
        if person != nil {
            // Revalidate friendship whenever shown again; never display a stale retained history on failure.
            entries = []
            status = .loading
        }
        do {
            let loaded = try await load()
            guard !Task.isCancelled else { return }
            entries = loaded
            status = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            entries = []
            status = .unavailable
        }
    }
}

private struct WatchHistoryArtwork: View {
    @Environment(AppContainer.self) private var container
    let item: FriendWatch
    let prominent: Bool
    var personalWidth: CGFloat? = nil
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var detail: MediaDetails?
    @State private var episodeDetail: EpisodeDetails?

    private var title: String {
        detail?.title ?? (item.kind == .movie ? "Movie" : "TV Episode")
    }

    private var subtitle: String {
        if item.kind == .movie {
            return item.watchedAt.formatted(.dateTime.hour().minute())
        }
        let label = "S\(item.season) · E\(item.episode)"
        if let episodeTitle = episodeDetail?.name, !episodeTitle.isEmpty {
            return "\(label) · \(episodeTitle)"
        }
        return label
    }

    var body: some View {
        Group {
            if let width = personalWidth {
                VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                    personalArtwork(width: width)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                    if item.kind == .episode {
                        Text("S\(item.season) · E\(item.episode)")
                            .font(.caption.weight(.semibold))
                            .accessibilityLabel("Season \(item.season), Episode \(item.episode)")
                        if let name = episodeDetail?.name, !name.isEmpty {
                            Text(name).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(textSize.isAccessibilitySize ? nil : 3)
                        }
                    } else {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            } else if prominent {
                VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                    if item.kind == .episode, let still = episodeDetail?.stillPath {
                        CachedArtworkImage(url: ImageURLBuilder.make(still, size: .posterTile),
                                           targetSize: CGSize(width: 134, height: 96)) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            PosterImage(path: detail?.posterPath, width: 64)
                        }
                        .frame(width: 134, height: 96)
                        .clipShape(.rect(cornerRadius: PosterImage.defaultCornerRadius))
                        .accessibilityHidden(true)
                    } else {
                        PosterImage(path: detail?.posterPath, width: 64)
                            .frame(width: 134, height: 96)
                    }
                    labels
                }
                .frame(width: 134, alignment: .leading)
            } else {
                HStack(spacing: AppSpacing.medium) {
                    PosterImage(path: detail?.posterPath, width: 37, cornerRadius: 7)
                    labels
                }
            }
        }
        .accessibilityElement(children: .combine)
        .task(id: item.catalogID) {
            if let loaded = try? await container.contentRepository.details(for: item.catalogID), !Task.isCancelled {
                detail = loaded
            }
        }
        .task(id: item) {
            guard item.kind == .episode else { return }
            let ref = EpisodeRef(showId: item.tmdbID, season: item.season, episode: item.episode)
            if let loaded = try? await container.contentRepository.episodeDetails(for: ref), !Task.isCancelled {
                episodeDetail = loaded
            }
        }
    }

    @ViewBuilder
    private func personalArtwork(width: CGFloat) -> some View {
        let height = prominent ? width * 9 / 16 : width / PosterImage.aspectRatio
        if prominent, item.kind == .episode, let still = episodeDetail?.stillPath {
            CachedArtworkImage(url: ImageURLBuilder.make(still, size: .posterTile),
                               targetSize: CGSize(width: width, height: height)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                PosterImage(path: detail?.posterPath, width: height * PosterImage.aspectRatio)
            }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: PosterImage.defaultCornerRadius))
        } else {
            PosterImage(path: detail?.posterPath, width: prominent ? height * PosterImage.aspectRatio : width)
                .frame(width: width, height: height)
        }
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(prominent ? .subheadline.weight(.semibold) : .headline)
                .lineLimit(2)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}
