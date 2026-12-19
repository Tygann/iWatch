import SwiftUI
import WidgetKit

@MainActor
final class LibraryWidgetPublisher {
    static let shared = LibraryWidgetPublisher()
    private var generation = 0

    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: LibraryWidgetSnapshot.appGroup)
    }

    static var hasSharedContainer: Bool {
        !ProcessInfo.processInfo.arguments.contains("UITEST_MODE") && directory != nil
    }

    func clear() {
        generation &+= 1
        guard Self.hasSharedContainer, let directory = Self.directory else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(LibraryWidgetSnapshot.fileName))
        WidgetCenter.shared.reloadTimelines(ofKind: LibraryWidgetSnapshot.continueKind)
        WidgetCenter.shared.reloadTimelines(ofKind: LibraryWidgetSnapshot.comingUpKind)
    }

    func refresh(repository: LibraryRepository, revision: Int, prefersDubs: Bool, loadArtwork: Bool = true) async {
        guard Self.hasSharedContainer, let directory = Self.directory else { return }
        generation &+= 1
        let request = generation
        guard let snapshot = try? await repository.showLibrarySnapshot(revision: revision),
              !Task.isCancelled, generation == request else { return }

        // Publish fresh text before optional artwork is downloaded. The widget itself never makes network requests.
        let dub = EnglishDubPreviewState.shared
        let previous = LibraryWidgetSnapshot.read(from: directory) ?? .empty
        let schedule = prefersDubs && dub.isAvailable ? dub.schedule : nil
        let lists = Self.rows(snapshot, dubSchedule: schedule)
        let cached: [String: Data] = Dictionary(
            (previous.continuing + previous.upcoming).compactMap { row in
                guard let key = row.artworkKey, let data = row.poster else { return nil }
                return (key, data)
            }, uniquingKeysWith: { first, _ in first }
        )
        func reuse(_ value: (LibraryWidgetSnapshot.Row, String?)) -> LibraryWidgetSnapshot.Row {
            var row = value.0
            row.poster = row.artworkKey.flatMap { cached[$0] }
            return row
        }
        let initial = LibraryWidgetSnapshot(continuing: lists.0.map(reuse), upcoming: lists.1.map(reuse))
        publish(initial, replacing: previous, directory: directory)

        guard loadArtwork else { return }
        var posters = cached
        for (row, path) in lists.0 + lists.1 {
            guard let key = row.artworkKey, posters[key] == nil, let url = ImageURLBuilder.make(path, size: .posterTile) else { continue }
            let image = await ArtworkLoader.shared.image(for: url, targetSize: CGSize(width: 110, height: 165), displayScale: 2)
            guard !Task.isCancelled, generation == request else { return }
            if let data = image?.jpegData(compressionQuality: 0.73), data.count <= 85_000 {
                posters[key] = data
            }
        }
        func decorate(_ row: LibraryWidgetSnapshot.Row) -> LibraryWidgetSnapshot.Row {
            var result = row
            result.poster = row.artworkKey.flatMap { posters[$0] }
            return result
        }
        publish(.init(continuing: initial.continuing.map(decorate), upcoming: initial.upcoming.map(decorate)),
                replacing: initial, directory: directory)
    }

    typealias ArtworkRow = (LibraryWidgetSnapshot.Row, String?)

    static func rows(_ snapshot: ShowLibrarySnapshot, dubSchedule: EnglishDubSchedule?, now: Date = .now)
        -> ([ArtworkRow], [ArtworkRow]) {
        let presentation = EnglishDubPresentation(
            snapshot: snapshot, continueWatching: snapshot.continueWatching,
            preferred: dubSchedule != nil, schedule: dubSchedule ?? .empty, now: now
        )
        let continuing: [ArtworkRow] = presentation.continueWatching.compactMap { item in
            guard let next = item.progress.nextEpisode else { return nil }
            let code = "S\(next.season) E\(next.episode)"
            let subtitle = next.name.map { code + " · " + $0 } ?? code
            return (.init(title: item.title, subtitle: subtitle, route: .episode(
                showID: item.id, showTraktID: item.mediaID.traktID, season: next.season, number: next.episode,
                tmdbID: next.tmdbID > 0 ? next.tmdbID : nil, traktID: next.traktID
            ), releaseDate: nil, artworkKey: item.posterPath), item.posterPath)
        }
        let upcoming: [ArtworkRow] = presentation.comingUp.compactMap { item in
            guard let date = presentation.scheduledDates[item.id] ?? item.status.nextAirDate else { return nil }
            return (.init(title: item.title, subtitle: nil,
                          route: .show(id: item.id, traktID: item.mediaID.traktID), releaseDate: date,
                          artworkKey: item.posterPath), item.posterPath)
        }
        return (Array(continuing.prefix(LibraryWidgetSnapshot.limit)),
                Array(upcoming.prefix(LibraryWidgetSnapshot.limit)))
    }

    private func publish(_ value: LibraryWidgetSnapshot, replacing old: LibraryWidgetSnapshot, directory: URL) {
        guard value != old else { return }
        do {
            try value.write(to: directory)
            if value.continuing != old.continuing {
                WidgetCenter.shared.reloadTimelines(ofKind: LibraryWidgetSnapshot.continueKind)
            }
            if value.upcoming != old.upcoming {
                WidgetCenter.shared.reloadTimelines(ofKind: LibraryWidgetSnapshot.comingUpKind)
            }
        } catch {
            // A missing or temporarily locked widget container must not affect the app.
        }
    }
}
