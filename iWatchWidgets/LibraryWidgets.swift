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
    var isSample = false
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
        galleryEntry(kind)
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
                LibraryArtworkTile(row: row, kind: entry.kind, date: entry.date, prominent: true, sampleIndex: entry.isSample ? 0 : nil) {
                    heading(compact: true)
                }
                .widgetURL(entry.isSample ? LibraryWidgetSnapshot.Route.shows.url : row.route.url)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    heading(compact: false)
                    GeometryReader { geometry in
                        let count = max(1, min(entry.rows.count, 3))
                        let width = max(0, (geometry.size.width - CGFloat(count - 1) * 7) / CGFloat(count))
                        HStack(spacing: 7) {
                            ForEach(Array(entry.rows.prefix(3).enumerated()), id: \.element.id) { index, row in
                                Link(destination: entry.isSample ? LibraryWidgetSnapshot.Route.shows.url : row.route.url) {
                                    LibraryArtworkTile(row: row, kind: entry.kind, date: entry.date, prominent: false, sampleIndex: entry.isSample ? index : nil) {
                                        EmptyView()
                                    }
                                    .frame(width: width, height: geometry.size.height)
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
        .font(.caption.weight(.medium))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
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
    let sampleIndex: Int?
    @ViewBuilder let heading: () -> Heading

    private var fullColor: Bool { renderingMode == .fullColor }
    private var padding: CGFloat { max(10, margins.leading) }

    var body: some View {
        Group {
            if prominent {
                ZStack(alignment: .bottomLeading) {
                    artwork
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.43),
                        .init(color: fullColor ? .black.opacity(0.84) : Color(uiColor: .systemBackground), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 3) {
                        heading()
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(fullColor ? 0.48 : 0), in: Capsule())
                        Spacer(minLength: 0)
                        title
                        if kind == .upcoming {
                            detail
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.white.opacity(fullColor ? 0.22 : 0.10), in: Capsule())
                        } else {
                            detail
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(padding)
                    .foregroundStyle(fullColor ? Color.white : Color.primary)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    artwork
                        .clipShape(.rect(cornerRadius: 8))
                        .frame(minHeight: 12)
                    title
                    detail
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .clipped()
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(row.title)
            .font((prominent ? Font.subheadline : .caption).weight(.semibold))
            .lineLimit(2, reservesSpace: !prominent)
            .minimumScaleFactor(0.75)
            .layoutPriority(1)
    }

    private var artwork: some View {
        GeometryReader { geometry in
            if let data = row.poster, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                    .clipped()
                    .opacity(fullColor ? 1 : 0.25)
            } else if let sampleIndex {
                GalleryPoster(index: sampleIndex)
                    .opacity(fullColor ? 1 : 0.25)
            } else {
                Image(systemName: kind.icon)
                    .font(.system(size: prominent ? 43 : 25, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.40))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(fullColor ? Color(uiColor: .darkGray) : Color.primary.opacity(0.12))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var detail: some View {
        if kind == .upcoming, let releaseDate = row.releaseDate {
            Text(Calendar.current.isDate(releaseDate, inSameDayAs: date)
                 ? "Today" : releaseDate.formatted(.dateTime.month(.abbreviated).day()))
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .widgetAccentable()
        } else if let subtitle = row.subtitle {
            Text(subtitle.components(separatedBy: " · ").first?
                .replacingOccurrences(of: " E", with: " · E") ?? subtitle)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}

// Original vector illustrations compiled into the extension. No asset fetch or
// personal snapshot is used in the gallery, and live entries never opt into them.
private struct GalleryPoster: View {
    let index: Int

    var body: some View {
        Canvas { context, size in
            let palettes: [[Color]] = [
                [.indigo, .cyan, Color(red: 0.07, green: 0.18, blue: 0.32)],
                [.purple, .orange, Color(red: 0.19, green: 0.09, blue: 0.28)],
                [.blue, .mint, Color(red: 0.04, green: 0.23, blue: 0.20)],
            ]
            let palette = palettes[index % palettes.count]
            let w = size.width, h = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(.init(colors: [palette[0], palette[1]]),
                                               startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
            let sun = min(w, h) * 0.43
            context.fill(Path(ellipseIn: CGRect(x: w * [0.31, 0.47, 0.22][index % 3], y: h * 0.15,
                                                width: sun, height: sun)), with: .color(.white.opacity(0.78)))
            for layer in 0..<3 {
                let base = 0.54 + CGFloat(layer) * 0.12
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: h))
                for step in 0...6 {
                    let x = CGFloat(step) / 6
                    let wave = CGFloat((step * 7 + index * 3 + layer * 5) % 11) / 50
                    ridge.addLine(to: CGPoint(x: w * x, y: h * (base + wave)))
                }
                ridge.addLine(to: CGPoint(x: w, y: h))
                ridge.closeSubpath()
                context.fill(ridge, with: .color(palette[2].opacity(0.42 + Double(layer) * 0.22)))
            }
        }
    }
}

private func galleryEntry(_ kind: LibraryWidgetKind) -> LibraryWidgetEntry {
    let now = Date.now
    let titles = ["The North Star", "Songs of the Sea", "Beyond the Mountains of Glass"]
    let rows = titles.enumerated().map { index, title in
        LibraryWidgetSnapshot.Row(
            title: title, subtitle: kind == .continuing ? "S2 E\(index + 3)" : nil,
            route: .show(id: index + 1, traktID: nil), releaseDate: kind == .upcoming
                ? Calendar.current.date(byAdding: .day, value: index, to: now) : nil
        )
    }
    return .init(date: now, kind: kind, rows: rows, isSample: true)
}

#if DEBUG
#Preview("Continue Watching · Small", as: .systemSmall) {
    ContinueWatchingWidget()
} timeline: {
    galleryEntry(.continuing)
}

#Preview("Continue Watching · Medium", as: .systemMedium) {
    ContinueWatchingWidget()
} timeline: {
    galleryEntry(.continuing)
}

#Preview("Coming Up · Small", as: .systemSmall) {
    ComingUpWidget()
} timeline: {
    galleryEntry(.upcoming)
}

#Preview("Coming Up · Medium", as: .systemMedium) {
    ComingUpWidget()
} timeline: {
    galleryEntry(.upcoming)
}
#endif
