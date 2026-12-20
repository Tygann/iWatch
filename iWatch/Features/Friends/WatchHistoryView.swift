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

    var body: some View {
        WatchHistoryView(title: "Recent Watch History", person: connection, loadKey: 0) {
            try await model.watchHistory(of: connection)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Remove Friend", systemImage: "person.badge.minus", role: .destructive) { confirmRemoval = true }
                } label: { Label("Friend Options", systemImage: "ellipsis.circle") }
            }
        }
        .alert("Remove \(connection.displayName)?", isPresented: $confirmRemoval) {
            Button("Remove Friend", role: .destructive) {
                Task {
                    guard await model.remove(connection) else { return }
                    dismiss()
                    await onRemoved()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Neither of you will be able to see the other’s watch history.")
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
        List {
            if let person {
                Section {
                    HStack(spacing: AppSpacing.medium) {
                        AccountAvatar(localPhoto: nil, size: 52)
                        VStack(alignment: .leading) {
                            Text(person.displayName).font(.title3.bold()).fontDesign(.rounded)
                            Text("@\(person.handle)").foregroundStyle(.secondary)
                        }
                    }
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
            if prominent {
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

    private var labels: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(prominent ? .subheadline.weight(.semibold) : .headline)
                .lineLimit(2)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}
