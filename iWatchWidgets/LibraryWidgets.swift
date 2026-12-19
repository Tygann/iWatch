import SwiftUI
import UIKit
import WidgetKit

@main
struct iWatchWidgets: WidgetBundle {
    var body: some Widget {
        ContinueWatchingWidget()
        ComingUpWidget()
    }
}

private enum LibraryWidgetKind: Sendable {
    case continuing, upcoming

    var identifier: String {
        self == .continuing ? LibraryWidgetSnapshot.continueKind : LibraryWidgetSnapshot.comingUpKind
    }

    var title: String { self == .continuing ? "Continue Watching" : "Coming Up" }
    var icon: String { self == .continuing ? "play.circle" : "calendar" }
    var emptyTitle: String { self == .continuing ? "Nothing in progress" : "Nothing scheduled" }
    var explanation: String {
        self == .continuing ? "Pick up with the next episode of your shows."
            : "See the next release dates for the shows you follow."
    }
}

private struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration { libraryConfiguration(.continuing) }
}

private struct ComingUpWidget: Widget {
    var body: some WidgetConfiguration { libraryConfiguration(.upcoming) }
}

@MainActor
private func libraryConfiguration(_ kind: LibraryWidgetKind) -> some WidgetConfiguration {
    StaticConfiguration(kind: kind.identifier, provider: LibraryWidgetProvider(kind: kind)) {
        LibraryWidgetView(entry: $0)
    }
    .configurationDisplayName(kind.title)
    .description(kind.explanation)
    .supportedFamilies([.systemSmall, .systemMedium])
}

private struct LibraryWidgetEntry: TimelineEntry {
    let date: Date
    let kind: LibraryWidgetKind
    let rows: [LibraryWidgetSnapshot.Row]
}

private struct LibraryWidgetProvider: TimelineProvider {
    let kind: LibraryWidgetKind

    func placeholder(in context: Context) -> LibraryWidgetEntry {
        sample()
    }

    func getSnapshot(in context: Context, completion: @escaping (LibraryWidgetEntry) -> Void) {
        completion(context.isPreview ? sample() : entry(at: .now, snapshot: saved()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LibraryWidgetEntry>) -> Void) {
        let now = Date.now
        let snapshot = saved()
        let current = entry(at: now, snapshot: snapshot)
        let rollover = kind == .upcoming ? Calendar.current.dateInterval(of: .day, for: now)?.end : nil
        completion(Timeline(entries: [current], policy: rollover.map { .after($0) } ?? .never))
    }

    private func saved() -> LibraryWidgetSnapshot {
        guard let directory = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: LibraryWidgetSnapshot.appGroup
        ) else { return .empty }
        return LibraryWidgetSnapshot.read(from: directory) ?? .empty
    }

    private func entry(at date: Date, snapshot: LibraryWidgetSnapshot) -> LibraryWidgetEntry {
        let today = Calendar.current.startOfDay(for: date)
        let rows = kind == .continuing ? snapshot.continuing : snapshot.upcoming.filter {
            $0.releaseDate.map { $0 >= today } ?? false
        }
        return .init(date: date, kind: kind, rows: Array(rows.prefix(LibraryWidgetSnapshot.limit)))
    }

    private func sample() -> LibraryWidgetEntry {
        let now = Date.now
        let titles = ["The North Star", "Songs of the Sea", "After the Rain"]
        let rows = titles.enumerated().map { index, title in
            LibraryWidgetSnapshot.Row(
                title: title, subtitle: kind == .continuing ? "S1 E\(index + 2) · Next Episode" : nil,
                route: .shows, releaseDate: kind == .upcoming
                    ? Calendar.current.date(byAdding: .day, value: index + 1, to: now) : nil
            )
        }
        return .init(date: now, kind: kind, rows: rows)
    }
}

private struct LibraryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LibraryWidgetEntry

    var body: some View {
        Group {
            if family == .systemSmall, let row = entry.rows.first {
                small(row)
                    .widgetURL(row.route.url)
            } else if entry.rows.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    heading
                    Spacer(minLength: 0)
                    Text(entry.kind.emptyTitle).font(.subheadline.weight(.semibold))
                    Text("Open iWatch").font(.caption).foregroundStyle(.secondary)
                }
                .widgetURL(LibraryWidgetSnapshot.Route.shows.url)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    heading
                    ForEach(entry.rows) { row in
                        Link(destination: row.route.url) { compact(row) }
                    }
                    Spacer(minLength: 0)
                }
                .widgetURL(LibraryWidgetSnapshot.Route.shows.url)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
        .containerBackground(for: .widget) { Color(uiColor: .secondarySystemBackground) }
    }

    private var heading: some View {
        Label(entry.kind.title, systemImage: entry.kind.icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func small(_ row: LibraryWidgetSnapshot.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            heading
            poster(row)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .clipShape(.rect(cornerRadius: 9))
            Text(row.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            detail(row)
        }
        .accessibilityElement(children: .combine)
    }

    private func compact(_ row: LibraryWidgetSnapshot.Row) -> some View {
        HStack(spacing: 8) {
            poster(row)
                .frame(width: 22, height: 27)
                .clipped()
                .clipShape(.rect(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                detail(row)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func detail(_ row: LibraryWidgetSnapshot.Row) -> some View {
        if let date = row.releaseDate {
            Text(Calendar.current.isDate(date, inSameDayAs: entry.date)
                 ? "Today" : date.formatted(.dateTime.month(.abbreviated).day()))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        } else if let subtitle = row.subtitle {
            Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func poster(_ row: LibraryWidgetSnapshot.Row) -> some View {
        GeometryReader { proxy in
            if let data = row.poster, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            } else {
                Color.secondary.opacity(0.12)
                    .overlay { Image(systemName: "tv").foregroundStyle(.secondary) }
            }
        }
        .accessibilityHidden(true)
    }
}
