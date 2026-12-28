import Observation
import SwiftUI
import SwiftData

// MARK: - Category State

@MainActor
@Observable
final class BrowseCategoryModel {
    struct Section: Identifiable {
        let collection: DiscoveryCollection
        var items: [SearchItem] = []
        var isLoading = true
        var errorText: String?
        var hasResolved = false
        var lastSuccessDay: Date?

        var id: DiscoveryCollection { collection }
    }

    typealias Loader = @MainActor (DiscoveryCollection, @escaping @MainActor ([SearchItem]) -> Void) async throws -> DiscoveryRailResult
    typealias Deadline = @MainActor (DiscoveryCollection) async throws -> Void

    private let loadCollection: Loader
    private let waitForDeadline: Deadline
    @ObservationIgnored private var requests: [DiscoveryCollection: Task<Void, Never>] = [:]
    @ObservationIgnored private var deadlines: [DiscoveryCollection: Task<Void, Never>] = [:]
    @ObservationIgnored private var generations: [DiscoveryCollection: UUID] = [:]

    var sections: [Section]

    convenience init(kind: MediaKind, repository: LibraryRepository, regionCode: String = MovieCatalogCalendar.currentRegion) {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("UITEST_MODE"), arguments.contains("UITEST_BROWSE_DISCOVERY_RECOVERY") {
            var attempts: [DiscoveryCollection: Int] = [:]
            self.init(kind: kind, loadCollection: { collection, progress in
                attempts[collection, default: 0] += 1
                let item = SearchItem(id: 100 + (DiscoveryCollection.allCases.firstIndex(of: collection) ?? 0),
                                      kind: kind, title: "Browse Fixture " + collection.rawValue,
                                      posterPath: nil, year: "2026")
                if collection == .nowPlaying && attempts[collection] == 1 {
                    progress([item])
                    try await Task.sleep(for: .seconds(60))
                }
                if collection == .upcoming && attempts[collection] == 1 {
                    throw AppError.unknown("Fixture unavailable")
                }
                return .init(items: [item], unresolvedCount: 0)
            }, waitForDeadline: { collection in
                try await Task.sleep(for: collection == .nowPlaying ? .milliseconds(400) : .seconds(20))
            })
            return
        }
        #endif
        self.init(kind: kind, loadCollection: { collection, progress in
            try await repository.discoveryRail(kind: kind, collection: collection, regionCode: regionCode, onProgress: progress)
        })
    }

    init(kind: MediaKind, loadCollection: @escaping Loader,
         waitForDeadline: @escaping Deadline = { collection in
             let dateSensitive = collection == .nowPlaying || collection == .upcoming
             try await Task.sleep(for: .seconds(dateSensitive ? 45 : 20))
         }) {
        self.loadCollection = loadCollection
        self.waitForDeadline = waitForDeadline
        sections = DiscoveryCollection.collections(for: kind).map { Section(collection: $0) }
    }

    /// Rows begin independently and publish results as they arrive. A slow
    /// regional rail cannot block Trending, Popular or Top Rated.
    func loadPending() {
        for section in sections where !section.hasResolved && requests[section.collection] == nil {
            start(section.collection)
        }
    }

    func refreshAll() {
        for section in sections where requests[section.collection] == nil { start(section.collection) }
    }

    func retry(_ collection: DiscoveryCollection) {
        guard let section = sections.first(where: { $0.collection == collection }),
              section.errorText != nil, requests[collection] == nil else { return }
        start(collection)
    }

    func cancelOutstandingLoads() {
        for collection in Array(requests.keys) {
            invalidate(collection)
            if let index = sections.firstIndex(where: { $0.collection == collection }) {
                sections[index].isLoading = false
                sections[index].hasResolved = false
                sections[index].errorText = nil
            }
        }
    }

    private func invalidate(_ collection: DiscoveryCollection) {
        // Clear the identity before cancellation so late task completion
        // cannot replace a retried row or a later view lifetime.
        generations[collection] = nil
        requests.removeValue(forKey: collection)?.cancel()
        deadlines.removeValue(forKey: collection)?.cancel()
    }

