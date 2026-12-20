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
    .contentMarginsDisabled()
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
                route: .show(id: index + 1, traktID: nil), releaseDate: kind == .upcoming
                    ? Calendar.current.date(byAdding: .day, value: index + 1, to: now) : nil
            )
        }
        return .init(date: now, kind: kind, rows: rows)
    }
}

private struct LibraryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins
    let entry: LibraryWidgetEntry

    var body: some View {
        Group {
            if entry.rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    heading(compact: family == .systemSmall)
                    Spacer(minLength: 0)
                    Text(entry.kind.emptyTitle).font(.subheadline.weight(.semibold))
                    Text("Open iWatch").font(.caption).foregroundStyle(.secondary)
                }
                .padding(margins)
                .widgetURL(LibraryWidgetSnapshot.Route.shows.url)
            } else if family == .systemSmall, let row = entry.rows.first {
                LibraryArtworkTile(row: row, kind: entry.kind, date: entry.date, prominent: true) {
                    heading(compact: true)
                }
                .widgetURL(row.route.url)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    heading(compact: false)
                    GeometryReader { geometry in
                        let count = max(1, min(entry.rows.count, 3))
                        let width = max(0, (geometry.size.width - CGFloat(count - 1) * 7) / CGFloat(count))
                        HStack(spacing: 7) {
                            ForEach(entry.rows.prefix(3)) { row in
                                Link(destination: row.route.url) {
                                    LibraryArtworkTile(row: row, kind: entry.kind, date: entry.date, prominent: false) {
                                        EmptyView()
                                    }
                                    .frame(width: width, height: geometry.size.height)
                                    .clipShape(.rect(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(margins)
                .widgetURL(LibraryWidgetSnapshot.Route.shows.url)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
        .containerBackground(for: .widget) { Color(uiColor: .secondarySystemBackground) }
    }

    private func heading(compact: Bool) -> some View {
        Label(
            compact && entry.kind == .continuing ? "Continue" : entry.kind.title,
            systemImage: entry.kind == .continuing ? "play.fill" : entry.kind.icon
        )
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .accessibilityLabel(entry.kind.title)
    }
}

private struct LibraryArtworkTile<Heading: View>: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetContentMargins) private var margins
    let row: LibraryWidgetSnapshot.Row
    let kind: LibraryWidgetKind
    let date: Date
    let prominent: Bool
    @ViewBuilder let heading: () -> Heading

    private var fullColor: Bool { renderingMode == .fullColor }
    private var padding: CGFloat { prominent ? max(10, margins.leading) : 7 }

    var body: some View {
        ZStack {
            GeometryReader { geometry in
                if let data = row.poster, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                        .clipped()
                        .widgetAccentedRenderingMode(.desaturated)
                        .opacity(fullColor ? (kind == .upcoming ? 0.70 : 1) : 0.20)
                } else {
                    Image(systemName: kind.icon)
                        .font(.system(size: prominent ? 43 : 25, weight: .light))
                        .foregroundStyle(.secondary.opacity(0.40))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            tint
            VStack(alignment: .leading, spacing: 2) {
                if prominent { heading() }
                Spacer(minLength: 0)
                if kind == .upcoming { detail }
                Text(row.title)
                    .font((prominent ? Font.subheadline : .caption).weight(.semibold))
                    .lineLimit(2)
                if kind == .continuing { detail }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .foregroundStyle(fullColor ? Color.white : Color.primary)
        }
        .background(fullColor ? Color(uiColor: .darkGray) : Color.primary.opacity(0.12))
        .clipped()
        .accessibilityElement(children: .combine)
    }

    private var tint: some View {
        LinearGradient(stops: [
            .init(color: fullColor ? .black.opacity(prominent ? 0.63 : 0.08) : .clear, location: 0),
            .init(color: .clear, location: 0.34),
            .init(color: fullColor ? .black.opacity(0.72) : Color(uiColor: .systemBackground).opacity(0.80), location: 0.70),
            .init(color: fullColor ? .black.opacity(0.97) : Color(uiColor: .systemBackground), location: 1),
        ], startPoint: .top, endPoint: .bottom)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var detail: some View {
        if kind == .upcoming, let releaseDate = row.releaseDate {
            Text(Calendar.current.isDate(releaseDate, inSameDayAs: date)
                 ? "Today" : releaseDate.formatted(.dateTime.month(.abbreviated).day()))
                .font((prominent ? Font.title3 : .caption).weight(.bold))
                .lineLimit(1)
                .widgetAccentable()
        } else if let subtitle = row.subtitle {
            Text(subtitle.components(separatedBy: " · ").first?
                .replacingOccurrences(of: " E", with: " · E") ?? subtitle)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .opacity(0.90)
        }
    }
}

#if DEBUG
@MainActor
private func artworkPreview(_ kind: LibraryWidgetKind) -> LibraryWidgetEntry {
    let now = Date.now
    let titles = ["The North Star", "Songs of the Sea", "Beyond the Mountains of Glass"]
    let palettes: [(UIColor, UIColor)] = [
        (.systemIndigo, .systemTeal), (.systemBrown, .systemOrange), (.darkGray, .systemGray)
    ]
    let rows = titles.enumerated().map { index, title in
        let (sky, land) = palettes[index]
        let poster = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 180)).pngData { context in
            sky.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 180))
            UIColor.white.withAlphaComponent(0.75).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 60 - index * 10, y: 24, width: 27, height: 27))
            land.setFill()
            let silhouette = UIBezierPath()
            silhouette.move(to: CGPoint(x: 0, y: 118))
            silhouette.addLine(to: CGPoint(x: 37, y: 70 - index * 9))
            silhouette.addLine(to: CGPoint(x: 65, y: 112))
            silhouette.addLine(to: CGPoint(x: 120, y: 81))
            silhouette.addLine(to: CGPoint(x: 120, y: 180))
            silhouette.addLine(to: CGPoint(x: 0, y: 180))
            silhouette.close()
            silhouette.fill()
        }
        return LibraryWidgetSnapshot.Row(
            title: title, subtitle: kind == .continuing ? "S2 E\(index + 3)" : nil,
            route: .show(id: index + 1, traktID: nil), releaseDate: kind == .upcoming
                ? Calendar.current.date(byAdding: .day, value: index, to: now) : nil,
            poster: index == 2 ? nil : poster
        )
    }
    return .init(date: now, kind: kind, rows: rows)
}

#Preview("Continue Watching · Small", as: .systemSmall) {
    ContinueWatchingWidget()
} timeline: {
    artworkPreview(.continuing)
}

#Preview("Continue Watching · Medium", as: .systemMedium) {
    ContinueWatchingWidget()
} timeline: {
    artworkPreview(.continuing)
}

#Preview("Coming Up · Small", as: .systemSmall) {
    ComingUpWidget()
} timeline: {
    artworkPreview(.upcoming)
}

#Preview("Coming Up · Medium", as: .systemMedium) {
    ComingUpWidget()
} timeline: {
    artworkPreview(.upcoming)
}
#endif
