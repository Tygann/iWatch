import SwiftUI
import SwiftData

struct AppStartupView: View {
    @Bindable var startup: AppStartupController
    @State private var pendingWidgetRoute: LibraryWidgetSnapshot.Route?

    var body: some View {
        Group {
            if let container = startup.container {
                ReadyAppView(container: container, pendingWidgetRoute: $pendingWidgetRoute)
            } else if let issue = startup.issue {
                LibraryRecoveryView(issue: issue) { Task { await startup.open() } }
            } else {
                ProgressView("Opening Library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onOpenURL { url in
            if let route = LibraryWidgetSnapshot.Route(url: url) { pendingWidgetRoute = route }
        }
        .task {
            guard startup.container == nil, startup.issue == nil else { return }
            await startup.open()
        }
    }
}

private struct ReadyAppView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(EnglishDubTracking.preferenceKey) private var prefersDubs = false
    @State private var dub = EnglishDubScheduleState.shared
    @State private var widgetDestination: ReleaseNotificationResponseStore.Destination?
    let container: AppContainer
    @Binding var pendingWidgetRoute: LibraryWidgetSnapshot.Route?

    private struct WidgetRefresh: Equatable {
        var revision: Int
        var scheduleRevision: Int
        var prefersDubs: Bool
        var scenePhase: ScenePhase
    }

    var body: some View {
        ContentView()
            .environment(container)
            .environment(container.session)
            .environment(container.router)
            .modelContainer(container.persistence.modelContainer)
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