    private func start(_ collection: DiscoveryCollection) {
        guard let index = sections.firstIndex(where: { $0.collection == collection }),
              requests[collection] == nil else { return }
        let generation = UUID()
        generations[collection] = generation
        if collection == .nowPlaying || collection == .upcoming,
           let day = sections[index].lastSuccessDay, !Calendar.current.isDateInToday(day) {
            sections[index].items = []
        }
        sections[index].isLoading = true
        sections[index].errorText = nil
        sections[index].hasResolved = false

        let loader = loadCollection
        requests[collection] = Task { [weak self] in
            do {
                let result = try await loader(collection) { [weak self] items in
                    self?.publish(items, collection: collection, generation: generation)
                }
                guard !Task.isCancelled else { return }
                self?.finish(collection, generation: generation, result: result)
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(collection, generation: generation, error: error)
            }
        }
        let deadline = waitForDeadline
        deadlines[collection] = Task { [weak self] in
            do { try await deadline(collection) } catch { return }
            guard !Task.isCancelled else { return }
            self?.timeOut(collection, generation: generation)
        }
    }

    private func currentIndex(_ collection: DiscoveryCollection, generation: UUID) -> Int? {
        guard generations[collection] == generation else { return nil }
        return sections.firstIndex(where: { $0.collection == collection })
    }

    private func publish(_ items: [SearchItem], collection: DiscoveryCollection, generation: UUID) {
        guard let index = currentIndex(collection, generation: generation), !items.isEmpty else { return }
        // Confirmed results arrive before the entire date-evidence batch.
        // Preserve any prior row until there is verified replacement content.
        sections[index].items = SearchItem.unique(sections[index].items + items)
        sections[index].lastSuccessDay = .now
    }

    private func finish(_ collection: DiscoveryCollection, generation: UUID, result: DiscoveryRailResult) {
        guard let index = currentIndex(collection, generation: generation) else { return }
        invalidate(collection)
        if result.unresolvedCount == 0 || !result.items.isEmpty { sections[index].items = result.items }
        sections[index].isLoading = false
        sections[index].hasResolved = true
        if result.unresolvedCount == 0 || !result.items.isEmpty { sections[index].lastSuccessDay = .now }
        sections[index].errorText = result.unresolvedCount > 0 ? "Some release dates couldn’t be verified." : nil
    }

    private func fail(_ collection: DiscoveryCollection, generation: UUID, error: Error) {
        guard let index = currentIndex(collection, generation: generation) else { return }
        invalidate(collection)
        sections[index].isLoading = false
        sections[index].hasResolved = true
        sections[index].errorText = error.isCancelled
            ? "Loading was interrupted. Try again."
            : UserFacingError.message(for: error)
    }

    private func timeOut(_ collection: DiscoveryCollection, generation: UUID) {
        guard let index = currentIndex(collection, generation: generation) else { return }
        invalidate(collection)
        sections[index].isLoading = false
        sections[index].hasResolved = true
        sections[index].errorText = sections[index].items.isEmpty
            ? "This is taking longer than expected. Try again."
            : "Some results are still unverified. Try again."
    }
}

// MARK: - Category Screen

struct BrowseCategoryView: View {
    let kind: MediaKind

    @Environment(AppContainer.self) private var container
    @Environment(\.locale) private var locale

    var body: some View {
        let region = locale.region?.identifier ?? "US"
        BrowseCategoryContent(kind: kind, repository: container.libraryRepository, region: region)
            .id(region)
    }
}

private struct BrowseCategoryContent: View {
    let kind: MediaKind
    @State private var model: BrowseCategoryModel

    init(kind: MediaKind, repository: LibraryRepository, region: String) {
        self.kind = kind
        _model = State(initialValue: BrowseCategoryModel(kind: kind, repository: repository, regionCode: region))
    }

    var body: some View {
        BrowseCategoryBody(model: model, kind: kind, title: kind == .movie ? "Movies" : "Shows")
            .task { model.loadPending() }
            .onDisappear { model.cancelOutstandingLoads() }
    }
}

