import SwiftUI
import SwiftData

struct AppStartupView: View {
    @Bindable var startup: AppStartupController
    @State private var pendingWidgetRoute: LibraryWidgetSnapshot.Route?
    @State private var friendInvite: PendingFriendInvite?

    var body: some View {
        Group {
            if let container = startup.container {
                ReadyAppView(container: container, pendingWidgetRoute: $pendingWidgetRoute)
                    .sheet(item: $friendInvite) { invite in
                        FriendInviteDestination(container: container, target: invite.target)
                    }
            } else if let issue = startup.issue {
                LibraryRecoveryView(issue: issue) { Task { await startup.open() } }
            } else {
                ProgressView("Opening Library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onOpenURL { url in
            if let target = FriendsRequestTarget.link(url) {
                friendInvite = PendingFriendInvite(target: target)
            } else if let route = LibraryWidgetSnapshot.Route(url: url) {
                pendingWidgetRoute = route
            }
        }
        .task {
            guard startup.container == nil, startup.issue == nil else { return }
            await startup.open()
        }
    }
}

private struct PendingFriendInvite: Identifiable {
    let target: FriendsRequestTarget
    let id = UUID()
}

private struct FriendInviteDestination: View {
    @Environment(\.dismiss) private var dismiss
    let container: AppContainer
    let target: FriendsRequestTarget

    var body: some View {
        NavigationStack {
            Group {
                if container.session.isReadOnlyPreview {
                    ContentUnavailableView("Friends Unavailable in Preview", systemImage: "person.2")
                } else if container.account.userID != nil {
                    FriendsView(account: container.account, initialTarget: target)
                } else {
                    AccountView(account: container.account)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
    }
}

private struct ReadyAppView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(EnglishDubTracking.preferenceKey) private var prefersDubs = false
    @State private var dub = EnglishDubScheduleState.shared
    @State private var friendsPublisher = FriendsHistoryPublisher()
    @State private var widgetDestination: ReleaseNotificationResponseStore.Destination?
    let container: AppContainer
    @Binding var pendingWidgetRoute: LibraryWidgetSnapshot.Route?

    private struct WidgetRefresh: Equatable {
        var revision: Int
        var scheduleRevision: Int
        var prefersDubs: Bool
        var scenePhase: ScenePhase
    }

    private struct FriendsRefresh: Equatable {
        let owner: UUID?
        let libraryRevision: Int
        let sharingRevision: Int
        let active: Bool
    }

    var body: some View {
        ContentView()
            .environment(container)
            .environment(container.session)
            .environment(container.router)
            .modelContainer(container.persistence.modelContainer)
            .task(id: scenePhase) {
                guard scenePhase == .active, !container.session.isReadOnlyPreview else { return }
                await container.account.refresh()
            }
            .task(id: pendingWidgetRoute) {
                guard let route = pendingWidgetRoute else { return }
                openWidgetRoute(route)
                pendingWidgetRoute = nil
            }
            .fullScreenCover(item: $widgetDestination) { destination in
                WidgetLibraryDestinationView(destination: destination)
                    .environment(container)
                    .environment(container.session)
                    .environment(container.router)
                    .modelContainer(container.persistence.modelContainer)
            }
            .task(id: [scenePhase == .active, prefersDubs]) {
                guard scenePhase == .active, prefersDubs,
                      LibraryWidgetPublisher.hasSharedContainer else { return }
                await dub.refresh(preferred: true)
            }
            .task(id: WidgetRefresh(revision: container.session.libraryRevision,
                                    scheduleRevision: prefersDubs ? dub.widgetRevision : 0,
                                    prefersDubs: prefersDubs, scenePhase: scenePhase)) {
                guard scenePhase == .active else { return }
                await LibraryWidgetPublisher.shared.refresh(
                    repository: container.libraryRepository, revision: container.session.libraryRevision,
                    prefersDubs: prefersDubs
                )
            }
            .task(id: FriendsRefresh(owner: container.account.userID,
                                     libraryRevision: container.session.libraryRevision,
                                     sharingRevision: container.account.friendsSharingRevision,
                                     active: scenePhase == .active)) {
                guard scenePhase == .active, !container.session.isReadOnlyPreview else { return }
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                await friendsPublisher.refresh(account: container.account) {
                    try await container.libraryRepository.watchHistoryForSharing()
                }
            }
            .task {
                // Opening may finish after the scene's initial active transition.
                if scenePhase == .active { container.session.appDidBecomeActive() }
                await container.maintainMetadataCache()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    Task { await container.maintainMetadataCache() }
                    container.session.appDidBecomeActive()
                case .background: container.session.appDidEnterBackground()
                default: break
                }
            }
    }

    private func openWidgetRoute(_ route: LibraryWidgetSnapshot.Route) {
        container.router.selectedTab = .shows
        container.router.isShowingSettings = false
        switch route {
        case .shows:
            widgetDestination = nil
        case let .show(id, traktID):
            widgetDestination = .media(MediaID(kind: .show, id: id, traktID: traktID))
        case let .episode(showID, showTraktID, season, number, tmdbID, traktID):
            widgetDestination = .episode(EpisodeRef(showId: showID, showTraktID: showTraktID,
                                                   season: season, episode: number, tmdbID: tmdbID, traktID: traktID))
        }
    }
}

private struct WidgetLibraryDestinationView: View {
    @Environment(\.dismiss) private var dismiss
    let destination: ReleaseNotificationResponseStore.Destination

    var body: some View {
        NavigationStack {
            switch destination {
            case let .episode(ref):
                EpisodeView(ref: ref, onClose: { dismiss() }, closeOnLeading: true)
            case let .media(ref):
                MediaDetailView(ref: ref, onClose: { dismiss() }, closeOnLeading: true)
            }
        }
    }
}

struct LibraryRecoveryView: View {
    let issue: StoreOpeningIssue
    let retry: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.large) {
                    Label("Library Unavailable", systemImage: "externaldrive.badge.exclamationmark")
                        .font(.title2.bold())
                    Text(issue.message)
                    Text("iWatch hasn’t reset or replaced your library.")
                        .foregroundStyle(.secondary)
                    Button("Try Again", action: retry)
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                    Link("Contact Support", destination: URL(string: "https://tylerkeegan.com/iwatch/support/")!)
                        .frame(minHeight: 44)
                    DisclosureGroup("Details") {
                        Text(issue.reference).font(.caption).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppSpacing.large)
            }
            .navigationTitle("iWatch")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