// MARK: - Category Content

private struct BrowseCategoryBody: View {
    @Bindable var model: BrowseCategoryModel
    let kind: MediaKind
    let title: String

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(model.sections) { section in
                    DiscoverySectionView(section: section, kind: kind) { model.retry(section.collection) }
                }
            }
            .padding(.bottom, 24)
        }
        .refreshable { model.refreshAll() }
        .artworkDetailNavigation()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Discovery Components

private struct DiscoverySectionView: View {
    let section: BrowseCategoryModel.Section
    let kind: MediaKind
    let retry: () -> Void

    var body: some View {
        if section.items.isEmpty && (section.isLoading || !section.hasResolved) {
            MediaCollectionRow(title: section.collection.title(for: kind)) {
                ForEach(0..<5, id: \.self) { _ in LoadingPosterTile(width: 110) }
            }
            .scrollDisabled(true)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading \(section.collection.title(for: kind))")
            .accessibilityIdentifier("discovery-loading-\(section.collection.rawValue)")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !section.items.isEmpty {
                    MediaCollectionRow(title: section.collection.title(for: kind)) {
                        SearchCollectionView(title: section.collection.title(for: kind), items: section.items)
                    } content: {
                        ForEach(section.items) { item in
                            MediaTile(ref: item.mediaID, title: item.title, posterPath: item.posterPath, showTitle: true)
                                .environment(\.movieCatalogEntryOrigin, .browse)
                                .frame(width: 110)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if section.isLoading {
                            ProgressView()
                                .accessibilityLabel("Verifying titles")
                                .accessibilityIdentifier("discovery-loading-\(section.collection.rawValue)")
                                .padding(.horizontal)
                                .padding(.top, 12)
                        }
                    }
                } else {
                    Text(section.collection.title(for: kind))
                        .font(.title3.bold())
                        .padding(.horizontal)
                }

                if !section.isLoading, let error = section.errorText {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Try Again", action: retry)
                            .accessibilityIdentifier("discovery-retry-\(section.collection.rawValue)")
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                } else if section.items.isEmpty && section.hasResolved {
                    Text("No titles available.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
            }
        }
    }
}

// MARK: - Previews

#Preview("Movies") {
    CategoryPreview(kind: .movie)
}

#Preview("Shows") {
    CategoryPreview(kind: .show)
}

// MARK: - Preview Support

private enum CategoryPreviewFixtures {
    static func model(kind: MediaKind, repository: LibraryRepository) -> BrowseCategoryModel {
        let model = BrowseCategoryModel(kind: kind, repository: repository)
        model.sections = DiscoveryCollection.collections(for: kind).map { collection in
            BrowseCategoryModel.Section(
                collection: collection,
                items: items(for: kind),
                isLoading: false,
                errorText: nil,
                hasResolved: true
            )
        }
        return model
    }

    private static func items(for kind: MediaKind) -> [SearchItem] {
        let noun = kind == .movie ? "Movie" : "Show"
        return [
            SearchItem(id: 201, kind: kind, title: "Featured \(noun)", posterPath: nil, year: "2025"),
            SearchItem(id: 202, kind: kind, title: "Popular \(noun)", posterPath: nil, year: "2024"),
            SearchItem(id: 203, kind: kind, title: "Classic \(noun)", posterPath: nil, year: "2020")
        ]
    }
}

private struct CategoryPreview: View {
    private let kind: MediaKind
    private let container: AppContainer
    @State private var model: BrowseCategoryModel

    init(kind: MediaKind) {
        let container = AppContainer.preview()
        self.kind = kind
        self.container = container
        _model = State(initialValue: CategoryPreviewFixtures.model(
            kind: kind,
            repository: container.libraryRepository
        ))
    }

    var body: some View {
        NavigationStack {
            BrowseCategoryBody(
                model: model,
                kind: kind,
                title: kind == .movie ? "Movies" : "Shows"
            )
        }
        .environment(container)
        .environment(container.session)
        .environment(container.router)
        .modelContainer(container.persistence.modelContainer)
    }
}
